# Gaze calibration wizard

## Intent

Fit one personal screen map per eye from a single-camera recording. Save the maps before the operator selects independent evaluation days. Show the result in [Accuracy](tracker-evaluation.md#requirement-inspect-screen-gaze-in-accuracy).

A personal evaluation [links its report](screen-recording.md) to each evaluation session that includes a screen recording.

## Invariants

- Keep the [session library](session-library.md), maps and reports on local storage. Create a new private file under data for each successful calculation. Do not include images in a map.
- Use only the interpreter and package in the Training folder that the operator selects. Use the running host for iris export. Do not download or install dependencies from the application.
- Use the [fixation rules](fixations.md) and [independent evaluation rules](tracker-evaluation.md). Never use a held-out observation to fit or update a map.
- Keep missing measurements in the eligible frame count. A count of usable calibration points is not an accuracy measurement.

## Non-goals

The maps estimate screen positions from normalized iris coordinates and optional image geometry. They do not change the live stream, estimate a 3D eye origin or calibrate the camera lens.

Select Open Live Camera to use a personal profile for [live gaze](live-gaze.md). The host checks the selected bytes with the local `verify-map` command before capture. This check does not fit a map or run an evaluation.

## Requirement: prepare a calibration session

### Scenario: select or record one session

Open Accuracy and select Calibrate gaze, or start the host with `--calibrate-gaze`. Choose the local data folder. For Personal gaze, select a head training session for motion compensation. Select a grid, pilot or uncategorized fixation recording for a fixed head. For Instrument check, use a dedicated fine evaluator recording. Omit invalid rows, validation sessions and the final test. Use Prepare recording to open the [recording wizard](recording-wizard.md) with the correct scenario and split. If there is a recording draft, select Keep draft to stay in calibration or Replace draft to prepare the new plan. Check the camera, format, lighting, seat and display before preview. Continue from the [recording report](recording-report.md) after verification. Tests: `GazeCalibrationTests.independentDays`, `GazeCalibrationTests.refreshSelection` and manual recording handoff.

## Requirement: save and reuse a fixed map

### Scenario: fit both eyes

Run `uv sync --locked --project Training` from the checkout before first use. Select the trusted Training directory in the wizard. Select Fit and save profile. The host runs the [local evaluator](../decisions/0003-offline-gaze-calibration.md) in that directory's Python environment. Reject a synthetic input, dropped frames, time gaps and changes to the image layout or effects. Fit each eye separately with one observation per visible fixation. Reject an eye with fewer than three visible fixations or a fit that does not span both axes. Show the available frames, fixations and positions for each eye. Use Show profile in Finder to locate the saved file.

The version 1 profile contains both affine matrices, the session, camera, day, purpose, timing parameters, image layout, coverage and the SHA-256 of the recording index. An additional SHA-256 covers the profile fields in sorted compact JSON. It detects accidental changes and does not authenticate the author. Tests: `test_frozen_profile`, `test_invalid_profile_source` and `GazeCalibrationTests.offlineArguments`.

### Scenario: calibrate with head movement

Select Prepare head movement. Record a complete [head scenario](scenarios.md) in the training split. Look at each target with the instructed head position. Continue from the recording report. Fit and save the profile. Repeat any block that lacks visible fixations across both axes. Repeat the session if horizontal and vertical movements cannot be distinguished in the measured nose offsets.

The version 2 profile includes the version 1 identity and integrity fields. Each eye uses a matrix with nine rows and two columns. Multiply the row vector of iris u, iris v, one and the six [head measurements](irises.md) by this matrix. Fit one median vector per fixation. Use the instructed pose only to check support and select level fixations for a separate three-row baseline. Apply ridge regularization only to the standardized motion terms. Fold the center and scale into the stored coefficients. Store padded per-feature limits from the training fixation medians in `head.low` and `head.high`. See the [design decision](../decisions/0004-head-motion-screen-map.md). Tests include `test_compensated_profile`, `test_head_support` and `GazeCalibrationTests.independentDays`.

### Scenario: evaluate another day

For a personal profile, select Balanced or Steady under Measurements to [compare the live filter](tracker-evaluation.md#requirement-measure-smoothing-on-held-out-sessions) with the original estimates. Select Off to omit the smoothing comparison. Personal evaluation always includes [eye movement detection](gaze-events.md). The setting affects evaluation only. Calibration and instrument checks always use the original measurements.

Keep the calibration recording and profile together in the local collection. To resume after a restart, select the same recording and purpose and use Use saved profile. Select one or more evaluator sessions on other days with the same camera. Use Prepare head movement check for a motion profile or Prepare evaluator grid for a fixed profile. Check the setup again. For angular estimates, supply all [six measurements](fixations.md#record-and-measure) in millimeters. Without them the report gives screen errors in pixels.

Select Evaluate and open report. Verify the profile digest and binding before processing evaluation frames. Reject a changed timing policy, incompatible setup or repeated session. Use the saved maps without running the detector on the fit day again. Show the new report only after validation. On failure or cancellation, keep the previous report. Tests: `WizardTests.sessionHandoff`, `GazeCalibrationTests.measuredGeometry`, `test_profile_cli`, `test_frozen_profile` and manual cancellation and report checks.

From Training, the equivalent commands for personal calibration use new output paths. For an instrument check, add `--instrument` to both commands. Repeat any custom timing options on both commands.

```sh
uv run --locked python -m eyelevel_data.tracker_eval calibrate "$TRAIN" --host "$HOST" --output ../data/gaze-map.json
uv run --locked python -m eyelevel_data.tracker_eval gaze "$TRAIN" "$EVAL" --host "$HOST" --profile ../data/gaze-map.json --output ../data/accuracy.json
```

## Requirement: Evaluate the selected profile

### Scenario: Another valid profile replaces the selected file

Keep the SHA-256 of the selected file. Check it when preparing the command and pass it to `gaze` with `--expected-hash`. Check the hash on the exact bytes that the evaluator decodes before reading evaluation frames. A different valid map for the same recording requires a new selection. `WizardTests.sessionHandoff` checks the command and replacement before launch. `test_frozen_profile` checks replacement during handoff. `test_profile_cli` checks the command with the original file.

#### Scenario: reject a different camera placement

Filter the evaluation list by position label and [camera placement](camera-placement.md). Restore these values when preparing the evaluation on the same camera. The independent reader must also reject a missing or different placement. Tests: `GazeCalibrationTests.placementCompatibility` and `test_camera_placement_binding`.

#### Scenario: filter evaluation sessions by viewing distance

Apply the [distance check](tracker-evaluation.md#requirement-check-the-measured-viewing-distance) when listing sessions and before starting the evaluator. Exclude a session if only one recording has a distance or the distances differ. Keep sessions with the same distance or with both distances absent. Test with `GazeCalibrationTests.distanceCompatibility`.

## Requirement: select a set of compatible personal maps

### Scenario: use one placement with several lighting conditions

Fit a personal profile for each training recording with the desired [camera placement](camera-placement.md) and [lighting](lighting.md). Open Adaptive calibration in the calibration wizard or Live gaze. Select Find local calibration profiles. Search only the selected data folder for `gaze-map-*.json`. Join profiles to training recordings by session ID. Require a position label, an active camera format, a host clock and sufficient lighting measurements under the [selection limits](../REQUIREMENTS.md#adaptive-calibration-limits). Keep manual loading available for individual profiles.

Choose a reference recording or use the placement from recording setup. Match the draft camera, position, spatial parameters and distance exactly. Prefer a head profile for the draft when available. Keep the selected recording first. Include only maps with the same camera mode, zoom, effects, lens profile, screen, screen corners, placement, distance and head compensation mode. Show the number of compatible maps and their reference measurements. Select Use only the selected profile to disable matching. Tests are `CollectionProgramTests.adaptiveCatalog` and `GazeCalibrationTests.adaptiveIsolation`.

### Scenario: verify each candidate

Verify all selected maps with the same local command as a single profile before capture. Check the setup and lighting reference again against the selection. Reject a change and require a new selection. Remove the selection if a library refresh invalidates a member. Use the selected reference profile alone for independent evaluation. Never use the evaluation observations for automatic selection. Tests are `CollectionProgramTests.adaptiveCatalog`, `test_profile_cli` and `GazeCalibrationTests.offlineArguments`.
