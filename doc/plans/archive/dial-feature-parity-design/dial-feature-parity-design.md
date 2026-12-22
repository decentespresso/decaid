# Dial Feature Parity Design

Status: Phases 1 to 4 implemented on `feat/home-feature-parity-audit`, pending review, the DE1XL checks (including H5 and H6 for each maintenance action), the P80X frame-time check (H4) and the plugin memory check (H7).

Scope: the native tablet UI in `lib/src/tablet_ui/`, for a Teclast P80X (962x601 dp, PowerVR GE8322, Android 9, 1.86 GB RAM) paired with a DE1XL that has a group head controller (GHC).

Baseline: branch `feat/home-feature-parity-audit` at `c7123e15`. `upstream/main` was at `7955dcd9` on 2026-12-21, 8 commits ahead of the merge base. References to de1app are to commit `d45c6e41`.

Builds on `doc/plans/archive/tablet-native-dial-ui/tablet-native-dial-ui.md`. Its locked decisions stand.

---

## 1. Summary

The Dial gains five things, in this order:

1. A Home screen that tells the truth on a GHC machine, with quick settings for steam, hot water and flush, plus scale, tank and sleep controls.
2. Live curves and numbers while brewing.
3. Rating, notes, dose and grind on the summary screen, with search and comparison in history.
4. Maintenance and power settings without leaving the Dial.
5. One quiet line for beans and grind.

Home gains no new panels or cards. Everything added there replaces something, or sits inside an existing strip.

### 1.1 Problems in the current code that shape this design

Reading the code turned up defects that sit underneath the requested features. Phase 1 fixes the first five, because the new screens would otherwise display wrong information.

| # | Finding | Evidence | Consequence |
|---|---|---|---|
| F1 | Pressing the GHC skips the Dial's yield safeguard. `_brew()` saves the displayed 36 g default when the workflow has no yield, but a GHC shot never calls `_brew()`. | `tablet_shell_view.dart:531-540`; `de1_state_manager.dart:787-788` passes `targetYield ?? 0`; `shot_sequencer.dart` only stops by weight when `targetYield > 0` | The Dial shows "36 g, auto-stop", and the shot does not stop by weight. |
| F2 | Touching the Dial does not count as presence. Only route changes call `heartbeat()`, and the Dial changes screens without routes. | `presence_navigator_observer.dart`; no `heartbeat` call in `lib/src/tablet_ui/` | The machine can go to sleep while someone is using the tablet. |
| F3 | `WorkflowController.updateWorkflow()` does not send steam, hot water or flush settings to the machine. `WorkflowDeviceSync` sends the profile only. | `workflow_device_sync.dart:62-71`; `updateWorkflowSettings` has one caller, `workflow_handler.dart:184` | A simple quick editor would look saved while the machine kept its old settings until the next connection. |
| F4 | The Dial's Stop does not record who stopped the shot. | `_stop()` at `tablet_shell_view.dart:542`; compare `realtime_shot_feature.dart:226` | Stops made on the tablet are stored as `machineEnded`. |
| F5 | The whole shell rebuilds on every machine sample, every weight sample and a 100 ms timer. | `tablet_shell_view.dart:336, 353, 364` | There is no frame budget left for a chart. |
| F6 | The MCP `control_machine` tool can request a start on a GHC machine. | `decaid_mcp_controller_bindings.dart:114` | An agent gets "ok" although nothing started. |

### 1.2 Where this departs from the brief

- **Save shots through `PersistenceController`, not `StorageService`.** `StorageService.updateShot` skips the `shotUpdated` plugin event and the `shotsChanged` stream, so Visualizer would miss ratings and notes added on the tablet.
- **"60 FPS chart" means no dropped frames, not 60 chart updates per second.** Machine samples arrive at up to about 10 Hz. The chart repaints when a sample arrives; the 60 FPS target applies to frame time while it does.
- **Temperature and weight get their own strips.** Four lines on one plot need four scales, and the four candidate colours failed a colour-blindness check when overlaid (section 2.4).
- **"Backflush" and the firmware "Clean" cycle are separate actions.** The documented detergent backflush is a bundled profile, which starts at the group head like a shot. Firmware Clean is a machine state. Section 7 covers both.

---

## 2. Design principles and budget

### 2.1 Principles

1. **One hero per screen.** The dial is always the largest object. New information goes in the right bay or the footer strip.
2. **Never offer a button that cannot work.** On a GHC machine there is no Brew button and no Start button, only an instruction.
3. **The same gesture does the same thing on every machine.** Tapping a row edits it. A separate play button starts it, and exists only where starting is possible.
4. **Quiet until relevant.** Tare appears when a scale is connected. The tank gauge changes colour only near the refill point. Beans appear only when set.
5. **Say what the machine is doing, not what was requested.** Labels follow the machine's reported state.
6. **Touch targets are at least 48 dp**, and primary actions at least 52 dp. This is a wall-side device used with wet hands.

### 2.2 Spatial budget

All coordinates are in the fixed 962x601 `DialCanvas`.

```
x=0   19                               525 539  558                929 948 962
      +--------------------------------+   +---------------------------+
y=19  |                                |   | RIGHT BAY                 | y=15
      |        DIAL  506 x 506         |   | pane    409 x 571         |
      |                                |   | content 371 x 547         |
      |                                |   |                           |
y=525 +--------------------------------+   |                           |
y=527 | FOOTER STRIP  504 x 58         |   |                           |
y=585 +--------------------------------+   +---------------------------+ y=586
```

- Full panels (`DialPanelScaffold`) offer 894 x 468 dp of content.
- The settings rail holds seven tabs at 72 dp each, 504 dp in total, so it already scrolls. Nine tabs at 52 dp fit 468 dp exactly (section 7.1).

### 2.3 Performance budget

