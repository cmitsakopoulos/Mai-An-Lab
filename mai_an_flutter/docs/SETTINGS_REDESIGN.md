# Settings redesign: handoff plan

Every Settings page is being rebuilt on one shared kit,
[`lib/settings/settings_kit.dart`](../lib/settings/settings_kit.dart), so the
pages share one look. This file is the plan and the record of progress.
Update the status table as you finish steps.

## Why

Before the redesign, Settings had three overlapping widget systems:
- the Flet-port leftovers (`SettingsCard`, `CardTitle`, `SwitchRow`,
  `SettingsDropdown`);
- a partly adopted grouped-inset style (`SettingsSection`, `InsetSwitchRow`,
  `SettingsPickerRow`);
- one-off widgets on individual pages.

On top of that:
- Four different switch setups used Material 3 defaults, which drew a dark
  thumb.
- The navigation segmented control was reused inside cards.
- Some pages saved as you changed them and others needed a Save button.

## Agreed rules

1. **One kit.** Pages build only from the widgets in `settings_kit.dart`, plus
   `GroupBody` for the scrolling page. Don't style rows inside a page; if a
   page needs something new, add it to the kit.
2. **Custom panels are allowed.** Content that isn't a row (EQ curve, sync
   status, glass preview, swatches) goes in a `SettingsCustomTile` inside a
   section, so it gets the same padding. Don't force it into a row.
3. **Saving.** Toggles, pickers, segmented controls and sliders apply
   immediately. An explicit Save is kept only where text is typed as a whole:
   credentials (Account, the Assistant API key) and the raw TOML editor. Put
   Save as a `SettingsTile.action` row inside the form's own section, with
   `onTap: null` until something changed. (The floating save button is
   gone.)
4. **Destructive actions** use `SettingsTile.action(destructive: true)` and
   confirm first (`confirmDelete`).
5. **Migrate one page at a time.** After each step:
   - run `flutter analyze` and `flutter test`;
   - build (see Shipping);
   - the user checks it on the phone;
   - commit on `flutter-port`.

## Kit reference (`lib/settings/settings_kit.dart`)

| Widget | Use |
|---|---|
| `SettingsSection(header:, footer:, headerTrailing:, children:)` | Uppercase accent header, one card of rows with hairline dividers added automatically (indented past the icon when the row has a `leading`), optional footnote. |
| `SettingsTile(title:, subtitle:, leading:, trailing:, onTap:)` | The base row. With no `onTap` it is informational. |
| `SettingsTile.toggle(value:, onChanged:)` | `AppSwitch`; tapping the whole row toggles it. |
| `SettingsTile.nav(value:, onTap:)` | Chevron, optional grey value text. Opens a sub-page, sheet or dialog. |
| `SettingsTile.action(destructive:, onTap:)` | Accent-coloured (or red) title, no trailing control. |
| `SettingsIcon(icon, color:)` | Tinted rounded-square leading badge. |
| `SettingsPickerTile<T>(value:, options:, onChanged:)` | Shows the current choice; opens `showSettingsPicker` (a frosted sheet with a check on the current choice). Replaces `SettingsDropdown`. |
| `SettingsSegmentedTile<T>(inline:)` / `SettingsSegmented<T>` | Neutral grey segmented control, 2–3 short options only. With `inline: true` it sits beside the title; with `false` it goes full width underneath. Use a picker for anything longer. |
| `SettingsSliderTile(value:, valueLabel:, marks:)` | Title and value on one line, slider below, optional end labels. |
| `SettingsCustomTile(title:, subtitle:, child:)` | Any panel, with the rows' padding. |
| `SettingsOption<T>(value, label, subtitle:, icon:)` | One option for pickers and segmented controls. |
| `SettingsStyle` | Type and spacing constants (title, subtitle, value, footer). |
| `ModernTextField(label:, controller:, hint:, info:, obscureToggle:, fieldKey:)` | Typed values (credentials, prompts), inside a `SettingsCustomTile`. |
| `info:` (on `SettingsSection`, every tile, `SettingsCustomTile` with a title, `ModernTextField`) | Explanation behind an ⓘ (`SettingsInfoButton`) that opens `showSettingsInfo`, a frosted sheet; blank lines split paragraphs. A section's ⓘ needs a `header`. The ⓘ never taps the row. |
| `SettingsAnchor(id:, child:)` | Makes a row or section findable by row-level search. The id must be in `kSettingRows` (`settings_search.dart`). |
| `SettingsTarget(id:)` | Set by the screen; the matching anchor scrolls into view and pulses once. |

