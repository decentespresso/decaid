const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const test = require('node:test');
const vm = require('node:vm');

const fixtureDirectory = path.join(__dirname, 'fixtures');
const profilesFixture = JSON.parse(fs.readFileSync(
  path.join(fixtureDirectory, 'time_to_ready_synthetic_profiles.json'),
  'utf8',
));
const edgeCasesFixture = JSON.parse(fs.readFileSync(
  path.join(fixtureDirectory, 'time_to_ready_synthetic_edge_cases.json'),
  'utf8',
));

function loadPlugin(now, emitted, options = {}) {
  const source = fs.readFileSync(
    path.join(__dirname, '../../assets/plugins/time-to-ready.reaplugin/plugin.js'),
    'utf8',
  );
  const context = {
    pendingTimeouts: [],
    fetchLog: [],
    Date: { now: () => now.value },
    console,
    createPlugin: undefined,
    setTimeout: (callback) => {
      context.pendingTimeouts.push(callback);
      return context.pendingTimeouts.length;
    },
    clearTimeout: (handle) => {
      context.pendingTimeouts[handle - 1] = null;
    },
    fetch: options.fetchAvailable === false
      ? undefined
      : () => {
        const script = options.fetchScript;
        if (script && script.length > 0) {
          const step = script.length === 1 ? script[0] : script.shift();
          context.fetchLog.push(step);
          if (step.deferred) {
            step.deferred = null;
            return new Promise((resolve) => {
              step.release = () => resolve({
                ok: step.ok !== false,
                status: step.status ?? 200,
                json: () => Promise.resolve({ model: step.model }),
              });
            });
          }
          if (step.ok === false) {
            return Promise.resolve({
              ok: false,
              status: step.status ?? 500,
              json: () => Promise.resolve(step.body ?? { error: 'unavailable' }),
            });
          }
          return Promise.resolve({
            ok: true,
            status: 200,
            json: () => Promise.resolve({ model: step.model }),
          });
        }
        context.fetchLog.push({ model: options.model ?? null });
        return Promise.resolve({
          ok: true,
          status: 200,
          json: () => Promise.resolve({ model: options.model ?? null }),
        });
      },
  };
  vm.createContext(context);
  vm.runInContext(source, context);
  const plugin = context.createPlugin({
    log() {},
    emit(name, payload) {
      emitted.push({ name, payload });
    },
    storage() {},
  });
  plugin.__context = context;
  return plugin;
}

function temperatures(start, step, count) {
  return Array.from({ length: count }, (_, index) => start + index * step);
}

function payload(temperature, target = 70, machineState = 'heating') {
  return {
    state: { state: machineState },
    groupTemperature: temperature,
    targetGroupTemperature: target,
  };
}

function ready(plugin, temperature, target = 70) {
  plugin.onEvent({ name: 'stateUpdate', payload: payload(temperature, target, 'idle') });
}

function replay(plugin, now, temperatures, cadenceMs, target = 70) {
  for (const temperature of temperatures) {
    plugin.onEvent({ name: 'stateUpdate', payload: payload(temperature, target) });
    now.value += cadenceMs;
  }
}

function estimates(emitted) {
  return emitted.filter((event) => event.name === 'timeToReady').map((event) => event.payload);
}

function temperaturesFor(profile) {
  const temperatures = [];
  const startupJitter = profile.startupJitter || [];
  const ongoingJitter = profile.ongoingJitter || [];
  for (let index = 0; ; index++) {
    const base = profile.initial + profile.ramp * index * profile.cadenceSeconds;
    if (base >= profile.target) {
      temperatures.push(profile.target);
      return temperatures;
    }
    const jitter = index < startupJitter.length
      ? startupJitter[index]
      : ongoingJitter[(index - startupJitter.length) % ongoingJitter.length];
    temperatures.push(base + jitter);
  }
}

function replaySynthetic(profile) {
  const now = { value: 0 };
  const emitted = [];
  const plugin = loadPlugin(now, emitted);
  ready(plugin, profile.initial, profile.target);
  replay(plugin, now, temperaturesFor(profile), profile.cadenceSeconds * 1000, profile.target);
  return estimates(emitted);
}

function assertNonIncreasingWithinRuns(values, message) {
  let run = [];
  const flush = () => {
    if (run.length > 1) assertNonIncreasing(run, message);
    run = [];
  };
  for (const value of values) {
    if (value.status === 'heating') {
      run.push(value);
    } else {
      flush();
    }
  }
  flush();
}

function assertNonIncreasing(values, message) {
  for (let index = 1; index < values.length; index++) {
    assert.ok(
      values[index].remainingTimeMs <= values[index - 1].remainingTimeMs,
      message + ' at index ' + index + ': ' + values[index - 1].remainingTimeMs +
        ' -> ' + values[index].remainingTimeMs,
    );
  }
}