| Rule | Detail |
|---|---|
| Renderer | Impeller is disabled in `AndroidManifest.xml:118-120`, so this device draws with Skia. |
| Forbidden on live screens | `BackdropFilter`, `saveLayer`, `Opacity` around composite children, blurred shadows, `fl_chart`. Disabled `DialRoundButton` and `DialPillButton` use `Opacity`, so live screens omit unavailable buttons rather than disabling them. |
| Rebuild scope | During a live operation the shell rebuilds only on a mode or phase change. Numbers, arc and chart listen to their own notifiers. |
| Chart layers | The grid and axis are one `RepaintBoundary`; the lines are another. |
| Line drawing | `Canvas.drawRawPoints(PointMode.polygon, ...)` over preallocated `Float32List` buffers. No `Path` objects and no per-frame lists. |
| Text | Numbers use tabular figures and repaint at no more than 5 Hz. |
| Target | In profile mode on the P80X, 99th percentile build plus raster time is 16 ms or less over a 60 s simulated shot. |

### 2.4 Chart colours

New `DialTheme` tokens:

| Token | Current, Dark glass | White glass, Frosted | Meaning |
|---|---|---|---|
| `seriesPressure` | `#2FA866` | `#128654` | Pressure, bar |
| `seriesFlow` | `#4A90E2` | `#2A6FD6` | Water flow, ml/s |
| `seriesTemperature` | `#E0605A` | `#C8372D` | Group temperature, C |
| `seriesWeight` | `#B98A2E` | `#9A6A00` | Weight, g |

I checked these with a palette validator against the approximate composited pane colour of each finish (`#181819`, `#121823`, `#F2F6FB`, `#F0EFF9`):

- Pressure and flow share a plot and pass every check in all four finishes. The worst red-green colour-blind separation is 19.8, against a target of 8.
- All four colours have at least 3:1 contrast on every finish.
- Overlaying all four **fails** (worst separations 3.0 dark, 1.5 light). They are therefore never overlaid.

Rules: a colour always means the same measure. Values and labels use `foreground` and `muted`, with a small coloured mark beside them. The temperature red is close to `danger`, so an alert is never shown by colour alone.

### 2.5 Finishes

| Finish | Specific consideration |
|---|---|
| Current | Pane is nearly transparent. Strips rely on 1 dp `border` lines for separation. |
| White glass | Target lines use `muted` at 70% alpha; `track` is too faint on white. |
| Dark glass | Default at night under Auto Day/Night. Chart fills are avoided, as they muddy the glass. |
| Frosted | The accent is navy, close to `seriesFlow`. Never use `accent` as a chart colour. |

Auto Day/Night can switch finish mid-shot. Painters compare `theme.finish` in `shouldRepaint`; sample buffers live outside the widget and survive the change.

---

## 3. Start policy: GHC and non-GHC

DE1 firmware requires espresso, steam, hot water and flush to start at the group head when a GHC is active. A remote start only arms the machine. Remote stop always works (`doc/device-notes/de1.md`, "Group-head controller start restriction").

```dart
enum StartPolicy { tablet, groupHead, unknown }
StartPolicy startPolicyFor(De1Interface? machine);
```

- `unknown` covers no machine, or placeholder identity (`version == "0"` and `model == "Unknown"`). The placeholder reports no GHC, so treating it as `tablet` would briefly offer a false Brew button.
- This lives beside the machine model, not in the UI, so the MCP tool can use it too (F6). MCP starts on a `groupHead` machine return a clear error.

### 3.1 Behaviour

| Element | `groupHead` (DE1XL) | `tablet` | `unknown` |
|---|---|---|---|
| Dial centre, ready | Plaque: "Ready / Press the group head" | Brew button | Plaque: "Checking machine" |
| Dial centre, warming | Plaque: "Warming up / 71 of 93 C" | Same plaque | Same |
| Dial centre, asleep | **Wake** button | **Wake** button | None |
| Dial centre, refill | Plaque: "Add water" | Same | Same |
| Tap a Steam, Water or Flush row | Opens the editor | Opens the editor | Opens the editor |
| Play button on the row | Absent | Present, starts | Absent |
| Stop while running | Works | Works | Works |
| Skip step | Works, espresso only | Same | Same |

The plaque has the size and position of the Brew button (198 x 66 dp) but no gradient, border or ripple, so it does not look tappable. It uses `theme.soft`.

Moving start from the row to a play button changes non-GHC behaviour: today tapping a row starts immediately, although its chevron suggests navigation. Existing tests that tap `home-steam` to start need updating.

### 3.2 Check on the real machine

Decaid tests bit `0x04` of the GHC register. de1app treats values 0, 1, 2 and 4 as "not required" and every other value as "required". The two disagree at 3 and 4. Record the raw value from the DE1XL before Phase 1 ships. If it is 3, Decaid reports no GHC, and the check in `unified_de1.dart:706` needs correcting first.

---

## 4. Home (`DialHomeView`)

### 4.1 Layout, GHC machine with a scale

```
+----------------------------------------+ +-----------------------------------+
|              . 45 .                    | | o DE1XL Ready 93C  [tank][zz][=]  |
|        35             55               | |                                   |
|                                        | | ESPRESSO                          |
|            Target yield                | | Adaptive v2                    >  |
|     25                       65        | | 18 g -> 36 g . 93C                |
|       (-)      36 g      (+)           | | Onyx Monarch . grind 2.4          |
|           18 g in . 1 : 2              | | Auto-stop by weight               |
|    15                         75       | |-----------------------------------|
|          +------------------+          | | ~ Steam        50 s . 150C    ::  |
|          |      Ready       |          | |-----------------------------------|
|          | Press group head |          | | o Hot Water    50 ml . 75C    ::  |
|          +------------------+          | |-----------------------------------|
|                                        | | " Flush        10 s . 90C     ::  |
+----------------------------------------+ |-----------------------------------|
( 7:42 AM | * 72 |   18.2 g  [ Tare ] |#)| | Last shot                         |
                                           | Today 7:12 . 36.4 g . 8/10     >  |
+----------------------------------------+ +-----------------------------------+
```

