# Session library

## Intent

Find a local single-camera session, inspect its recording conditions, check the stored video and prepare another recording.

The [gaze calibration wizard](gaze-calibration.md) uses the current library to select fit and evaluator sessions. A refresh removes selections that no longer qualify.

A display icon identifies [paired recordings](screen-recording.md). Include both pixel files in the storage total and check both streams on verification.

Include the [audio files](recording-audio.md) in the storage total and integrity check.

## Invariants

- Read session folders under the gaze directory of a local data folder. Apply the recorder storage checks. Reject symbolic links in stream paths and parent references in catalogs.
- Read catalogs, camera metadata, target logs and available reports in the background. Do not decode frames to build the list. Retain a summary for each folder. Supply the duration, pause state and check result to the [recording dashboard](workspace.md#requirement-show-the-personal-recording-dashboard).
- Do not change recordings, catalogs, splits or reports. Keep only the selected data path in local preferences. Forget folder clears the selection without deleting files.
- Keep the collection [coverage report](coverage.md) separate. A complete session describes recorded tasks. It does not prove correct gaze or complete collection coverage.

## Non-goals

The library does not import arbitrary movies, run detectors, assign splits or repair incomplete files.

## Requirement: browse one collection

#### Scenario: select and refresh a folder

Open Sessions with Command–4. Choose the data folder or the root of a local [SD card](recorder.md#scenario-record-on-an-sd-card). Remember the resulting data folder. List the immediate session folders in gaze, newest first. Restore the folder after restart. Refresh with Command–R or after the wizard finishes. Show recent recordings in Overview. Keep the current list and show the error if a new location fails. Tests: `LibraryTests.folderBoundary`, manual folder and navigation check.

#### Scenario: check all split assignments

On refresh, read the split assignments from every catalog in the selected data folder in the background. A catalog outside gaze can reserve a day without adding a row to Sessions. Require a Gregorian date in YYYY-MM-DD format and a [dataset split](dataset.md), including auxiliary_only. Reject conflicting splits for the same day. If the check fails, keep the session list available and show the error in the planner. Do not suggest a program task until a refresh succeeds. Tests include `RecordingAuditTests.plannerUsesAllCatalogs` and `RecordingAuditTests.validateCatalogAssignments`.

#### Scenario: find a session

Search by date, folder, scenario, split, camera key or lighting. Match all words across fields. Combine the search with camera, scenario, split and status filters. Reverse the order or reset the filters. Show the result count and the total size of the frame files that the library could read. Test: `LibraryTests.filters`.

## Requirement: inspect and check a recording

#### Scenario: inspect a partial session

Open the report to review the [lighting samples](lighting.md) separately from the operator label. Check with `LightingTests.sessionBinding`. Open a row to see the session ID, camera settings, lighting, distance, calibration status and plan. Show the [recording report](recording-report.md) when it matches the stream. Show No report when the file is absent. Keep a damaged session visible with an error and access to Finder. An invalid report cannot supply steps to repeat. Test: `WizardTests.sessionHandoff`.

#### Scenario: verify and repeat

Open video sends the stream to the local player. Verify reads the current files with the [recorder](recorder.md) and checks the session identity. Cancel stops the check between records. Keep a failed check visible during refresh of the current library. A successful check clears the failure. Tests: `WizardTests.sessionHandoff` and manual player and cancellation checks.

Before either repeat, confirm replacement of an existing [recording draft](recording-wizard.md#requirement-keep-one-recording-draft-in-memory). For a paused session, show the remaining time and Resume capture. The [recording program](recording-program.md) combines original indices across matching sessions. Repeat plan uses the recorded plan. Repeat missing uses the original indices of missed steps. Return to camera setup with the matching camera if available. Review the format, lighting and distance. Select calibration data again. Require a new preview and confirmation. Tests: `RecordingReportTests.repeatSelection` and manual wizard handoff.

#### Scenario: check a modified report

`WizardTests.sessionHandoff` changes the outcome and eligible frame count of a visit without changing the stream or its duration. Verify must reject the changed report and any unreadable report. If the report is absent, verify the stream and show the current session without report actions. Refresh the details and library row from the checked files on success.

#### Scenario: review a camera placement

Search for a camera position label. Inspect the saved [camera placement](camera-placement.md) and its source in Capture conditions. Repeat the recording with the same device to restore the values. Do not apply the coordinates to a substitute device. Test: `CollectionProgramTests.placementRoundTrip` and the manual session repeat check.