`SettingsTile.toggle(switchKey:)` keys the `AppSwitch` itself (for finders).

Page shell: `GroupBody(children: [sections…])` (spacing 26 by default).
`AppSwitch` (`lib/ui/app_switch.dart`) is the only switch in the app.
`Tokens.theme()` also styles any plain Material `Switch` as a fallback.

## Status

| # | Step | Status | Commit |
|---|---|---|---|
| 1 | `AppSwitch` everywhere, switch theme, `GlassCard` always provides a `Material` (ripples show) | done | a0c5f57 |
| 2 | Kit, plus Appearance rebuilt | done | 431c484 |
| 3 | Haptics, Permissions, Advanced, About | done | 004071b |
| 4 | Storage & Paths, Database | done | 03f180a |
| 5 | Audio & DSP | done | 7054d02 |
| 6 | Account, AI Assistant | done | 635f9e6 |
| 7 | Companion & Sync | done | 22f6752 |
| 8 | Cleanup and row-level search | done | 536b3d4 |

## Remaining steps in detail

### 4. Storage & Paths, Database (`groups.dart`)
Storage (`_StorageGroupState`):
- **Download/library folders:** currently two `SettingsCard`s, each with a
  `TextField` and a browse button, saved through `GroupBody.onSave`. Make
  them `SettingsTile.nav` rows (title, path as the subtitle) that open the
  existing folder browser (`_browse`). Apply the change as soon as a folder
  is picked (`_picked`) and drop the Save button.
- **Default quality:** becomes a `SettingsPickerTile` over
  `kDefaultQualityOptions`, applied immediately.

Database (`_DatabaseGroupState`):
- **Maintenance buttons:** `TextButton.icon`s → `SettingsTile.action`; keep
  `_confirmThen`, and mark the wipe actions `destructive: true`.
- **Compute pipeline buttons:** become rows too.
- **Progress:** the progress bar and status (`LinearProgressIndicator` with
  `analysis.status`) go in a `SettingsCustomTile` in the same section, shown
  while a job runs.
- **Kit gap:** the page's intro `Dim` texts become section footers. If a
  maintenance row needs a disabled state while a job runs, add `enabled:` to
  `SettingsTile.action`.

Then delete `SettingsDropdown` and `_fieldDecoration` if nothing else uses
them.

**As built:** folder rows open the Android browser; on other platforms they
open a type-the-path dialog (no navigator there). Picking applies at once; a
new library folder triggers a scan (the old Save did). Quality options are
short labels with the detail as subtitle ('CD Quality' / '16-bit FLAC').
No `enabled:` was needed: `SettingsTile.action(onTap: null)` already dims.
`SettingsDropdown` and `_fieldDecoration` are deleted.

### 5. Audio & DSP (`audio_dsp.dart`)
- It uses `LegacySettingsSection` and `InsetSwitchRow`. Move it to
  `SettingsSection` with `SettingsTile.toggle`.
- The EQ curve and band sliders are a `SettingsCustomTile`; keep their
  drawing as is.
- Presets become a `SettingsPickerTile`, or nav rows to their own sheet.
- `settings_test.dart` "Audio & DSP" taps the texts
  'Enable 5-Band Equalizer' and 'Custom Presets'. Keep those strings or
  update the test.

