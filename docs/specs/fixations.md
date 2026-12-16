# Independent fixation sessions

## Intent

Select frames with known screen targets for calibration and an independent check of gaze estimates.

## Invariants

Use separate sessions on separate local days. Keep the same camera, format, display, seat and camera position. Keep all data under the ignored `data/` directory. Select the settling time before evaluation. Never use the evaluator to fit a model or tune a threshold.

## Non-goals

A correct answer does not prove fixation. The check reports coverage. It does not measure gaze error or convert a screen target to a gaze angle.

## Operation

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

Create `data/catalog.json`. Replace the example paths, dates and rates with the actual values. Use the stream directory that contains `index.jsonl` and `frames.bin`. Its parent directory contains `targets.jsonl`. The camera directory name identifies the camera in the catalog. Check the physical device separately.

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

In `test_independent_sessions`, select only train and evaluator streams with verified target logs and a common host clock. Reject a shared day, a different camera name or a different display configuration. Exclude auxiliary clips and the final test.

### Scenario: count eligible observations

In `test_target_intervals`, use the presentation time from the [recorder](recorder.md). Include frames from the end of the settling interval up to but excluding the answer. Exclude wrong answers, timeouts and interrupted targets. Report session, frame and distinct position counts for each group. Fail if a group has no eligible frames.