test('slow and fast profiles track recent heating rates', () => {
  assert.equal(
    profilesFixture.header,
    "assumption: synthetic stress profile, not recorded data; grounded only in the issue's faster-ramp/denser-cadence Bengle premise",
  );

  const profiles = [profilesFixture.profiles[0], profilesFixture.profiles[3]];
  for (const profile of profiles) {
    const values = replaySynthetic(profile);
    const heatingValues = values.filter((value) => value.status === 'heating');
    const firstHeatingIndex = values.findIndex((value) => value.status === 'heating');
    assert.ok(
      firstHeatingIndex >= 7,
      profile.name + ' published before the rate window was established',
    );
    assert.ok(
      values.slice(0, firstHeatingIndex).every((value) => value.status === 'insufficient_data'),
      profile.name + ' did not report insufficient_data while rate was unestablished',
    );
    assert.ok(heatingValues.length > 0, profile.name + ' had no heating estimate');
    assert.ok(
      heatingValues.every((value) => value.heatingRate > 0),
      profile.name + ' reports a positive recent heating rate',
    );

    const finalHeating = heatingValues.at(-1);
    const finalRemainingSeconds =
      (profile.target - finalHeating.currentTemp) / profile.ramp;
    assert.ok(
      Math.abs(finalHeating.remainingTimeMs / 1000 - finalRemainingSeconds) <= 10000 / 1000,
      profile.name + ' final estimate missed the true remaining time by more than one ten-second step',
    );

    const midpoint = heatingValues.find(
      (value) => value.currentTemp >= profile.initial + (profile.target - profile.initial) / 2,
    );
    const midpointRemainingSeconds = (profile.target - midpoint.currentTemp) / profile.ramp;
    assert.ok(
      Math.abs(midpoint.remainingTimeMs / 1000 - midpointRemainingSeconds) <= 20000 / 1000,
      profile.name + ' midpoint estimate missed the true remaining time by more than two ten-second steps',
    );

    const floorCandidates = heatingValues.filter(
      (value) => profile.target - value.currentTemp > (profile === profiles[0] ? 5 : 10),
    );
    assert.ok(
      floorCandidates.every((value) => value.remainingTimeMs >= 10000),
      profile.name + ' collapsed below the ten-second rounded floor too early',
    );
    console.log(
      `${profile.name}: midpoint=${midpoint.remainingTimeMs / 1000}s, final=${finalHeating.remainingTimeMs / 1000}s, finalRate=${finalHeating.heatingRate.toFixed(3)} K/s`,
    );
    assert.equal(values.at(-1).status, 'reached');
  }
});

test('a full synthetic ramp never increases its published countdown', () => {
  for (const profile of profilesFixture.profiles) {
    const heatingValues = replaySynthetic(profile).filter((value) => value.status === 'heating');
    assertNonIncreasing(heatingValues, profile.name);
  }
});

test('a target change resets the reference and the new session has its own ceiling', () => {
  const now = { value: 0 };
  const emitted = [];
  const plugin = loadPlugin(now, emitted);
  ready(plugin, 20, 70);
  replay(plugin, now, temperatures(20.5, 0.5, 20), 1000);
  const oldSession = estimates(emitted).filter((value) => value.status === 'heating');
  assert.ok(oldSession.length > 0);

  plugin.onEvent({ name: 'stateUpdate', payload: payload(30, 71) });
  assert.equal(estimates(emitted).at(-1).status, 'insufficient_data');
  now.value += 1000;
  replay(plugin, now, temperatures(30.5, 0.5, 20), 1000, 71);

  const newSession = estimates(emitted).filter((value) => value.status === 'heating').slice(oldSession.length);
  assert.ok(newSession.length > 1);
  assertNonIncreasing(newSession, 'target-reset session increased');
});

test('the estimator clamps countdowns to five and three hundred seconds', () => {
  const slowNow = { value: 0 };
  const slowEmitted = [];
  const slowPlugin = loadPlugin(slowNow, slowEmitted);
  ready(slowPlugin, 20);
  for (let index = 1; index <= 80; index++) {
    slowPlugin.onEvent({
      name: 'stateUpdate',
      payload: payload(20 + index * 0.1),
    });
    slowNow.value += 1000;
  }
  expectClamped(slowEmitted, 300000, 'slow ramp');

  const fastNow = { value: 0 };
  const fastEmitted = [];
  const fastPlugin = loadPlugin(fastNow, fastEmitted);
  ready(fastPlugin, 20);
  for (let index = 1; index <= 99; index++) {
    fastPlugin.onEvent({
      name: 'stateUpdate',
      payload: payload(20 + index * 0.5),
    });
    fastNow.value += 500;
  }
  expectClamped(fastEmitted, 5000, 'fast ramp');
});

function expectClamped(emitted, bound, label) {
  const heating = estimates(emitted).filter((value) => value.status === 'heating');
  assert.ok(heating.length > 0, label + ' published no estimate');
  assert.equal(heating.at(-1).remainingTimeMs, bound, label + ' did not clamp');
  for (const value of heating) {
    assert.ok(
      value.remainingTimeMs >= 5000 && value.remainingTimeMs <= 300000,
      label + ' published outside the clamp band',
    );
  }
}

test('a noisy synthetic trace remains non-increasing', () => {
  const values = replaySynthetic(edgeCasesFixture.scenarios.noisyStartup);
  const heatingValues = values.filter((value) => value.status === 'heating');
  assert.ok(heatingValues.length > 1);
  assertNonIncreasing(heatingValues, 'noisy trace increased');
});

