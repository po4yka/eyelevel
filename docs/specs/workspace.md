# Main window and navigation

## Intent

Give the operator one place to prepare a single-camera session, review local reports, inspect a video and control the virtual camera.

## Invariants

- Opening the window, navigating and reading a report cannot start capture, activate the extension or write a recording.
- Keep one stream supervisor and one bypass shortcut for the application. Changing sections cannot stop supervision.
- Keep the local player in a separate window. Only load video that the operator selects.
- Treat each report as a snapshot. Never show missing measurements as zero.

## Non-goals

The window does not run the Python tools, scan recording directories or replace the [recording procedure](scenarios.md). It does not establish camera readiness or confirm gaze correction.

## Requirement: navigate by mouse and keyboard

#### Scenario: switch sections

Start the host without arguments. Overview opens first. Use Navigate or Command–1 through Command–9 for Overview, Live Camera, Record, Sessions, Coverage, Player, Detectors, Accuracy and Settings. Hide the sidebar and repeat the shortcuts. Toggle the stream inspector from the toolbar. Change the window size and check that each form scrolls. Check the stream status and bypass switch after a section change. Tests: manual window check and `WorkspaceTests.navigationOrder`.

#### Scenario: inspect a recording

Open the player with Shift–Command–P or from Player. Choose a stream. Select a mode in Detectors. The same player must show that mode with the same input. Use the Window menu to return to the main window. Tests: manual player handoff and [player checks](player.md).

## Requirement: prepare a recording

#### Scenario: rehearse a plan

Choose a scenario in Record. Select a permitted split, seed and number of rounds. Rehearse in a separate process without a camera. Escape ends the rehearsal. Copy the command and check the options before running it from Training. Tests: `WorkspaceTests.planHandoff` and manual rehearsal.

## Requirement: review local reports

#### Scenario: inspect session history

Use Open report to select a full [coverage report](coverage.md) from the output option. Compare the counts, date and sessions with the file. Prepare the next scenario from Overview or Coverage. Keep the previous report if the new file is invalid. Tests: `WorkspaceTests.coverageImport` and manual report check.

#### Scenario: inspect independent accuracy

Open a [tracker gaze report](tracker-evaluation.md). Check eligible frames and the median and p95 errors for both eyes and each eye. A missing angular estimate shows as Not measured. Reports must be local JSON files of at most 32 MiB. Test: `WorkspaceTests.missingAngles`.
