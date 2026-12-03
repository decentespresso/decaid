# Café and commercial device provisioning

Last checked against Decaid 0.9.4-beta.1.

How to harden a Decaid tablet in a place where you don't control every device
nearby: a café, a roastery, an office, or anywhere else guests and staff use
the same building's network. It applies to Decaid 0.9.3 and later, and it
is written for whoever sets the tablets up, at one site or several.

At home you don't need this. Decaid ships in compatibility mode so that Home
Assistant, MCP clients, skins and scripts on your own network work without
tokens, and on a network where you trust every device that is the right
setting.

## Checklist

Print this and tick it off per tablet. The links lead to each step.

**Before service**

- [ ] Decaid is on a release you have tested, and so are its plugins and skin
      ([Set the tablet up](#1-set-the-tablet-up))
- [ ] Every installed plugin is one you chose, and you have read its
      permissions; the rest are removed, or unloaded with auto-load off
- [ ] Plugin settings are filled in (accounts, upload options)
- [ ] **Automatic update checks** is off
- [ ] Old API tokens are revoked
- [ ] **Settings → Security → Require authorization for extension management**
      is on, and the page reads **Protected mode (ON)**
      ([Turn on protected mode](#2-turn-on-protected-mode))
- [ ] The tablet is on its own network, and nothing else can open a connection
      to it ([Restrict the network](#3-restrict-the-network))
- [ ] Each remote client has its own named token, stored in a password manager
      ([Manage it remotely](#4-manage-it-remotely))
- [ ] USB debugging and Wireless debugging are off
      ([The tablet itself](#5-the-tablet-itself))
- [ ] The commissioning test passes, and its two test tokens are revoked
      ([Test it before service](#6-test-it-before-service))

**Record**

- [ ] Who owns this tablet and who to call when it misbehaves
- [ ] Decaid, plugin and skin versions, and the name of each token

## What you are protecting against

Decaid runs a web server on the tablet. A skin, a plugin and any integration
you add all talk to the machine through it. So can any other device that can
reach the tablet over the network, unless something stops it.

| A device that can reach the tablet can | Compatibility mode (OFF, the default) | Protected mode (ON) |
|---|---|---|
| Install, replace, configure or remove plugins and skins, and approve new plugin permissions. A plugin is code, so this is running code on the tablet | Yes | Only with an `extensions:manage` token |
| Start a shot or steam, change machine settings and calibration, upload machine firmware | Yes | Yes |
| Read and change shots, beans, profiles and plugin data, read the logs, and read through your linked Decent account | Yes | Yes |

Two things follow.

- **On a shared network, compatibility mode is not safe.** Guest Wi-Fi that can
  reach the tablet gives every guest the first row.
- **Protected mode covers extension management only.** The second and third
  rows stay open to every device on the network until Decaid can require a
  token for the whole API, which is tracked in
  [#1216](https://github.com/decentespresso/decaid/issues/1216). Until then
  the network has to close them, and
  [Restrict the network](#3-restrict-the-network) is a required step.

The linked Decent account keeps its own token scopes in both modes. Reads
through it need an `account:proxy` token, writes need `account:proxy:write`,
and an `extensions:manage` token opens neither. It is in the third row because
every skin page is handed a read token, and a device that can load the skin
can read that token off the page.

Tokens are also sent over plain HTTP. Anyone who can watch the network a token
crosses can copy it. HTTPS for the API is tracked in
[#925](https://github.com/decentespresso/decaid/issues/925).

## 1. Set the tablet up

Do this before you turn protected mode on. Some of it is awkward afterwards.

**Settings**, **Plugins** and **Skins** in this guide are Decaid's own screens,
reached from its dashboard. A skin such as Streamline has a settings page of
its own, and that page has no Security section. If a skin is on screen, leave
it first: on an Android tablet, swipe inward from either screen edge, or
reveal the navigation bar and tap Back. On a Mac, press ⌘D. On Windows, choose
**Back to Dashboard** from the window's system menu.

1. **Install a release you have tested.** Use the same Decaid version on every
   tablet at a site.
2. **Update plugins and the skin, then turn automatic updates off.** Open
   **Plugins** from the dashboard and choose **Check for updates** in the menu
   at the top; do the same in **Skins**. Then, in **Settings → Updates**, turn
   **Automatic update checks** off (on some platforms it is labelled
   **Automatic skin and plugin updates**). While it is on, Decaid checks every
   12 hours and installs whatever each plugin's and skin's source has
   published, with nobody watching.
   [Keep it that way](#7-keep-it-that-way) covers updating by hand.
3. **Review what is installed.** In **Plugins**, check where each plugin came
   from and read its permissions. Remove any you don't use or don't recognise.
   A plugin that comes with the app is copied back at the next start if
   removed, and again by a Decaid update, so removing one does not get rid of
   it. For those choose **Unload** and turn **Auto-load on startup** off
   instead.
   A plugin that holds `manage.extensions` can manage plugins and skins, which
   is full control of the tablet; keep one only if you mean to manage the
   tablet through it ([Manage it remotely](#4-manage-it-remotely)).
4. **Fill in plugin settings now.** Skins and plugin pages have their own
   dialogs for this, such as the Visualizer settings in DYE2, and those dialogs
   stop working in protected mode. Afterwards you change plugin settings from
   **Plugins → Settings** on the tablet.
5. **Revoke tokens you no longer need.** Open **Settings → Security → API
   tokens**. Under **API access tokens**, revoke anything left from testing.
6. **Write down the owner.** Record who is responsible for this tablet, who
   staff call when it misbehaves, and where its tokens are stored.

## 2. Turn on protected mode

1. On the tablet, open **Settings → Security**.
2. Turn on **Require authorization for extension management**.
3. The heading changes from **Compatibility mode (OFF)** to **Protected mode
   (ON)**, and the card below it reads **What protected mode covers**.

The change applies to the next request, with no restart, and it survives one.

The switch can only be changed on the tablet. It cannot be set through the
API, by a plugin, or by restoring a backup, and a backup does not contain it.

### What stops working

In protected mode a skin or a plugin page has no authority to manage
extensions, so its own management controls answer `HTTP 401`:

- Streamline's plugin on and off switches and plugin settings, its DYE2
  install, its plugin update and approval buttons, and its skin switching over
  the API;
- DYE2's Visualizer settings dialog;
- the plugin and skin controls on the bundled settings page
  (`/api/v1/plugins/settings.reaplugin/ui`).

Everything else in the skin works as before, and so does making coffee. Make
these changes on the tablet's own screens instead: **Plugins** for loading,
unloading, settings, updates and removal, and **Skins** for choosing a skin.
Don't turn the switch off to get a skin dialog back.

## 3. Restrict the network

Required for now. Protected mode leaves machine control and data open to every
device that can reach the tablet (see
[What you are protecting against](#what-you-are-protecting-against)), so the
network has to close them. When Decaid can require a token for the whole API
([#1216](https://github.com/decentespresso/decaid/issues/1216)), this section
becomes an extra layer.

**The rule: nothing may open a connection to the tablet, and the tablet may
open connections out.**

1. Put the tablets on their own VLAN or SSID. Keep guest Wi-Fi, the till,
   staff phones and office computers off it.
2. Deny every inbound connection to the tablets, from other networks and from
   other devices on the same one (often called client or AP isolation).
   Isolation works both ways, so it also cuts the tablet off from a Wi-Fi
   scale or networked grinder on the same SSID. Put such devices on a network
   the tablet can reach out to, or allow tablet-to-device traffic explicitly,
   then confirm they still connect.
3. Allow the tablets out to the internet. They fetch updates, upload shots and
   reach whatever services their plugins use.
4. Add an exception only for a host you can name, such as a Home Assistant
   server or a management computer, and only to the port it needs. Port 8080
   is the whole API, so an exception host can do everything in the second and
   third rows of the threat table with no token, in either mode. Treat every
   exception host as trusted, the way you trust the tablet.

Block by address, not by port. The ports are listed so you can write the
exceptions:

| Port | What it serves |
|---|---|
| 8080 | The REST and WebSocket API. This is the one that matters |
| 4001 | The built-in API documentation viewer |
| 3000 | The skin entry point, which redirects to the skin's own port |
| 24800 to 28895 | Skin pages. Each skin keeps one port. If that port is taken when Decaid starts, the skin is served on a temporary port, which can be any free port, until the next start |

The machine and most scales connect over Bluetooth or USB, so these rules
don't affect them. A device the tablet connects to over Wi-Fi, such as a Wi-Fi
scale, has to be reachable from the tablet (see step 2).

### Check it

A request that fails proves nothing by itself. A mistyped address, a tablet
that is asleep, a Decaid that isn't running and a skin server that has stopped
all fail the same way a firewall does. So the check has two halves: every
listener answers a host you trust, and at the same moment none of them answers
anyone else. A listener you could not get an answer from on the trusted host
is not "closed". It is untested.

Define this on every device you test from. It tries each listener once and
says what happened. It takes the tablet's address and the skin port:

```bash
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
```

| Line | What happened |
|---|---|
| `ANSWERED` | Something on that port replied. From a trusted host that is the baseline. From anywhere else it is an open port |
| `CONNECTED, no reply` | The connection was accepted and then closed without an HTTP reply. The port can be reached, so from anywhere but a trusted host count it as open |
| `refused` | The connection was turned away at once: by a firewall that rejects, by the tablet because nothing is listening on that port, or by a network with no route to that address |
| `timed out` | Nothing came back in five seconds: a firewall that drops, a tablet that is off or asleep, or a wrong address |
| `TEST FAILED` | curl could not make the request, for example because the address is malformed or a name did not resolve. Fix the command and run it again |

`refused` and `timed out` cannot tell a firewall from a tablet that is not
there. Only the baseline can, so read them together with it, as step 3 says.

1. **Get a baseline for every listener from a host you trust.** The host has
   to be allowed to reach all four ports for this, which an exception host
   limited to port 8080 is not. Allow one laptop to every port on the tablet
   for the test. Keep that exception until
   [Test it before service](#6-test-it-before-service) is finished, which
   needs the same laptop, and remove it then. With Decaid open on the tablet,
   run:

   ```bash
   curl --max-time 5 -s "http://<tablet address>:8080/api/v1/webui/server/status"
   ```

   It must answer with JSON such as
   `{"serving":true,"path":"...","port":24837,"ip":"..."}`. Write down `port`:
   it is the port the skin is served on now. Read it each time, because it can
   differ after a restart. Then run:

   ```bash
   check <tablet address> <skin port>
   ```

   All four lines must read `ANSWERED`. That proves the address is right,
   Decaid is running, and each listener is up. If one does not answer, find
   out why before going on (`"serving":false` means the skin server is
   stopped, for example). If you go on without it, that listener's result is
   inconclusive whatever the other networks show.

2. **Run the same command from each network that must not reach the tablet.**
   That is the guest Wi-Fi, the staff Wi-Fi, the office network, and a second
   device on the tablets' own network, which tests isolation. First confirm
   the test device is on the network you mean to test and that its connection
   works, by loading any web page. Then use the address and skin port from
   step 1:

   ```bash
   check <tablet address> <skin port>
   ```

   No line may read `ANSWERED` or `CONNECTED, no reply`. Skin pages also
   serve the skin's token, so a rule written per port that leaves 3000 or the
   skin port open fails here. Write down the four lines for each network,
   with the address you typed, and compare that address with step 1: a
   mistyped address reads `timed out` just as a closed port does. On a guest
   network with a sign-in page, sign in first, or the sign-in page may answer
   in the tablet's place.

3. **Repeat step 1 straight away, then judge each listener by itself.**

   Read the rows from the top and stop at the first that fits:

   | Trusted host, before and after | Other networks | Verdict for that listener |
   |---|---|---|
   | Anything | `ANSWERED` or `CONNECTED, no reply` anywhere | Open. Fix the rule and start again |
   | Anything | `TEST FAILED` anywhere | Inconclusive. The test did not run there |
   | Not `ANSWERED`, before or after | `refused` or `timed out` | Inconclusive. The listener was not up, or the tablet was not reachable, so nothing was tested. Wake the tablet, open Decaid and start again |
   | `ANSWERED` both times | `refused` or `timed out` everywhere | Closed by your rules |

   The check passes only when all four listeners are closed. An inconclusive
   listener is a failed check, not a pass.

4. **Check IPv6 if your network carries it.** Decaid listens on IPv4 only
   today, so there is no IPv6 baseline to get, and a `refused` or `timed out`
   on the tablet's IPv6 address shows only that nothing answered. Apply the
   same deny rule to IPv6 anyway, and run step 2 against each IPv6 address
   the tablet's Wi-Fi settings list, in square brackets
   (`check "[<address>]" <skin port>`). Skip addresses that start with
   `fe80`, which only work on the tablet's own network segment. An `ANSWERED`
   there is an open port. This guards against a later Decaid
   version opening a path your rules never covered.

Keep a note of which networks you tested from. A port forward, a VPN and a
second access point are each another way in, and this check only covers the
places you ran it from.

## 4. Manage it remotely

There are two ways to manage a tablet without standing at it. They trust
different things.

| | A named token | A management plugin |
|---|---|---|
| What it is | A client elsewhere calls the tablet's API and sends `Authorization: Bearer <token>` | A plugin on the tablet holds `manage.extensions` and calls the management routes in process, usually on instruction from its own server |
| What crosses the network | The token, in plain HTTP, on every request | Nothing inbound. The plugin opens its own connection out |
| What must be reachable | Port 8080 on the tablet, from the client | The plugin's server, from the tablet |
| Who you are trusting | Whoever holds the token, and every network it crosses | The plugin, wherever its updates come from, the server it listens to, and every other plugin loaded beside it |
| What it can do | Everything in extension management, which includes running code on the tablet | The same |
| How to revoke it | Revoke the token on the tablet. It stops working at once | Remove the plugin on the tablet. To keep it installed, or if it came with the app, choose **Unload** and turn **Auto-load on startup** off; one without the other leaves it running or brings it back at the next start. A plugin that came with the app is copied back at the next start if you remove it, so removing alone does not revoke it |

Revoking stops what the token or plugin can do from now on. It does not undo
what was already done with it: a plugin it installed, a setting it changed or
a permission it approved stays. If you revoke because you think it was
misused, follow [If you suspect a compromise](#if-you-suspect-a-compromise).

### Named tokens

1. On the tablet, open **Settings → Security → API tokens**.
2. Under **API access tokens**, choose **Create**.
3. Name the token for the one client that will use it, for example
   `office-laptop`. Turn on **Manage plugins and skins**, and choose
   **Create**.
4. **Copy your token now** shows the token once. Put it in a password manager.

Rules that keep a token worth having:

- One token per client per tablet. When a laptop is lost or someone leaves,
  you revoke one name.
- Never put a token in a skin, a plugin's source, a URL or a log. A page's
  JavaScript is readable by anyone who can load the page.
- Don't type a token into a command either. The shell keeps it in its
  history. Read it from a prompt, as
  [Test it before service](#6-test-it-before-service) does, or from your
  password manager's command-line tool.
- Anyone who can watch the traffic can copy a token each time it is used. Send
  it only over a path you trust, such as a VPN that ends at the tablets'
  network, and never through a port forwarded from the internet. For a one-off
  job, create a token and revoke it when the job is done.
- To rotate, create the new token, move the client over, then revoke the old
  one.

Decaid logs each management request it allows or refuses with the token's
name, never its value.

A token passed at launch (`--extensions-token`, `DECAID_EXTENSIONS_TOKEN`) is
for development and testing. Don't provision a tablet in service that way; see
[`Api.md`](../Api.md#extension-management-authorization).

### A management plugin

A plugin that declares `manage.extensions` can install, update, configure and
remove plugins and skins through `host.localApi`, with no token. That suits
managing many tablets from one place: the tablets need no inbound exception,
and no credential crosses the network.

It is full trust, and the trust reaches further than the plugin:

- the plugin can install any other plugin, with any permissions;
- whoever can publish an update to it, or instruct it from its server, can do
  the same on every tablet that runs it;
- treat its authority as available to every plugin loaded beside it.

So install one only from a source you would give the keys to, and keep few
other plugins on those tablets.

Installing such a plugin from the **Plugins** screen asks **Allow \<name\> to
manage plugins and skins?**, and an update that adds the permission waits
under **Review** until someone chooses **Approve and update**. A manager token
can install or approve one without that prompt, so treat a manager token as
the same grant. See
[`Plugins.md`](../Plugins.md) for the permission and `host.localApi`.

## 5. The tablet itself

Decaid cannot protect itself from its own tablet.

- **Anyone at an unlocked tablet can do everything**, including turning the
  switch off and creating tokens. Decaid's settings have no lock. Put the
  tablet where staff can see it, and recheck the Security page on your rounds.
- **Turn off USB debugging and Wireless debugging** once setup is done.
  Debugging access controls the whole tablet, and a port forwarded through it
  reaches Decaid as if from the tablet.
- **Install nothing else.** Another app on the tablet, or a web page opened in
  its browser, can reach the API as a local caller.
- **Schedule system updates.** On Android, an update to Android System WebView
  can stop every app that uses it, Decaid included, and Decaid then stays
  closed until someone opens it. Update at a time when someone can check the
  tablet.
- **Use a screen lock or app pinning** if the tablet is in reach of customers.

## 6. Test it before service

Run this once per tablet when everything above is done, and again after a
Decaid update, a restore or a tablet swap. It takes about ten minutes.

The requests below name a plugin and a skin that do not exist,
`no-such-plugin` and `no-such-skin`, so they change nothing whatever the
answer. Don't test with a real install,
update or approval on a tablet in service.

**Set up**

1. Restart the tablet, open Decaid, and open **Settings → Security**. It must
   still read **Protected mode (ON)**.
2. In **Settings → Security → API tokens**, create two tokens for the test:
   `commissioning-manager` with **Manage plugins and skins** on, and
   `commissioning-plain` with it off.
3. On a host you trust (the laptop from [Check it](#check-it)), set the
   address:

   ```bash
   TABLET="http://<tablet address>:8080"
   probe() { curl --max-time 5 -s -o /dev/null -w '%{http_code}\n' "$@"; }
   ```

4. Read each token at a prompt. `read -rs` keeps a token off the screen and
   out of the shell's history, which a token typed into a command is not. Run
   these two lines one at a time, and paste the token when each one waits:

   ```bash
   read -rs MANAGER
   ```

   ```bash
   read -rs PLAIN
   ```

**Run**

| | Request | Must answer |
|---|---|---|
| A | `probe "$TABLET/api/v1/webui/server/status"` | `200`. The tablet is reachable from here, so the answers below mean something |
| B | `probe -X POST "$TABLET/api/v1/plugins/no-such-plugin/enable"` | `401`. No token |
| C | `probe -X POST "$TABLET/api/v1/plugins/no-such-plugin/settings" -H 'content-type: application/json' -d '{}'` | `401` |
| D | `probe -X POST "$TABLET/api/v1/plugins/no-such-plugin/update/approve"` | `401` |
| E | `probe -X DELETE "$TABLET/api/v1/plugins/no-such-plugin"` | `401` |
| F | `probe -X PUT "$TABLET/api/v1/webui/skins/default" -H 'content-type: application/json' -d '{"skinId":"no-such-skin"}'` | `401` |
| G | `probe -X POST "$TABLET/api/v1/plugins/no-such-plugin/enable" -H "Authorization: Bearer $PLAIN"` | `403`. A token without **Manage plugins and skins** |
| H | `probe -X POST "$TABLET/api/v1/plugins/no-such-plugin/enable" -H "Authorization: Bearer $MANAGER"` | `404`. The manager token was accepted, and there was nothing to enable |

The test passes only if every row answers exactly what the table says. Any
other answer is a failed test, whatever the cause turns out to be: keep the
tablet out of service, find the cause, and run the whole table again.

Where to look first:

- A is not `200`, or any row answers `000`: the tablet did not answer this
  host, so the other rows mean nothing. Check the address, wake the tablet
  and open Decaid.
- B to F answer `404`, or C answers `500`: the request was accepted without a
  token. Open **Settings → Security** on the tablet. It most likely reads
  **Compatibility mode (OFF)**, but confirm it there before you conclude that.
- G or H answers `401`: the token was mistyped or is already revoked. G
  answers `404`: `commissioning-plain` was created with **Manage plugins and
  skins** on. H answers `403`: `commissioning-manager` was created with it
  off.
- Anything else: don't guess. Save Decaid's log and compare the Decaid
  version with the one this guide was last checked against.

**Finish**

- [ ] The guest-device check in [Check it](#check-it) passes.
- [ ] On the tablet, the skin opens, a shot runs from start to stop, and the
      shot appears in the history. Steam and hot water work if you use them.
- [ ] Each plugin you rely on still does its job: a shot uploads, for example.
- [ ] Both `commissioning-` tokens are revoked, and request H now answers
      `401`. Then run `unset MANAGER PLAIN` on the test host.
- [ ] The test laptop's exception from [Check it](#check-it) is removed.

## 7. Keep it that way

- **Update on your schedule.** Pick a quiet time and update one tablet:
  Decaid itself from **Settings → Updates → Check for updates** (or through
  the app store, where it came from one), plugins and skins from **Check for
  updates** in the menus on **Plugins** and **Skins**. Use it for a day, then
  do the rest. Record the versions. Decaid cannot yet hold a plugin or skin at
  a release you choose
  ([#1030](https://github.com/decentespresso/decaid/issues/1030),
  [#985](https://github.com/decentespresso/decaid/issues/985)), so an update
  check takes whatever is newest.
- **Read permission changes.** When a plugin update waits under **Review**,
  the dialog lists **This update requests new permissions**. Read the list
  before **Approve and update**, and stop if it includes `manage.extensions`
  and you didn't expect it.
- **After every Decaid update**, check the plugin versions (some plugins come
  with the app) and check the Security page.
- **After a staff or device change**, revoke the tokens that person or device
  held.
- **After any network change**, repeat [Check it](#check-it) under Restrict
  the network.
- **After a Decaid update, a restore or a tablet swap**, repeat
  [Test it before service](#6-test-it-before-service).
- **Each month**, compare the **Plugins** list and the token list with your
  record. `GET /api/v1/plugins` returns the installed plugins without a token.
- **Back up.** **Data → Export Full Backup** saves shots, beans, profiles,
  settings and plugin data. Plugin data may be incomplete for now
  ([#1235](https://github.com/decentespresso/decaid/issues/1235)), so after a
  restore check each plugin's settings and state. The backup does not contain
  the security switch or any token, so after a restore or on a replacement
  tablet, turn protected mode on again and create new tokens.

## Running several tablets

- Tokens are created on each tablet and work only there. Name them for the
  client, and keep one record that lists every tablet with its site, owner,
  versions and token names.
- Addresses move. Before changing anything remotely, confirm which tablet you
  have reached: `GET /api/v1/machine/info` returns the connected machine's
  model and serial number.
- Update one tablet, then one site, then the rest.
- Keep the tablets alike. Two tablets with different plugins need two
  reviews.

## Troubleshooting and recovery

| What you see | Why | What to do |
|---|---|---|
| A skin or plugin dialog shows `HTTP 401` when you switch a plugin on or save its settings | Protected mode: the page has no token, and should not be given one | Make the change in **Plugins** on the tablet |
| Home Assistant, an MCP client or a script gets 401 on a management call | Protected mode | Give that client its own named token. Its reads and machine control are not affected |
| 403, `Token is not scoped for extensions:manage` | The token was created without **Manage plugins and skins** | Create a manager token for that client |
| 403, `Extension management is not allowed from this browser origin` | The request came from a web page on another host, or one opened by name. This applies in both modes, token or not | Call from a non-browser client, or open Decaid's own pages by the tablet's numeric address |
| The switch was found off, or there is a plugin, skin or token you don't recognise | Someone at the tablet, or a client that reached it while it was open | Treat it as a compromise, not a setting to put back. See [If you suspect a compromise](#if-you-suspect-a-compromise) |
| A token is lost or may have been seen | | Revoke it on the tablet and create a new one. Revoking takes effect at once |
| The tablet answers a ping but nothing on port 8080 | Your network rules are blocking you, or Decaid isn't running | Try from a host you have allowed. If that fails too, open Decaid on the tablet. See system updates under [The tablet itself](#5-the-tablet-itself) |
| You are locked out remotely | | Nothing is lost. Everything can be done at the tablet: its own screens need no token |

### If you suspect a compromise

Turning the switch back on, revoking a token or removing one unknown plugin
closes the door. It does not tell you what came through it. Whoever could
manage extensions could run code on the tablet, and that code could have
installed or changed other plugins and skins, approved permissions, read
plugin settings and read through the linked account. So:

1. **Take the tablet out of service.** Stop making coffee with it now, and
   keep it out of service until step 9. Taking it off the network is not
   enough: a plugin already on the tablet needs no network to start the
   machine, heat it or change its settings. Turn the machine off or
   disconnect it from the tablet (unplug USB, or turn the tablet's Bluetooth
   off) while you work through these steps. If you have to keep serving, use
   another tablet that you have provisioned and trust.
2. **Isolate the tablet.** Take it off the network, or block it at the
   router, so that nothing can reach it and it can send nothing out.
3. **Take it out of remote management.** Revoke every token on it. Unload any
   management plugin and turn its **Auto-load on startup** off. Removing a
   management plugin that came with the app is not enough, because it is
   copied back at the next start.
4. **Look before you clean.** Save Decaid's log first. Then compare every
   plugin and skin, its version, its source and its permissions with your
   record, and look for plugin settings that changed, such as an upload
   address. One unknown plugin is a reason to distrust all of them.
5. **Rotate what the tablet held or could reach.** That is every API token,
   the passwords and keys stored in plugin settings (Visualizer, for
   example), and the Decent account password if an account was linked. If the
   tablets share tokens, accounts or a management plugin's server, do the same
   for the other tablets.
6. **Rebuild if you cannot account for everything.** Uninstall Decaid or
   clear its data, install the release you tested, and install plugins and
   skins again from their sources. Don't carry plugins over from the old
   install. A backup restores shots, beans and profiles; check restored
   plugin settings by hand. This needs a network. Use the tablets' own
   restricted network once you know how the tablet was reached and have
   closed that path, and keep the machine off or disconnected.
7. **Start again from [Set the tablet up](#1-set-the-tablet-up)** and run
   [Test it before service](#6-test-it-before-service) as far as the table of
   requests, with the machine still off or disconnected.
8. **Check the machine.** Its settings, calibration and firmware are stored on
   the machine, not the tablet, and whoever reached the tablet could change
   them. Rebuilding the tablet does not put them back. Reconnect the machine
   and compare its settings, calibration and firmware version with your
   record before you serve from it. If you cannot account for a difference,
   ask Decent support before the machine goes back into service.
9. **Return to service.** Do the test's **Finish** list, which includes a
   shot, and only then serve from the tablet again.

The tablet stays out of service until you can account for everything on it,
or have rebuilt it. Find out how it was reached before it goes back: an open
network path, a lost token, or someone at the screen.

## Related

- [`Api.md`, Extension management authorization](../Api.md#extension-management-authorization):
  the exact routes, responses and limits of the setting.
- [`Plugins.md`](../Plugins.md): permissions, `manage.extensions` and
  `host.localApi`.
- [#1191](https://github.com/decentespresso/decaid/issues/1191): the setting
  and why it is off by default.
- [#1216](https://github.com/decentespresso/decaid/issues/1216) and
  [#1135](https://github.com/decentespresso/decaid/issues/1135): requiring a
  token for the rest of the API.
- [#925](https://github.com/decentespresso/decaid/issues/925): HTTPS for the
  API.
