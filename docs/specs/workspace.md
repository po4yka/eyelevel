# Main window and navigation

## Intent

Give the operator one place to prepare a single-camera session, review local reports, inspect a video and control the virtual camera.

Use [gaze calibration](gaze-calibration.md) to prepare Head movement. Live Camera shows whether the selected map compensates for motion. Accuracy shows the [paired comparison](tracker-evaluation.md#requirement-compare-head-motion-compensation-on-independent-frames) for a motion profile.

Use the [export preview](report-export.md) to save a report or a figure from the current selection.

In the local player, select **Use Accuracy report** for [synchronized playback](player-gaze.md).

## Invariants

- Opening the window, navigating and reading a report cannot start capture, activate the extension or write a recording.
- Keep one stream supervisor and one bypass shortcut for the application. Changing sections cannot stop supervision.
- Keep the local player in a separate window. Only load video that the operator selects.
- Treat each report as a snapshot. Never show missing measurements as zero.

## Non-goals

The [gaze calibration wizard](gaze-calibration.md) runs the local Python evaluator for calibration, evaluation and the profile check before live tracking. The operator selects the tool directory and starts each operation. The window does not confirm gaze correction. The [recording wizard](recording-wizard.md) checks the selected collection for split conflicts.

## Requirement: navigate by mouse and keyboard

#### Scenario: switch sections

Start the host without arguments. Overview opens first. Use Navigate or Command–1 through Command–9 for Overview, Live Camera, Record, Sessions, Coverage, Player, Detectors, Accuracy and Settings. Hide the sidebar and repeat the shortcuts. Toggle the stream inspector from the toolbar. Change the window size and check that each form scrolls. Check the stream status and bypass switch after a section change. Tests: manual window check and `WorkspaceTests.navigationOrder`.

Open Live Camera with Command–2 or `--live-gaze`. Check that capture stays off. Start [live gaze](live-gaze.md) locally and check the sidebar status in another section. Stop the camera from the toolbar. Use the manual window check for this scenario.

Select a [smoothing mode](live-gaze.md#requirement-stabilize-the-calibrated-screen-estimate) before or during tracking. Check the original midpoint overlay and the text values. The selection stays in the live monitor across section changes. Use the manual window check for this scenario.

In Accuracy, select a session to inspect [detected fixations and saccades](gaze-events.md). Use the timeline or the previous and next buttons. The target map below it uses the same session.

In the calibration wizard, check that the list for independent evaluation shows only sessions with a [compatible viewing distance](gaze-calibration.md#scenario-filter-evaluation-sessions-by-viewing-distance). Test with `GazeCalibrationTests.distanceCompatibility`.

Use the [gaze map](gaze-maps.md) above the timeline to inspect the full session, a moving window or the selected event.

In Accuracy, enable [Compare gaze distribution](area-study.md) to compare full recordings. Add report applies only to the comparison. Turn comparison off to return to the original report.

#### Scenario: inspect a recording

Open the player with Shift–Command–P or from Player. Choose a stream. Select Compare detectors in Detectors. Check that the [player comparison](player.md#requirement-compare-eye-detectors-on-one-source-frame) opens. Select another mode in Detectors. The same player must show that mode with the same input. Use the Window menu to return to the main window. Tests: manual player handoff and [player checks](player.md). Use the player inspector to review the selected frame and scan results.

## Requirement: prepare a recording

#### Scenario: rehearse a plan

For multiple sessions, open [Recording planner](recording-program.md) in Record. For a single session, choose a scenario in Record. Select a permitted split, seed and number of rounds. Rehearse in a separate process without a camera. Escape ends the rehearsal. Continue to the [recording wizard](recording-wizard.md) to check the camera and start capture. Tests: `WorkspaceTests.planHandoff` and manual rehearsal.

## Requirement: show the personal recording dashboard

#### Scenario: continue the next task

Open Overview. Return to an active wizard or resume the current draft first. Otherwise show the next [program task](recording-program.md) permitted for this day, its conditions, split and the number and estimated duration of steps available today. Read the split from the [session library](session-library.md#scenario-check-all-split-assignments). Continue program opens camera setup with those original steps. Never start preview automatically. If the camera is absent, offer the program view. Open Recording planner to schedule tasks. If no task is available, show the next planned date, a split conflict or a complete program. With no program, offer the latest paused session, a current coverage suggestion or manual setup. Show stale reports for review only. Tests: `RecordingAuditTests.plannerUsesAllCatalogs`, `CollectionProgramTests.resumeMultiDaySelection`, `CollectionProgramTests.calendarAndQueue`, `CollectionProgramTests.resumeAfterRestart`, `CollectionProgramTests.completedDashboardTask` and the manual window check.

#### Scenario: inspect personal activity

Count fully completed scenarios and show the total, remaining count and percentage. Do not use imported coverage cells as the program total. Count sessions by the local day saved at capture. Select a marked day to see its sessions. Open a session to inspect the report. Distinguish a saved result, a verification in this library view, failed checks and missing reports. Sum the durations of usable complete and partial reports and state how many are included. Show an unavailable value if no report qualifies. Tests: `DashboardTests.emptyAndUnavailable`, `DashboardTests.useRecordedDayAndKnownDurations`, `DashboardTests.calendarBoundaries`, `DashboardTests.verificationStates`.

#### Scenario: plan storage for the remaining program

Show available space on the selected recording volume. Refresh it while Overview is visible. Show an unavailable value if the selected [SD card](recorder.md#scenario-record-on-an-sd-card) is missing. Estimate HD and Full HD camera storage from all unfinished steps, including visits reserved for later days. Use a valid remaining time after a pause or the wizard estimate. Include the recorder reserve once. Exclude optional audio, screen recording and further retries. Warn about insufficient space without blocking shorter sessions. The recording preflight still checks actual settings. Tests: `DashboardTests.oneReserveForAllRemainingTasks` and `CollectionProgramTests.completedDashboardTask`.

## Requirement: review local reports

#### Scenario: inspect session history

Use Open report to select a full [coverage report](coverage.md) from the output option. Compare the counts, date and sessions with the file. Prepare the next scenario from Overview or Coverage only when the report permits it today. After a recording or a date change, refresh the report before using the recommendation. The operator can still prepare a manual plan. Test: `WorkspaceTests.coverageImport`. Keep the previous report if the new file is invalid. Tests: `WorkspaceTests.coverageImport` and manual report check. Sessions opens the [local library](session-library.md). Overview shows recent local sessions when a folder is selected. In Coverage, inspect the [condition map](coverage.md#requirement-inspect-coverage-in-the-main-window). The window marks the snapshot as stale when the recorder finishes. Import a new report to update it.

#### Scenario: inspect independent accuracy

Use Command–8 and Open report, or start the host with `--accuracy-report <path>`. Choose the JSON file from `tracker_eval gaze`. Check the [target map and error summaries](tracker-evaluation.md#requirement-inspect-screen-gaze-in-accuracy). A pooled summary alone shows the frame counts and errors without a map. A missing angular estimate shows as Not measured. Reports must be local JSON files of at most 32 MiB. Keep the current report on a read error. A new report resets the session and target selection. Tests: `WorkspaceTests.missingAngles`, `AccuracyTests.corruptReport` and manual report replacement.

#### Scenario: return to camera setup

The [recording report](recording-report.md) can prepare a repeat in Record. Show the selected step count. Keep the original indices for rehearsal and recording when the operator goes back. Select Use full scenario to remove the filter before editing the plan. Overview and the empty library can resume the [current draft](recording-wizard.md#requirement-keep-one-recording-draft-in-memory). Test: `RecordingReportTests.repeatSelection`.

## Requirement: select the language and appearance

Use the system language and appearance at first start. In Settings, let the operator select English or Russian and a light or dark appearance independently. Keep both choices on this Mac. Use English if the preferred language has no translation. Apply the choices to the main window, sheets and local player. Use the same accent, panel shapes, selection marks and number style. Keep text or a symbol with each status. Keep the stimulus and captured pixels independent of the theme.

Translate controls, menu items, instructions and recording feedback. Keep user labels, paths, device names, commands, file formats and identifiers intact. System dialogs use the language of macOS for system controls. Diagnostic details from lower layers and the contents of exported reports can stay in their original language.

#### Scenario: change the language during setup

In the manual window test, prepare a single-camera draft. Select Russian and dark appearance in Settings. Return to Record and verify the same scenario, split and camera. Open the local player. Check both windows at their minimum size. Select English and light appearance. Check the titles, menu, keyboard shortcuts and controls. Restart and check the two choices. Return both choices to System. See `InterfaceTests.languageAndAppearance` for preference resolution.

#### Scenario: check the two language tables

Localize [adaptive calibration](gaze-calibration.md) choices and live matching messages. Localize the [lighting sample](lighting.md) labels and advice in preview and review. `InterfaceTests.matchingCatalogs` compares all keys and format arguments. Each translation must contain text. `InterfaceTests.translatedGuidance` checks the navigation labels, task instructions and recording process language.

#### Scenario: restore a placement from coverage

Open a full report. Prepare a recommended session with the original camera. Restore the [camera placement](camera-placement.md), format, zoom and distance. Keep an existing draft intact when returning to setup. Test: `WorkspaceTests.spatialCoverage` and the manual draft check in [Recording wizard](recording-wizard.md).

### Scenario: inspect tracking conditions

In Accuracy, open a personal report and select [Compare tracking conditions](tracker-evaluation.md#requirement-compare-tracking-accuracy-by-camera-angle-and-lighting). Keep the original report separate from the comparison and the gaze distribution view. Use one bar scale for all visible conditions. Select Reset comparison to remove added reports. Tests are `AccuracyTests.conditionExport` and `AccuracyTests.compareConditions`.

## Requirement: show a setup recommendation in Accuracy

### Scenario: start a repeat evaluation

Show the [recommendation](tracker-evaluation.md#requirement-recommend-a-camera-placement-and-lighting) above the condition scores. Update it when the comparison changes. Allow the operator to inspect exclusions. Require the original camera and use the existing draft replacement confirmation before opening the recording wizard. The panel and draft test is `AccuracyTests.recommendationHandoff`.
