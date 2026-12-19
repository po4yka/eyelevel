# Independent tracker evaluation

## Intent

Measure [eye tracking](tracking.md) and [iris detection](irises.md) against manual observations. Measure screen gaze on recordings that the fitting step never uses. Keep these two experiments separate. A small difference between prediction and measurement can hide an error in both.

The [gaze calibration wizard](gaze-calibration.md) can save a fixed map before the evaluation day. Use the gaze command with `--profile` to reuse it. The `verify-map` command checks a personal profile for [live gaze](live-gaze.md). It reads no evaluation sessions and reports no accuracy.

Select [Export accuracy](report-export.md) to save the summaries and target maps.

## Invariants

- Use one physical camera per session. Use local catalogs and a trusted host build. Do not open a camera during evaluation.
- Select frames and timing rules before inspection. Do not supply reference marks to a detector. Do not replace a difficult frame with a different frame.
- Use measurements from the same session, camera, frame and presentation time. Keep missing estimates in the coverage denominator. A null metric means no measurement.
- Keep the final test separate. Do not use the evaluator for model selection or to tune the source estimator.

## Non-goals

This check does not certify the direction of generated video. It cannot measure a personal 3D eye origin. Angular estimates assume the supplied viewing geometry even when the head moves. A manual mark has operator error. A correct arrow answer cannot prove continuous fixation.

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

