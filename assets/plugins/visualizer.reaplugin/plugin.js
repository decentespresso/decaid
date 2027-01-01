/* visualizer.reaplugin
 *
 * Contract:
 * - This file must define a function named 'createPlugin'
 * - Factory function receives 'host' object as parameter
 * - Returns a plugin object with onLoad, onUnload, onEvent methods
 */

// Standard factory function - receives host object from PluginManager
function createPlugin(host) {
  "use strict";

  const SHOT_FETCH_DELAY_MS = 5000;
  const NS = "visualizer.reaplugin";
  const LOCAL_API_URL = "http://localhost:8080/api/v1";
  const DEFAULT_SERVER_URL = "https://visualizer.coffee";
  const CANONICAL_ENJOYMENT_MAX = 10;
  const VISUALIZER_ENJOYMENT_SCALE = 10;
  const BEAN_BATCH_LOOKUP_TIMEOUT_MS = 3000;
  const STORAGE_INIT_TIMEOUT_MS = 6000;
  const ISO_DATE_TIME = /^(\d{4})-(\d{2})-(\d{2})(?:[T ]\d{2}:\d{2}(?::\d{2}(?:\.\d+)?)?(?:Z|[+-]\d{2}(?::?\d{2})?)?)?$/;

  let shotFetchTimeoutId = null;
  let backSyncTimeoutId = null;
  let storageInitTimeoutId = null;
  let isUploading = false;

  const state = {
    lastUploadedShot: null,
    lastVisualizerId: null,
    lastCheckedShotId: null,
    username: null,
    password: null,
    serverUrl: DEFAULT_SERVER_URL,
    serverState: {},
    serverStateLoaded: false,
    storageError: null,
    credentialsBlocked: false,
    autoUpload: true,
    lengthThreshold: 5,
    lastMachineState: null,
    // Back-sync: pull metadata edited on Visualizer back onto local shots.
    backSyncEnabled: false,
    backSyncIntervalSeconds: 300,
    backSyncCursor: 0, // newest remote updated_at we've processed
    shotMap: {}, // visualizerId -> localShotId, for our own uploads only
    uploadedGrinderModels: {}, // visualizerId -> exact grinder_model we uploaded
    backSyncState: {}, // visualizerId -> { remoteUpdatedAt }
    backSyncRunning: false,
    localSyncPending: {},
    localSyncRunning: {},
    localSyncSuppressions: {},
    localTagRevisions: {},
    managedLocalTags: {},
    localSyncStatus: { lastCheck: null, lastResult: null, lastError: null, lastShotId: null, lastVisualizerId: null },
    backSyncStatus: { lastCheck: null, lastResult: null, lastError: null, lastApplied: 0 },
  };
  const storedFields = ["lastUploadedShot", "lastVisualizerId", "lastCheckedShotId", "backSyncCursor", "backSyncState", "shotMap", "uploadedGrinderModels", "managedLocalTags"];
  const storageReads = new Set(["lastUploadedShot", "lastVisualizerId", "shotMap", "uploadedGrinderModels", "backSyncCursor", "backSyncState", "managedLocalTags", "serverState"]);
  const legacyState = {};
  let managedLocalTagsReadyResolve;
  let serverStateReadyResolve;
  const serverStateReady = new Promise((resolve) => {
    serverStateReadyResolve = resolve;
  });
  const managedLocalTagsReady = new Promise((resolve) => {
    managedLocalTagsReadyResolve = resolve;
  });

  function safeMessage(message, additionalSecrets = []) {
    let text = String(message);
    const secrets = [state.password, ...additionalSecrets];
    try {
      if (state.username && state.password) secrets.push(btoa(state.username + ":" + state.password));
    } catch (_) {}
    for (const secret of secrets) {
      if (typeof secret === "string" && secret.length > 0) text = text.split(secret).join("[redacted]");
    }
    return text;
  }

  function log(msg) {
    host.log(`[visualizer] ${safeMessage(msg)}`);
  }

  function normalizeServerUrl(value) {
    const text = String(value == null || value === "" ? DEFAULT_SERVER_URL : value).trim();
    const match = /^(https?):\/\/(\[[0-9a-f:.]+\]|[a-z0-9.-]+)(?::([0-9]+))?(\/[^?#\\\s]*)?$/i.exec(text);
    if (!match) throw new Error("Visualizer server URL must be an http or https URL without credentials, query, fragment, or spaces");
    const scheme = match[1].toLowerCase();
    const hostname = match[2].toLowerCase();
    const port = match[3] == null ? null : Number(match[3]);
    if (port != null && (!Number.isInteger(port) || port < 1 || port > 65535)) {
      throw new Error("Visualizer server URL has an invalid port");
    }
    let path = (match[4] || "").replace(/\/+$/, "");
    if (path.split("/").some((part) => /^(\.|%2e){1,2}$/i.test(part))) {
      throw new Error("Visualizer server URL cannot contain dot path segments");
    }
    const suffix = port == null || (scheme === "https" && port === 443) || (scheme === "http" && port === 80) ? "" : `:${port}`;
    return `${scheme}://${hostname}${suffix}${path}`;
  }

  function serverKey(value) {
    return normalizeServerUrl(value);
  }

  function visualizerApiUrl(path) {
    if (state.serverUrlError) throw new Error(state.serverUrlError);
    if (!path.startsWith("/") || path.startsWith("//") || /[\\\r\n]/.test(path)) throw new Error("Invalid Visualizer API path");
    return `${state.serverUrl}/api${path}`;
  }

  function visualizerWebUrl(path) {
    return `${state.serverUrl}${path}`;
  }

  async function waitForServerState() {
    await serverStateReady;
    if (state.storageError) throw new Error(state.storageError);
  }

  function failServerStateInitialization(message) {
    if (state.serverStateLoaded || state.storageError) return;
    if (storageInitTimeoutId !== null) {
      clearTimeout(storageInitTimeoutId);
      storageInitTimeoutId = null;
    }
    state.storageError = message;
    state.credentialsBlocked = true;
    managedLocalTagsReadyResolve();
    serverStateReadyResolve();
    log(message);
  }

  function activeServerState() {
    const key = serverKey(state.serverUrl);
    return state.serverState[key] || {};
  }

  function applyServerState() {
    const stored = activeServerState();
    for (const key of storedFields) {
      if (stored[key] != null) state[key] = stored[key];
    }
    state.managedLocalTags = Object.fromEntries(Object.entries(state.managedLocalTags).map(([id, tags]) => [id, canonicalizeVisualizerTags(tags)]));
  }

  function captureServerState() {
    const current = {};
    for (const key of storedFields) current[key] = state[key];
    state.serverState[serverKey(state.serverUrl)] = current;
  }

  function persistServerState() {
    if (!state.serverStateLoaded || state.storageError || state.serverUrlError) return;
    captureServerState();
    host.storage({
      type: "write",
      key: "serverState",
      namespace: NS,
      data: JSON.stringify(state.serverState),
    });
  }

  function connectionError(error, serverUrl = state.serverUrl, additionalSecrets = []) {
    const message = safeMessage(error?.message || String(error), additionalSecrets);
    if (/certificate|tls|ssl|handshake/i.test(message)) {
      return `Visualizer TLS connection to ${serverUrl} failed. Check the server certificate.`;
    }
    if (/redirect/i.test(message)) return `Visualizer at ${serverUrl} redirected the request. Configure the final server URL; credentials were not forwarded.`;
    if (/failed to fetch|network|connection|timeout|socket/i.test(message)) {
      return `Could not connect to Visualizer at ${serverUrl}. Check the server URL and network connection.`;
    }
    if (/401|403|credential|password|username|unauthori/i.test(message)) {
      return `Visualizer rejected the credentials for ${serverUrl}. Check the username and password.`;
    }
    // Never return arbitrary transport text: a proxy or server can echo
    // credentials or other sensitive request data in an exception message.
    return `Visualizer request to ${serverUrl} failed.`;
  }

  async function visualizerFetch(url, init, serverUrl = state.serverUrl, additionalSecrets = []) {
    try {
      return await fetch(url, { ...init, redirect: "error" });
    } catch (error) {
      throw new Error(connectionError(error, serverUrl, additionalSecrets));
    }
  }

  async function remoteJson(response) {
    try {
      return await response.json();
    } catch (_) {
      throw new Error("Visualizer returned an invalid JSON response.");
    }
  }

  async function fetchShot(shotId) {
    try {
      const url = shotId
        ? `http://localhost:8080/api/v1/shots/${encodeURIComponent(shotId)}`
        : "http://localhost:8080/api/v1/shots/latest";
      const res = await fetch(url);
      if (!res.ok) {
        log(`Failed to fetch shot: HTTP ${res.status}`);
        return null;
      }
      return await remoteJson(res);
    } catch (e) {
      log(`Error fetching shot: ${e.message}`);
      return null;
    }
  }

  function getAuthHeader(authState) {
    if (authState == null) {
      authState = state;
    }

    if (!authState.username || !authState.password) {
      throw new Error("Username or password not configured");
    }
    return "Basic " + btoa(authState.username + ":" + authState.password);
  }

  function buildMultipartBody({ fieldName, filename, contentType, data }) {
    const boundary = "----reaBoundary" + Math.random().toString(16).slice(2);

    const body =
      `--${boundary}\r\n` +
      `Content-Disposition: form-data; name="${fieldName}"; filename="${filename}"\r\n` +
      `Content-Type: ${contentType}\r\n\r\n` +
      data + `\r\n` +
      `--${boundary}--\r\n`;

    return {
      body,
      boundary,
    };
  }
  /// FormData and Blob not available in Flutter_JS
  async function uploadShot(shotData, onRetry) {
    await waitForServerState();
    if (state.credentialsBlocked) throw new Error("Enter credentials again for the selected Visualizer server");
    const retries = 3;
    const delay = 2000;
    const url = visualizerApiUrl("/shots/upload");

    log(`shot duration: ${shotData.duration}`);
    if (shotData.duration < state.lengthThreshold) {
      log(`Not uploading shot because it's too short: ${shotData.duration}`);
      throw new Error(`Not uploading shot because it's too short: ${shotData.duration}`);
    }

    const payload = buildMultipartBody({
      fieldName: "file",
      filename: "file.shot",
      contentType: "application/json",
      data: JSON.stringify(shotData),
    });

    for (let i = 0; i < retries; i++) {
      try {
        const authHeader = getAuthHeader();
        const response = await visualizerFetch(url, {
          method: "POST",
          headers: {
            "Authorization": authHeader,
            "Content-Type": `multipart/form-data; boundary=${payload.boundary}`,
          },
          body: payload.body,
        });

        if (response.ok) {
          return await remoteJson(response);
        }

        // Do not copy an untrusted response body into logs or the host response.
        // A Visualizer server may echo credentials or shot data in an error page.
        throw new Error(`HTTP ${response.status}`);

      } catch (error) {
        log(`Upload attempt ${i + 1}/${retries} failed: ${error.message}`);

        if (i === retries - 1) {
          throw error;
        }

        if (onRetry) {
          onRetry(i + 1, retries);
        }

        await new Promise(res => setTimeout(res, delay));
      }
    }
  }

  function isEspressoUploadFrame(measurement) {
    const substate = measurement?.machine?.state?.substate;
    return substate === 'preinfusion' || substate === 'pouring';
  }

  function visualizerUploadMeasurements(measurements) {
    const firstEspressoIndex = measurements.findIndex(isEspressoUploadFrame);
    if (firstEspressoIndex < 0) {
      throw new Error("Shot has no espresso frames for Visualizer upload.");
    }

    let lastEspressoIndex = firstEspressoIndex;
    for (let i = firstEspressoIndex + 1; i < measurements.length; i++) {
      if (!isEspressoUploadFrame(measurements[i])) break;
      lastEspressoIndex = i;
    }

    return measurements.slice(firstEspressoIndex, lastEspressoIndex + 1);
  }

  function normalizeTags(tags) {
    if (!Array.isArray(tags)) return [];
    return Array.from(new Set(tags.map((tag) => String(tag).trim()).filter((tag) => tag.length > 0)));
  }

  function canonicalizeVisualizerTag(tag) {
    return String(tag).replace(/\s+/g, " ").trim().replace(/[^\w\s-]/g, "").toLowerCase();
  }

  function canonicalizeVisualizerTags(tags) {
    if (!Array.isArray(tags)) return [];
    return Array.from(new Set(
      tags
        .flatMap((tag) => String(tag).split(","))
        .map(canonicalizeVisualizerTag)
        .filter((tag) => tag.length > 0)
    ));
  }

  function extractTags(shot) {
    const annotations = shot?.annotations || {};
    const context = shot?.workflow?.context || {};
    const recipeTags = Array.isArray(context.extras?.tags) ? context.extras.tags : [];
    const shotTags = Array.isArray(annotations.extras?.tags) ? annotations.extras.tags : [];
    return normalizeTags([...recipeTags, ...shotTags]);
  }

  function toVisualizerEnjoyment(value) {
    const number = Number(value);
    if (!Number.isFinite(number)) return null;
    const canonical = Math.min(Math.max(number, 0), CANONICAL_ENJOYMENT_MAX);
    return Math.round(canonical * VISUALIZER_ENJOYMENT_SCALE);
  }

  function tokenizeGrinderText(s) {
    return String(s || "").toLowerCase().split(/[^a-z0-9]+/i).filter(Boolean);
  }

  function combineModelAndBurrs(model, burrs) {
    const trimmedModel = typeof model === "string" ? model.trim() : "";
    const trimmedBurrs = typeof burrs === "string" ? burrs.trim() : "";
    if (!trimmedModel || !trimmedBurrs) return model;
    const modelTokens = new Set(tokenizeGrinderText(trimmedModel));
    const burrTokens = tokenizeGrinderText(trimmedBurrs);
    const alreadyNamed = burrTokens.length > 0 && burrTokens.every((t) => modelTokens.has(t));
    if (alreadyNamed) return model;
    return `${trimmedModel} (${trimmedBurrs})`;
  }

  // Burrs come from the snapshot the shot itself recorded, never from the current
  // grinder record. See doc/AI_PLUGINS_NOTES.md.
  function uploadGrinderModel(context, baseModel) {
    return combineModelAndBurrs(baseModel, context.grinderBurrs);
  }

  function uploadedGrinderModelOf(visualizerShot) {
    const value = visualizerShot?.app?.data?.settings?.grinder_model;
    return typeof value === "string" && value.trim() !== "" ? value : null;
  }

  // The date as written in the ISO value, never converted through UTC. See
  // doc/AI_PLUGINS_NOTES.md.
  function calendarDateOf(isoValue) {
    if (typeof isoValue !== "string") return null;
    const match = ISO_DATE_TIME.exec(isoValue.trim());
    if (!match) return null;
    const [, year, month, day] = match;
    const date = new Date(Date.UTC(Number(year), Number(month) - 1, Number(day)));
    const isRealDate =
      date.getUTCFullYear() === Number(year) &&
      date.getUTCMonth() === Number(month) - 1 &&
      date.getUTCDate() === Number(day);
    return isRealDate ? `${year}-${month}-${day}` : null;
  }

  async function requestBeanBatch(batchId) {
    try {
      const res = await fetch(`${LOCAL_API_URL}/bean-batches/${encodeURIComponent(batchId)}`);
      if (!res.ok) {
        log(`Failed to fetch bean batch ${batchId}: ${res.status} ${res.statusText}`);
        return null;
      }
      return await res.json();
    } catch (e) {
      log(`Error fetching bean batch ${batchId}: ${e.message}`);
      return null;
    }
  }

  // The batch the shot itself recorded, never the current selection. The lookup
  // is optional, so it gets a short deadline of its own and a late answer is
  // ignored. See doc/AI_PLUGINS_NOTES.md.
  async function fetchShotBeanBatch(shot) {
    const batchId = shot?.workflow?.context?.beanBatchId;
    if (typeof batchId !== "string" || batchId.trim() === "") return null;
    let timeoutId = null;
    const timedOut = new Promise((resolve) => {
      timeoutId = setTimeout(() => {
        log(`Bean batch ${batchId} lookup timed out after ${BEAN_BATCH_LOOKUP_TIMEOUT_MS} ms`);
        resolve(null);
      }, BEAN_BATCH_LOOKUP_TIMEOUT_MS);
    });
    try {
      return await Promise.race([requestBeanBatch(batchId), timedOut]);
    } finally {
      clearTimeout(timeoutId);
    }
  }

  function roastSettingsOf(batch) {
    const settings = {};
    const roastDate = calendarDateOf(batch?.roastDate);
    if (roastDate) settings.roast_date = roastDate;
    const roastLevel = typeof batch?.roastLevel === "string" ? batch.roastLevel.trim() : "";
    if (roastLevel) settings.roast_level = roastLevel;
    return settings;
  }

  async function convertShotForUpload(shot) {
    const visualizerShot = convertReaToVisualizerFormat(shot);
    const batch = await fetchShotBeanBatch(shot);
    visualizerShot.app.data.settings = {
      ...visualizerShot.app.data.settings,
      ...roastSettingsOf(batch),
    };
    return visualizerShot;
  }

  function convertReaToVisualizerFormat(reaShot) {
    if (!reaShot || !reaShot.measurements || reaShot.measurements.length === 0) {
      throw new Error("Invalid or empty Decent shot data for conversion.");
    }

    const uploadMeasurements = visualizerUploadMeasurements(reaShot.measurements);
    const firstTimestamp = new Date(uploadMeasurements[0].machine.timestamp).getTime();
    const lastMeasurement = uploadMeasurements[uploadMeasurements.length - 1];
    const lastTimestamp = new Date(lastMeasurement.machine.timestamp).getTime();
    const annotations = reaShot.annotations || {};
    const context = reaShot.workflow?.context || {};
    let totalWaterDispensed = 0;

    const baseGrinderModel = context.grinderModel ?? reaShot.workflow.grinderData?.model;
    const grinderModel = uploadGrinderModel(context, baseGrinderModel);

    const visualizerShot = {
      // start_time: reaShot.measurements[0].machine.timestamp,
      timestamp: Math.floor(firstTimestamp / 1000),
      duration: (lastTimestamp - firstTimestamp) / 1000,
      elapsed: [],
      pressure: { pressure: [], goal: [] },
      flow: { flow: [], goal: [], by_weight: [] },
      temperature: { mix: [], basket: [], goal: [], mix_goal: [] },
      totals: { weight: [], water_dispensed: [] },
      state_change: [],
      profile: reaShot.workflow.profile,
      app: {
        data: {
          settings: {
            bean_weight: String(annotations.actualDoseWeight ?? context.targetDoseWeight ?? reaShot.workflow.doseData?.doseIn ?? 0),
            drink_weight: String(annotations.actualYield ?? lastMeasurement.scale?.weight ?? 0),
            target_weight: String(context.targetYield ?? reaShot.workflow.profile.target_weight),
            grinder_model: grinderModel,
            grinder_setting: context.grinderSetting ?? reaShot.workflow.grinderData?.setting,
            bean_brand: context.coffeeRoaster ?? reaShot.workflow.coffeeData?.roaster,
            bean_type: context.coffeeName ?? reaShot.workflow.coffeeData?.name,
            drink_tds: annotations.drinkTds != null ? String(annotations.drinkTds) : undefined,
            drink_ey: annotations.drinkEy != null ? String(annotations.drinkEy) : undefined,
            espresso_enjoyment: annotations.enjoyment != null ? String(toVisualizerEnjoyment(annotations.enjoyment)) : undefined,
            espresso_notes: annotations.espressoNotes,
          }
        }
      },
    };

    for (let i = 0; i < uploadMeasurements.length; i++) {
      const m = uploadMeasurements[i];
      const machine = m.machine;
      const scale = m.scale;

      const currentTimestamp = new Date(machine.timestamp).getTime();
      const elapsed = (currentTimestamp - firstTimestamp) / 1000;
      if (i > 0) {
        const prevMachine = uploadMeasurements[i - 1].machine;
        const timeDelta = elapsed - visualizerShot.elapsed[i - 1];
        totalWaterDispensed += prevMachine.flow * timeDelta;
      }
      const waterDispensed = Number.isFinite(m.volume) ? m.volume : totalWaterDispensed;

      visualizerShot.elapsed.push(elapsed);

      visualizerShot.pressure.pressure.push(machine.pressure);
      visualizerShot.pressure.goal.push(machine.targetPressure);
      visualizerShot.flow.flow.push(machine.flow);
      visualizerShot.flow.goal.push(machine.targetFlow);
      visualizerShot.flow.by_weight.push(scale?.weightFlow ?? 0);
      visualizerShot.temperature.mix.push(machine.mixTemperature);
      visualizerShot.temperature.basket.push(machine.groupTemperature);
      visualizerShot.temperature.goal.push(machine.targetGroupTemperature);
      visualizerShot.temperature.mix_goal.push(machine.targetMixTemperature);
      visualizerShot.totals.weight.push(scale?.weight ?? 0);
      visualizerShot.totals.water_dispensed.push(waterDispensed / 10);
      // Visualizer's stage parser ignores numeric 0, so the zero-based DE1
      // frame index must be shifted to a 1-based marker.
      visualizerShot.state_change.push(machine.profileFrame + 1);
    }

    return visualizerShot;
  }

  async function handleShotComplete() {
    if (isUploading) return;
    isUploading = true;

    try {
      await waitForServerState();
      if (!state.autoUpload) {
        log("Auto upload disabled, skipping");
        return;
      }

      // Fetch latest shot metadata (without measurements)
      const latestMeta = await fetchShot();
      if (!latestMeta || !latestMeta.id) {
        log("No shot data available");
        return;
      }

      if (latestMeta.id === state.lastCheckedShotId) {
        log(`Shot ${latestMeta.id} already checked`);
        return;
      }

      state.lastCheckedShotId = latestMeta.id;

      if (!state.username || !state.password) {
        log("Username/password not configured. Skipping upload.");
        return;
      }

      // Fetch full shot with measurements for upload
      const fullShot = await fetchShot(latestMeta.id);
      if (!fullShot) {
        log(`Failed to fetch full shot ${latestMeta.id}`);
        return;
      }

      const visualizerShot = await convertShotForUpload(fullShot);
      const result = await uploadShot(visualizerShot, null);
      rememberSuccessfulUpload(fullShot.id, result.id, uploadedGrinderModelOf(visualizerShot));
      syncSuccessfulUpload(fullShot.id, result.id, fullShot);

      log(`Uploaded ${fullShot.id} → ${result.id}`);

      host.emit("shotUploaded", {
        shotId: fullShot.id,
        visualizerId: result.id,
        serverUrl: state.serverUrl,
        shotUrl: visualizerWebUrl(`/shots/${encodeURIComponent(result.id)}`),
        tagSyncPending: true,
        timestamp: Date.now()
      });
    } catch (e) {
      log(`Error: ${e.message}`);
      host.emit("uploadError", {
        error: e.message,
        timestamp: Date.now()
      });
    } finally {
      isUploading = false;
    }
  }

  function handleStorageRead(payload) {
    if (state.serverStateLoaded || state.storageError) return;
    if (!payload || !storageReads.has(payload.key)) return;
    if (payload.key === "serverState") {
      state.serverState = safeParseObject(payload.value) || {};
    } else {
      legacyState[payload.key] = payload.value;
    }
    storageReads.delete(payload.key);
    if (storageReads.size !== 0) return;
    if (!Object.prototype.hasOwnProperty.call(state.serverState, DEFAULT_SERVER_URL)) {
      const migrated = {};
      for (const key of storedFields) {
        if (legacyState[key] == null) continue;
        migrated[key] = ["shotMap", "backSyncState", "uploadedGrinderModels", "managedLocalTags"].includes(key)
          ? safeParseObject(legacyState[key]) || {}
          : key === "backSyncCursor" ? Number(legacyState[key]) || 0 : legacyState[key];
      }
      state.serverState[DEFAULT_SERVER_URL] = migrated;
    }
    applyServerState();
    if (storageInitTimeoutId !== null) {
      clearTimeout(storageInitTimeoutId);
      storageInitTimeoutId = null;
    }
    state.serverStateLoaded = true;
    state.credentialsBlocked = !state.username || !state.password;
    managedLocalTagsReadyResolve();
    serverStateReadyResolve();
  }

  function handleStorageWrite(payload) {
    log(`Saved to storage: ${payload.key}`);
  }

  async function checkCredentials(body) {
    const target = normalizeServerUrl(body?.serverUrl == null ? state.serverUrl : body.serverUrl);
    if (body?.serverUrl == null && state.serverUrlError) throw new Error(state.serverUrlError);
    const authHeader = getAuthHeader(body);
    const redactionSecrets = [body?.password, authHeader];
    const headers = { Authorization: authHeader };
    try {
      const response = await visualizerFetch(`${target}/api/me`, { method: "GET", headers }, target, redactionSecrets);
      if (response.status === 401 || response.status === 403) return { valid: false, serverUrl: target, error: `Visualizer rejected the credentials for ${target}. Check the username and password.` };
      if (!response.ok) return { valid: false, serverUrl: target, error: `Visualizer returned HTTP ${response.status}. Check that ${target} is a Visualizer server.` };
      return { valid: true, serverUrl: target };
    } catch (error) {
      return { valid: false, serverUrl: target, error: connectionError(error, target, redactionSecrets) };
    }
  }

  async function importFromShareCode(shareCode) {
    await waitForServerState();
    if (state.credentialsBlocked) throw new Error("Enter credentials again for the selected Visualizer server");
    const code = shareCode.trim();

    if (!code) {
      throw new Error("No share code provided");
    }

    log(`Importing profile from share code: ${code}`);

    // Step 1: Fetch shot metadata from share code
    const sharedUrl = `${visualizerApiUrl("/shots/shared")}?code=${encodeURIComponent(code)}`;
    log(`Fetching from: ${sharedUrl}`);

    const sharedResponse = await visualizerFetch(sharedUrl, {
      method: 'GET',
      headers: {
        'Authorization': getAuthHeader(),
        'Content-Type': 'application/json'
      }
    });

    if (!sharedResponse.ok) {
      const statusCode = sharedResponse.status;
      if (statusCode === 401) {
        throw new Error("Invalid Visualizer credentials");
      }
      throw new Error(`Failed to fetch share code: HTTP ${statusCode}`);
    }

    const sharedData = await remoteJson(sharedResponse);
    log(`Share code response: ${JSON.stringify(sharedData).slice(0, 200)}`);

    // Handle both array and object responses
    let shotId;
    if (Array.isArray(sharedData)) {
      if (sharedData.length === 0) {
        throw new Error("No shared shots found for this code");
      }
      shotId = sharedData[0]?.id;
    } else {
      shotId = sharedData?.id;
    }

    if (!shotId) {
      throw new Error("Share code response missing shot ID");
    }

    log(`Got shot ID: ${shotId}, fetching profile...`);

    // Step 2: Fetch profile data using shot ID
    const profileUrl = visualizerApiUrl(`/shots/${encodeURIComponent(shotId)}/profile?format=json`);
    log(`Fetching profile from: ${profileUrl}`);

    const profileResponse = await visualizerFetch(profileUrl, {
      method: 'GET',
      headers: {
        'Authorization': getAuthHeader(),
        'Content-Type': 'application/json'
      }
    });

    if (!profileResponse.ok) {
      const statusCode = profileResponse.status;
      if (statusCode === 401) {
        throw new Error("Invalid Visualizer credentials");
      }
      throw new Error(`Failed to fetch profile: HTTP ${statusCode}`);
    }

    const profileData = await remoteJson(profileResponse);
    log(`Fetched profile: ${JSON.stringify(profileData).slice(0, 200)}`);

    // Step 3: POST profile to Decent workflow endpoint
    log(`Posting profile to Decent workflow endpoint...`);
    const workflowResponse = await fetch('http://localhost:8080/api/v1/profiles', {
      method: 'POST',
      headers: {
        'Content-Type': 'application/json'
      },
      body: JSON.stringify({
        profile: profileData,
        metadata: { 'comment': `imported from visualizer: ${profileData.id}` }
      })
    });

    if (!workflowResponse.ok) {
      throw new Error(`Failed to import profile to Decent: HTTP ${workflowResponse.status}`);
    }

    const workflowResult = await remoteJson(workflowResponse);
    log(`Profile imported successfully: ${JSON.stringify(workflowResult).slice(0, 100)}`);

    return {
      success: true,
      profileTitle: profileData.title || 'Imported Profile',
      profileId: workflowResult.id || workflowResult.profile?.id || null,
      shotId: shotId,
      workflowResult: workflowResult
    };
  }

  // ---- Back-sync: pull metadata edited on Visualizer back onto local shots ----

  function safeParseObject(value) {
    if (value == null) return null;
    if (typeof value === "object") return value;
    try {
      const parsed = JSON.parse(value);
      return parsed && typeof parsed === "object" ? parsed : null;
    } catch (e) {
      return null;
    }
  }

  function persistBackSyncState() {
    persistServerState();
  }

  function localShotVisualizerId(shot) {
    const extras = shot?.annotations?.extras || {};
    const marker = extras.visualizerServerUrl ?? extras.visualizer?.serverUrl;
    if (marker == null && state.serverUrl !== DEFAULT_SERVER_URL) return null;
    if (marker != null) {
      try { if (normalizeServerUrl(marker) !== state.serverUrl) return null; } catch (_) { return null; }
    }
    if (extras.visualizerId != null) return String(extras.visualizerId);
    if (extras.visualizer?.shot_id != null) return String(extras.visualizer.shot_id);
    return null;
  }

  async function refreshLocalShotMap() {
    let offset = 0;
    const limit = 100;
    let total = null;
    let added = 0;

    do {
      const res = await fetch(`${LOCAL_API_URL}/shots?limit=${limit}&offset=${offset}&order=desc`);
      if (!res.ok) throw new Error(`Local shots lookup failed: HTTP ${res.status}`);
      const page = await remoteJson(res);
      const items = Array.isArray(page) ? page : (page.items || []);
      if (total == null) total = Number(page.total) || items.length;

      for (const shot of items) {
        const visualizerId = localShotVisualizerId(shot);
        if (!visualizerId || !shot.id) continue;
        if (state.shotMap[visualizerId] !== shot.id) {
          state.shotMap[visualizerId] = shot.id;
          added++;
        }
      }

      offset += items.length;
      if (items.length === 0) break;
    } while (offset < total);

    if (added > 0) {
      persistBackSyncState();
      log(`Back-sync: discovered ${added} local Visualizer mapping(s)`);
    }
    return { total: Object.keys(state.shotMap).length, added };
  }

  function rememberUpload(localId, visualizerId, uploadedGrinderModel) {
    if (!localId || visualizerId == null) return;
    const id = String(visualizerId);
    state.shotMap = { ...state.shotMap, [id]: localId };
    state.uploadedGrinderModels = { ...state.uploadedGrinderModels };
    if (uploadedGrinderModel == null) {
      delete state.uploadedGrinderModels[id];
    } else {
      state.uploadedGrinderModels[id] = uploadedGrinderModel;
    }
    persistBackSyncState();
    const update = { annotations: { extras: { visualizerId: String(visualizerId), visualizerServerUrl: state.serverUrl } } };
    suppressLocalSync(localId, update);
    fetch(`${LOCAL_API_URL}/shots/${encodeURIComponent(localId)}`, {
      method: "PUT",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify(update),
    })
      .then((response) => {
        if (!response.ok) throw new Error(`HTTP ${response.status}`);
      })
      .catch((e) => {
        consumeLocalSyncSuppression(localId, update);
        log(`Could not stamp visualizerId on ${localId}: ${e.message}`);
      });
  }

  // A remote model edit we apply locally makes our recorded upload string stale: keeping
  // it would suppress a later revert to that very value. See doc/AI_PLUGINS_NOTES.md.
  function forgetUploadedGrinderModel(visualizerId) {
    const id = String(visualizerId);
    if (!hasOwn(state.uploadedGrinderModels, id)) return;
    state.uploadedGrinderModels = { ...state.uploadedGrinderModels };
    delete state.uploadedGrinderModels[id];
  }

  function rememberSuccessfulUpload(localId, visualizerId, uploadedGrinderModel) {
    state.lastUploadedShot = localId;
    state.lastVisualizerId = visualizerId;
    persistServerState();
    rememberUpload(localId, visualizerId, uploadedGrinderModel);
  }

  function syncSuccessfulUpload(localId, visualizerId, fallbackShot) {
    const id = String(visualizerId);
    const tagRevision = Number(state.localTagRevisions[id]) || 0;
    return fetchShot(localId)
      .then((currentShot) => {
        if ((Number(state.localTagRevisions[id]) || 0) !== tagRevision) {
          return { skipped: "newer tag update" };
        }
        return queueLocalSync(localId, id, { tags: extractTags(currentShot || fallbackShot) });
      })
      .catch((e) => {
        log(`Post-upload tag sync failed for ${localId}: ${e.message}`);
        recordLocalSyncStatus(localId, visualizerId, "error", e.message);
      });
  }

  async function visualizerGet(path) {
    await waitForServerState();
    if (state.credentialsBlocked) throw new Error("Enter credentials again for the selected Visualizer server");
    const res = await visualizerFetch(visualizerApiUrl(path), {
      method: "GET",
      headers: { "Authorization": getAuthHeader(), "Content-Type": "application/json" },
    });
    if (!res.ok) throw new Error(`HTTP ${res.status}`);
    return await remoteJson(res);
  }

  async function visualizerPatch(path, body) {
    await waitForServerState();
    if (state.credentialsBlocked) throw new Error("Enter credentials again for the selected Visualizer server");
    const res = await visualizerFetch(visualizerApiUrl(path), {
      method: "PATCH",
      headers: {
        "Authorization": getAuthHeader(),
        "Content-Type": "application/json",
        "Accept": "application/json"
      },
      body: JSON.stringify(body),
    });
    if (!res.ok) {
      if ((res.status === 400 || res.status === 403) && hasOwn(body?.shot, "tag_list")) {
        throw new Error(`Visualizer tag sync requires Visualizer Premium. HTTP ${res.status}`);
      }
      throw new Error(`HTTP ${res.status}`);
    }
    return await remoteJson(res);
  }

  function withoutKey(object, key) {
    return Object.fromEntries(Object.entries(object).filter(([entryKey]) => entryKey !== key));
  }

  function suppressLocalSync(localId, patch) {
    if (!localId) return;
    const id = String(localId);
    state.localSyncSuppressions = {
      ...state.localSyncSuppressions,
      [id]: [...(state.localSyncSuppressions[id] || []), JSON.stringify(patch || {})]
    };
    setTimeout(() => consumeLocalSyncSuppression(id, patch), 10000);
  }

  function consumeLocalSyncSuppression(localId, patch) {
    const id = String(localId || "");
    const suppressions = state.localSyncSuppressions[id] || [];
    const index = suppressions.indexOf(JSON.stringify(patch || {}));
    if (index < 0) return false;
    const remaining = [...suppressions.slice(0, index), ...suppressions.slice(index + 1)];
    state.localSyncSuppressions = remaining.length > 0
      ? { ...state.localSyncSuppressions, [id]: remaining }
      : withoutKey(state.localSyncSuppressions, id);
    return true;
  }

  function visualizerIdForLocalShot(shot) {
    const localId = shot?.id;
    if (!localId) return null;
    const stampedId = localShotVisualizerId(shot);
    if (stampedId != null) return stampedId;
    if (state.lastUploadedShot === localId && state.lastVisualizerId != null) {
      return String(state.lastVisualizerId);
    }
    for (const [visualizerId, mappedLocalId] of Object.entries(state.shotMap)) {
      if (mappedLocalId === localId) return String(visualizerId);
    }
    return null;
  }

  function hasOwn(object, key) {
    return object != null && Object.prototype.hasOwnProperty.call(object, key);
  }

  function localTagsTouched(patch) {
    if (hasOwn(patch, "metadata")) {
      if (patch.metadata == null || hasOwn(patch.metadata, "tags")) return true;
    }
    if (hasOwn(patch, "annotations")) {
      if (patch.annotations == null) return true;
      if (hasOwn(patch.annotations, "extras")) {
        if (patch.annotations.extras == null || hasOwn(patch.annotations.extras, "tags")) return true;
      }
    }
    if (hasOwn(patch, "workflow")) {
      if (patch.workflow == null) return true;
      if (hasOwn(patch.workflow, "context")) {
        if (patch.workflow.context == null) return true;
        if (hasOwn(patch.workflow.context, "extras")) {
          if (patch.workflow.context.extras == null || hasOwn(patch.workflow.context.extras, "tags")) return true;
        }
      }
    }
    return false;
  }

  // Build a Visualizer update from a local shot. In edit mode (force=false) a
  // field is pushed ONLY when the incoming patch touched it, so editing one
  // field (e.g. enjoyment) never re-sends — and clobbers — Visualizer-side
  // edits to other fields that haven't been back-synced yet. In force mode
  // (manual full sync) every mapped field is pushed: local-wins.
  function localShotToVisualizerUpdate(shot, patch, force) {
    const annotations = shot.annotations || {};
    const context = shot.workflow?.context || {};
    const patchAnnotations = patch?.annotations || {};
    const patchContext = patch?.workflow?.context || {};
    const payload = {};
    const touched = (source, sourceKey) => force === true || hasOwn(source, sourceKey);
    const setNumber = (key, value, source, sourceKey, transform) => {
      if (!touched(source, sourceKey)) return;
      if (hasOwn(source, sourceKey) && (value == null || value === "")) {
        payload[key] = null;
        return;
      }
      if (value == null || value === "") return;
      const number = Number(value);
      if (!Number.isFinite(number)) return;
      payload[key] = transform ? transform(number) : String(number);
    };
    const setString = (key, value, source, sourceKey, extraTouched) => {
      if (!extraTouched && !touched(source, sourceKey)) return;
      if ((extraTouched || hasOwn(source, sourceKey)) && (value == null || value === "")) {
        payload[key] = null;
        return;
      }
      if (typeof value === "string" && value.trim() !== "") payload[key] = value;
    };

    setNumber("espresso_enjoyment", annotations.enjoyment, patchAnnotations, "enjoyment", toVisualizerEnjoyment);
    setNumber("drink_tds", annotations.drinkTds, patchAnnotations, "drinkTds");
    setNumber("drink_ey", annotations.drinkEy, patchAnnotations, "drinkEy");
    setNumber("bean_weight", annotations.actualDoseWeight ?? context.targetDoseWeight, patchAnnotations, "actualDoseWeight");
    setNumber("drink_weight", annotations.actualYield ?? context.targetYield, patchAnnotations, "actualYield");
    setString(
      "espresso_notes",
      annotations.espressoNotes,
      patchAnnotations,
      "espressoNotes",
      hasOwn(patch, "shotNotes")
    );
    setString("barista", context.baristaName, patchContext, "baristaName");
    setString("grinder_setting", context.grinderSetting, patchContext, "grinderSetting");
    setString("bean_brand", context.coffeeRoaster, patchContext, "coffeeRoaster");
    setString("bean_type", context.coffeeName, patchContext, "coffeeName");
    // profile_title has no patch key; only send it in a full (force) sync.
    if (force === true) {
      const title = shot.workflow?.profile?.title || shot.workflow?.name;
      if (typeof title === "string" && title.trim() !== "") payload.profile_title = title;
    }
    if (force === true || localTagsTouched(patch)) {
      payload.tags = extractTags(shot);
    }

    return payload;
  }

  function recordLocalSyncStatus(shotId, visualizerId, result, error) {
    state.localSyncStatus = {
      lastCheck: Date.now(),
      lastResult: result || null,
      lastError: error || null,
      lastShotId: shotId || null,
      lastVisualizerId: visualizerId || null,
    };
  }

  async function mergeCurrentVisualizerTags(visualizerId, pending) {
    if (!hasOwn(pending.update, "tags")) {
      return { update: pending.update, managedTags: null };
    }
    await managedLocalTagsReady;
    const detail = await visualizerGet(`/shots/${encodeURIComponent(visualizerId)}?essentials=1`);
    const localTags = normalizeTags(pending.update.tags);
    const managedTags = new Set(canonicalizeVisualizerTags(state.managedLocalTags[visualizerId]));
    const remoteOnlyTags = normalizeTags(detail?.tags).filter(
      (tag) => !managedTags.has(canonicalizeVisualizerTag(tag))
    );
    const remoteOnlySet = new Set(canonicalizeVisualizerTags(remoteOnlyTags));
    return {
      update: { ...pending.update, tags: normalizeTags([...localTags, ...remoteOnlyTags]) },
      managedTags: canonicalizeVisualizerTags(localTags).filter((tag) => !remoteOnlySet.has(tag))
    };
  }

  async function drainLocalSync(visualizerId) {
    while (state.localSyncPending[visualizerId]) {
      const pending = state.localSyncPending[visualizerId];
      try {
        const merged = await mergeCurrentVisualizerTags(visualizerId, pending);
        if (merged.managedTags !== null) {
          state.managedLocalTags = {
            ...state.managedLocalTags,
            [visualizerId]: merged.managedTags
          };
          persistBackSyncState();
        }
        const visualizerUpdate = hasOwn(merged.update, "tags")
          ? { ...withoutKey(merged.update, "tags"), tag_list: merged.update.tags }
          : merged.update;
        const detail = await visualizerPatch(`/shots/${encodeURIComponent(visualizerId)}`, { shot: visualizerUpdate });
        const updatedAt = Number(detail?.updated_at) || Number(detail?.meta?.visualizer?.updated_at) || 0;
        if (updatedAt > 0) {
          state.backSyncState = {
            ...state.backSyncState,
            [visualizerId]: { remoteUpdatedAt: updatedAt }
          };
          persistBackSyncState();
        }
        const current = state.localSyncPending[visualizerId];
        if (current?.revision !== pending.revision) {
          const update = Object.fromEntries(
            Object.entries(current.update).filter(([key, value]) =>
              !hasOwn(pending.update, key) || JSON.stringify(value) !== JSON.stringify(pending.update[key])
            )
          );
          if (Object.keys(update).length > 0) {
            state.localSyncPending = {
              ...state.localSyncPending,
              [visualizerId]: { ...current, update }
            };
            continue;
          }
        }
        state.localSyncPending = withoutKey(state.localSyncPending, visualizerId);
        host.emit("shotForwardSynced", {
          shotId: pending.shotId,
          visualizerId,
          timestamp: Date.now()
        });
        log(`Local sync: updated ${pending.shotId} → ${visualizerId}`);
        recordLocalSyncStatus(pending.shotId, visualizerId, "updated", null);
        return { ok: true, visualizerId };
      } catch (e) {
        const current = state.localSyncPending[visualizerId] || pending;
        if (current.revision !== pending.revision) continue;
        state.localSyncPending = withoutKey(state.localSyncPending, visualizerId);
        log(`Local sync failed for ${current.shotId}: ${e.message}`);
        host.emit("shotForwardSyncError", {
          shotId: current.shotId,
          visualizerId,
          error: e.message,
          timestamp: Date.now()
        });
        recordLocalSyncStatus(current.shotId, visualizerId, "error", e.message);
        return { error: e.message, visualizerId };
      }
    }
    return { ok: true, visualizerId };
  }

  function startLocalSync(visualizerId) {
    const id = String(visualizerId);
    if (state.localSyncRunning[id]) return state.localSyncRunning[id];
    const running = drainLocalSync(id).finally(() => {
      state.localSyncRunning = withoutKey(state.localSyncRunning, id);
      if (state.localSyncPending[id]) startLocalSync(id);
    });
    state.localSyncRunning = { ...state.localSyncRunning, [id]: running };
    return running;
  }

  function queueLocalSync(shotId, visualizerId, update) {
    const id = String(visualizerId);
    const previous = state.localSyncPending[id] || {};
    if (hasOwn(update, "tags")) {
      state.localTagRevisions = {
        ...state.localTagRevisions,
        [id]: (Number(state.localTagRevisions[id]) || 0) + 1
      };
    }
    state.localSyncPending = {
      ...state.localSyncPending,
      [id]: {
        shotId,
        update: { ...(previous.update || {}), ...update },
        revision: (Number(previous.revision) || 0) + 1
      }
    };
    return startLocalSync(id);
  }

  async function pushLocalShotUpdate(shot, patch, opts) {
    await waitForServerState();
    opts = opts || {};
    if (!shot || !shot.id) {
      recordLocalSyncStatus(null, null, "skipped: missing shot", null);
      return { skipped: "missing shot" };
    }
    if (!opts.force && consumeLocalSyncSuppression(shot.id, patch)) {
      recordLocalSyncStatus(shot.id, null, "skipped: suppressed", null);
      return { skipped: "suppressed" };
    }
    if (!state.username || !state.password) {
      recordLocalSyncStatus(shot.id, null, "skipped: no credentials", null);
      return { skipped: "no credentials" };
    }

    const visualizerId = visualizerIdForLocalShot(shot);
    if (!visualizerId) {
      log(`Local sync: ${shot.id} has no visualizer mapping`);
      recordLocalSyncStatus(shot.id, null, "skipped: no mapping", null);
      return { skipped: "no mapping" };
    }

    const update = localShotToVisualizerUpdate(shot, patch || {}, opts.force === true);
    if (Object.keys(update).length === 0) {
      recordLocalSyncStatus(shot.id, visualizerId, "skipped: empty update", null);
      return { skipped: "empty update" };
    }

    return await queueLocalSync(shot.id, visualizerId, update);
  }

  async function syncLocalShotNow(shotId) {
    await waitForServerState();
    const id = shotId || state.lastUploadedShot;
    if (!id) {
      recordLocalSyncStatus(null, null, "skipped: no shot id", null);
      return { skipped: "no shot id" };
    }
    const shot = await fetchShot(id);
    if (!shot) {
      recordLocalSyncStatus(id, null, "error", "shot not found");
      return { error: "shot not found" };
    }
    return await pushLocalShotUpdate(shot, {}, { force: true });
  }

  // /api/me returns 401 on bad creds, 200 when valid. Gate back-sync on it so we
  // never hit /api/shots unauthenticated (which would return the public feed).
  async function verifyCredentials() {
    try {
      await waitForServerState();
      if (state.credentialsBlocked) return null;
      const res = await visualizerFetch(visualizerApiUrl("/me"), {
        method: "GET",
        headers: { "Authorization": getAuthHeader() },
      });
      if (res.status === 401 || res.status === 403) return null;
      if (!res.ok) throw new Error(`Visualizer returned HTTP ${res.status}. Check the server URL.`);
      return await remoteJson(res);
    } catch (e) {
      log(`Back-sync: /me check failed: ${e.message}`);
      throw e;
    }
  }

  // The shot index echoes the authenticated user's id at the top level. If it's
  // present and isn't us, we are not looking at our own shots — bail rather than
  // risk writing someone else's edits onto local shots. (Absent => older server
  // without the field; the own-uploads map downstream is the real backstop, so
  // don't hard-fail on absence.)
  function assertOwnShotIndex(resp, myUserId) {
    if (!resp || Array.isArray(resp)) return;
    if (resp.user_id != null && myUserId != null && String(resp.user_id) !== String(myUserId)) {
      throw new Error("shot index user_id mismatch");
    }
  }

  // Authenticated → server returns only Current.user.shots, and `updated_after`
  // (Unix seconds) makes it return only shots changed since our cursor. So we
  // just page newest-first until a short page; no client-side cursor comparison.
  // Older servers ignore the unknown param and return everything, but the
  // per-shot sync state below still prevents re-applying unchanged shots.
  async function listChangedShots(cursor, myUserId) {
    const items = [];
    const maxPages = 20;
    const after = cursor > 0 ? `&updated_after=${cursor}` : "";
    for (let page = 1; page <= maxPages; page++) {
      const resp = await visualizerGet(`/shots?sort=updated_at&items=50&page=${page}${after}`);
      assertOwnShotIndex(resp, myUserId);
      const data = Array.isArray(resp) ? resp : (resp && resp.data) || [];
      if (data.length === 0) break;
      for (const shot of data) {
        items.push({ id: String(shot.id), updatedAt: Number(shot.updated_at) || 0 });
      }
      if (data.length < 50) break;
      if (page === maxPages) {
        log(`Back-sync: hit ${maxPages}-page cap (${items.length} changed shots); remaining advance next tick`);
      }
    }
    return items;
  }

  // Newest remote updated_at, for the first-run baseline — one item, so enabling
  // back-sync records a starting point without paging the whole library.
  async function newestRemoteUpdatedAt(myUserId) {
    const resp = await visualizerGet(`/shots?sort=updated_at&items=1`);
    assertOwnShotIndex(resp, myUserId);
    const data = Array.isArray(resp) ? resp : (resp && resp.data) || [];
    return data.reduce((max, shot) => Math.max(max, Number(shot.updated_at) || 0), 0);
  }

  // Build a partial reaprime shot update from a visualizer shot detail. PUT
  // /api/v1/shots/<id> deep-merges it, so only the changed fields are sent.
  function mapRemoteToLocal(remote) {
    const annotations = {};
    const context = {};
    const extras = {};
    const has = (key) => Object.prototype.hasOwnProperty.call(remote || {}, key);
    const numberField = (key) => {
      const value = has(key) ? remote[key] : null;
      if (value == null || value === "") return null;
      const number = Number(value);
      return Number.isFinite(number) ? number : undefined;
    };
    const stringField = (key) => {
      const value = has(key) ? remote[key] : null;
      if (value == null) return null;
      if (typeof value !== "string") return undefined;
      return value.trim() === "" ? null : value;
    };
    const set = (obj, key, value) => {
      if (value !== undefined) obj[key] = value;
    };

    set(annotations, "drinkTds", numberField("drink_tds"));
    set(annotations, "drinkEy", numberField("drink_ey"));
    const remoteEnjoyment = numberField("espresso_enjoyment");
    set(
      annotations,
      "enjoyment",
      typeof remoteEnjoyment === "number"
        ? Math.min(Math.max(remoteEnjoyment, 0), 100) / VISUALIZER_ENJOYMENT_SCALE
        : remoteEnjoyment
    );
    if (has("espresso_notes")) {
      set(annotations, "espressoNotes", stringField("espresso_notes"));
    }
    set(annotations, "actualDoseWeight", numberField("bean_weight"));
    set(annotations, "actualYield", numberField("drink_weight"));
    set(context, "coffeeRoaster", stringField("bean_brand"));
    set(context, "coffeeName", stringField("bean_type"));
    set(context, "grinderModel", stringField("grinder_model"));
    set(context, "grinderSetting", stringField("grinder_setting"));

    for (const key of ["roast_level", "roast_date", "bean_notes", "private_notes",
      "tags", "fragrance", "aroma", "flavor", "aftertaste", "acidity",
      "bitterness", "sweetness", "mouthfeel"]) {
      set(extras, key, has(key) ? (remote[key] == null || remote[key] === "" ? null : remote[key]) : null);
    }

    const update = {};
    if (Object.keys(annotations).length || Object.keys(extras).length) {
      update.annotations = annotations;
      if (Object.keys(extras).length) update.annotations.extras = { visualizer: extras };
    }
    if (Object.keys(context).length) update.workflow = { context };
    return update;
  }

  function normalizeGrinderModelText(s) {
    return String(s == null ? "" : s).trim().toLowerCase().replace(/\s+/g, " ");
  }

  // Only normalized equality with what we uploaded counts as an echo, so a genuine
  // Visualizer edit of the same shape still applies. See doc/AI_PLUGINS_NOTES.md.
  async function shouldSkipBackSyncedGrinderModel(visualizerId, localId, remoteGrinderModel) {
    if (typeof remoteGrinderModel !== "string" || remoteGrinderModel.trim() === "") return false;
    const remote = normalizeGrinderModelText(remoteGrinderModel);

    const uploaded = state.uploadedGrinderModels[String(visualizerId)];
    if (uploaded != null) return remote === normalizeGrinderModelText(uploaded);

    const shot = await fetchShot(localId);
    if (!shot) return false;
    const context = shot.workflow?.context || {};
    const baseModel = context.grinderModel ?? shot.workflow?.grinderData?.model;
    if (baseModel == null) return false;
    const base = normalizeGrinderModelText(baseModel);
    return remote === base || remote === normalizeGrinderModelText(uploadGrinderModel(context, baseModel));
  }

  async function runBackSync(opts) {
    opts = opts || {};
    if (state.backSyncRunning) return { skipped: "already running" };
    if (!state.backSyncEnabled && !opts.force) return { skipped: "disabled" };
    if (!state.username || !state.password) return { skipped: "no credentials" };

    state.backSyncRunning = true;
    state.backSyncStatus.lastCheck = Date.now();
    let applied = 0;
    try {
      // 1) Never query shots unless we're a verified, authenticated user.
      const me = await verifyCredentials();
      if (me == null) {
        state.backSyncStatus.lastError = "invalid credentials";
        log("Back-sync: credentials not valid — not querying shots");
        return { error: "invalid credentials" };
      }
      const myUserId = me.id != null ? me.id : (me.user_id != null ? me.user_id : (me.user && me.user.id));

      // The map is persisted and kept current on upload via rememberUpload, so
      // routine ticks rely on it; only a forced run re-pages the whole library
      // (heavy on large libraries) to rediscover mappings stamped out-of-band.
      const forceAll = opts.force === true;
      const localMap = forceAll
        ? await refreshLocalShotMap()
        : { total: Object.keys(state.shotMap).length, added: 0 };

      // 2) First run: set a baseline and apply nothing, so enabling back-sync
      // doesn't rewrite the entire history. Record the newest remote updated_at
      // (one item) rather than paging the whole library.
      if (!forceAll && state.backSyncCursor === 0) {
        state.backSyncCursor = await newestRemoteUpdatedAt(myUserId);
        persistBackSyncState();
        state.backSyncStatus.lastResult = "baseline set";
        state.backSyncStatus.lastError = null;
        log(`Back-sync baseline set at ${state.backSyncCursor}`);
        return { baseline: true };
      }

      const items = forceAll
        ? Object.keys(state.shotMap).map((id) => ({ id, updatedAt: 0, force: true }))
        : await listChangedShots(state.backSyncCursor, myUserId);

      // Process oldest-first so the cursor advances monotonically.
      const ordered = items.slice().sort((a, b) => a.updatedAt - b.updatedAt);
      let maxProcessed = state.backSyncCursor;
      let cursorBlocked = false;
      for (const item of ordered) {
        // 3) Only ever touch shots we uploaded ourselves.
        const localId = state.shotMap[item.id];
        if (!localId) {
          if (!cursorBlocked) maxProcessed = Math.max(maxProcessed, item.updatedAt);
          continue;
        }

        const prev = state.backSyncState[item.id];
        if (!item.force && prev && Number(prev.remoteUpdatedAt) >= item.updatedAt) {
          if (!cursorBlocked) maxProcessed = Math.max(maxProcessed, item.updatedAt);
          continue;
        }

        let detail;
        try {
          detail = await visualizerGet(`/shots/${encodeURIComponent(item.id)}?essentials=1`);
        } catch (e) {
          log(`Back-sync: failed to fetch ${item.id}: ${e.message}`);
          cursorBlocked = true;
          continue;
        }
        const itemUpdatedAt = Number(detail?.updated_at) || item.updatedAt || 0;

        const update = mapRemoteToLocal(detail);
        let appliedGrinderModelEdit = false;
        if (hasOwn(update.workflow?.context, "grinderModel")) {
          const remoteGrinderModel = update.workflow.context.grinderModel;
          const remoteNamesModel =
            typeof remoteGrinderModel === "string" && remoteGrinderModel.trim() !== "";
          if (remoteNamesModel && await shouldSkipBackSyncedGrinderModel(item.id, localId, remoteGrinderModel)) {
            delete update.workflow.context.grinderModel;
            if (Object.keys(update.workflow.context).length === 0) delete update.workflow;
          } else if (remoteNamesModel) {
            update.workflow.context.grinderBurrs = null;
            appliedGrinderModelEdit = true;
          }
        }
        let processed = Object.keys(update).length === 0;
        if (Object.keys(update).length > 0) {
          suppressLocalSync(localId, update);
          const res = await fetch(`${LOCAL_API_URL}/shots/${encodeURIComponent(localId)}`, {
            method: "PUT",
            headers: { "Content-Type": "application/json" },
            body: JSON.stringify(update),
          });
          if (res.ok) {
            applied++;
            processed = true;
            if (appliedGrinderModelEdit) forgetUploadedGrinderModel(item.id);
            host.emit("shotBackSynced", { shotId: localId, visualizerId: item.id, timestamp: Date.now() });
          } else {
            consumeLocalSyncSuppression(localId, update);
            log(`Back-sync: PUT ${localId} failed ${res.status}`);
          }
        }

        if (processed) {
          state.backSyncState[item.id] = { remoteUpdatedAt: itemUpdatedAt };
          if (!cursorBlocked) maxProcessed = Math.max(maxProcessed, itemUpdatedAt);
        } else {
          cursorBlocked = true;
        }
      }

      state.backSyncCursor = maxProcessed;
      persistBackSyncState();
      state.backSyncStatus.lastResult = `applied ${applied}${forceAll ? ` (checked ${items.length}, mapped ${localMap.total})` : ''}`;
      state.backSyncStatus.lastApplied = applied;
      state.backSyncStatus.lastError = null;
      log(`Back-sync applied ${applied} change(s)`);
      return { applied };
    } catch (e) {
      state.backSyncStatus.lastError = e.message;
      log(`Back-sync error: ${e.message}`);
      return { error: e.message };
    } finally {
      state.backSyncRunning = false;
    }
  }

  // Arm a single back-sync run after delayMs, then re-arm at the configured
  // interval. A no-op (and cancels any pending run) when back-sync is disabled.
  function armBackSync(delayMs) {
    if (backSyncTimeoutId !== null) {
      clearTimeout(backSyncTimeoutId);
      backSyncTimeoutId = null;
    }
    if (!state.backSyncEnabled) return;
    backSyncTimeoutId = setTimeout(async () => {
      backSyncTimeoutId = null;
      try { await runBackSync(); } catch (e) { log(`Back-sync tick error: ${e.message}`); }
      const configured = Number(state.backSyncIntervalSeconds) || 300;
      const intervalSeconds = Math.max(60, configured);
      if (configured < 60) {
        log(`Back-sync interval ${configured}s is below the 60s minimum, clamped to 60s`);
      }
      armBackSync(intervalSeconds * 1000);
    }, delayMs);
  }

  // Return the plugin object
  return {
    id: "visualizer.reaplugin",
    version: "1.6.0",

    onLoad(settings) {
      try {
        state.serverUrl = normalizeServerUrl(settings.ServerUrl);
      } catch (e) {
        state.serverUrl = DEFAULT_SERVER_URL;
        state.serverUrlError = e.message;
      }
      state.username = settings.Username;
      state.password = settings.Password;
      state.autoUpload = settings.AutoUpload != undefined ? settings.AutoUpload : true;
      state.lengthThreshold = settings.LengthThreshold != undefined ? settings.LengthThreshold : 5;
      state.backSyncEnabled = settings.BackSync === true;
      state.backSyncIntervalSeconds = settings.BackSyncIntervalSeconds != undefined ? settings.BackSyncIntervalSeconds : 300;

      log(`Loaded Visualizer server ${state.serverUrl}; username ${state.username ? 'configured' : 'not configured'}, back-sync ${state.backSyncEnabled ? 'on' : 'off'}`);

      // Load saved state from storage
      host.storage({ type: "read", key: "lastUploadedShot", namespace: NS });
      host.storage({ type: "read", key: "lastVisualizerId", namespace: NS });
      host.storage({ type: "read", key: "shotMap", namespace: NS });
      host.storage({ type: "read", key: "uploadedGrinderModels", namespace: NS });
      host.storage({ type: "read", key: "backSyncCursor", namespace: NS });
      host.storage({ type: "read", key: "backSyncState", namespace: NS });
      host.storage({ type: "read", key: "managedLocalTags", namespace: NS });
      host.storage({ type: "read", key: "serverState", namespace: NS });

      // Legacy storage reads emit no event on failure, so bound startup. On
      // timeout the barrier settles with an error and state stays read-only.
      storageInitTimeoutId = setTimeout(() => {
        storageInitTimeoutId = null;
        failServerStateInitialization(
          "Saved Visualizer state could not be loaded from plugin storage. Reload the plugin to try again.",
        );
      }, STORAGE_INIT_TIMEOUT_MS);

      // First run ~30s after load so storage reads have settled.
      if (state.backSyncEnabled) armBackSync(30000);
    },

    onUnload() {
      log("Unloaded");
      if (shotFetchTimeoutId !== null) {
        clearTimeout(shotFetchTimeoutId);
        shotFetchTimeoutId = null;
      }
      if (backSyncTimeoutId !== null) {
        clearTimeout(backSyncTimeoutId);
        backSyncTimeoutId = null;
      }
      if (storageInitTimeoutId !== null) {
        clearTimeout(storageInitTimeoutId);
        storageInitTimeoutId = null;
      }
      persistBackSyncState();

    },

    // HTTP request handler (optional - can also handle via onEvent)
    __httpRequestHandler(request) {
      host.log(`Received HTTP request for ${request.endpoint}: ${request.method}`);

      if (request.endpoint === "status") {
        return {
          requestId: request.requestId,
          status: 200,
          headers: {
            'Content-Type': 'application/json',
            'X-Custom-Header': 'Plugin-Response'
          },
          body: JSON.stringify({
            status: "online",
            serverUrl: state.serverUrl,
            serverUrlError: state.serverUrlError || null,
            storageReady: state.serverStateLoaded,
            storageError: state.storageError || null,
            timestamp: Date.now(),
          })
        };
      }

      if (request.endpoint === "upload") {
        const shotId = request.body?.shotId;

        if (!shotId) {
          return {
            requestId: request.requestId,
            status: 400,
            headers: { "Content-Type": "application/json" },
            body: JSON.stringify({ error: "shotId is required" }),
          };
        }

        let requestedShot;
        let uploadedModel = null;
        return fetch(`${LOCAL_API_URL}/shots/${encodeURIComponent(shotId)}`)
          .then(async (response) => {
            const body = await response.text();

            if (!response.ok) {
              throw new Error(
                `Failed to fetch local shot ${shotId}: HTTP ${response.status}: ${body}`,
              );
            }

            return JSON.parse(body);
          })
          .then(async (shot) => {
            requestedShot = shot;
            const visualizerShot = await convertShotForUpload(shot);
            uploadedModel = uploadedGrinderModelOf(visualizerShot);
            return uploadShot(visualizerShot, null);
          })
          .then((shotResponse) => {
            rememberSuccessfulUpload(shotId, shotResponse.id, uploadedModel);
            syncSuccessfulUpload(shotId, shotResponse.id, requestedShot);

            return {
              requestId: request.requestId,
              status: 202,
              headers: { "Content-Type": "application/json" },
              body: JSON.stringify({
                visualizer_id: shotResponse.id,
                serverUrl: state.serverUrl,
                shotUrl: visualizerWebUrl(`/shots/${encodeURIComponent(shotResponse.id)}`),
                tag_sync_pending: true
              }),
            };
          })
          .catch((error) => ({
            requestId: request.requestId,
            status: state.storageError ? 503 : 502,
            headers: { "Content-Type": "application/json" },
            body: JSON.stringify({
              error: state.storageError ? "Visualizer state unavailable" : "Visualizer upload failed",
              detail: safeMessage(error?.message || "request failed"),
            }),
          }));
      }

      if (request.endpoint === "verifyCredentials") {
        return checkCredentials(request.body).then((result) => ({
          status: 200,
          headers: { "Content-Type": "application/json" },
          body: JSON.stringify(result),
        })).catch((error) => ({
          status: 400,
          headers: { "Content-Type": "application/json" },
          body: JSON.stringify({ valid: false, error: safeMessage(error?.message || "credential check failed", [request.body?.password]) }),
        }));
      }

      if (request.endpoint === 'lastUpload') {
        return waitForServerState().then(() => ({
          status: 200,
          headers: { 'Content-Type': 'application/json' },
          body: JSON.stringify({
            reaId: state.lastUploadedShot,
            visId: state.lastVisualizerId,
            serverUrl: state.serverUrl,
            shotUrl: state.lastVisualizerId == null ? null : visualizerWebUrl(`/shots/${encodeURIComponent(state.lastVisualizerId)}`),
          })
        })).catch((error) => ({
          status: 503,
          headers: { 'Content-Type': 'application/json' },
          body: JSON.stringify({
            error: safeMessage(error?.message || "Visualizer state unavailable"),
          }),
        }));
      }

      if (request.endpoint === 'import') {
        if (request.method !== 'POST') {
          return {
            status: 405,
            headers: { 'Content-Type': 'application/json' },
            body: JSON.stringify({ error: 'Method not allowed' })
          };
        }

        const shareCode = request.body?.shareCode;
        if (!shareCode) {
          return {
            status: 400,
            headers: { 'Content-Type': 'application/json' },
            body: JSON.stringify({ error: 'shareCode is required' })
          };
        }

        // Call importFromShareCode and handle the async result
        return importFromShareCode(shareCode)
          .then((result) => {
            // Emit event for UI listeners
            host.emit('profileImported', {
              success: true,
              profileTitle: result.profileTitle,
              shotId: result.shotId,
              timestamp: Date.now()
            });

            return {
              status: 200,
              headers: { 'Content-Type': 'application/json' },
              body: JSON.stringify(result)
            };
          })
          .catch((error) => {
            log(`Import failed: ${error.message}`);

            // Emit error event for UI listeners
            host.emit('importError', {
              success: false,
              error: error.message,
              timestamp: Date.now()
            });

            return {
              status: state.storageError ? 503 : error.message.includes('credentials') ? 401 : 400,
              headers: { 'Content-Type': 'application/json' },
              body: JSON.stringify({
                success: false,
                error: error.message
              })
            };
          });
      }

      if (request.endpoint === 'backSyncStatus') {
        return {
          status: 200,
          headers: { 'Content-Type': 'application/json' },
          body: JSON.stringify({
            enabled: state.backSyncEnabled,
            intervalSeconds: state.backSyncIntervalSeconds,
            cursor: state.backSyncCursor,
            mappedShots: Object.keys(state.shotMap).length,
            lastCheck: state.backSyncStatus.lastCheck,
            lastResult: state.backSyncStatus.lastResult,
            lastError: state.backSyncStatus.lastError,
            lastApplied: state.backSyncStatus.lastApplied,
          })
        };
      }

      if (request.endpoint === 'backSyncNow') {
        if (request.method !== 'POST') {
          return {
            status: 405,
            headers: { 'Content-Type': 'application/json' },
            body: JSON.stringify({ error: 'Method not allowed' })
          };
        }
        return runBackSync({ force: true }).then((result) => ({
          status: 200,
          headers: { 'Content-Type': 'application/json' },
          body: JSON.stringify({ ok: true, result })
        }));
      }

      if (request.endpoint === 'forwardSyncStatus') {
        return {
          status: 200,
          headers: { 'Content-Type': 'application/json' },
          body: JSON.stringify({
            lastCheck: state.localSyncStatus.lastCheck,
            lastResult: state.localSyncStatus.lastResult,
            lastError: state.localSyncStatus.lastError,
            lastShotId: state.localSyncStatus.lastShotId,
            lastVisualizerId: state.localSyncStatus.lastVisualizerId,
            running: Object.keys(state.localSyncRunning),
            pending: Object.keys(state.localSyncPending),
          })
        };
      }

      if (request.endpoint === 'forwardSyncNow') {
        if (request.method !== 'POST') {
          return {
            status: 405,
            headers: { 'Content-Type': 'application/json' },
            body: JSON.stringify({ error: 'Method not allowed' })
          };
        }
        return syncLocalShotNow(request.body?.shotId).then((result) => ({
          status: result && result.error ? 400 : 200,
          headers: { 'Content-Type': 'application/json' },
          body: JSON.stringify({ ok: !(result && result.error), result, status: state.localSyncStatus })
        })).catch((error) => ({
          status: 503,
          headers: { 'Content-Type': 'application/json' },
          body: JSON.stringify({
            ok: false,
            error: safeMessage(error?.message || "Visualizer state unavailable"),
            status: state.localSyncStatus,
          }),
        }));
      }

      // Default 404 response
      return {
        status: 404,
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ error: "Endpoint not found" })
      };
    },


    onEvent(event) {
      if (!event || !event.name) return;

      switch (event.name) {
        case "stateUpdate":
          const currentState = event.payload?.state?.state;
          if (state.lastMachineState === "espresso" && currentState !== "espresso") {
            log(`Shot ended (${state.lastMachineState} → ${currentState}), scheduling upload in ${SHOT_FETCH_DELAY_MS / 1000}s`);
            if (shotFetchTimeoutId !== null) {
              clearTimeout(shotFetchTimeoutId);
            }
            shotFetchTimeoutId = setTimeout(() => {
              shotFetchTimeoutId = null;
              handleShotComplete();
            }, SHOT_FETCH_DELAY_MS);
          }
          state.lastMachineState = currentState;
          break;

        case "shutdown":
          if (shotFetchTimeoutId !== null) {
            clearTimeout(shotFetchTimeoutId);
            shotFetchTimeoutId = null;
          }
          break;

        case "storageRead":
          handleStorageRead(event.payload);
          break;

        case "storageWrite":
          handleStorageWrite(event.payload);
          break;

        case "settingsUpdated":
          if (event.payload?.ServerUrl !== undefined) {
            try {
              if (normalizeServerUrl(event.payload.ServerUrl) !== state.serverUrl) {
                state.serverUrlError = "Reload the Visualizer plugin after changing the server URL";
                state.username = null;
                state.password = null;
                state.credentialsBlocked = true;
                break;
              }
            } catch (e) {
              state.serverUrlError = e.message;
              state.credentialsBlocked = true;
              break;
            }
          }
          if (event.payload?.AutoUpload !== undefined) {
            state.autoUpload = event.payload.AutoUpload;
            log(`AutoUpload updated: ${state.autoUpload}`);
          }
          if (event.payload?.Username !== undefined) {
            state.username = event.payload.Username;
          }
          if (event.payload?.Password !== undefined) {
            state.password = event.payload.Password;
          }
          state.credentialsBlocked = !state.username || !state.password;
          if (event.payload?.LengthThreshold !== undefined) {
            state.lengthThreshold = event.payload.LengthThreshold;
          }
          if (event.payload?.BackSyncIntervalSeconds !== undefined) {
            state.backSyncIntervalSeconds = event.payload.BackSyncIntervalSeconds;
            if (state.backSyncEnabled) armBackSync(2000);
          }
          if (event.payload?.BackSync !== undefined) {
            state.backSyncEnabled = event.payload.BackSync === true;
            log(`BackSync updated: ${state.backSyncEnabled}`);
            // armBackSync cancels the pending run when disabled, or kicks one
            // off shortly after enabling.
            armBackSync(2000);
          }
          break;

        case "shotUpdated":
          pushLocalShotUpdate(event.payload?.shot || { id: event.payload?.id }, event.payload?.patch || {})
            .catch((e) => {
              log(`Local sync unexpected failure: ${e.message}`);
              recordLocalSyncStatus(event.payload?.id, null, "error", e.message);
            });
          break;
      }
    },
  };
}