test('a machine slowdown cannot raise the session ceiling', () => {
  const now = { value: 0 };
  const emitted = [];
  const plugin = loadPlugin(now, emitted);
  ready(plugin, 20);
  const temperatures = [];
  for (let index = 0; index < 20; index++) temperatures.push(20 + index * 0.2);
  for (let index = 1; index <= 40; index++) temperatures.push(23.8 + index * 0.05);
  replay(plugin, now, temperatures, 1000);

  const heatingValues = estimates(emitted).filter((value) => value.status === 'heating');
  assertNonIncreasing(heatingValues, 'slowdown trace increased');
});

test('cooling, sleeping, and missing state remain insufficient and sleeping resets the reference', () => {
  const now = { value: 0 };
  const emitted = [];
  const plugin = loadPlugin(now, emitted);
  ready(plugin, 20);
  now.value = 1000;
  plugin.onEvent({ name: 'stateUpdate', payload: payload(20.2, 70, 'cooling') });
  assert.equal(estimates(emitted).at(-1).status, 'insufficient_data');
  plugin.onEvent({ name: 'stateUpdate', payload: payload(20.2, 70, 'sleeping') });
  assert.equal(estimates(emitted).at(-1).status, 'insufficient_data');
  now.value = 2000;
  plugin.onEvent({ name: 'stateUpdate', payload: payload(20.4) });
  assert.equal(estimates(emitted).at(-1).status, 'insufficient_data');
});

test('heating is detected from temperature alone, not from a heating state', () => {
  const now = { value: 0 };
  const emitted = [];
  const plugin = loadPlugin(now, emitted);
  const idle = (temperature, target) => ({
    state: { state: 'idle', substate: 'preparingForShot' },
    groupTemperature: temperature,
    targetGroupTemperature: target,
  });

  for (const temperature of temperatures(44, 2, 20)) {
    plugin.onEvent({ name: 'stateUpdate', payload: idle(temperature, 92) });
    now.value += 1000;
  }

  const heating = estimates(emitted).filter((value) => value.status === 'heating');
  assert.ok(
    heating.length > 0,
    'a machine reporting idle/preparingForShot while heating must still publish a countdown',
  );
  assertNonIncreasing(heating, 'idle-state heating increased');
});

test('a cold start without a prior ready still publishes an estimate', () => {
  const now = { value: 0 };
  const emitted = [];
  const plugin = loadPlugin(now, emitted);
  for (const temperature of [23, 25, 27, 29, 31, 33, 35, 37]) {
    plugin.onEvent({ name: 'stateUpdate', payload: payload(temperature, 92, 'idle') });
    now.value += 1000;
  }
  const value = estimates(emitted).at(-1);
  assert.equal(value.status, 'heating');
  assert.ok(value.remainingTimeMs > 0);
});

test('a fast machine ticking at 15 Hz publishes through a cold-start plateau', () => {
  const now = { value: 0 };
  const emitted = [];
  const plugin = loadPlugin(now, emitted);
  const target = 93;
  const tick = 67;
  let temperature = 54.7;

  for (let index = 0; index < 300; index++) {
    plugin.onEvent({ name: 'stateUpdate', payload: payload(temperature, target, 'idle') });
    now.value += tick;
  }
  const rampStart = now.value;
  for (let index = 0; index < 4000 && temperature < target; index++) {
    temperature = Math.min(target, temperature + 0.5 * (tick / 1000));
    plugin.onEvent({ name: 'stateUpdate', payload: payload(temperature, target, 'idle') });
    now.value += tick;
  }

  const values = estimates(emitted);
  const heating = values.filter((value) => value.status === 'heating');
  assert.ok(heating.length > 0, 'a 15 Hz ramp published no estimate');
  const first = values.find((value) => value.status === 'heating');
  const firstSecondsAfterRamp = (first.timestamp - rampStart) / 1000;
  assert.ok(
    firstSecondsAfterRamp < 20,
    'first estimate took ' + firstSecondsAfterRamp.toFixed(1) + ' s to appear',
  );
  const trueRemaining = (target - first.currentTemp) / 0.5;
  assert.ok(
    Math.abs(first.remainingTimeMs / 1000 - trueRemaining) <= 20,
    'first estimate ' + first.remainingTimeMs / 1000 +
      ' s missed the true ' + trueRemaining.toFixed(0) + ' s by more than two steps',
  );
  assertNonIncreasing(heating, '15 Hz ramp increased');
});

const recordedDirectory = path.join(fixtureDirectory, 'recorded');
const recordedFixtures = ['bengle_cold_start.json', 'de1_cold_start.json', 'de1_reheat_tail.json']
  .map((name) => ({
    name,
    data: JSON.parse(fs.readFileSync(path.join(recordedDirectory, name), 'utf8')),
  }));

