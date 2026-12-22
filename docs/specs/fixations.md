# Independent fixation sessions

## Intent

Record one camera, fit a personal screen mapping and measure gaze error on a separate day. Use the [recorder](recorder.md) and the [iris detector](irises.md) on the same Mac.

## Invariants

Use separate sessions on separate local days. Keep the same camera, format, display, seat and camera position. Keep all data in one local `data/` directory. Select the settling time before evaluation. Never use the evaluator to fit a model or tune a threshold.

## Non-goals

A correct answer does not prove fixation. The [eye movement detector](gaze-events.md) estimates fixation intervals independently. Its results never select the calibration or test frames. The baseline assumes a fixed head and a flat display. It does not track the eye origins in 3D, measure the physical time of display, or test generated video. Do not use its results to certify [direction accuracy](../REQUIREMENTS.md#4-direction-accuracy). The coverage command alone does not estimate direction.

## Record and measure

For reproducible fixation sessions, use [guided recording](scenarios.md). Use pilot or grid with a fixed head for the baseline. To compensate for motion, use head and the [personal calibration wizard](gaze-calibration.md). Use a separate evaluator day for the screen check. Timed tasks cannot supply fixation samples. Do not interpret a head motion session as a fixed-head measurement. Tests: `test_guided_fixations`, `test_eyelid_interval`.

Run from the repository root on macOS. Install the current Eyelevel app for camera access. Older recordings without confirmed display times require a new session. Run the [display check](recorder.md#scenario-check-the-display-without-a-camera) before capture. Use a local Debug build for offline analysis. The build needs no system extension activation. If necessary, run `xcodegen generate` and `build-gate -- xcodebuild -project Eyelevel.xcodeproj -scheme Eyelevel -derivedDataPath .build/DerivedData -configuration Debug -jobs 4 CODE_SIGNING_ALLOWED=NO build`. To use another trusted build, pass `--host` with the path to its Eyelevel executable. The executable must support `--check-irises --frames`.

Stop other camera clients. Disable automatic framing and effects. Keep the display angle, seat, camera and head still. Use the same setup on both days. Run the first command and choose the physical camera by number. To skip the menu, supply `--camera` with its exact device ID. Each recording uses a new private directory in `data/gaze/`. The default plan has 50 targets, a time limit of 180 seconds and a capture size of 1280 × 720. Change these with `--targets`, `--seconds` and `--format`. The recording stops when the plan ends or time runs out.

```sh
cd Training
uv run --locked python -m eyelevel_data.gaze record train
```

Look at the ring. Keep looking for about half a second. Press the arrow key that points to the gap. Keep the head still when you press the key. Escape stops capture. Wait for the pixel check and the offline scan. Save the printed catalog path as TRAIN. Check the shown, correct and eligible counts and the number of distinct positions. A short run can have too little coverage even if its pixels pass verification.

To use an [SD card](recorder.md#scenario-record-on-an-sd-card), add `--volume /Volumes/SanDisk512` to each record command. Substitute the mount path of your card. Without this option the launcher uses the checkout data folder. Tests: `test_missing_recording_volume` and `test_no_hard_links`.

On another local day, set TRAIN to the first catalog path and run the following command from Training. Choose the same physical camera and format. The command checks the new recording, fits both eyes from the first recording and prints the independent result. Without physical measurements it reports display pixels only.

```sh
uv run --locked python -m eyelevel_data.gaze record evaluator --train "$TRAIN"
```

To get degrees, add `--geometry-mm WIDTH HEIGHT DISTANCE X Y IPD`. Supply six measured numbers in millimeters. WIDTH and HEIGHT cover the active display. DISTANCE is the perpendicular distance from the midpoint between the eyes to the display plane. X and Y locate that midpoint projected onto the plane, relative to the display center. Positive X is to the viewer's right. Positive Y is down. IPD is the distance between the pupil centers. Keep the eyes level and parallel to the display plane. The estimated angles depend on these measurements. The size from the display driver alone is insufficient.

Set EVAL to the second catalog path. To repeat the analysis without recording, run the following commands with both catalog paths and the measured values. The `check` command reads only one session. Both commands use the same settling time as the recording commands. Set `--settle` in seconds before evaluation. The default is 0.3 seconds.

```sh
uv run --locked python -m eyelevel_data.gaze check "$TRAIN"
uv run --locked python -m eyelevel_data.gaze score "$TRAIN" "$EVAL" --geometry-mm "$WIDTH" "$HEIGHT" "$DISTANCE" "$X" "$Y" "$IPD"
```

The [coverage check](coverage.md) and the gaze check use the same frame interval for a correct answer. Before camera selection, the launcher checks every catalog.json in the selected data folder, including manual catalogs outside data/gaze. Reject a day already assigned to another split. Report the affected path if a catalog cannot be read. Tests: `test_partial_grid_and_seed`, `test_reject_duplicate_and_shared_day`, `test_data_root_assignments`.

## Requirement: measure held-out screen gaze

### Scenario: verify capture before calibration

Check disk space against the raw frame volume and a reserve before recording. Keep one catalog entry per attempt. Bind the camera selector by its hash and record the active format. Reject different selectors, modes, image layouts, effect states, clock domains, days shared across splits, reported drops and detected time gaps. Verify the session, frame index, camera name and exact presentation time of every detector row. Tests include `test_bad_capture`, `test_camera_and_disk_checks`, `test_independent_sessions` and `test_player_iris_rows`.

### Scenario: fit an eye without evaluator labels

Apply the display inset to the vertical target coordinate. Fit a separate affine map from normalized iris coordinates to screen coordinates for each eye. Use the median observation of each eligible fixation. Reject calibration data that cannot span two dimensions. Do not clip off-screen predictions. Tests include `test_samples_use_presentation_time_and_display_inset`, `test_degenerate_fit_and_leakage` and `test_catalog_to_score`.

### Scenario: report error and coverage together

Report median and p95 distances in pixels. With geometry, compare unit rays from each eye to the target and estimate. Report the angle between rays, absolute yaw and elevation errors, and vertical errors by target direction. Jitter is the population standard deviation of each angle within a fixation with at least two observations. Summarize jitter across fixations. Use the larger error of both eyes on each paired frame. Keep missing estimates in the coverage denominator. Show errors per screen position. A null value means no measurement. Tests include `test_held_out_direction` and `test_missing_eye_and_pixels_only`.

### Scenario: compare independent days

Use [independent tracker evaluation](tracker-evaluation.md) to keep one fit across multiple sessions. Report wrong answers, timeouts, interruptions and early stops. Give the signed horizontal and vertical bias and fixation jitter in pixels for each eye. Count eligible frames without an estimate as unverified. Test: `test_multi_day`.

## Manual capture and coverage only

Use the installed host with camera access. Stop other capture sessions. Check free disk space for lossless video. From the repository root, list cameras and select the same device and format for both runs. Add `--camera "<ID>" --format 1920x1080:<index>` to each recording command if necessary.

```sh
mkdir -p data
open -n -W --stdout "$PWD/data/cameras.log" -a /Applications/Eyelevel.app --args --list-cameras
open -n -W --stdout "$PWD/data/calibration.log" -a /Applications/Eyelevel.app --args --record "$PWD/data/recordings/calibration" 180 --targets 50
```

Look at each symbol. Hold your gaze for about half a second. Press the arrow key that points to the gap in the ring. Answer within five seconds. Escape stops the run. Check the verification result and the stream path in the log. On a different day, repeat the procedure.

```sh
open -n -W --stdout "$PWD/data/evaluation.log" -a /Applications/Eyelevel.app --args --record "$PWD/data/recordings/evaluation" 180 --targets 50
```

Create `data/catalog.json`. Replace the example paths, dates and rates with the actual values. Use the stream directory that contains `index.jsonl` and `frames.bin`. Its parent directory contains `targets.jsonl`. The recorded camera key identifies the device after a directory change.

```json
[
  {"path":"recordings/calibration/20261217T100000Z/Camera","day":"2026-12-17","split":"train","fps":30},
  {"path":"recordings/evaluation/20261218T100000Z/Camera","day":"2026-12-18","split":"evaluator","fps":30}
]
```

Run the check from the repository root. The example excludes the first 300 ms of each target interval.

```sh
cd Training
uv run python -m eyelevel_data.fixations ../data/catalog.json --settle 0.3
```

## Requirement: separate calibration and evaluation

### Scenario: reject incompatible recordings

In `test_independent_sessions`, select only train and evaluator streams with verified target logs and a common host clock. Reject a shared day, a different camera key or a different display configuration. Exclude auxiliary clips and the final test.

### Scenario: check the recording before iris detection

For `gaze check`, accept only a train or evaluator session. Reject validation, auxiliary and final test sessions before the detector starts. For `gaze score`, check both sessions before the first detector call. Both commands require camera metadata that identifies a physical recording. Tests are `test_gaze_check_split` and `test_gaze_requires_physical_sessions`.

### Scenario: count eligible observations

In `test_target_intervals`, use the presentation time from the [recorder](recorder.md). Start the settling interval at the confirmed display time. Include frames from the end of that interval up to but excluding the key press. Exclude wrong answers, timeouts and interrupted targets. Report session, frame and distinct position counts for each group. Fail if a group has no eligible frames.

## Requirement: reproduce a measured arrangement

### Scenario: attach the camera and display measurements

Use the current installed recorder. Add `--camera-profile "$PROFILE" --zoom-setting "$ZOOM"` to both record commands for a [calibrated lens](camera-calibration.md). Use the same profile file. Optional `--lighting` and `--distance-mm` store observations. For an arrangement measured in camera coordinates, give `--screen-corners-mm` nine space-separated numbers on each run. Use XYZ in millimeters for the top left, top right and bottom left of the active display as the viewer sees it. Camera X points to image right, Y down and Z into the scene. Confirm these measurements again after movement. Omit them if unknown.

In `test_screen_target`, account for the top inset before mapping a correct fixation to `camera_mm`. In `test_catalog_to_score`, use a consistent camera mode, lens and arrangement for both days. The report identifies the lens source. The fixed-head angle calculation still needs the separate measured eye geometry.

### Scenario: separate display time from response time

In `test_display_delay_and_key_cutoff`, use camera presentation time even when callback delivery is late. A key can precede removal of the symbol. Reject all samples at or after the key press. Set `--timing-margin-ms` before evaluation to exclude an additional interval at each end. The default is zero. The gaze commands and the coverage command use the same rule. A sample is eligible if its timestamp is at least the confirmed onset plus settling time plus margin and strictly less than the key time minus margin. An empty interval supplies no samples.

The gaze report includes the timing source, transition count, settling time, margin and the p95 and maximum delay from request to presentation. This delay is already accounted for in the onset. Do not subtract it from camera timestamps. In `test_invalid_presentation`, reject a missing or false clock declaration, an old log, an unconfirmed or skipped change, a response before onset, overlapping requests and a late confirmation even when the checksum is correct.

#### Scenario: record a selected plan

When a [guided plan](scenarios.md) specifies original step indices, pass them to the host. Check the recorded plan before accepting the session. Test: `test_repeat_coverage`.

## Requirement: Check catalog publication and capture quality

### Scenario: Check the deadline and the selected profile

Before camera selection and again before launch, reject a time limit that reaches the next local day. Pass the chosen date to the recorder with `--capture-day`. Check the deadline again after permission prompts. Keep the publication check after verification. With `--camera-profile`, calculate the SHA-256 digest of the selected bytes before camera selection. Pass the digest to the host with `--camera-profile-sha256`. Require the same digest in the embedded profile before publication. Tests: `test_local_deadline`, `test_scenario_record_options`.

### Scenario: Two requests select different splits for one day

The command and the [recording wizard](recording-wizard.md) take the same exclusive file lock on the gaze directory before publication. Check the local day and split again under the lock. Publish the complete private catalog in one operation. Never replace another catalog. Release the lock on success or failure. Do not hold it during capture. In `test_competing_splits`, both requests pass the first check. Exactly one can publish.

### Scenario: Detect an initial timing gap

In `test_first_interval_gap`, a session has a camera gap before the reader can estimate the cadence. Reject a capture with a recorded gap or mode change even if the device reports no dropped frames. Apply the same [measured distance check](tracker-evaluation.md#requirement-check-the-measured-viewing-distance) to the single-session score and the multi-session evaluation.

#### Scenario: compare the camera setup

In `test_camera_placement_binding`, require the same position label and [camera placement](camera-placement.md) across calibration and evaluation. Do not substitute a planned placement for a measured one.

Use the same `--distance-mm` on both recording days or omit it on both days. For `gaze record evaluator --train`, check the requested distance and any supplied geometry against the training session before capture. For `gaze score`, apply the [distance check](tracker-evaluation.md#requirement-check-the-measured-viewing-distance) even for pixel errors alone. Test with `test_pixel_score_distance`.

### Scenario: review repeated training fixations

For the trial in [Data and training](../DATA_AND_TRAINING.md#31-fixation-compliance), specify `--max-iris-deviation LIMIT` before analysis. Use the same positive finite limit with `gaze check` on a training catalog and with `gaze score`. The limit is a distance in normalized iris coordinates. There is no measured default. The check returns a review list even if the retained visits cannot fit a map. The score requires enough retained visits for calibration.

Within one session, compare each eye at the same target and instructed pose. Require at least three visits with visible samples for that eye. Use the coordinate medians within each visit and then across visits. If the distance from the group median exceeds the limit for either eye, omit that visit from the training samples. List its session, target index and deviations under `iris_review.manual_review` for inspection in the local player. Keep the original eligibility counts and all evaluation observations. Tests include `test_repeated_iris_review` and `test_only_training_visits_are_filtered`.