`::` is the adjust icon. On a non-GHC machine it becomes a 52 dp play button.

Right-bay height:

| Block | Height |
|---|---|
| Status row, plus gap | 59 |
| Recipe card with the bean line, plus gap | 146 |
| Three rows at 70 | 210 |
| Last shot | 132 |
| **Total** | **547** |

### 4.2 Status row: machine, tank, sleep

Status text (about 211 dp), then three 48 dp buttons: tank, sleep or wake, settings.

| State | Text | Dot |
|---|---|---|
| Ready | `DE1XL Ready . 93C` | `active` |
| Warming | `Warming 71 -> 93C` | `accent` |
| Sleeping | `Sleeping` | `muted` |
| Refill | `Add water` | `danger` |
| Disconnected | Existing connect labels | `muted` |

- Warming shows `groupTemperature` against `targetGroupTemperature`. If the target is 0, use the profile's first step temperature. No time estimate in this design: the estimator belongs to the `time-to-ready` plugin, which Lean Mode does not load.
- `MachineReadiness` currently reports idle as ready whatever the temperature. Whether the DE1XL stays in `idle` while still heating must be observed on the machine before choosing a tolerance. The machine's own state stays authoritative.
- Sleep needs no confirmation, because Wake is one tap in the same place. It is hidden while an operation is running.

**Tank button.** A 20 x 26 dp outline filled to the current level. It is `muted` normally and `danger` with a "!" when within 5 mm of the refill point. Tapping opens the tank editor:

```
| <  Water tank                     |
|                                   |
|   +------+    About 1.2 litres    |
|   |      |    38 mm               |
|   |######|                        |
|   |######|    Refill warning at   |
|   |--5---|    (-)   5 mm   (+)    |
|   +------+                        |
```

- Read from `De1Interface.waterLevels`. Save with `De1Controller.updateRefillLevel(int)`, which stores the value per machine and reapplies it on connect. Range 0 to 30 mm, matching `WaterLevelsForm`.
- Litres are an estimate from de1app's `water_tank_level_to_milliliters` table, which adds a 5 mm correction to the raw level. Port the table with a test, check it once against a measured fill, and label it "About". The table may not suit every model's tank.

### 4.3 Footer strip: scale and Tare

With a scale connected, weather collapses to icon and temperature to make room.

| Item | Width |
|---|---|
| Clock | 100 |
| Weather, compact | 80 |
| Weight | 118 |
| Tare | 76 |
| Photo frame | 44 |
| Padding and dividers | 22 |
| **Total** | **440 of 504** |

With no scale, the strip looks as it does today.

- Weight comes from `ScaleController.weightSnapshot` through its own `ValueNotifier`, so Home itself does not rebuild.
- Tare calls `ScaleController.tare()`. The button shows a tick once a reading lands within 0.5 g of zero; after 2 s without one, show "Scale did not zero. Try again."
- Tapping the weight opens a small editor with **Use 18.2 g as dose**, enabled between 5 g and 30 g. It sets `context.targetDoseWeight` and leaves the yield unchanged.
- A shot tares itself: `ShotSequencer` does this while the machine prepares. Home Tare is for weighing beans or a cup.
- Tare is not offered during espresso. Taring mid-shot would corrupt stop-by-weight, and the REST route already guards against it with `blockTareDuringShot`.

### 4.4 Quick editors

The editor replaces the right bay's content. The dial stays visible, nothing is dimmed, and no overlay is composited.

```
| <  Steam                      On  |   49
|-----------------------------------|
| Temperature     (-)  150 C   (+)  |   68
| Time            (-)   50 s   (+)  |   68
| Flow            (-)  0.8     (+)  |   68
| Two-tap stop                 [ ]  |   68
|                                   |
| Press Steam on the group head     |
|                       [  Done  ]  |   52
```

| Editor | Field | Range | Step |
|---|---|---|---|
| Steam | On/off | Off writes temperature 0 | |
| | Temperature | 135 to 170 C | 1 |
| | Time | 5 to 255 s | 5 |
| | Flow | 0.4 to 2.5 ml/s | 0.1 |
| | Two-tap stop | `steamPurgeMode` 0 or 1 | |
| Hot water | Temperature | 50 to 95 C | 1 |
| | Volume | 0 to 250 ml | 5 |
| | Time limit | 5 to 60 s | 5 |
| | Flow | 1 to 10 ml/s | 0.5 |
| Flush | Temperature | 5 to 95 C | 5 |
| | Time | 3 to 60 s | 1 |
| | Flow | 1 to 8 ml/s | 0.5 |

- Ranges come from the upstream forms, with three deliberate changes: a minimum time above zero, finer flush time steps, and hot water flow to 10. `HotWaterData.defaults()` is 10 ml/s, which is outside the upstream form's own maximum of 8.
- `steamPurgeMode` is the register de1app calls `steam_two_tap_stop` (`0x803850`). Read it with `getSteamPurgeMode()` when the editor opens, write it with `updateMachineSettings(steamPurgeMode:)`, and hide the row if the read fails.
- Holding a stepper repeats at 8 per second.
- Done and Back both keep changes. The hint line follows the start policy. If an operation starts while the editor is open, pending changes are saved and the live screen takes over.

### 4.5 Saving accessory settings

One shared helper, used by the editors and later by the REST handler:

```dart
class WorkflowSettingsCommitter {
  Future<CommitResult> commit(Workflow Function(Workflow current) edit);
}
```