async function replayRecorded(series, options = {}) {
  const now = { value: series.series[0].t * 1000 };
  const emitted = [];
  const plugin = loadPlugin(now, emitted, {
    model: options.model,
    fetchAvailable: options.fetchAvailable ?? true,
  });
  plugin.onLoad({});
  await new Promise((resolve) => setImmediate(resolve));
  await new Promise((resolve) => setImmediate(resolve));
  for (const sample of series.series) {
    now.value = sample.t * 1000;
    plugin.onEvent({
      name: 'stateUpdate',
      payload: {
        state: { state: 'idle' },
        groupTemperature: sample.temp,
        targetGroupTemperature: sample.target,
      },
    });
  }
  const last = series.series.at(-1);
  now.value = (last.t + 0.5) * 1000;
  plugin.onEvent({
    name: 'stateUpdate',
    payload: {
      state: { state: 'idle' },
      groupTemperature: series.target,
      targetGroupTemperature: series.target,
    },
  });
  return {
    values: estimates(emitted),
    endTime: last.t * 1000,
    target: series.target,
  };
}

test('recorded device ramps replay without an upward countdown', async () => {
  for (const fixture of recordedFixtures) {
    assert.equal(fixture.data.recorded, true, fixture.name + ' is not marked as recorded');
    const { values } = await replayRecorded(fixture.data);
    const heating = values.filter((value) => value.status === 'heating');
    assert.ok(heating.length > 0, fixture.name + ' published no countdown');
    assertNonIncreasingWithinRuns(values, fixture.name);
    assert.equal(values.at(-1).status, 'reached', fixture.name + ' never reported reached');
  }
});

test('a recorded Bengle ramp tracks the real remaining time', async () => {
  const fixture = recordedFixtures.find((entry) => entry.name === 'bengle_cold_start.json');
  const { values, endTime } = await replayRecorded(fixture.data, { model: 'Bengle' });
  const heating = values.filter((value) => value.status === 'heating');

  const first = heating[0];
  const firstError = first.remainingTimeMs / 1000 - (endTime - first.timestamp) / 1000;
  assert.ok(
    Math.abs(firstError) <= 30,
    'first estimate was ' + firstError.toFixed(0) + ' s off the recorded ramp',
  );

  const mid = heating[Math.floor(heating.length * 0.5)];
  const midError = mid.remainingTimeMs / 1000 - (endTime - mid.timestamp) / 1000;
  assert.ok(
    Math.abs(midError) <= 15,
    'midpoint estimate was ' + midError.toFixed(0) + ' s off',
  );

  const floorWithWorkLeft = heating.filter(
    (value) => fixture.data.target - value.currentTemp > 20 &&
      value.remainingTimeMs <= 10000,
  );
  assert.equal(
    floorWithWorkLeft.length,
    0,
    'the countdown sat on the ten second floor with more than 20 K remaining',
  );

  console.log(
    'bengle_cold_start.json: samples=' + fixture.data.series.length +
      ' heating=' + heating.length +
      ' first=' + first.remainingTimeMs / 1000 +
      's mid=' + mid.remainingTimeMs / 1000 + 's',
  );
});

test('a recorded DE1 ramp counts down to ten kelvin below target', async () => {
  const fixture = recordedFixtures.find((entry) => entry.name === 'de1_cold_start.json');
  const target = fixture.data.target;
  const { values } = await replayRecorded(fixture.data, { model: 'DE1Pro' });
  const heating = values.filter((value) => value.status === 'heating');
  assert.ok(heating.length > 0, 'the DE1 recording published no countdown');
  assert.ok(heating.every((value) => value.currentTemp < target - 10));
  const firstReached = values.find((value) => value.status === 'reached');
  assert.ok(firstReached.currentTemp >= target - 10);
  assert.ok(firstReached.currentTemp < target - 5);
});

function de1Frame(temperature, substate, target = 94) {
  return {
    name: 'stateUpdate',
    payload: {
      state: substate === 'sleeping' ? { state: 'sleeping' } : { state: 'idle', substate },
      groupTemperature: temperature,
      targetGroupTemperature: target,
    },
  };
}

async function loadDe1() {
  const now = { value: 0 };
  const emitted = [];
  const plugin = loadPlugin(now, emitted, { model: 'DE1Pro' });
  plugin.onLoad({});
  await settle();
  const send = (temperature, substate = 'preparingForShot', target = 94) => {
    plugin.onEvent(de1Frame(temperature, substate, target));
    now.value += 1000;
    return estimates(emitted).at(-1);
  };
  return { send };
}

test('a two-rate DE1 warm-up tracks the ready point after the bend', async () => {
  const { send } = await loadDe1();
  const bend = 53;
  const readyAt = bend + Math.round((83.8 - (19 + 0.8 * bend)) / 0.3);
  for (let second = 0; second < readyAt; second++) {
    const temperature = second < bend
      ? 19 + 0.8 * second
      : 19 + 0.8 * bend + 0.3 * (second - bend);
    const value = send(temperature);
    if (second >= bend + 20) {
      assert.equal(value.status, 'heating', 'no countdown at ' + second + ' s');
      const error = value.remainingTimeMs / 1000 - (readyAt - second);
      assert.ok(Math.abs(error) <= 10, 'estimate at ' + second + ' s was ' + error.toFixed(0) + ' s off');
    }
  }
});

test('a DE1 countdown can rise when the group head slows down', async () => {
  const { send } = await loadDe1();
  let lowest = Infinity;
  for (let second = 0; second < 50; second++) {
    const value = send(19 + second);
    if (value.status === 'heating') lowest = Math.min(lowest, value.remainingTimeMs);
  }
  let last;
  for (let second = 1; second <= 40; second++) last = send(68 + 0.2 * second);
  assert.equal(last.status, 'heating');
  assert.ok(last.remainingTimeMs > lowest);
});

