# Frame reliability

## Intent

Identify unreliable measurements in local video before experiments with eye controls. Show the reason for each decision. Keep evidence for each eye and for the complete frame. See [Architecture, section 7](../ARCHITECTURE.md#7-tracking-and-the-control-estimator).

The [recording wizard](recording-wizard.md) also uses the eye signal checks on the center of each normalized iris patch. This preview has no tracking verdict. Test: `WizardTests.diagnostics`.

The [player comparison](player.md#requirement-compare-eye-detectors-on-one-source-frame) reports distances separately. A missing pair does not change a reliability decision.

## Invariants

- Use the [recorded camera key](recorder.md#format) for detector rows when present. A directory change keeps the same identity.

- Use only the current and earlier frames. Keep the previous valid observation and a recovery counter. Reset at a seek, a change of input or mode, a gap or a new track.
- Use the [tracker](tracking.md) without feedback from this check. Never infer an iris position from a missing observation. A real blink can have valid geometry and no visible irises.
- Keep each frame, its time and its external labels. Never use the decision to change evaluation groups, bypass correction or remove difficult examples.
- Keep all pixels local. The output contains numbers and states. Do not commit the output.

## Non-goals

The detector uses heuristic limits. It cannot identify an object that covers the eye, prove a person's identity or certify control validity for a trained generator. The current-frame Vision check adds offline work. It does not measure the live budget or change the virtual camera.

## Operation

Select **Frame reliability** in the [player](player.md) or under Detectors in the [main window](workspace.md). Read the frame decision, reasons, lid phase and difference between the tracked and current Vision anchors. The difference is the larger eye error divided by the tracked anchor span. The eye rows show iris state, mean luma, contrast, detail and issues. The track panel gives the loss reason. The source and the crop remain available for inspection when tracking succeeds. Scan quality in the inspector uses a separate sequential pass and keeps the last complete result when canceled. See [frame review](player.md#requirement-review-individual-frames-and-intervals).

Run the host with `--check-reliability [--stream] [--sample] [--frames] <path> ...`. The input and sampling rules are the same as for [tracking](tracking.md#operation). The summary counts each frame once per verdict. One frame can have several issues. Count tracker requests and current comparisons separately. The extra comparison uses Vision revision 3 on each source frame with a tracked crop.

Use `--frames` for version 2 JSON lines with the tracking row and a reliability object. Use an ignored local directory. Each report includes the verdict, faults, warnings and blink phase. For a usable crop it also includes coverage, face count and one record per eye. The anchor difference is absent when the contours are missing or ambiguous. The local iris flag requires a visible fit without eye issues. Check the frame verdict separately.

## Requirement: distinguish loss from uncertain measurements

### Scenario: lose the track or find a conflicting face

`ReliabilityTests.rejectConflictsAndWaitForRecovery` checks the decision and recovery. A fault makes the frame **Unreliable** immediately. Faults include loss, missing crop, multiple faces in the comparison, anchor difference of at least 12 percent or an invalid eye region. Do not run the iris detector on conflicting positions. After a fault, acquisition or gap, require two consecutive observations without issues to return to **Reliable**. A warning interrupts this count.

`ReliabilityTests.inspectBlankSource` checks dark, bright and uniform inputs. On loss, inspect scene brightness and variation on a small copy of the source. Do not report eye measurements. Run `--check-reliability` on the synthetic recorder stream to check the complete path without a face.

### Scenario: inspect uncertain motion and lighting

`ReliabilityTests.blurAndExposureStep` and `ReliabilityTests.clippedExposureAndMissingPixels` check the eye regions. Use a 56 by 30 pixel rectangle at each measured center in the binocular crop. Reject missing pixels, extreme exposure and insufficient contrast. Measure contrast as the standard deviation of luma. Measure detail as the root mean square of the four-neighbor Laplacian. Low detail and a sudden change of brightness give warnings. Do not compare brightness across a gap.

A warning without a fault gives **Review**. Check for weak motion support, large prediction error, drift, a keyframe match without landmark confirmation, incomplete crop coverage, unavailable landmarks, uncertain lids and weak iris support. Without faults or warnings the frame is **Reliable**.

### Scenario: blink with good tracking

`ReliabilityTests.closedLidsPreserveFrame` checks that closure alone does not invalidate the frame. Keep the [iris detector](irises.md) state for each eye. Mark both iris observations unavailable during closure. Report asymmetric or prolonged closure for review.

### Scenario: inspect a lateral arc near an eye corner

In `ReliabilityTests.clippedIrisNeedsReview`, check the raw and filtered iris circles. If either circle has less than three patch pixels between a lateral edge and an eye corner along the eye axis, the outer contrast sample can be outside the eye. Keep the visible measurement for inspection. Set `clippedIris` and clear the validity flag for the affected eye. The v2 reader checks this warning in `test_clipped_iris_masks_only_one_eye`.

### Scenario: reject conflicting iris measurements

In `ReliabilityTests.conflictingIrisesNeedReview`, compare visible fits in the two aligned patches. Use the smaller radius as the unit. Flag both observations if the center difference exceeds 0.75 units horizontally or 0.4 vertically, or if the radii differ by more than 0.35 units. During reopening flag each visible fit. Keep the measurements for inspection. Set the eye warning `irisConflict` and clear the affected iris validity flags. The v2 reader checks the flags in `test_iris_conflict_masks`.

In `ReliabilityTests.sourceScaleConflict`, also compare dimensions in the source image. When one corner span exceeds the other by more than 8 percent and the larger source radius exceeds the smaller by more than 15 percent, flag both fits with `irisConflict`. Independent normalization can hide this disagreement.

### Scenario: inspect the first observation after reopening

In `ReliabilityTests.firstFrameAfterReopening`, keep each visible fit on the frame immediately after a reopening phase. Set its `settlingIris` warning and clear its iris validity flag. Clear this history on a fault, a gap or a new track. The Training reader checks the interval in `test_iris_settling_interval`.

## Requirement: preserve training references

### Scenario: join an entire stream

Pass complete unsampled output to `eyelevel_data.reliability.with_reliability(frames, rows)`. Consume the iterator to check both lengths. Apply window selection after the join. Use `prepare_reliability(window)` to get three frame masks, local iris flags in time and right/left order, and the observations. The signal tuple contains mean, contrast, detail and the fractions of dark and bright pixels. Preserve the tracking resets. A review decision by itself does not split a window.

`test_reliability_masks`, `test_invalid_reliability` and `test_reliability_identity_and_loss` check frame identity, label preservation, masks, invalid values and contradictory loss records.

## Requirement: check tracking without a second landmark request

### Scenario: measure only the track and the crop

Select **Tracking quality** or add `--stream` to the check. Assess motion, geometry, coverage and eye pixels. Omit the current Vision comparison. Show that iris and lid measurements are unavailable. The verdict applies only to the measured signals. Use the `geometryQuality` field for this result. The full report reader requires `reliability`. See `ReliabilityTests.geometryOnly`.

### Scenario: reject conflicting reports

In `test_invalid_reliability` and `test_premature_recovery`, reject a verdict that conflicts with coverage, eye measurements, lid state, landmark disagreement or the two clean frames required for recovery.