**As built:** Acoustic Index is a custom tile (count, %, bar) plus action
rows (Analyse N / Rebuild All / Cancel) and the auto-analyse toggle; the
badge is the header trailing. The Dynamism warning is the section footer;
Active Track Boost is a row shown while boosting. Presets: a System/Custom
`SettingsSegmented` over a `SettingsPickerTile` (the chip strip is gone).
The curve and band sliders are one custom tile. Saving a custom preset is a
name field plus a 'Save Preset' action row; saved presets are their own
section (tap applies, trash deletes after `confirmDelete`).

**Since then (5.3):** the equalizer and Punch share one graph
(`sound_graph.dart`; the maths is in `player/sound_curves.dart`), and
Dynamism is gone with its warning and boost row. Rules of the graph: the line
is the EQ; a fill only ever means Punch, lifting now (accent) or holding down
now (second colour); the outline is Punch's reach on a typical hit. "Move the
EQ / Move Punch" picks what a finger moves; a tapped handle takes a typed
value. One preset list each, your own below the app's. Punch's other numbers
are in the closed "Punch fine tuning". The Companion's Sound page draws the
same graph (`mai_an_mac/src/ui/sound_graph.dart`): change both together.

### 6. Account (`auth_settings.dart`), AI Assistant (`assistant_settings.dart`)
- Credentials stay explicit-save (rule 3): `ModernTextField`s in a
  `SettingsCustomTile`, then a 'Save' `SettingsTile.action` row in the same
  section.
- Remove `GroupBody.onSave` from both pages.
- The Account token switch row becomes `SettingsTile.toggle`.
- Assistant uses `SettingsPickerRow` (provider, model) → `SettingsPickerTile`.
  Its own toggles → `SettingsTile.toggle`.