test('a DE1 still preparing past the offset keeps a short countdown', async () => {
  const { send } = await loadDe1();
  const value = send(86);
  assert.equal(value.status, 'heating');
  assert.equal(value.remainingTimeMs, 5000);
});

test('a DE1 leaving preparingForShot is reached while the group head keeps climbing', async () => {
  const { send } = await loadDe1();
  for (let second = 0; second < 60; second++) send(50 + 0.3 * second);
  for (let second = 0; second < 90; second++) {
    const value = send(68 + 0.15 * second, 'idle');
    assert.equal(value.status, 'reached');
    assert.equal(value.remainingTimeMs, 0);
  }
  assert.notEqual(send(70).status, 'reached');
});

test('raising the target of a ready DE1 drops reached on the first update', async () => {
  const { send } = await loadDe1();
  send(83.6);
  assert.equal(send(83.7, 'idle').status, 'reached');
  assert.equal(send(83.7, 'idle', 98).status, 'insufficient_data');
});

test('a sleeping DE1 is not reported as ready below its target', async () => {
  const { send } = await loadDe1();
  assert.equal(send(82, 'sleeping').status, 'insufficient_data');
  assert.equal(send(86, 'sleeping').status, 'insufficient_data');
  assert.equal(send(94, 'sleeping').status, 'reached');
});

test('a DE1 going to sleep forgets that it was ready', async () => {
  const { send } = await loadDe1();
  send(80);
  assert.equal(send(80, 'idle').status, 'reached');
  send(30, 'sleeping');
  assert.notEqual(send(30, 'idle').status, 'reached');
});

test('a Bengle never receives the deceleration allowance', async () => {
  const fixture = recordedFixtures.find((entry) => entry.name === 'bengle_cold_start.json');
  const { values } = await replayRecorded(fixture.data, { model: 'Bengle' });
  const heating = values.filter((value) => value.status === 'heating');
  assertNonIncreasing(heating, 'Bengle received an upward correction');
});

test('without machine info the estimator stays on the conservative path', async () => {
  const fixture = recordedFixtures.find((entry) => entry.name === 'de1_cold_start.json');
  const { values } = await replayRecorded(fixture.data, { fetchAvailable: false });
  const heating = values.filter((value) => value.status === 'heating');
  assert.ok(heating.length > 0, 'no estimate without machine info');
  assertNonIncreasingWithinRuns(values, 'unknown model received an upward correction');
});

test('a stalled machine reports not_heating after a valid countdown', () => {
  const now = { value: 0 };
  const emitted = [];
  const plugin = loadPlugin(now, emitted);
  for (const temperature of temperatures(20, 0.5, 40)) {
    plugin.onEvent({ name: 'stateUpdate', payload: payload(temperature, 70, 'idle') });
    now.value += 1000;
  }
  assert.ok(
    estimates(emitted).some((value) => value.status === 'heating'),
    'no countdown before the stall',
  );

  for (let index = 0; index < 120; index++) {
    plugin.onEvent({ name: 'stateUpdate', payload: payload(40, 70, 'idle') });
    now.value += 1000;
  }
  const last = estimates(emitted).at(-1);
  assert.equal(last.status, 'not_heating');
  assert.equal(last.heatingRate, 0);
  assert.equal(last.remainingTimeMs, null);
});

test('a short pause is not mistaken for a stall', () => {
  const now = { value: 0 };
  const emitted = [];
  const plugin = loadPlugin(now, emitted);
  for (const temperature of temperatures(20, 0.5, 40)) {
    plugin.onEvent({ name: 'stateUpdate', payload: payload(temperature, 70, 'idle') });
    now.value += 1000;
  }
  for (let index = 0; index < 20; index++) {
    plugin.onEvent({ name: 'stateUpdate', payload: payload(39.5, 70, 'idle') });
    now.value += 1000;
  }
  const last = estimates(emitted).at(-1);
  assert.notEqual(last.status, 'not_heating', 'a 20 s pause was reported as a stall');
});

function driveRamp(plugin, now, temperatures, cadenceMs, target) {
  for (const temperature of temperatures) {
    plugin.onEvent({
      name: 'stateUpdate',
      payload: payload(temperature, target, 'idle'),
    });
    now.value += cadenceMs;
  }
}

async function settle() {
  await new Promise((resolve) => setImmediate(resolve));
  await new Promise((resolve) => setImmediate(resolve));
}

test('machine discovery retries after an HTTP error and then applies the model', async () => {
  const now = { value: 0 };
  const emitted = [];
  const plugin = loadPlugin(now, emitted, {
    fetchScript: [{ ok: false, status: 500 }, { ok: true, model: 'DE1Pro' }],
  });
  const harness = { context: plugin.__context };
  plugin.onLoad({});
  await settle();
  assert.equal(harness.context.fetchLog.length, 1, 'no retry queued after HTTP 500');
  assert.equal(harness.context.pendingTimeouts.filter(Boolean).length, 1);

  harness.context.pendingTimeouts.filter(Boolean)[0]();
  await settle();
  assert.equal(harness.context.fetchLog.length, 2, 'retry did not run');

  const fixture = recordedFixtures.find((entry) => entry.name === 'de1_cold_start.json');
  driveRamp(plugin, now, fixture.data.series.map((sample) => sample.temp), 500, fixture.data.target);
  assert.ok(
    estimates(emitted).some((value) => value.status === 'heating'),
    'no estimate after recovering the model',
  );
});