1. Read the current workflow and its revision, and apply `edit` to a copy.
2. If a machine is connected, await `De1Controller.updateWorkflowSettings(old, updated)`.
3. Call `setWorkflowIfRevision`. If the revision moved, repeat from step 1.
4. With no machine, save the workflow only. Startup defaults apply it on the next connection.
5. On failure, keep the previous value and show "The machine did not save that. Try again."

This mirrors `WorkflowHandler._applyUpdate`. Debounce by 400 ms. The setting classes are mutable, so always copy; `RinseData` has no `copyWith` and needs one.

**Merge upstream first.** `7955dcd9` changes this write path in `De1Controller`, `WorkflowController` and `WorkflowHandler`. Its commit message marks it as draft and says BLE verification is outstanding, so review it rather than assuming it is finished.

---

## 5. Live screen (`LiveBrewView`)

### 5.1 Espresso layout

```
+----------------------------------------+ +-----------------------------------+
|              . 40% . 60%               | | ESPRESSO                          |
|         20%              80%           | | Adaptive v2                       |
|                                        | | (*)Soaking --(*)Pouring --( )Fin. |
|              Pouring                   | |                                   |
|                                        | | 8.9     2.1     93.2    1.9       |
|             24.6 g                     | | bar     ml/s    C       g/s       |
|                                        | | 12 |      ____                    |
|             18.4 s                     | |    |   __/    \____ pressure      |
|                                        | |  6 |  /  - - - - - target         |
|          +------------------+          | |    | /  ____________ flow         |
|          |     [] Stop      |          | |  0 +-----------------------------  |
|          +------------------+          | | 36 g - - - - - - - - - -          |
|                                        | |            ______/  weight        |
+----------------------------------------+ | 93 C ~~~~~~~~~~~~~  temperature   |
(        Auto-stop at 36 g             )   |  0     10     20     30 s         |
+----------------------------------------+ | [ >| Skip step ]                  |
                                           +-----------------------------------+
```

| Block | Height |
|---|---|
| Caption and title | 54 |
| Phase stepper | 28 |
| Four numbers | 56 |
| Pressure and flow | 172 |
| Weight | 70 |
| Temperature | 56 |
| Skip | 52 |
| Six 8 dp gaps | 48 |
| **Total** | **536 of 547** |

The dial is unchanged. The vertical phase list becomes a horizontal stepper, which is what makes room for the chart.

### 5.2 Numbers

- Pressure, flow and group temperature come from the machine sample. Values are 24 sp, units 13 sp.
- Grams are already the hero on the dial, so the fourth tile shows weight flow (g/s). With no scale, that tile and the weight strip are removed, the first chart grows to fill the space, and the dial shows percent as it does today.

### 5.3 Chart rules

- **Pressure and flow** share one fixed 0 to 12 scale, labelled "bar and ml/s". This is a familiar espresso convention and avoids two competing axes.
- **Weight** runs from 0 to 115% of target, with the target as a dashed line.
- **Temperature** shows the target plus or minus 6 C, widening if the reading leaves that range, with a dashed target.
- **Targets** are dashed and thinner. The firmware reports a target of 0 for whichever of pressure or flow is not being controlled, so a target of 0 breaks the line instead of drawing along the floor.
- **Time zero** is the first `preinfusion` or `pouring` sample. Before that the dial shows "Getting ready", a new phase; today `brewPhaseFor` labels heating as "Soaking".
- **Time axis** starts at 30 s and extends to 45, 60, 90, 120, then in 60 s steps. It never scrolls.
- **Labels** sit at the right end of each line and move apart when they would collide.
- **Semantics:** one summary label for the chart, updated on phase changes only.

### 5.4 Other operations

| Mode | Dial | Numbers | Chart | Action |
|---|---|---|---|---|
| Steam | Time left | Steam temperature, pressure, flow | Pressure and flow, then steam temperature | **+10 s**, via `extendSteamDuration(10)` |
| Hot water | ml by scale, else time left | Flow, temperature, g/s | Flow, then weight | None |
| Flush | Time left | Flow, group temperature | Flow only | None |

- Steam reports `pausedSteam` and `puffing`. The stage label shows "Paused" and "Purging", so the screen does not look stuck after stopping.
- After +10 s, the returned duration becomes the live target. This does not alter the saved steam time.
- "Auto-stop at 36 g" is shown only when it is true: scale connected, gateway mode not `full`, and `ShotStateEvent.scaleLost` false. Otherwise show "No scale: stops with the recipe".

### 5.5 Live state

```dart
class LiveTelemetry {
  LiveTelemetry({int capacity = 1200});
  final ValueNotifier<LiveReadout> readout;   // text, at most 5 Hz
  final ValueNotifier<double> progress;       // dial arc
  final ChangeNotifier samples;               // chart repaint
  void begin(LiveMode mode, LiveTargets targets);
  void addMachine(MachineSnapshot snapshot);
  void addWeight(WeightSnapshot snapshot);
  void end();
}
```

- The shell owns one instance and disposes it. Views receive it through the constructor.
- 1200 samples hold two minutes at 10 Hz. When full, drop every second sample and halve the accepted rate. Long cleaning profiles (140 to 399 s) then stay within fixed memory.
- This buffer is for display. `De1StateManager` keeps recording the stored shot, and nothing here changes that.
- `_onSnapshot`, `_onWeight` and `_liveTimer` stop calling `setState` during live operation, except on a mode or phase change.

---

## 6. Summary and history

### 6.1 Summary layout, espresso

