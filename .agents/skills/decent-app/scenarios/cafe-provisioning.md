# Scenario: café provisioning, compatibility and protected mode end to end

The hardware-free form of
[`doc/deployment/cafe-provisioning.md`](../../../../doc/deployment/cafe-provisioning.md)
(decaid#1192). It walks a simulated tablet through what the guide tells an
operator to do and checks each claim the guide makes: what compatibility mode
leaves open, what protected mode closes and what it does not, the guide's
commissioning probes (401, wrong-scope 403, manager accepted), named-token
revocation, the browser-origin boundary, a trusted management plugin, the
native-only switch, persistence across a restart, and that the skin and a shot
still work.

It is the regression baseline for decaid#1135, decaid#1216 and decaid#925.
When one of them changes an expected answer here, the guide's threat table and
its "Test it before service" section change with it.

This scenario does not repeat the route-by-route matrix. That is
`scenarios/extension-management-auth.md`, with
`test/webserver/extension_management_pipeline_test.dart` and
`extension_management_route_coverage_test.dart` behind it. Run that scenario
for a change to the authorization code; run this one for a change to the guide
or to the operator-visible contract.

**Must not connect real hardware.** `scripts/sb-dev.sh` injects
`--dart-define=simulate=1` by default. Do not pass `--real`. Simulate mode adds
the simulated devices; it does not stop Decaid finding a real machine, and
`sb-dev.sh start` carries on when its `--connect-machine` step fails. What
keeps a real machine from connecting is the environment in the preconditions:
none within reach over USB or Bluetooth. Connecting to a DE1 already writes to
it, so the scenario's own check is a backstop that catches a connection after
the fact, not a guarantee: `require_mock_machine`, below, confirms that the one
connected machine is `MockDe1` and stops the scenario if it is not. Every
request that changes machine state goes through `machine_state`, which runs
that check first.

**The probes change nothing.** Authorization probes name `no-such-plugin` and
`no-such-skin`, which do not exist, so an accepted request answers `404`. The
only state this scenario creates is two fixture plugins (section 6), one named
token (section 5) and one simulated shot (section 8). All are removed or listed
in the postconditions.

## Preconditions

- macOS or Linux desktop session with the Decaid window visible. Sections 2 and
  5 are native actions in that window.
- Nothing else holds port 8080. No installed plugin is named `cafe-manager` or
  `cafe-plain`. Requires jq and openssl.
- A disposable test environment: a development computer, not a tablet or
  computer that runs a machine in service. No DE1 or Bengle is connected by
  USB, and none is powered on within Bluetooth range. If one has to stay on,
  turn this computer's Bluetooth off for the run.
- No production credentials in this Decaid profile: no linked Decent account,
  no API tokens in use elsewhere, and no real account in a plugin's settings
  (Visualizer, for example). Section 6 installs plugins and section 7 exports
  a backup of this profile. Start from a fresh profile if unsure
  (`simulated-devices.md` -> "Fresh slate").
- Simulated devices only. No linked Decent account is needed.
- **Settings → Security** reads **Compatibility mode (OFF)** at the start.
  Record the position if it does not, and restore it at the end.

```bash
TOKEN="$(openssl rand -hex 32)"
scripts/sb-dev.sh start --platform macos --connect-machine MockDe1 \
  --connect-scale MockScale --app-arg "--extensions-token=$TOKEN"
BASE=http://localhost:8080
MANAGER="Authorization: Bearer $TOKEN"
probe() { curl --max-time 5 -s -o /dev/null -w '%{http_code}\n' "$@"; }
scripts/sb-dev.sh logs -n 400 | grep -c 'ignored: it must be at least' # 0, the launch token was accepted
```

`$TOKEN` stands in for the guide's `commissioning-manager` token. It lasts as
long as the process and `restart` reuses it.

**Preflight. Do not skip it.** The connected machine must be `MockDe1` and
nothing else:

```bash
require_mock_machine() {
  curl -sf --max-time 5 "$BASE/api/v1/devices" | jq -e '
      [.[] | select(.type == "machine" and .state != "discovered" and .state != "disconnected")]
      | length == 1 and .[0].id == "MockDe1" and .[0].name == "MockDe1" and .[0].state == "connected"' \
    >/dev/null \
  && curl -sf --max-time 5 "$BASE/api/v1/machine/info" \
    | jq -e '.serialNumber == "mock-de1"' >/dev/null \
  || { echo "ABORT: the connected machine is not MockDe1" >&2; return 1; }
}
machine_state() { require_mock_machine && probe -X PUT "$BASE/api/v1/machine/state/$1"; }
require_mock_machine && echo simulated-machine-ok                    # simulated-machine-ok
```

The first check fails when no machine is connected, when a machine other than
`MockDe1` is connected or connecting, or when more than one is. The second
reads the serial number the connected machine reports, which is `mock-de1` for
`MockDe1` (a build with `--dart-define=MOCK_DE1_SERIAL=...` reports another
and fails here; build without it). If the line prints `ABORT` instead, look at
`curl -s "$BASE/api/v1/devices" | jq -c '.[] | select(.type == "machine")'`.
If no machine is connected, the simulated one has not connected yet: run
`curl -sf "$BASE/api/v1/devices/scan?connect=true"` once, wait five seconds
and run the preflight again. If any machine other than `MockDe1` is connected
or connecting, run `scripts/sb-dev.sh stop` and do not continue: take that
machine out of reach before starting again. `machine_state` prints nothing but
`ABORT` and sends nothing when the check fails.

**If `sb-dev.sh start` times out.** It waits 120 seconds for the REST server
and then stops the build. A first build takes longer than that. Build once
without the wait, through the same wrapper `start` uses, so that the skins are
bundled:

```bash
./flutter_with_commit.sh build macos --debug --dart-define=simulate=1 \
  --dart-define=preferredMachineId=MockDe1 --dart-define=preferredScaleId=MockScale
```

Then run `start` again. It recompiles the Dart code each time and reuses only
the native part of the build, so it is quicker but not quick: on an Apple
silicon laptop it took 87 to 115 seconds after a completed build. If it still
times out, launch the built binary directly, which takes a few seconds. The
simulate and preferred-device defines are compiled in by the build above, and
the token goes in the environment, not the arguments:

```bash
mkdir -p /tmp/cafe-prov
launch() {
  DECAID_EXTENSIONS_TOKEN="$TOKEN" \
    build/macos/Build/Products/Debug/Decaid.app/Contents/MacOS/Decaid \
    >> /tmp/cafe-prov/decaid.log 2>&1 &
  APP_PID=$!
  local i
  for i in $(seq 60); do
    kill -0 "$APP_PID" 2>/dev/null || { echo "Decaid exited; see /tmp/cafe-prov/decaid.log" >&2; return 1; }
    [ "$i" = 20 ] && curl -sf --max-time 10 "$BASE/api/v1/devices/scan?connect=true" >/dev/null
    curl -sf --max-time 2 "$BASE/api/v1/devices" \
      | jq -e '.[] | select(.id == "MockDe1" and .state == "connected")' >/dev/null && return 0
    sleep 1
  done
  echo "MockDe1 did not connect within 60 seconds" >&2
  return 1
}
launch
```

`launch` waits for Decaid's own connect at startup and asks for a scan once,
after twenty seconds. Do not ask in a loop: each `scan?connect=true` stops the
connection attempt in progress and starts another, and a scan every few
seconds keeps `MockDe1` from ever connecting.

On Linux the binary is `build/linux/<arch>/debug/bundle/decaid`, from the same
command with `linux` in place of `macos`. A directly launched app is unknown
to `sb-dev.sh`, so for the rest of the scenario read
`/tmp/cafe-prov/decaid.log` where a step says `scripts/sb-dev.sh logs`, run
`kill "$APP_PID"; wait "$APP_PID"; launch` where it says `restart`, and
`kill "$APP_PID"` where it says `stop`. Run the preflight after `launch`
exactly as after `start`, and say in the evidence which way the app was
started.

The guide's `commissioning-plain` token is any known token without
`extensions:manage`. The skin token is one: Decaid hands every served skin page
a fresh read-only `account:proxy` token. It is rotated when the skin server
restarts, so read it again after section 7.

```bash
skin_token() {
  curl -s "http://localhost:3000/" -L \
    | sed -n 's/.*<meta name="reaprime-proxy-token" content="\([^"]*\)".*/\1/p' | head -1
}
PLAIN="Authorization: Bearer $(skin_token)"
[ "${#PLAIN}" -gt 30 ] && echo plain-token-ok                        # plain-token-ok
```

The eight commissioning probes, lettered as in the guide's "Test it before
service" table:

```bash
commission() {
  printf 'A %s ' "$(probe "$BASE/api/v1/webui/server/status")"
  printf 'B %s ' "$(probe -X POST "$BASE/api/v1/plugins/no-such-plugin/enable")"
  printf 'C %s ' "$(probe -X POST "$BASE/api/v1/plugins/no-such-plugin/settings" \
    -H 'content-type: application/json' -d '{}')"
  printf 'D %s ' "$(probe -X POST "$BASE/api/v1/plugins/no-such-plugin/update/approve")"
  printf 'E %s ' "$(probe -X DELETE "$BASE/api/v1/plugins/no-such-plugin")"
  printf 'F %s ' "$(probe -X PUT "$BASE/api/v1/webui/skins/default" \
    -H 'content-type: application/json' -d '{"skinId":"no-such-skin"}')"
  printf 'G %s ' "$(probe -X POST "$BASE/api/v1/plugins/no-such-plugin/enable" -H "$PLAIN")"
  printf 'H %s ' "$(probe -X POST "$BASE/api/v1/plugins/no-such-plugin/enable" -H "$MANAGER")"
}
```

## 1. Compatibility mode (OFF): everything answers, with or without a token

```bash
commission
# A 200 B 404 C 500 D 404 E 404 F 404 G 404 H 404
```

Every management probe reaches its handler and finds nothing to act on (the
settings handler answers an unknown plugin with `500`, not `404`). That is the guide's first threat-table row under "Compatibility mode": a real plugin
identifier in the same requests would be acted on. `G` shows a token is not
looked at in this mode, whatever its scope.

## 2. Turn protected mode on, in the app

If the skin is on screen, leave it first: ⌘D on macOS (**View → Back to
Dashboard**), system back on Linux. The skin's own settings page has no
Security section.

In the Decaid window: **Settings → Security → Require authorization for
extension management**, on. The heading reads **Protected mode (ON)** and the
card below it **What protected mode covers**. There is no REST, command-line,
import, sync or plugin way to do this (section 7).

## 3. The guide's commissioning test

```bash
commission
# A 200 B 401 C 401 D 401 E 401 F 401 G 403 H 404
curl -s -X POST "$BASE/api/v1/plugins/no-such-plugin/enable" | jq -c .
# {"error":"Missing or malformed bearer token"}
curl -s -X POST "$BASE/api/v1/plugins/no-such-plugin/enable" -H "$PLAIN" | jq -c .
# {"error":"Token is not scoped for extensions:manage"}
curl -s -X POST "$BASE/api/v1/plugins/no-such-plugin/enable" -H "$MANAGER" | jq -c .
# {"error":"Plugin not found: no-such-plugin"}
curl -s -X POST "$BASE/api/v1/plugins/no-such-plugin/enable" \
  -H 'Authorization: Bearer not-a-token' | jq -c .
# {"error":"Invalid token"}
```

`A` is the positive baseline: the tablet answers this host, so the refusals
mean something. `G` is the wrong-scope case, and `H` is the manager token
accepted with nothing to act on.

## 4. What protected mode leaves open

The guide's second and third threat-table rows, in protected mode and with no
token. These are the answers decaid#1216 is expected to change.

```bash
probe "$BASE/api/v1/machine/state"                                   # 200
probe "$BASE/api/v1/machine/info"                                    # 200
probe "$BASE/api/v1/shots?limit=1"                                   # 200
probe "$BASE/api/v1/data/export"                                     # 200
probe "$BASE/api/v1/plugins"                                         # 200, the read routes stay open
probe "$BASE/api/v1/settings"                                        # 200
machine_state sleeping                                               # 200, machine control, no token
machine_state idle                                                   # 200, back
```

`machine_state` is the preflight followed by `PUT /api/v1/machine/state/<state>`.
An `ABORT` here ends the scenario.

The linked account keeps its own scopes, independent of the switch:

```bash
ACCOUNT=/api/v1/account/proxy/support/api/beans
probe "$BASE$ACCOUNT"                                                # 401, no token
probe "$BASE$ACCOUNT" -H "$MANAGER"                                  # 403
curl -s "$BASE$ACCOUNT" -H "$MANAGER" | jq -c .
# {"error":"Token is not scoped for account:proxy"}
probe -X POST "$BASE$ACCOUNT" -H "$PLAIN"                            # 403, a read token cannot write
```

With the skin token, a `GET` passes the scope check and then answers `401`
when no account is linked, or waits for native consent when one is.
`scenarios/account-proxy-consent.md` covers that path. The point for the guide
is that the skin token is readable by any device that can load the skin page,
which is why the linked account sits in the third row.

## 5. A named token, then revoked

Native steps, in the Decaid window:

1. **Settings → Security → API tokens → API access tokens → Create**. Name it
   `cafe-scenario`, turn **Manage plugins and skins** on, **Create**, and copy
   the value from **Copy your token now**.
2. In the shell, paste it at a prompt, so the value stays out of the shell's
   history:

```bash
read -rs NAMED
```

Run that line by itself and paste the token while it waits. Pasted together
with the lines after it, `read` takes the next line as the token. Then:

```bash
NAMED="Authorization: Bearer $NAMED"
```

```bash
probe -X POST "$BASE/api/v1/plugins/no-such-plugin/enable" -H "$NAMED"   # 404, accepted
scripts/sb-dev.sh logs -n 200 | grep -c 'cafe-scenario'                  # 1 or more: the request is logged by token name
scripts/sb-dev.sh logs -n 400 | grep -c "${NAMED#Authorization: Bearer }" # 0: never the value
```

3. In the window, revoke `cafe-scenario` (**Revoke "cafe-scenario"?** →
   **Revoke**).

```bash
probe -X POST "$BASE/api/v1/plugins/no-such-plugin/enable" -H "$NAMED"   # 401, at once, no restart
probe -X POST "$BASE/api/v1/plugins/no-such-plugin/enable" -H "$MANAGER" # 404, other tokens unaffected
```

## 6. Browser origins and a trusted management plugin

A page on another origin is refused before the token is looked at, in both
modes:

```bash
probe -X POST "$BASE/api/v1/plugins/no-such-plugin/enable" -H "$MANAGER" \
  -H 'Origin: https://evil.example'                                  # 403
curl -s -X POST "$BASE/api/v1/plugins/no-such-plugin/enable" -H "$MANAGER" \
  -H 'Origin: https://evil.example' | jq -r .error
# Extension management is not allowed from this browser origin
SKIN_PORT=$(curl -sf "$BASE/api/v1/webui/server/status" | jq -r 'select(.serving) | .port')
probe -X POST "$BASE/api/v1/plugins/no-such-plugin/enable" -H "$MANAGER" \
  -H "Origin: http://localhost:$SKIN_PORT"                           # 404, the skin's own origin with a token
probe -X POST "$BASE/api/v1/plugins/no-such-plugin/enable" \
  -H "Origin: http://localhost:$SKIN_PORT"                           # 401, a skin page has no authority of its own
```

The last line is the guide's "What stops working": a skin's own management
dialog sends no token and gets `401`.

Two fixture plugins, alike except for `manage.extensions`. Each tries the same
harmless management call through `host.localApi` and reports the answer:

```bash
mkdir -p /tmp/cafe-prov
cat > /tmp/cafe-prov/plugin.js <<'JS'
function createPlugin(host) {
  "use strict";
  return {
    id: "PLUGIN_ID",
    onLoad: function () {},
    onUnload: function () {},
    onEvent: function () {},
    __httpRequestHandler: function () {
      return host.localApi("/api/v1/plugins/no-such-plugin/enable", { method: "POST" }).then(
        function (res) { return { localApi: res.status }; },
        function (err) { return { localApi: String(err && err.message ? err.message : err) }; }
      ).then(function (body) {
        return { status: 200, headers: { "Content-Type": "application/json" },
          body: JSON.stringify(body) };
      });
    }
  };
}
JS
fixture() {
  jq -n --arg id "$1" --argjson permissions "$2" --rawfile plugin /tmp/cafe-prov/plugin.js '{
    manifest: {id: $id, name: $id, author: "decent-app scenarios", description: "",
      version: "1.0.0", apiVersion: 1, permissions: $permissions, settings: {},
      api: [{id: "probe", type: "http", data: {}}]},
    plugin: ($plugin | gsub("PLUGIN_ID"; $id))}'
}
install() {
  fixture "$1" "$2" | probe -X PUT "$BASE/api/v1/plugins/$1/source" "${@:3}" \
    -H 'content-type: application/json' --data-binary @-
}
install cafe-plain '["api"]'                                         # 401, no token, nothing installed
install cafe-plain '["api"]' -H "$MANAGER"                           # 200
install cafe-manager '["api","manage.extensions"]' -H "$MANAGER"     # 200, no native prompt: a manager token is the same grant
probe -X POST "$BASE/api/v1/plugins/cafe-plain/enable" -H "$MANAGER"    # 200
probe -X POST "$BASE/api/v1/plugins/cafe-manager/enable" -H "$MANAGER"  # 200
curl -s "$BASE/api/v1/plugins/cafe-manager/probe" | jq -c .
# {"localApi":404}   authorized in process, with no token and nothing inbound
curl -s "$BASE/api/v1/plugins/cafe-plain/probe" | jq -c .
# {"localApi":"Plugin cafe-plain requires manifest permission manage.extensions"}
```

Unload without removal, the guide's way to revoke a plugin that is to stay
installed:

```bash
probe -X POST "$BASE/api/v1/plugins/cafe-manager/disable" -H "$MANAGER" # 200
probe "$BASE/api/v1/plugins/cafe-manager/probe"                          # 404, no longer loaded
```

## 7. The switch is native-only and survives a restart

```bash
probe -X POST "$BASE/api/v1/settings" -H "$MANAGER" -H 'content-type: application/json' \
  -d '{"requireExtensionManagementAuthorization": false}'            # 200, unknown key ignored
probe -X POST "$BASE/api/v1/plugins/no-such-plugin/enable"           # 401, still protected
curl -sf "$BASE/api/v1/settings" | jq -r 'has("requireExtensionManagementAuthorization")'
# false
curl -sf "$BASE/api/v1/data/export" -o /tmp/cafe-prov/export.zip
unzip -p /tmp/cafe-prov/export.zip settings.json | grep -c requireExtensionManagementAuthorization
# 0: a backup does not carry the switch

scripts/sb-dev.sh restart
require_mock_machine && echo simulated-machine-ok                    # simulated-machine-ok, checked again after the restart
PLAIN="Authorization: Bearer $(skin_token)"
commission
# A 200 B 401 C 401 D 401 E 401 F 401 G 403 H 404
probe "$BASE/api/v1/plugins/cafe-manager/probe"                      # 404: unloaded plugins stay unloaded
```

The import, pull-sync and plugin-bridge attempts on the switch are pinned by
`test/webserver/extension_management_native_only_test.dart` and
`extension_management_settings_import_test.dart`.

## 8. The skin and a shot still work

```bash
curl -s -o /dev/null -w '%{http_code} %{redirect_url}\n' "http://localhost:3000/"
# 307 http://localhost:<SKIN_PORT>/
SKIN_PORT=$(curl -sf "$BASE/api/v1/webui/server/status" | jq -r 'select(.serving) | .port')
probe "http://localhost:$SKIN_PORT/"                                 # 200
BEFORE=$(curl -sf "$BASE/api/v1/shots/latest" | jq -r '.id // empty')
machine_state espresso                                               # 200
sleep 6
machine_state idle                                                   # 200
sleep 6
AFTER=$(curl -sf "$BASE/api/v1/shots/latest" | jq -r '.id // empty')
[ -n "$AFTER" ] && [ "$AFTER" != "$BEFORE" ] && echo shot-recorded   # shot-recorded
```

In the window, open the skin from the dashboard and confirm it draws and shows
the machine state. That is the native half of "normal skin operation".

## 9. The network check's baseline

Real isolation cannot be verified here: it depends on the site's switches,
access points and firewall, and is a separate step at each site. What can be
checked is that the recipe in the guide's "Check it" has a working positive
half, and which listeners there are to block:

```bash
curl -s "$BASE/api/v1/webui/server/status" | jq -c '{serving, port}'
# {"serving":true,"port":<SKIN_PORT>}
LAN_IP=$( (ipconfig getifaddr en0 || ipconfig getifaddr en1) 2>/dev/null \
  || hostname -I | awk '{print $1}'; )
check() {
  [ -n "$2" ] || { echo "usage: check <tablet address> <skin port>"; return 1; }
  for port in 8080 4001 3000 "$2"; do
    curl -g --max-time 5 -s -o /dev/null "http://$1:$port/"
    case $? in
      0)     echo "$port ANSWERED" ;;
      52|56) echo "$port CONNECTED, no reply" ;;
      7)     echo "$port refused" ;;
      28)    echo "$port timed out" ;;
      *)     echo "$port TEST FAILED" ;;
    esac
  done
}
check "$LAN_IP" "$SKIN_PORT"                                         # check is the guide's function, verbatim
# 8080 ANSWERED, 4001 ANSWERED, 3000 ANSWERED, <SKIN_PORT> ANSWERED:
# the per-listener baseline, and every listener is on every IPv4 interface
check "[::1]" "$SKIN_PORT"
# four lines of "refused": Decaid does not listen on IPv6
check "$LAN_IP" 9                                                    # last line: 9 refused
check "$LAN_IP"                                                      # usage: check <tablet address> <skin port>
check 192.0.2.1 9                                                    # four lines of "timed out": an address nothing answers at
check "bad address" 9                                                # four lines of "TEST FAILED"
```

The last three show the other outcomes the guide's table names: a port with no
listener on a host that is there, an address that drops everything
(`192.0.2.1` is reserved for documentation), and a request curl cannot make.
The `192.0.2.1` run takes twenty seconds.

**Honesty note:** the LAN address here is this machine's own, so this shows the
listeners are not loopback-only and that the guide's function tells its four
outcomes apart. It says nothing about another device, a guest network or a
firewall rule.

## Postconditions

In the window, return **Settings → Security** to the position recorded in the
preconditions (normally OFF), and confirm no `cafe-scenario` token is listed.

```bash
for p in cafe-manager cafe-plain; do
  probe -X DELETE "$BASE/api/v1/plugins/$p" -H "$MANAGER"            # 200 each
done
curl -sf "$BASE/api/v1/plugins" | jq -c '[.[] | select(.id|startswith("cafe-"))]'
# []
scripts/sb-dev.sh stop
unset TOKEN MANAGER PLAIN NAMED
```

After a direct launch, `/tmp/cafe-prov/decaid.log` is the run's only log. Copy
what the evidence needs out of it, then remove the directory:

```bash
rm -rf /tmp/cafe-prov
```

The simulated shot from section 8 stays in the shot history. Remove it with
`curl -X DELETE "$BASE/api/v1/shots/$AFTER"` before `stop` if the history
matters. The `--extensions-token` value ends with the
process.

## Limitations

- Simulated devices only. Nothing here proves behaviour on a tablet, a real
  machine or a real network.
- `curl` states its own `Origin`, so section 6 shows the server's refusal, not
  a browser sandbox.
- A successful account-proxy read needs a linked account and native consent,
  and is not exercised.
- The native prompts (**Allow \<name\> to manage plugins and skins?**,
  **Approve and update**) are widget-tested, not driven here.
- Sections 2, 5 and the postconditions need a person, or a UI driver, at the
  window.