test('machine discovery treats a response without a model as a failure', async () => {
  const now = { value: 0 };
  const emitted = [];
  const plugin = loadPlugin(now, emitted, {
    fetchScript: [{ ok: true, model: undefined }],
  });
  const harness = { context: plugin.__context };
  plugin.onLoad({});
  await settle();
  assert.ok(
    harness.context.pendingTimeouts.filter(Boolean).length > 0,
    'an empty model did not schedule a retry',
  );
});

test('a machine connecting after the retry window is discovered on the next update', async () => {
  const now = { value: 0 };
  const emitted = [];
  const plugin = loadPlugin(now, emitted, {
    fetchScript: [{ ok: false, status: 503 }, { ok: true, model: 'DE1Pro' }],
  });
  const harness = { context: plugin.__context };
  plugin.onLoad({});
  await settle();
  harness.context.pendingTimeouts.fill(null);
  const attemptsBefore = harness.context.fetchLog.length;

  now.value += 61000;
  plugin.onEvent({ name: 'stateUpdate', payload: payload(30, 92, 'idle') });
  await settle();

  assert.ok(
    harness.context.fetchLog.length > attemptsBefore,
    'no discovery attempt after the machine connected',
  );
});

test('switching machines refreshes the model classification', async () => {
  const now = { value: 0 };
  const emitted = [];
  const plugin = loadPlugin(now, emitted, {
    fetchScript: [{ ok: true, model: 'DE1Pro' }, { ok: true, model: 'Bengle' }],
  });
  plugin.onLoad({});
  await settle();

  now.value += 61000;
  plugin.onEvent({ name: 'stateUpdate', payload: payload(30, 93, 'idle') });
  await settle();

  driveRamp(plugin, now, temperatures(32, 0.5, 40), 1000, 93);
  const heating = estimates(emitted).filter((value) => value.status === 'heating');
  assert.ok(heating.length > 0, 'no estimate after the machine changed');
  assertNonIncreasing(heating, 'a Bengle inherited the DE1 deceleration allowance');
});

test('discovery resolving after unload does not touch state', async () => {
  const now = { value: 0 };
  const emitted = [];
  const pending = { deferred: true, model: 'DE1Pro' };
  const plugin = loadPlugin(now, emitted, { fetchScript: [pending] });
  const harness = { context: plugin.__context };
  plugin.onLoad({});
  await settle();

  plugin.onUnload();
  const emittedBefore = emitted.length;
  pending.release();
  await settle();

  assert.equal(
    emitted.length,
    emittedBefore,
    'a discovery resolving after unload touched plugin state',
  );
  assert.equal(
    harness.context.pendingTimeouts.filter(Boolean).length,
    0,
    'a retry survived unload',
  );
});

test('a twenty second pause mid-session is not reported as a stall', () => {
  const now = { value: 0 };
  const emitted = [];
  const plugin = loadPlugin(now, emitted);
  for (const temperature of temperatures(20, 0.2, 180)) {
    plugin.onEvent({ name: 'stateUpdate', payload: payload(temperature, 90, 'idle') });
    now.value += 1000;
  }
  const pausedAt = now.value;
  for (let index = 0; index < 20; index++) {
    plugin.onEvent({ name: 'stateUpdate', payload: payload(55.8, 90, 'idle') });
    now.value += 1000;
  }
  const during = estimates(emitted).filter(
    (value) => value.timestamp >= pausedAt && value.timestamp < now.value,
  );
  assert.ok(
    during.every((value) => value.status !== 'not_heating'),
    'a 20 s pause inside a 60 s rising history was reported as a stall',
  );

  for (const temperature of temperatures(56, 0.2, 40)) {
    plugin.onEvent({ name: 'stateUpdate', payload: payload(temperature, 90, 'idle') });
    now.value += 1000;
  }
  assert.ok(
    estimates(emitted).some((value) => value.status === 'heating'),
    'heating did not resume after the pause',
  );
});

test('a stationary machine below target becomes not_heating', () => {
  const now = { value: 0 };
  const emitted = [];
  const plugin = loadPlugin(now, emitted);
  for (const temperature of temperatures(20, 0.5, 60)) {
    plugin.onEvent({ name: 'stateUpdate', payload: payload(temperature, 90, 'idle') });
    now.value += 1000;
  }
  for (let index = 0; index < 90; index++) {
    plugin.onEvent({ name: 'stateUpdate', payload: payload(49.5, 90, 'idle') });
    now.value += 1000;
  }
  const last = estimates(emitted).at(-1);
  assert.equal(last.status, 'not_heating');
  assert.equal(last.heatingRate, 0);
});

