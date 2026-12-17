# Independent tracker evaluation

## Intent

Measure [eye tracking](tracking.md) and [iris detection](irises.md) against manual observations. Measure screen gaze on recordings that the fitting step never uses. Keep these two experiments separate. A small difference between prediction and measurement can hide an error in both.

## Invariants

- Use one physical camera per session. Use local catalogs and a trusted host build. Do not open a camera during evaluation.
- Select frames and timing rules before inspection. Do not supply reference marks to a detector. Do not replace a difficult frame with a different frame.
- Use measurements from the same session, camera, frame and presentation time. Keep missing estimates in the coverage denominator. A null metric means no measurement.
- Keep the final test separate. Do not use the evaluator for model selection or to tune the source estimator.

## Non-goals

This check does not certify the direction of generated video. It cannot measure a personal 3D eye origin or compensate for head motion. A manual mark has operator error. A correct arrow answer cannot prove continuous fixation.

## Operation

Run from Training. Use the local Debug host from [the fixation instructions](fixations.md#record-and-measure). Supply `--host PATH` to select another build. Set the shell variables below to the paths of separate single-session catalogs. Use a new file under an existing local data directory for each optional `--output`. Without that option the command prints JSON. Keep all results local.

### Manual landmarks

Select a validation or evaluator recording as REVIEW. Include occlusions and blinks when possible. Choose the stride before you inspect the images. A stride of one marks every frame.

```sh
uv run --locked python -m eyelevel_data.tracker_eval label "$REVIEW" --stride 30
uv run --locked python -m eyelevel_data.tracker_eval anchors "$REVIEW" --output ../data/anchors.json
```

Start with the person's right eye on the left of the unmirrored image. Click near the eye to enlarge it. Mark the two lid corners from left to right. Mark the iris center and select Open. For a closed eye, mark only the corners and select Closed. Select Occluded or Uncertain if the landmarks cannot be verified. Use Reset to repeat an eye. Escape cancels the review and removes its incomplete file.

The reviewer writes `eye-references.jsonl` beside the catalog. Use a separate directory for each recording. The command never overwrites a completed file. Each row binds the marks to the source frame and its pixel digest. The end record gives the frame count and the SHA-256 of the preceding lines.

### Held-out direction

Use a fixed-head training session as TRAIN. Use evaluator sessions on other days as EVAL1 and EVAL2. Supply one or more evaluation catalogs. Use the same camera, format, arrangement and seat. Select `--settle` and `--timing-margin-ms` before the run. For the second command reserve a separate fine evaluator session as FINE. Use the [six measured geometry values](fixations.md#record-and-measure) for angular estimates.

```sh
uv run --locked python -m eyelevel_data.tracker_eval gaze "$TRAIN" "$EVAL1" "$EVAL2" --output ../data/gaze.json
uv run --locked python -m eyelevel_data.tracker_eval gaze "$FINE" "$EVAL1" --instrument --geometry-mm "$WIDTH" "$HEIGHT" "$DISTANCE" "$X" "$Y" "$IPD" --output ../data/instrument.json
```

The evaluation and [dataset coverage](coverage.md) commands use the same private file writer. They reject an existing output file. Test: `test_private_result`.

## Requirement: compare with external landmarks

### Scenario: check a blind review

Show only source luma and the operator's marks. Require both eyes at each scheduled frame from index zero. Reject an invalid corner order, a point outside the frame, a missing row, a changed digest or a different frame. Tests: `test_review_schedule`, `test_bad_landmarks`, `test_private_result`.

### Scenario: count errors and losses

Use the midpoint between the two corners as the anchor. Report median and p95 distances in source pixels and anchor error divided by manual eye width. Exclude acquisition copies from prediction error. Compare iris centers on open eyes. Count visible estimates on closed and occluded eyes separately. Report uncertain counts. Use every frame for availability, loss reasons, time to first acquisition and time from first loss to recovery. A gap ends a pending loss without a recovery time. Tests: `test_manual_error_and_recovery`, `test_blind_anchor_pipeline`.

## Requirement: separate fit and measurement

### Scenario: freeze the mapping

Fit one affine map per eye before evaluation. Reject a shared fit day, duplicate session, incompatible setup, synthetic recording or final test. The source check uses training fixations. Instrument mode fits a separate map on fine evaluator targets only. Test it on other evaluator days. Tests: `test_multi_day`, `test_instrument_isolation`.

### Scenario: report error with coverage

Use the [fixation intervals](fixations.md). Report both eyes and the larger paired error, per session, position and instructed head pose. Include per-fixation paired results and a frame-weighted pooled report. Report signed pixel bias as estimate minus target. Report the population standard deviation within each fixation with at least two observations. Keep missing eyes and entire missed groups visible. Head poses are instructions. Use those groups to inspect sensitivity to head motion.

Instrument mode compares each measured component with the half-budget rule in [REQUIREMENTS section 4.2](../REQUIREMENTS.md#42-rules). A result within budget is a diagnostic for that group only. Inspect each target and the unverified counts. Without measured geometry, angular components remain unmeasured. Tests: `test_instrument_components`, `test_multi_day`.
