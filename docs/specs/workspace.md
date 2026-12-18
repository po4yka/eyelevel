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

Use the [gaze map](gaze-maps.md) above the timeline to inspect the full session, a moving window or the selected event.

In Accuracy, enable [Compare gaze distribution](area-study.md) to compare full recordings. Add report applies only to the comparison. Turn comparison off to return to the original report.

#### Scenario: inspect a recording

Open the player with Shift–Command–P or from Player. Choose a stream. Select Compare detectors in Detectors. Check that the [player comparison](player.md#requirement-compare-eye-detectors-on-one-source-frame) opens. Select another mode in Detectors. The same player must show that mode with the same input. Use the Window menu to return to the main window. Tests: manual player handoff and [player checks](player.md). Use the player inspector to review the selected frame and scan results.

## Requirement: prepare a recording

#### Scenario: rehearse a plan

For multiple sessions, open [Program and coverage](recording-program.md) in Record. For a single session, choose a scenario in Record. Select a permitted split, seed and number of rounds. Rehearse in a separate process without a camera. Escape ends the rehearsal. Continue to the [recording wizard](recording-wizard.md) to check the camera and start capture. Tests: `WorkspaceTests.planHandoff` and manual rehearsal.

## Requirement: review local reports

#### Scenario: inspect session history

Use Open report to select a full [coverage report](coverage.md) from the output option. Compare the counts, date and sessions with the file. Prepare the next scenario from Overview or Coverage only when the report permits it today. After a recording or a date change, refresh the report before using the recommendation. The operator can still prepare a manual plan. Test: `WorkspaceTests.coverageImport`. Keep the previous report if the new file is invalid. Tests: `WorkspaceTests.coverageImport` and manual report check. Sessions opens the [local library](session-library.md). Overview shows recent local sessions when a folder is selected. In Coverage, inspect the [condition map](coverage.md#requirement-inspect-coverage-in-the-main-window). The window marks the snapshot as stale when the recorder finishes. Import a new report to update it.

#### Scenario: inspect independent accuracy

Use Command–8 and Open report, or start the host with `--accuracy-report <path>`. Choose the JSON file from `tracker_eval gaze`. Check the [target map and error summaries](tracker-evaluation.md#requirement-inspect-screen-gaze-in-accuracy). A pooled summary alone shows the frame counts and errors without a map. A missing angular estimate shows as Not measured. Reports must be local JSON files of at most 32 MiB. Keep the current report on a read error. A new report resets the session and target selection. Tests: `WorkspaceTests.missingAngles`, `AccuracyTests.corruptReport` and manual report replacement.

#### Scenario: return to camera setup

The [recording report](recording-report.md) can prepare a repeat in Record. Show the selected step count. Keep the original indices for rehearsal and recording when the operator goes back. Select Use full scenario to remove the filter before editing the plan. Overview and the empty library can resume the [current draft](recording-wizard.md#requirement-keep-one-recording-draft-in-memory). Test: `RecordingReportTests.repeatSelection`.