test('a slow but rising machine keeps a countdown', () => {
  const now = { value: 0 };
  const emitted = [];
  const plugin = loadPlugin(now, emitted);
  for (const temperature of temperatures(20, 0.5, 60)) {
    plugin.onEvent({ name: 'stateUpdate', payload: payload(temperature, 90, 'idle') });
    now.value += 1000;
  }
  assert.ok(
    estimates(emitted).some((value) => value.status === 'heating'),
    'no countdown during the fast warm-up',
  );

  let temperature = 49.5;
  for (let index = 0; index < 120; index++) {
    temperature += 0.03;
    plugin.onEvent({ name: 'stateUpdate', payload: payload(temperature, 90, 'idle') });
    now.value += 1000;
  }
  const late = estimates(emitted).slice(-30);
  assert.ok(
    late.some((value) => value.status === 'heating'),
    'a slow positive ramp lost its countdown',
  );
  assert.ok(
    late.every((value) => value.status !== 'not_heating'),
    'a slow positive ramp was reported as stalled',
  );
});

test('a stationary machine at a 67 ms cadence becomes not_heating', () => {
  const now = { value: 0 };
  const emitted = [];
  const plugin = loadPlugin(now, emitted);
  for (let index = 0; index < 900; index++) {
    plugin.onEvent({ name: 'stateUpdate', payload: payload(40, 90, 'idle') });
    now.value += 67;
  }
  for (let index = 0; index < 1800; index++) {
    plugin.onEvent({ name: 'stateUpdate', payload: payload(40, 90, 'idle') });
    now.value += 67;
  }
  const last = estimates(emitted).at(-1);
  assert.equal(last.status, 'not_heating', 'a stationary machine never stalled at 67 ms');
});

test('a stationary machine with irregular sampling becomes not_heating', () => {
  const now = { value: 0 };
  const emitted = [];
  const plugin = loadPlugin(now, emitted);
  const gaps = [67, 130, 71, 99, 66, 250, 68, 84];
  for (let index = 0; index < 1600; index++) {
    plugin.onEvent({ name: 'stateUpdate', payload: payload(38, 92, 'idle') });
    now.value += gaps[index % gaps.length];
  }
  const last = estimates(emitted).at(-1);
  assert.equal(last.status, 'not_heating', 'irregular sampling prevented the stall');
});

test('a 0.01 K/s ramp keeps its countdown and is not treated as stalled', () => {
  const now = { value: 0 };
  const emitted = [];
  const plugin = loadPlugin(now, emitted);
  for (const temperature of temperatures(20, 0.5, 60)) {
    plugin.onEvent({ name: 'stateUpdate', payload: payload(temperature, 120, 'idle') });
    now.value += 1000;
  }
  assert.ok(
    estimates(emitted).some((value) => value.status === 'heating'),
    'no countdown during the fast warm-up',
  );

  let temperature = 49.5;
  for (let index = 0; index < 400; index++) {
    temperature += 0.01;
    plugin.onEvent({ name: 'stateUpdate', payload: payload(temperature, 120, 'idle') });
    now.value += 1000;
  }
  const late = estimates(emitted).slice(-60);
  assert.ok(
    late.some((value) => value.status === 'heating'),
    'a 0.01 K/s ramp lost its countdown',
  );
  assert.ok(
    late.every((value) => value.status !== 'not_heating'),
    'a 0.01 K/s ramp was reported as stalled',
  );
});

test('a machine woken with the standby switch on never publishes a countdown', () => {
  const now = { value: 0 };
  const emitted = [];
  const plugin = loadPlugin(now, emitted);
  const jitter = [0, 0.03, -0.02, 0.04, -0.03, 0.02, -0.04, 0.01];
  for (let second = 0; second <= 120; second++) {
    plugin.onEvent({
      name: 'stateUpdate',
      payload: payload(60 + jitter[second % jitter.length], 92, 'idle'),
    });
    now.value += 1000;
  }
  const values = estimates(emitted);
  assert.ok(values.every((value) => value.status !== 'heating'), 'standby published a countdown');
  assert.equal(values[31].status, 'not_heating', 'standby was not reported within 30 s');
  assert.equal(values.at(-1).status, 'not_heating');
});

test('pressing standby mid-ramp drops the countdown and releasing it starts a new one', () => {
  const now = { value: 0 };
  const emitted = [];
  const plugin = loadPlugin(now, emitted);
  driveRamp(plugin, now, temperatures(50, 0.5, 40), 1000, 92);
  assert.equal(estimates(emitted).at(-1).status, 'heating');

  const pressedAt = now.value;
  driveRamp(plugin, now, Array(45).fill(69.5), 1000, 92);
  const stalled = estimates(emitted).find((value) => value.status === 'not_heating');
  assert.ok(stalled, 'standby was never reported');
  assert.ok(stalled.timestamp - pressedAt <= 31000, 'standby took longer than the 30 s window');
  assert.equal(estimates(emitted).at(-1).status, 'not_heating');

  const releasedAt = now.value;
  driveRamp(plugin, now, temperatures(70, 0.5, 30), 1000, 92);
  const resumed = estimates(emitted).filter(
    (value) => value.timestamp >= releasedAt && value.status === 'heating',
  );
  assert.ok(resumed.length > 0, 'no countdown after the switch was released');
  assert.ok(
    Math.abs(resumed[0].remainingTimeMs / 1000 - (92 - resumed[0].currentTemp) / 0.5) <= 10,
    'the resumed countdown inherited the stalled session',
  );
});

