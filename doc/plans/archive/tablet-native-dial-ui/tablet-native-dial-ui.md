# Native Tablet Dial UI, Bare-Metal Core & Local MCP Design

## Goals & Locked Decisions

Target hardware: Teclast `P80X(G5K9)` (8" landscape `1280x800` @ `213 dpi` = `962x601 dp`, Unisoc SC9863A 8x Cortex-A55, PowerVR Rogue GE8322 OpenGL ES 3.2 @ 60 Hz, 1.86 GB RAM, 23 GB free eMMC, Android 9 API 28), paired over BLE with a Decent Espresso DE1XL.

1. **Zero-WebView Native Flutter UI ("Dial"):** Runs strictly inside the Decaid app on Android 9+ with zero WebView and zero external browser redirect.
2. **Approachable Live Instrument:** Tactile rotary yield dial (`CustomPainter`) sets target yield when idle and animates live extraction progress with plain-English phases (`Soaking` -> `Pouring` -> `Finishing`), `Skip step`, and `Stop` during a shot.
3. **4 Finishes + Auto Day/Night (Zero `BackdropFilter`):** Ships `Current`, `White glass`, `Dark glass`, and `Frosted` finishes plus optional Auto Day/Night (`White glass` daytime -> `Dark glass` nighttime), implemented via layered gradients, hairline specular borders, and cached static textures so PowerVR GE8322 stays locked at 60 FPS without blur stalls.
4. **Ambient Frame + Instant Brew Mode:** Full-screen photo screensaver with clock, live Weather, and machine readiness pill. Tapping anywhere wakes in 0 ms into Dial; physical DE1 group head button presses jump directly into active brewing.
5. **Google Photos Picker API (`v1`):** Official Google Photos Picker API (`photospicker.googleapis.com/v1`) via OAuth 2.0 (works without Google Play Services), downloading and caching `1280x800` images locally on eMMC with built-in offline landscape scenes when unconfigured.
6. **Live Weather (`v1`):** Direct Open-Meteo integration (zero API key required) with location search/lat-lon, current conditions, hourly/daily forecast, and local caching. (Nest thermostat and Spotify now-playing are deferred past v1.)
7. **Bare-Metal Lean Mode + Local MCP Server (`v1`):** Static skin web server (`:3000`), API docs server (`:4001`), and unused QuickJS plugins default off in lean mode (re-enableable in Settings). A lightweight in-process JSON-RPC / Streamable HTTP MCP server runs locally so external AI agents can inspect/control machine state, recipes, shots, wake schedules, theme, and photo frame.

## Architecture Plan

### Phase 1: Bare-Metal Core & Lean Mode
- Remove unconditional `SemanticsBinding.instance.ensureSemantics()` in `lib/main.dart`.
- Default root log level to `Level.INFO` (not `Level.FINE`) and replace synchronous `File.lengthSync()` in `WebViewLogService` with an in-memory byte counter.
- Remove Android `< 12` in-app lockout when Native Tablet UI is active; skip `HeadlessInAppWebView` probe and 500 ms Teclast sleep when native mode is active.
- Enable SQLite `PRAGMA journal_mode = WAL`, `synchronous = NORMAL`, `temp_store = MEMORY`, and `cache_size = -8000` in `AppDatabase`.
- Add metadata-only paginated shot query in `ShotDao` (avoiding reading/JSON-decoding `measurements_json` only to drop it in `ShotsHandler`) and index-friendly timestamp ordering.
- Cache `NetworkInterface.list()` in `BrowserAdmission` / `WebUIService` (TTL 30 s) and remove `logRequests()` middleware overhead in release.
- Add Lean Mode & Tablet UI preferences (`tabletNativeUiEnabled`, `leanModeEnabled`, `dialThemeFinish`, `dialAutoDayNight`, `mcpServerEnabled`, `mcpServerPort`, weather location/units, Google Photos Picker config/cache metadata) cleanly in `SettingsService` / `SettingsController` (no Drift schema break needed).

### Phase 2: Local AI Agent MCP Server
- `lib/src/services/mcp/mcp_server_service.dart`: Lightweight `dart:io` HTTP server (default port `8765`, LAN-accessible) implementing MCP Streamable HTTP JSON-RPC 2.0 (`initialize`, `notifications/initialized`, `ping`, `tools/list`, `tools/call`, `resources/list`, `resources/read`).
- Initial extensible tool registry (designed for easy expansion):
  - `get_machine_status` — live DE1 state/substate, temps, pressure, flow, water level, active workflow, scale status
  - `control_machine` — wake, sleep, start/stop espresso, steam, hotWater, flush, skip step
  - `set_target_yield` — update active workflow target yield (g)
  - `list_profiles` / `select_profile` — browse and switch active profile
  - `list_recent_shots` / `get_shot_details` — inspect imported and recent shots
  - `get_weather` — current weather snapshot
  - `control_display` — enter/exit photo frame, next photo, switch Dial finish (`current`, `white_glass`, `dark_glass`, `frosted`, `auto`)
  - `get_wake_schedules` — inspect morning warm-up schedules
- Maintains an in-memory ring buffer of recent agent calls (`McpActivityEntry`) exposed to the `AI Agents` settings tab in the Dial UI.

### Phase 3: Weather & Google Photos Picker Services
- `lib/src/services/weather/weather_service.dart`: Open-Meteo client with 15-minute refresh, disk/prefs cache, geocoding city search, °F/°C formatting, and zero startup blocking.
- `lib/src/services/photos/google_photos_picker_service.dart`: Official Google Photos Picker API (`sessions`, polling `mediaItemsSet`, listing `mediaItems`, downloading `=w1280-h800` copies to local cache directory) + OAuth device/loopback helper + local cache manifest (`photos_cache.json`) + slideshow controller (interval, shuffle, pause, next/prev, built-in vector/canvas fallback scenes).

### Phase 4: Native Flutter "Dial" UI (`lib/src/tablet_ui/`)
- `dial_theme.dart`: Tokenized palettes & surface descriptors for `Current`, `White glass`, `Dark glass`, and `Frosted` + Auto Day/Night resolver.
- `dial_painter.dart`: Zero-allocation `CustomPainter` rotary dial (tick marks, specular glass ring, glowing/accent active arc, draggable thumb, live shot fill progress).
- `tablet_shell_view.dart`: Root host coordinating `AmbientPhotoFrameView` <-> `DialHomeView` <-> `LiveBrewView` <-> `ShotSummaryView`, listening to `De1Controller.shotController` / `De1State` so physical DE1 group head presses snap in 0 ms straight into active brewing!
- Secondary drawers/sheets: `RecipesSheet`, `ShotHistorySheet` (paginated over 566+ shots with "Repeat this shot"), `WeatherDetailView`, `SettingsSheet` (`Google Photos`, `Weather`, `Appearance`, `Devices`, `AI Agents`, `System`).
- Wired cleanly into `lib/src/app.dart` (with an option in Settings to switch back to legacy launcher/WebView if ever needed, and keeping all existing routes/tests passing!).