```
+------------------------------------------------------------------------------+
| <  Enjoy your coffee                                             [ Done ]    |
|------------------------------------------------------------------------------|
|  ADAPTIVE V2                            How was it?                          |
|  28.4 s     36.4 g     1 : 2.0          [1][2][3][4][5][6][7][8][9][10]      |
|  Time       In cup     Ratio                                                 |
|                                         Dose     (-)  18.0 g  (+)            |
|  +---------------------------------+    Grind    (-)  2.4     (+)            |
|  |   pressure / flow               |                                         |
|  +---------------------------------+    [Sour][Bitter][Balanced][Sweet]      |
|  |   weight                        |    [Fast][Slow][Channelled]             |
|  +---------------------------------+    [ Add a note...                 ]    |
|                                                                              |
|  [ Compare ]  [ History ]               Saved                                |
+------------------------------------------------------------------------------+
```

Left column 378 dp, right column 490 dp, gap 26 dp. The right column is wide enough for ten rating targets of at least 48 dp. Steam, hot water, flush and maintenance keep the current simple summary. Aborted shots have no stored record, so the review column is hidden.

- **Rating:** ten 49 x 48 dp segments matching the stored 0 to 10 scale. One tap sets it; tapping the same value clears it. Imported fractional ratings are shown as stored.
- **Dose:** `annotations.actualDoseWeight`, prefilled from the target.
- **Grind:** `workflow.context.grinderSetting` on that shot. The step comes from the grinder's `settingSmallStep`, or preset values where defined. After a change, offer **Use for next shot**, which updates the current workflow.
- **Chips** append plain words to `espressoNotes`. Tapping again removes the word only if it is still intact. This needs no new schema, and search finds the words.
- **Saving** is automatic, 600 ms after the last change and on leaving. The footer reads "Saving", "Saved" or "Not saved. Retry".

### 6.2 Linking the summary to the right shot

Today the shell waits 3 s and loads the latest shot. That can miss, and can pick the wrong record. Instead:

1. During the operation, take `shotId` from `De1Controller.shotState`.
2. Hold edits in a draft keyed by that ID.
3. On `PersistenceController.shotsChanged`, load `getShot(shotId)`. When it exists, apply the draft.
4. If it has not appeared 10 s after the shot finishes, show "This shot was not saved" and stop accepting edits.

### 6.3 Editing a stored shot safely

```dart
class ShotEditor {
  Future<ShotRecord> apply(String shotId, ShotEdit edit);
}
```

- **Always load the full record first.** History lists return records with `measurements` replaced by `[]`, and `ShotMapper.toCompanion` writes every column. Saving a list record would erase the shot's curve.
- Save with `PersistenceController.updateShot(record, patch: ...)`, passing only the changed fields as `patch`, in the REST shape.
- `ShotAnnotations.copyWith` cannot clear a value. Add explicit clear flags. A cleared note is stored as `''`, as the REST handler does.
- Set `updatedAt` only when `sameContent` reports a change.
- Serialise edits per shot, and re-read inside the queue so that plugin updates to `extras` are kept.
- Delete with `PersistenceController.deleteShot`, after a confirmation naming the shot.

### 6.4 History

```
| [ Search shots...            ]  |  Adaptive v2                  [Edit] [Del]  |
| (All)(Rated 8+)(This recipe)    |  Today 7:12 . 93C                           |
| (This coffee)                   |  +---------------------------------------+  |
| Adaptive v2                8    |  | pressure / flow                       |  |
|  Today 7:12 . 36.4 g            |  | weight                                |  |
| Adaptive v2                6    |  +---------------------------------------+  |
|  Yesterday 7:20 . 35.8 g        |  28.4 s    18.0 g    36.4 g    8/10        |
| ...                             |  Notes...                                   |
|                                 |  [ Compare ]        [ Repeat this shot ]    |
```

- Search and filters run in the database through the existing `search`, `minEnjoyment`, `profileTitle`, `coffeeName` and `beanBatchId` parameters. Debounce by 300 ms, and discard results from an older query.
- After the upstream merge, use `ShotSummaryStorage` (`a2fe370b`) for the list; it avoids reading curves.
- Edit reuses the summary's review column.

### 6.5 Comparison

Compare defaults to the previous shot with the same recipe. "Change" returns to the list to choose another.

- The selected shot is solid. The reference is the same colour, dashed, at 55% alpha. Target lines are hidden, because dashes now mean "reference".
- Both are aligned at first flow, not at the start of heating.
- A table under the chart shows time, dose, yield, ratio, grind and rating, with differences such as "+2.1 s".
- Dragging across the chart shows both sets of values at that moment.
- Only two full shots are held in memory. Imported shots with missing series show "No data" for that strip.

`ShotCurvesChart` serves the live screen, summary, history and comparison, and replaces `_ShotCurvePainter`. That painter draws weight as 0 when no scale was present; the new one leaves a gap.

---

## 7. Settings: machine, power and system

### 7.1 Tabs

Nine tabs, using a new 48 dp rail row with a 4 dp gap:

Machine, Power and schedule, Devices, Appearance, Screensaver, Google Photos, Weather, AI Agents, System.

Settings opens on Machine instead of Google Photos. Existing tab keys stay the same.

### 7.2 Machine tab

```
| Machine                                                           |
| DE1XL . firmware 1358 . group head controller                     |
|-------------------------------------------------------------------|
| Backflush with detergent     Blind basket . about 2 min   [Start] |
| Clean cycle                  Group and steam path         [Start] |
| Steam wand rinse                                          [Start] |
| Descale                      Citric acid . read first     [Start] |
| Empty for transport          Removes water                [Start] |
|-------------------------------------------------------------------|
| Refill warning                               (-)   5 mm   (+)     |
```

Durations shown for firmware cycles must be measured. The repository does not state them.

| Action | How it runs | On a GHC machine |
|---|---|---|
| Backflush | Bundled profile "Cleaning/Forward Flush x5" (9 steps, up to 140 s) | User presses espresso on the group head |
| Clean cycle | `MachineState.cleaning` | Sent from the tablet |
| Steam wand rinse | `MachineState.steamRinse` | Sent from the tablet |
| Descale | `MachineState.descaling` | Sent from the tablet |
| Empty for transport | `MachineState.airPurge` | Sent from the tablet |