Use a fixed-head or head movement training session as TRAIN. Use evaluator sessions on other days as EVAL1 and EVAL2. Supply one or more evaluation catalogs. Use the same camera, format, arrangement and seat. Select `--settle` and `--timing-margin-ms` before the run. For the second command reserve a separate fine evaluator session as FINE. Use the [six measured geometry values](fixations.md#record-and-measure) for angular estimates.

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

## Requirement: inspect screen gaze in Accuracy

### Scenario: find a large error or a missing measurement

Open the gaze report in [Accuracy](workspace.md#scenario-inspect-independent-accuracy). Select one evaluation session. Use the display aspect ratio and the reported target positions. The origin is the upper left corner. Do not apply the display inset again. Select both eyes or one eye. With measured geometry, start with direction error in degrees and offer the horizontal and vertical components. Without geometry, start with screen error in pixels and omit the angular controls.

Switch between median and P95. Color only the sampled positions from zero to the largest reported value for the selection. Mark missing measurements with a cross. The scale does not give a pass limit. For coverage, divide available frames by eligible frames and use the full percentage scale. A target with eligible frames and no estimate has zero coverage and no numeric error.

Select a point or choose a target from the list. Sort measured errors from high to low and coverage from low to high. Show the reported median and P95 for each eye and the larger paired error. For one eye, add the signed mean pixel bias to the target to show the mean estimate. Show the paired fixations at that target with their indices, instructed poses and available counts. Tests: `AccuracyTests.mapAndMissingTargets`, `AccuracyTests.noGeometry` and manual map selection.

### Scenario: compare sessions and poses

Use the same metric and eye for the session and pose bars. Use one scale in each comparison. Select a session bar to change the map. Inspect the session bias and within-fixation jitter for each eye. For an instrument check, inspect the component diagnostics for the selected eye at the target, session and pooled levels. Show the frame-weighted pooled result directly from the report. Do not average group percentiles.

Reject invalid coordinates, geometry, percentile order, overlapping fit and evaluation days or inconsistent group counts. Do not use a missing eye as evidence of a small error. Tests: `AccuracyTests.corruptReport`, `test_multi_day`, `test_instrument_components` and manual session comparison.

## Requirement: compare head motion compensation on independent frames

### Scenario: evaluate a head movement profile

Fit a [motion profile](gaze-calibration.md#scenario-calibrate-with-head-movement) and select an evaluator head session on another day. Open Accuracy. The report uses `head_geometry_iris_uv` and shows pooled errors for the motion map and the level-only map in `fixed_baseline`. Use the same visible eyes on the same frames for both. Include missing and out-of-range geometry in the eligible denominator. Inspect the compensated results by instructed pose. Reject a baseline with inconsistent counts. Tests include `test_compensated_profile` and `AccuracyTests.sameFrameBaseline`.

## Requirement: measure smoothing on held-out sessions

### Scenario: compare error and jitter at the same coverage

Use the personal calibration wizard or add `--stabilize balanced` or `--stabilize steady` to `tracker_eval gaze`. Run the same Swift filter as [Live Camera](live-gaze.md#requirement-stabilize-the-calibrated-screen-estimate). Start a new filter for each evaluation session. Process all frames in capture order before selecting fixation intervals. Never send target positions, answers or fixation boundaries to the filter.

Keep the original scores, target map and head comparison. Add `stabilization.mode` and `stabilization.pooled` to the report. In Accuracy, compare screen errors and within-fixation jitter on each axis. Include angular results only with measured geometry. Show the median and P95 of the per-fixation standard deviations. Keep the same eligible frames and eye availability in both groups. Reject changed coverage or an instrument run with smoothing. Tests include `test_project_before_smoothing`, `test_filtered_metrics`, `test_no_instrument_smoothing` and `AccuracyTests.smoothingComparison`.

The host command `--stabilize-gaze <mode> <width> <height>` reads one JSON object per line from standard input. Supply display pixels, capture time in seconds as `time`, a Boolean `reset` and optional `right` and `left` objects. Each eye contains a normalized screen `point` pair and iris fit `quality`. Read one output object with the available eye positions before sending another frame. This path uses no camera or video output.

Each output also includes `activity` from the [eye movement detector](gaze-events.md). Add `--events` to a personal `tracker_eval gaze` run to include the timeline without a smoothing comparison. Both smoothing modes include it automatically. Instrument evaluation rejects `--events`.

Personal replay with events or smoothing writes the [frame coordinates](gaze-maps.md) to the local report. The command rejects reports larger than the 32 MiB input limit of Accuracy. Select fewer evaluation sessions if necessary.

The [player](player-gaze.md) uses the report camera key, session identity, display dimensions and frame times to verify a recorded stream.

Use the frame coordinates to [compare gaze distribution](area-study.md) across sessions. The comparison does not change any accuracy score.

## Requirement: Check the measured viewing distance

### Scenario: The eye distance changed between days

Before processing frames, require the same recorded eye distance in all fit and evaluation sessions. Accept an absent distance only if all sessions omit it. Apply this rule to both pixel and angular reports. Evaluate different setups separately.

For an angular report, use one measured geometry. Check its eye distance against the recorded distance when available. Reject a conflict. If all recordings omit the distance, use the supplied value. `test_multi_day` checks matching, absent and conflicting distances.

## Requirement: compare tracking accuracy by camera angle and lighting

### Scenario: keep the conditions of each independent evaluation

Run a personal evaluation with one calibration placement and matching held-out placements. For another angle, fit and evaluate another profile. Keep the position, [camera placement](camera-placement.md), distance and operator lighting label of the fit and each evaluation. Include scene and face brightness means and counts from the [lighting report](lighting.md) only if its session, camera and relative stream path match. An absent or damaged summary leaves these values unavailable. Never infer the label from brightness.

Write a comparison key from the camera mode, lens profile, display identity and point geometry, fit scenario and timing settings. Store a separate digest of the optional screen corners in camera coordinates. These coordinates can change when the camera moves. Tests are `test_condition_report` and `test_condition_identity`.

### Scenario: compare independent reports

Open Accuracy and select Compare tracking conditions. Select Add reports to include more personal reports. Require matching comparison keys, cameras, fit methods, calibration scenarios, pixel dimensions and measured viewing geometry. Reject a repeated evaluation session, shared fit and evaluation days or sessions, and reports with invalid placement, split or measurement fields. Keep the existing comparison if any new file fails. For a report without a comparison key, request a new evaluation. Tests are `AccuracyTests.comparisonGuards` and `AccuracyTests.compareConditions`.

### Scenario: compare like conditions

Select a scenario, an optional head pose, an eye, a metric and a reference condition. Group sessions by camera position, exact placement and source, screen arrangement, lighting label and distance. Keep sessions with missing position or lighting separate. For Camera angle, hold lighting and recorded distance constant. For Lighting, hold position, spatial placement, screen arrangement and recorded distance constant. An unspecified distance gives no evidence that the actual distances agree. Use All conditions to inspect all groups. Use Show each session separately to inspect variation within a group.

Use original estimates. For each error metric, average the available session medians or session P95 values with equal session weights. This statistic differs from a percentile over pooled frames. For coverage, divide the total measured frames by the total eligible frames for the selected eye and pose. Use the larger eye error on paired frames. Show the number of sessions with values and the frame counts. Keep a missing metric and a difference with a missing operand unavailable. Subtract the reference value from each value. Use percentage points for coverage differences. Show the calibration day, session and lighting for each evaluation. Different profiles, days and target distributions can contribute to differences. This comparison cannot establish the cause of an error. Tests are `AccuracyTests.compareConditions` and `AccuracyTests.conditionExport`.

## Requirement: recommend a camera placement and lighting

Use only the personal reports in the current comparison. The recommendation applies to the tested setups. It does not establish a cause or predict the effect of a new placement. It does not change the calibration.

### Scenario: select a setup from repeated evaluations

Use the selected scenario, head pose, comparison axis and reference. Group all sessions for each setup even when the chart shows separate sessions. Ignore chart controls for eye, metric and statistic. Require position and lighting labels. Apply the [setup recommendation limits](../REQUIREMENTS.md#setup-recommendation-limits) to each session. If a session fails, exclude the setup and show the reason.

Use the larger eye error on each paired frame. Use direction error when the report has measured geometry. Otherwise use screen error in pixels. For each setup, take the highest session P95. Recommend the setup with the lowest such value. Show its highest session median, minimum coverage, evaluation days, session count and advantage over the next setup. Indicate when the result is preliminary. Withhold the choice for a tie or insufficient evidence. The tests are `AccuracyTests.recommendationGuardrails` and `AccuracyTests.recommendationPixels`.

### Scenario: detect different target distributions

Compare the number of visits to each target coordinate and head pose. Ignore visit order. Exclude a setup with different distributions across its sessions. If the remaining setups have different distributions, request matching targets and poses. The test is `AccuracyTests.recommendationTargets`.

### Scenario: reproduce a tested setup

Show changes in camera coordinates and angles from the reference when both placements are available. Show the recommended lighting label and the mean face brightness if available. Use this value as a visual guide. It is an image measurement, not illuminance. Offer a [new evaluation](recording-wizard.md#requirement-prepare-a-recommended-setup) for a supported scenario. The test is `AccuracyTests.recommendationHandoff`.