test('a machine cooling on standby stays not_heating past the session reset', () => {
  const now = { value: 0 };
  const emitted = [];
  const plugin = loadPlugin(now, emitted);
  for (let second = 0; second <= 300; second++) {
    plugin.onEvent({ name: 'stateUpdate', payload: payload(60 - second * 0.01, 92, 'idle') });
    now.value += 1000;
  }
  const settled = estimates(emitted).slice(31);
  assert.ok(
    settled.every((value) => value.status === 'not_heating'),
    'cooling left not_heating when it crossed the 2 K session reset',
  );
});

test('recovering from a temperature dip is not reported as not_heating', () => {
  const now = { value: 0 };
  const emitted = [];
  const plugin = loadPlugin(now, emitted);
  driveRamp(plugin, now, Array(40).fill(85), 1000, 92);
  driveRamp(plugin, now, temperatures(84.2, -0.8, 10), 1000, 92);
  const recoveryStart = now.value;
  driveRamp(plugin, now, temperatures(77, 0.5, 25), 1000, 92);

  const recovering = estimates(emitted).filter(
    (value) => value.timestamp >= recoveryStart + 2000,
  );
  assert.ok(recovering.length > 0);
  assert.ok(
    recovering.every((value) => value.status !== 'not_heating'),
    'a machine climbing out of a dip was reported as not heating',
  );
});

function slowRamp(start, ratePerSecond, seconds) {
  return Array.from({ length: seconds }, (_, index) => start + (index + 1) * ratePerSecond);
}

function firstCountdownAfter(emitted, timestamp) {
  return estimates(emitted).find(
    (value) => value.timestamp >= timestamp && value.status === 'heating',
  );
}

test('a slow resume after standby brings the countdown back', () => {
  const now = { value: 0 };
  const emitted = [];
  const plugin = loadPlugin(now, emitted);
  driveRamp(plugin, now, temperatures(50, 0.5, 40), 1000, 92);
  driveRamp(plugin, now, Array(45).fill(69.5), 1000, 92);
  assert.equal(estimates(emitted).at(-1).status, 'not_heating');

  const resumedAt = now.value;
  driveRamp(plugin, now, slowRamp(69.5, 0.03, 120), 1000, 92);

  const countdown = firstCountdownAfter(emitted, resumedAt);
  assert.ok(countdown, 'a 0.03 K/s resume never regained its countdown');
  assert.ok(
    countdown.timestamp - resumedAt <= 20000,
    'the countdown took ' + (countdown.timestamp - resumedAt) / 1000 + ' s to return',
  );
  assert.equal(estimates(emitted).at(-1).status, 'heating');
});

test('a slow resume after cooling past the session reset brings the countdown back', () => {
  const now = { value: 0 };
  const emitted = [];
  const plugin = loadPlugin(now, emitted);
  driveRamp(plugin, now, temperatures(80, 0.5, 20), 1000, 92);
  assert.equal(estimates(emitted).at(-1).status, 'heating');
  driveRamp(plugin, now, slowRamp(89.5, -0.1, 130), 1000, 92);
  assert.equal(estimates(emitted).at(-1).status, 'not_heating');

  const resumedAt = now.value;
  driveRamp(plugin, now, slowRamp(76.5, 0.03, 120), 1000, 92);

  assert.ok(
    firstCountdownAfter(emitted, resumedAt),
    'cooling past the session reset lost the established session',
  );
});

test('standby noise after a stall does not bring the countdown back', () => {
  const now = { value: 0 };
  const emitted = [];
  const plugin = loadPlugin(now, emitted);
  driveRamp(plugin, now, temperatures(50, 0.5, 40), 1000, 92);
  driveRamp(plugin, now, Array(45).fill(69.5), 1000, 92);

  const stalledAt = now.value;
  const jitter = [0, 0.03, -0.02, 0.04, -0.03, 0.02, -0.04, 0.01];
  const noise = Array.from(
    { length: 120 },
    (_, second) => 69.5 + jitter[second % jitter.length] + (second % 40 === 39 ? 0.4 : 0),
  );
  driveRamp(plugin, now, noise, 1000, 92);

  assert.equal(
    firstCountdownAfter(emitted, stalledAt),
    undefined,
    'stationary noise published a countdown',
  );
});

test('a slow rise that never published stays behind the cold-start gate', () => {
  const now = { value: 0 };
  const emitted = [];
  const plugin = loadPlugin(now, emitted);
  driveRamp(plugin, now, Array(45).fill(60), 1000, 92);
  assert.equal(estimates(emitted).at(-1).status, 'not_heating');

  driveRamp(plugin, now, slowRamp(60, 0.03, 120), 1000, 92);

  assert.ok(
    estimates(emitted).every((value) => value.status !== 'heating'),
    'the cold-start gate was weakened',
  );
});

test('reached state publishes zero remaining time', () => {
  const now = { value: 0 };
  const emitted = [];
  const plugin = loadPlugin(now, emitted);
  plugin.onEvent({ name: 'stateUpdate', payload: payload(70) });
  const value = estimates(emitted).at(-1);

  assert.equal(value.remainingTimeMs, 0);
  assert.equal(value.heatingRate, 0);
  assert.equal(value.status, 'reached');
});
