# Dataset input

## Intent

Read local [recorder streams](recorder.md#format) and auxiliary eye crops in Python. Use the same sequence rules for both sources. See [data and training](../DATA_AND_TRAINING.md) sections 2, 4 and 9.

The [gaze calibration wizard](gaze-calibration.md) consumes single-camera catalogs. Its maps and reports are separate from the dataset and cannot supply training labels.

The [iris reader](irises.md) adds measured image geometry as `head_geometry` on the same frame. A missing measurement stays absent from the fit. Keep the instructed pose in `scenario_step` separate from the measurement. See `test_head_rows`.

## Invariants

- Use a local directory under `data/`. The reader rejects known sync paths and links out of the input directory. It sends no data and the command prints only counts. The caller must check the volume and any custom sync rules.
- Use one catalog for all splits. Keep all streams of a session and all sessions of a day together. Select a split explicitly. Do not use auxiliary labels as ground truth.
- Each window ends at its last frame. No window crosses a stream boundary, reset or gap. Keep the original times and the order of the eyes. Do not interpolate, repeat frames or remove uncertain frames.
- The reader keeps a window of pixels and the requested batch. It maps auxiliary crops read-only and reads timing and quality arrays for one clip at a time. Do not change the files during a read.

Use [independent tracker evaluation](tracker-evaluation.md) to attach local manual observations by frame identity after both detector exports.

The [blink reader](blinks.md) checks simultaneous closure of both eyes before it accepts an event. See `test_separate_depth_and_bilateral_evidence`.

## Non-goals

This reader does not train a model, calibrate gaze, choose a split, decode a movie to RGB or synchronize cameras. It does not decide whether the user looked at a target. The auxiliary labels can use observations from later frames. Do not use them as causal model inputs.

## Use

Run these commands from `Training/` after `uv sync --locked`. The first command reads the local auxiliary dataset. The second reads a recorder catalog on macOS or Linux. Both commands verify the selected input to the end. Use `--day YYYY-MM-DD`, `--session ID` or `--camera NAME` to select a subset. Use `--blinks`, `--irises`, `--tracking` or `--reliability` with a file of the `--frames` output of the same host check to join that output to the selected frames. The reliability output has the tracking rows, so do not use `--tracking` with `--reliability`. A join stops the command when the host and the package disagree. CI runs these joins on a synthetic stream.

```sh
uv run python -m eyelevel_data --auxiliary ../data/auxiliary/legacy --split auxiliary_only --length 8 --stride 1
uv run python -m eyelevel_data --recordings ../data/catalog.json --split train --length 8 --stride 4
```

For independent gaze checks, use the [fixation protocol](fixations.md). The recorder catalog is a JSON array. For each physical session, point one entry at its stream directory. No group manifest is required. For a generated group, point the entry at the directory with `session.json`. Supply the recording day and nominal frame rate. The stream supplies its session UUID. Allowed splits are `train`, `validation`, `test`, `evaluator` and `auxiliary_only`. Example entry for a single stream in a local catalog is shown below.

```json
[{"path":"recordings/session-01/camera","day":"2026-01-01","split":"train","fps":30}]
```

Use the following code to process auxiliary windows. The last batch can be short.

```python
from pathlib import Path
from eyelevel_data import auxiliary, batches, prepare_eyes, windows

data = auxiliary(Path("../data/auxiliary/legacy"))
samples = windows(data.frames("auxiliary_only"), length=8, stride=4)
for batch in batches(samples, 16, prepare_eyes):
    for sequence in batch:
        assert sequence.luma.shape == (8, 2, 64, 96)
```

Use [automatic dataset coverage](coverage.md) to check the session and day assignments across multiple catalogs before you count visits. Test: `test_reject_duplicate_and_shared_day`.

## Requirements

### Requirement: preserve auxiliary frame identity and uncertainty

Use `manifest.json` with a relative movie path, clip ID, group day, intent, split, time base, the SHA-256 of the movie, and `files`: the SHA-256 of each of `frames.csv`, `eyes.npy`, `quality.npz` and `mesh.npz`. The clip ID is the movie stem. Read the revised `frames.csv`, `eyes.npy`, `quality.npz` and the timestamps in `mesh.npz` beside each movie. Keep raw labels and the patch transform on each frame. The reader checks all listed checksums before it reads a clip. A checksum shows that a file changed after the manifest got its value. It does not show that the derived data agrees with the movie.

#### Scenario: process a clip with missing labels

- Given an unknown eye state and a missing patch, keep the sample in the sequence. Return the patch mask and NaN for missing iris coordinates. Keep `direction_known` separate from the blink flag.
- Return float32 luma codes divided by 255 in time, right and left eye, row and column order. Keep the original transfer function. Times are relative to the anchor in seconds. The first frame of a stream has no previous interval.
- Test: `test_sequences`

#### Scenario: use reviewed iris centers as auxiliary targets

- To apply a review, put the rows for one clip in `centers.csv` beside its movie. Add the SHA-256 of this file to the `files` object for that clip. The reader uses only files in the manifest. Keep the header in this order: `session,frame,seconds,right_action,right_iris_x,right_iris_y,left_action,left_iris_x,left_iris_y`.
- Use the clip ID, the zero-based frame index and the presentation time in seconds. Reject duplicate frames, incorrect identity, time errors above one microsecond, invalid actions and invalid coordinates.
- Both `keep` (confirmed detector center) and `replace` (manual center) supply source pixel coordinates. Invert the patch transform for each eye. Subtract (47.5, 31.5) from the patch coordinates and divide by 64. Reject a missing patch, a singular transform or a center outside the patch. For `exclude`, leave both fields empty.
- Keep raw labels in the frame and the review row in `labels["iris_review"]`. Use `prepare_eyes` to get the effective `iris_uv` targets. Use `iris_valid` for the iris loss and `valid` for the pixels. An excluded eye has a false iris mask and NaN coordinates. A blink, blink transition or sustained narrowing blocks both centers. Keep the frames in the window.
- Set `direction_known` to false for reviewed frames. The review does not verify the original direction. Other frames retain the original targets. The split remains `auxiliary_only`.
- Tests: `test_review_targets`, `test_review_damage`, `test_review_integrity`

#### Scenario: reject inconsistent sources

- Reject a changed movie, a changed derived file, a manifest without the four derived checksums, mismatched timestamps, missing rows, invalid masks, invalid shapes, path traversal or promotion of an auxiliary clip to training.
- Reject two clips in one directory. The arrays and labels beside a movie have no clip name, so the second clip would read the files of the first.
- Tests: `test_damage`, `test_shared_directory`

### Requirement: verify recorder input

#### Scenario: read a complete recording

- Check index structure, byte ranges and the end checksum before iteration. Check each frame hash before delivery. Read raw or LZFSE planes. Keep Y and interleaved CbCr as separate arrays. Preserve the high bits of ten-bit samples. Keep color attachments and effects.
- For [guided sessions](scenarios.md), set the stream intent from the plan. Reject a different catalog intent or split. Set `scenario_step` from the confirmed onset up to the stop decision, with the end excluded. Use null between steps. A neutral step has no `shown_at_pts` target. Tests: `test_guided_fixations`, `test_eyelid_interval`, `test_neutral_task`. For a repeat, use the local target index. Only the plan maps this index to the original step. Ignore the [recording report](recording-report.md) when you read labels.
- Expose the target log on the source. Use `shown_at_pts` for the target on the display at the camera presentation timestamp. The interval includes the confirmed show and excludes the confirmed removal. The frame carries no answer. A target still visible after a key press cannot supply a fixation label. See [fixations](fixations.md) and tests `test_targets` and `test_display_delay_and_key_cutoff`.
- Tests: `test_drop_and_planes`, `test_compressed_plane`, `test_targets`, `test_invalid_stream`

#### Scenario: collect one camera at a time

- Load a training catalog of separate single-camera sessions on the same day. Accept a change of camera and a return to the first camera. Keep each window inside one session.
- Test: `test_sequential_camera_sessions`

#### Scenario: exclude a paired display from a manual catalog

Select the camera directory of a [paired recording](screen-recording.md). Reject a directory inside a stream with its own index, even if the operator changed the name of the display directory. Accept a single stream named `display` in any letter case only if its index binds verified camera metadata. Test `test_screen_is_not_a_camera` checks the camera, its display, a renamed child and a separate display directory.

#### Scenario: keep sessions together

- Check all three group ends against the manifest. Reject missing or changed streams, drops in a group, duplicate streams and conflicting session or day assignments. Never join cameras into one sequence.
- Treat a single stream named `a`, `b` or `c` as an independent camera only if its index binds verified camera metadata and no group manifest exists. Reject a partial group. Tests include `test_short_camera_name` and `test_unbound_group_member`.
- Tests: `test_group`, `test_split_leak`, `test_day_leak`. CI also reads the streams from `--synthetic-rig`.

### Requirement: form causal windows

#### Scenario: start fresh after a discontinuity

- Reset on a new stream, a drop, a format change, a change in camera effects, a repeated timestamp or a gap. Honor explicit gaps. Compare each positive interval with the smaller of 100 ms and 1.6 times the upper median of up to 15 preceding intervals since the last reset. Start with 100 ms. Allow 1 ns for rounding. Use the same rule in the player. See `test_causal_cadence` and `test_effect_change_starts_window`.
- Retain the actual interval and preceding drop times and reasons. Keep only complete windows. Start the stride again at each reset. Each window has a deterministic random generator for a given seed, epoch and anchor. Apply a transform consistently across the window.
- Tests: `test_sequences`, `test_invalid_window`, `test_drop_and_planes`, `test_group`

## Requirement: use auxiliary geometry in training

### Scenario: keep missing observations in sequence

`eyelevel_data.normalization.auxiliary_warps(source.read(), camera)` yields one frame and its [normalization](normalization.md) transform or `None` for each observation. Supply one camera for the displayed frame of one stream. The patch midpoint maps to the midpoint of the two corners. The transform can project points or sample an independently decoded, matching full sRGB frame. The eye patches alone cannot supply a face image. `test_sequence_preserves_loss_and_resets` checks the sequence contract.

## Requirement: attach blink detections

### Scenario: preserve the reference labels

Join the [detector output](blinks.md) before window selection. Keep the result in `blink_detection` and keep all source labels. Reject a different session, camera, index or rational presentation time. See `test_blink_window` and `test_invalid_blink_row`.

## Requirement: use measured iris positions

### Scenario: keep estimates separate from references

Join the [iris detector](irises.md) output from the player before window selection. Keep the original label mask and the detector mask separate. The tests `test_packet_excludes_labels` and `test_project_and_mask` check the inputs and the sequence output.

## Requirement: keep windows inside a continuous eye track

### Scenario: read the tracking output of the player

Attach the [tracking records](tracking.md) in frame order. Retain each missing observation. Reset the window on loss and acquisition. Keep track boundaries separate from source resets. In `test_join_order`, both orders of the blink and tracking readers preserve a blink across track loss. The tests `test_tracking_windows` and `test_tracking_identity` check window boundaries and frame identity.

## Requirement: attach frame reliability

### Scenario: retain difficult examples

Use the [reliability reader](reliability.md#requirement-preserve-training-references) before window selection. `test_reliability_masks` checks the advisory masks and the original reference labels.

## Requirement: preserve the recorded camera

### Scenario: move a stream and check its identity

In `test_moved_camera_and_catalog_tamper`, verify the [camera file](recorder.md#format) with the index. Retain it in `Source.metadata` and in the camera label of each frame. Use its key for the stream and detector joins. Check the catalog day and nominal rate and any declared selector, format and plan against the recording. Streams without a camera file have only a directory label. They cannot supply a measured lens. Use `profile_camera` with the decoded profile and the recorded mode to get the Python normalization camera.

### Scenario: read a spatial camera setup

When camera metadata contains a [camera placement](camera-placement.md), check the label, source, coordinates and angles. Keep those values with the camera metadata. They cannot establish the direction of gaze. Test: `test_validate_placement`.

### Scenario: read compressed planes on Linux

On macOS use the system Compression library. On Linux install the shared library from [Apple LZFSE](https://github.com/lzfse/lzfse) and make liblzfse.so available to the system loader. The library is required only for compressed planes. Use a destination with one byte more than the expected plane length. Reject a different decoded length, a damaged stream or a digest mismatch. Test `test_compressed_plane` uses the same macOS-encoded bytes on both systems. This support does not authorize transfer of recordings to another system.

The [Linux dataset workflow](../../.github/workflows/linux.yml) verifies the source archive checksum and builds the pinned shared library. Run the Training tests with that library. In `test_compressed_plane`, decode compressed luma and uncompressed chroma. Compare both planes with the original bytes. Verify the frame digest and reject a changed chroma byte even if the compressed plane is intact.