- Tests: `assistant_ui_test.dart` and `settings_test.dart` ("Authentication
  saves Qobuz and Deezer credentials independently") look up labels and the
  save button by their text. Update them with the UI.

**As built:** `ModernTextField` moved into the kit (with a `help:` line).
Account: Qobuz and Deezer are separate forms with 'Save Qobuz' / 'Save
Deezer' rows (dimmed until something is typed); the API-key section is
saved with Save Qobuz; the token switch applies at once; token and ARL
fields are obscured behind an eye. Assistant: the switch, provider, model
and research mode apply at once; the API key, local server and directive
each have a Save row ('Save API Key', 'Save Server', 'Save Directive');
Load Available Models and Test Connection are rows.

### 7. Companion & Sync (`sync_hub.dart`)
- It has its own `card([...])` helper over `SettingsCard`, and a custom
  `head(...)` row.
- The connection status (coloured dot, peer name) is a `SettingsCustomTile`
  or a `SettingsTile` with a custom `trailing`.
- The `sync-switch` and `ask-switch` `AppSwitch` keys must survive: tests and
  the interop test use them. Pass `key:` to `SettingsTile.toggle`; the key
  lands on the row, so check the finders still hit the switch, or put the
  key on the `AppSwitch` through a custom `trailing`.
- App Updates and the Report dialog: action and nav rows.

**As built:** `SettingsTile.toggle(switchKey:)` keys the switch itself, so
`sync-switch` / `ask-switch` stay on the `AppSwitch`. Sections: Connection
(switch, status dot, Find Mac / Test Connection, Unpair (now confirms),
Manual IP expander + Connect row, diagnosis), App Updates (`AppUpdatePanel`
as a custom tile), Transfers from Mac, DSP Acoustic Offload (row key
`offload`), Library State Backup, Support (Report a Problem, moved last).

### 8. Cleanup
- Delete what nothing uses any more: `SettingsCard`, `LegacySettingsSection`,
  `InsetSwitchRow`, `SettingsPickerRow`, `SettingsDropdown`, `AccentLabel`
  (still used by the hub in `settings_page.dart`), and `GroupBody.onSave`
  with its floating `OnyxButton`.
- Optionally rebuild the hub (`_Hub` / `_HubItem` in `settings_page.dart`) on
  `SettingsSection` + `SettingsTile.nav` with `SettingsIcon`. It already
  looks close, so keep the highlight pulse.
- **Row-level search:** give rows stable ids, and extend
  `settings_search.dart` entries so a result opens the page and scrolls to
  and pulses the row. The hub already does this for pages with
  `Scrollable.ensureVisible` and `_pulse`.
- Search: `test/goldens/settings_search.json` must stay in sync.

**As built:** `LegacySettingsSection`, `InsetSwitchRow`, `SettingsPickerRow`,
`SettingsCard`, `AccentLabel` and `GroupBody.onSave` are deleted
(`OnyxButton` stays for the hub's Clear Search). The hub is `SettingsSection`
+ `SettingsTile.nav` + `SettingsIcon`; its gear highlight is an anchor
(`page:<name>`). Row search is separate from the Flet-parity page search, so
the golden is untouched: `kSettingRows` (`SettingRow(page, id, title,
keywords)`) + `searchSettingRows`, shown in the hub as a "Settings (n)"
section under the page results; tapping one opens the page with
`SettingsTarget(id)`. `test/settings_rows_test.dart` checks each id has
exactly one anchor. To make a new row findable: wrap it in
`SettingsAnchor(id: 'page.thing', …)` and add a `SettingRow`.

## Info buttons (started 2026-12-01)

Explanatory text moves out from under the cards into ⓘ sheets.

What moves: explanations, tips, how-tos (section footers, long
subtitles, field `help:`). What stays visible: live status (warnings,
progress, counts, paths); short subtitles that change what a control means
("Off: …", the wipe rows); a one-line version of safety text (Soulseek
password, shares) with the full text behind ⓘ; the Soulseek licence
disclaimer and About's intro.

| # | Step | Status | Commit |
|---|---|---|---|
| 1 | Kit: `info:`, `SettingsInfoButton`, `showSettingsInfo`; `test/settings_info_test.dart` | done | 5a04e36 |
| 2 | Storage, Appearance, Haptics, Permissions | done | 5a04e36 |
| 3 | Database, Advanced, Audio & DSP ("Tap a preset" dropped) | done | 201b3d9 |
| 4 | Account (field help → `info:`; visible one-liners: shares, Soulseek password, "Saved with Save Qobuz"), AI Assistant | done | 87df0e0 |
| 5 | Companion & Sync (App Updates text is now the section's ⓘ; Report dialog unchanged) | done | see log |
| 6 | Cleanup: `ModernTextField.help` removed | done | see log |

Footers still visible: Soulseek licence
disclaimer, About's year, the Report dialog note, and the one-liners above.

## Shipping each step to the phone (maian)

```
cd mai_an_flutter
flutter build apk --release --target-platform android-arm64
```

The Mac companion (`mai_an_mac`, "Mai An Companion.app") watches
`build/app/outputs/flutter-apk/app-release.apk` and offers each new build to
the phone. Companion Sync must be on in the phone app. The companion must be
running: open the app, or run `./build/maian`. You can also use the control
page's "Build & offer to phone" button. See `mai_an_mac/README.md`.

## Known pre-existing test failures (not caused by this work)

- `settings_search_test.dart` "every query lists what Flet lists"
- `download_dock_test.dart` "pill, sheet and the downloads notification
  target"
- `agent_progress_test.dart` "streamed text shows as a draft…" (flaky)

## Checking layout without a device

Temporarily put a test under `test/_tmp/` that pumps the kit widgets under
`Tokens.theme()`, and run it with `--update-goldens` and
`matchesGoldenFile('x.png')`. Look at the PNG (the test font draws text as
blocks), then delete `test/_tmp/`.