de1app sends the last four without its group-head prompt, on GHC machines too. That is good evidence but not proof for this machine and firmware; confirm it (section 10).

### 7.3 Maintenance flow

```
Prepare (checklist) -> Requested -> Running -> Finishing -> Done
                           |            |
                           |            +-> Stopped / Error
                           +-> Not started
```

1. **Prepare.** A full-panel checklist. Descale and Transport need every step ticked and a 1.5 s press-and-hold. The others need a single tap.
2. **Requested.** Show "Starting". Success means the machine reports the expected state; a completed BLE write is not enough. After 5 s without it, show "The machine has not started. If a light is showing on the group head, press it." Offer Cancel, which requests `idle`.
3. **Running.** The dial shows elapsed time, the stage from the reported substate, and Stop. Show a percentage only for the profile-based backflush, whose length is known.
4. **Done.** Show what to do next, then return to Settings.

Preparation text comes from sources already in use:

- **Backflush** (from the bundled profile's notes): blind basket, 3 g (half a teaspoon) of espresso detergent, then run, then flush until clear.
- **Descale** (from de1app): remove the drip tray and cover; mix 1.5 litres of hot water with 300 g of citric acid powder and let it cool to room temperature; fit a blind basket and lower the steam wand; push the tank back and replace the tray without its cover. Check this against Decent's current guidance before release.
- **Transport** (from de1app): start, then pull the tank forward. When no more water comes out, the machine can be switched off.

Safety rules:

- Start is available only from `idle` or `schedIdle`, with no firmware update in progress. Transport and a cold machine need the observations in section 10 first.
- The photo frame and idle timer stay off throughout. `PresenceController` already treats cleaning and descaling as active, but not `airPurge` or `steamRinse`; add both.
- Closing the app does not stop the machine. On reopening, the running screen attaches to the reported state.
- Losing the connection shows "Connection lost. The machine may still be running. Check it before touching the group."

Two details that would otherwise break the next coffee:

- **Restore the recipe on the machine.** On older firmware (below 1356), a cold maintenance start uploads a 1-second, 1 C profile to a GHC machine. `WorkflowDeviceSync` does not know, so nothing restores the user's recipe. After any maintenance action, call `runDeviceWrite((d) => d.setProfile(current))` and send the refill level again, as de1app does after transport.
- **Restore the workflow after a backflush.** Loading the cleaning profile replaces the current workflow, which is saved immediately. Store the previous workflow under a `pendingWorkflowRestore` setting first, set the target yield to 0 during cleaning, and restore on completion, cancel or next launch. The F1 fix must skip cleaning profiles, or it would put 36 g back.

Cleaning profiles are already excluded from shot history and from the "scale required" rule.

### 7.4 Power and schedule tab

```
| Power and schedule                                                |
| Sleep when idle                  (-)  30 min  (+)          [on ]  |
| Wake times                                                        |
|   6:30 AM   M T W T F . .   stay on 60 min                 [on ]  |
|   8:00 AM   . . . . . S S                                  [on ]  |
|   [ + Add wake time ]                                             |
|-------------------------------------------------------------------|
| Tablet battery      62% . not charging                            |
|   (Always charge)(Lifespan)(Balanced)(Always ready)               |
| Overnight charging  10:30 PM to 6:30 AM                    [on ]  |
|-------------------------------------------------------------------|
| Scale when machine sleeps   (Leave on)(Display off)(Disconnect)   |
```

| Control | Binds to |
|---|---|
| Sleep when idle | `userPresenceEnabled`, `sleepTimeoutMinutes` (0 to 240) |
| Wake times | `wakeSchedules`, through `WakeSchedule.serializeList` |
| Awake until | `PresenceController.keepAwakeUntil` |
| Battery status | `BatteryController.chargingState` |
| Battery mode | `chargingMode`: `disabled`, `longevity` (45 to 55%), `balanced` (40 to 80%), `highAvailability` (80 to 95%) |
| Overnight | `nightModeEnabled`, `nightModeSleepTime`, `nightModeMorningTime` |
| Scale | `scalePowerMode` |

- Battery modes work by switching the DE1's USB port, so they need the machine connected and the tablet powered from it. State this in the subtitle. The controller checks once a minute, so a change can take that long.
- Keep the upstream safeguards visible: charging always resumes at 15%, and warn when the no-charge window exceeds 10 hours.
- For a wall-mounted tablet, recommend Lifespan or Balanced in the text. Do not change the user's setting automatically.
- **Upstream behaviour to settle:** `_checkSchedules` does not check `userPresenceEnabled`, so on a DE1, wake times still fire with the master switch off, while the upstream page hides them. The Dial keeps wake times visible and independently switchable, which matches what the code does.
- Wake times are edited in the panel with steppers and day buttons, not the Material clock dialog, which would ignore the Dial theme.

### 7.5 Lean Mode and background plugins

Today Lean Mode skips the skin server, the API docs server, remote skin refresh and **all** plugins. The main API on port 8080 still runs, so plugins that call it can work.

```
| Lean Mode                                                  [on ]  |
|   Saves memory by skipping web skins and API docs.                |
|   Still run in the background:                                    |
|     Visualizer upload          Needs sign-in  [Set up]     [ ]    |
|     Decent shot upload         Ready                       [on ]  |
|     Auto flow calibration      Not installed                      |
```

- New setting `leanModePluginIds`, a set of strings, empty by default. The panel offers only the three plugins above.
- New method `PluginLoaderService.initializeSelected(Set<String> ids)`. It awaits `initializeOwnership()`, runs `applyPendingSettings`, loads only the listed installed plugins, and marks the service initialised. That flag matters, because `machineControlGranted` returns false without it.
- It must not call `_ensureBundledPluginsAutoLoadEnabled` or change `plugin.autoload.*`, so turning Lean Mode off restores the previous plugin set.
- `AppStartupCoordinator._startOptionalWork` calls it in lean mode when the set is not empty. A failure degrades that plugin only.
- Toggling takes effect at once through `loadPlugin` and `unloadPlugin`. Switching Lean Mode itself still needs a restart.
- "Set up" opens the existing `PluginsSettingsView` route, which already handles credentials safely.
- `shot-upload` and `auto-flow-cal` are external bundles, absent from this checkout. Show "Not installed" rather than hiding them.
- Each plugin runs its own QuickJS runtime. Measure memory with zero, one and three plugins on the P80X before recommending any default.

---

## 8. Beans and grinder

Home shows one 15 sp line in the recipe card, such as `Onyx Monarch . grind 2.4`, and nothing at all when neither is set. Tapping the card opens Recipes, as it does now.

```
| Recipes                                                           |
| [ Filter... ]        |  Adaptive v2                               |
| (All)(Custom)(Built) |  Dose            (-) 18 g  (+)             |
| ...                  |  Yield  1 : 2.0  (-) 36 g  (+)             |
|                      |  Temperature     (-) 93 C  (+)             |
|                      |  Coffee    Onyx Monarch, 12 days old    >  |
|                      |  Grind     Niche Zero  (-) 2.4 (+)      >  |
|                      |                 [Cancel] [ Use recipe ]    |
```

Five rows at 60 dp fit without scrolling, because the ratio moves into the yield row.

- **Coffee** opens a picker in the detail area: recent batches first, then all beans. Selecting a batch sets `beanBatchId`, `coffeeName` and `coffeeRoaster`. "None" uses `clearBeanBatch()`.
- **Grind** steps by the grinder's `settingSmallStep`, or through `settingValues` for preset grinders. The chevron picks the grinder and sets `grinderId` and `grinderModel`. "None" uses `clearGrinder()`.
- **Quick add** asks for roaster, name and optional roast date, and creates a `Bean` and a `BeanBatch`. Everything else stays in the full web or plugin tools.
- Data comes from `BeanStorageService` and `GrinderStorageService` streams, already available in `MyApp` as `beanStorage` and `grinderStorage`.
- Bean age counts from `roastDate`. Show no age for a frozen batch, since the count would be misleading.
- Coffee and grind choices are held in the panel until **Use recipe**; **Cancel** drops them. Choosing a bean without naming a batch uses its newest batch.
- `clearGrinder()` keeps the grind setting, so Home still shows `grind 2.4` after the grinder is set to None.
- **Left out:** stock tracking. `decrementBatchWeight` exists but nothing calls it, so "grams left" would never change. Adding it means deciding who owns the deduction, including for plugins and imports.

---

## 9. Architecture and wiring

### 9.1 New files

| File | Purpose | Phase |
|---|---|---|
| `lib/src/models/device/start_policy.dart` | GHC start policy | 1 |
| `lib/src/controllers/workflow_settings_committer.dart` | Saves accessory settings to machine and workflow | 1 |
| `lib/src/tablet_ui/home/quick_editors.dart` | Steam, water, flush, tank and dose editors | 1 |
| `lib/src/tablet_ui/home/scale_strip.dart` | Weight and Tare | 1 |
| `lib/src/tablet_ui/live/live_telemetry.dart` | Sample buffers and notifiers | 2 |
| `lib/src/tablet_ui/charts/shot_curves_chart.dart` | Shared chart | 2 |
| `lib/src/controllers/shot_editor.dart` | Safe shot edits | 2 |
| `lib/src/tablet_ui/panels/shot_review.dart` | Rating, notes, dose, grind | 2 |
| `lib/src/controllers/maintenance_controller.dart` | Maintenance states and restore steps | 3 |
| `lib/src/tablet_ui/panels/machine_tab.dart`, `power_tab.dart` | Settings tabs | 3 |
| `lib/src/tablet_ui/panels/shot_compare.dart` | Comparison | 4 |
| `lib/src/tablet_ui/panels/bean_grinder_picker.dart` | Pickers | 4 |

`dial_home_view.dart` and `settings_panel.dart` (1333 lines) should not grow further. New tabs go in their own files.

### 9.2 New `TabletShellView` inputs

`app.dart` already holds all of these. All are optional, so existing tests keep compiling:

`persistenceController`, `presenceController`, `batteryController`, `beanStorage`, `grinderStorage`, `pluginLoaderService`.

`shotStorage` stays for reads.

### 9.3 Fixes to existing code

| Fix | Where |
|---|---|
| F1: save the displayed yield when the workflow has none, on mount and on workflow change, except for cleaning profiles | `TabletShellView` |
| F2: call `presenceController.heartbeat()` in the existing `Listener.onPointerDown` | `TabletShellView` |
| F4: call `recordStopIntent(ShotDecisionReason.appStop)` before requesting idle, for espresso only | `TabletShellView._stop` |
| F6: refuse MCP starts on a GHC machine | `decaid_mcp_controller_bindings.dart` |

For F1, guard against a loop: the write triggers the listener again, and must then be a no-op.

### 9.4 Keyboard

`DialCanvas` scales everything to fit, and `Scaffold` shrinks its body when the keyboard opens. From the code, the whole interface should shrink while typing. Set `resizeToAvoidBottomInset: false` on the shell and place text fields in the top 250 dp; the note field opens as a full-width editor at the top. Confirm on the tablet with the existing recipe search.

### 9.5 Persistence and API

- No Drift schema change. New preferences: `leanModePluginIds` and `pendingWorkflowRestore`.
- No REST or WebSocket change. If `leanModePluginIds` is later exposed through settings, update `assets/api/rest_v1.yml` in the same commit.
- Update `doc/Plugins.md` for Lean Mode plugin loading, and `doc/device-notes/de1.md` with the hardware findings.

---

## 10. Hardware checks

These cannot be settled from the code. Each needs Brett's explicit authorisation on the DE1XL, as `AGENTS.md` requires.

| # | Question | Blocks |
|---|---|---|
| H1 | Raw GHC register value and firmware build | Phase 1 |
| H2 | Confirm on the DE1XL that heating is reported as `idle` + `preparingForShot`, as `doc/plans/1019-de1app-time-to-ready-reference.md` records. Phase 1 relies on it. | Warm-up text |
| H3 | Tank estimate against a measured fill | Litres label |
| H4 | Frame times during a real shot on the P80X | Phase 2 |
| H5 | Do clean, steam rinse, descale and transport start from the tablet, both warm and cold? | Phase 3, per action |
| H6 | After a cold maintenance run, is the recipe restored and the next shot normal? | Phase 3 |
| H7 | Memory with zero, one and three plugins | Plugin guidance |

An action that fails H5 is left out, not shipped with a warning. H5 for descale should be done as part of a real descale, not as a test run.

---

## 11. Roadmap

Ordered by value for effort. Effort: S is contained to one or two files, M crosses several, L adds a subsystem. Each phase ships as its own PR or small stack.

### Phase 1: Daily brew and GHC

| Work | Effort |
|---|---|
| Merge upstream and review `7955dcd9` | M |
| Start policy, dial plaque, row behaviour, MCP guard | M |
| F1, F2 and F4 | S |
| Settings committer and three quick editors | M |
| Scale strip and Tare | S |
| Tank gauge and editor; sleep and wake; warm-up text | M |

Done when:

- With `MOCK_DE1_GHC=true`, no Home control requests espresso, steam, hot water or flush; with it false, each play button requests exactly one.
- A GHC-started shot with no stored yield reaches `ShotSequencer` with a target of 36.
- A stepper change produces one coalesced machine write, survives a restart, and rolls back on failure.
- Tapping the Dial resets the sleep timer.
- A tablet stop is stored as `appStop`.
- On the DE1XL: Home shows the group-head instruction, a changed flush time takes effect on the next flush, and Stop works.

### Phase 2: Live graph and post-shot

| Work | Effort |
|---|---|
| `LiveTelemetry` and rebuild scoping (F5) | M |
| Shared chart, live layout, all four modes | L |
| Shot ID linking and `ShotEditor` | M |
| Summary review column | M |
| History edit and delete | S |

Done when:

- The shell builds no more than once per phase change during a simulated shot, checked with a build counter.
- The P80X meets the 16 ms target in section 2.3.
- Golden tests cover the chart in all four finishes, with and without a scale, and with target gaps.
- **Editing a shot opened from the paginated list leaves its measurements unchanged**, tested against a real SQLite database.
- An edit made before the shot is stored is applied to the correct shot.
- A rating made on the tablet emits `shotUpdated`.

### Phase 3: Maintenance, power and schedules

| Work | Effort |
|---|---|
| Power and schedule tab | M |
| Lean Mode plugin selection | M |
| Maintenance controller, checklists, running screen | L |
| Backflush with workflow restore | M |

The first two items have no hardware dependency and can ship ahead of maintenance.

Done when:

- Every maintenance state has a test, including not started, disconnected and app restart.
- After each action, the user's profile is uploaded again, and an interrupted backflush restores the workflow on next launch.
- With one plugin selected, startup loads only that plugin and no web skin or docs server, and `plugin.autoload.*` is untouched.
- Each action passes H5 and H6 before it appears in the release build.

### Phase 4: Beans, grinders and comparison

| Work | Effort |
|---|---|
| History search and filters | S |
| Comparison | M |
| Bean and grinder rows, pickers, Home line | M |
| Quick add | S |
| "Use as dose" from the scale | S |

Done when:

- Search is correct when typing quickly, when paging, and after a delete.
- Two shots with different heating times line up at first flow.
- Selecting a batch and grinder is recorded on the next stored shot.
- Home is pixel-identical to Phase 1 when no bean or grinder is set.

### Every phase

- `flutter analyze` and the full `flutter test`, with any missing bundled assets named as such.
- No `BackdropFilter`: extend the existing test to new screens.
- The existing 120-character overflow test covers every new screen at 962x601.
- Targets are at least 48 dp, checked in widget tests.
- Smoke test with `scripts/sb-dev.sh`. Simulated devices do not count as hardware evidence.

---

## 12. Risks

| Risk | Response |
|---|---|
| Saving a list record erases a shot's curve | `ShotEditor` is the only edit path; database test in Phase 2 |
| GHC misdetected on the DE1XL | H1 before Phase 1 ships |
| Upstream workflow sync is still changing | Keep all writes behind `WorkflowSettingsCommitter`, so there is one place to adapt |
| Home becomes crowded | Fixed budgets in sections 4.1 and 4.3; a new item must replace an old one |
| Plugins use up the memory Lean Mode saves | Opt-in, three plugins offered, measured in H7 |
| Descale or transport used by mistake | Checklist, press-and-hold, and confirmation from machine state |

## 13. Not included

Profile editing, calibration, firmware updates, stock tracking, extraction yield (TDS) entry, Bengle-specific controls, and multi-shot trend charts. The existing web and settings pages still cover the ones that upstream offers.

## 14. Decisions

1. **Row tap on non-GHC machines.** Approved: tapping a row edits it on every machine, and a separate play button starts it where the tablet can.
2. **Maintenance actions.** Approved: all of them ship in Phase 3 (Backflush, Clean, Descale, Air Purge / Transport, Steam Rinse). H5 still has to pass for each one.
3. **Upstream merge.** Deferred. Phase 1 is built on `c7123e15`, and all accessory writes go through `WorkflowSettingsCommitter` so `7955dcd9` can be reconciled in one place.
