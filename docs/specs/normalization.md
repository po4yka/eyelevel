# Eye and face normalization

## Intent

Use the [local player](player.md) and the [training data](dataset.md) to inspect a normalized crop. Compare the geometry of the two implementations before training. See [Architecture, section 5.7](../ARCHITECTURE.md#57-normalized-crop-and-mirroring).

The [player comparison](player.md#requirement-compare-eye-detectors-on-one-source-frame) shows the anchors in the source image before projection into a normalized crop.

## Invariants

- Coordinates refer to the displayed, unmirrored frame after track rotation. The origin is the upper left edge. X points right, Y points down and Z points into the scene. The first pixel center is at (0.5, 0.5).
- The anchor of each eye is the midpoint of the two lid corners. Sort the anchors from image left to image right. Do not use the iris center, pupil, eye opening or gaze label for alignment.
- Use one inverse sampling step from the original frame. Zero alpha identifies missing pixels. It is not an edit mask.
- Do not reuse a crop after a lost detection. Never send a frame to the virtual camera or store it in a diagnostic log.

## Non-goals

This offline prototype uses the current Vision observation. It does not implement the live predictor in Architecture section 7.2. It cannot recover personal eye rotation centers, metric distance or a frontal view of an occluded face. It retains yaw, pitch, expression and gaze. The virtual camera settings are experimental. The training camera decision in the roadmap remains open.

## Operation

Select **Normalize eyes** or **Normalize face** in the [player](player.md) or under Detectors in the [main window](workspace.md). The green boundary on the source shows the inverse projection of the crop. Yellow lines show the Vision contours. Cyan labels are independent auxiliary estimates. The output shows the percentage of valid pixels. Roll and span come from the current observation. Offset is the larger distance between an observed anchor and its reference position in output pixels. Turn off **Stabilize** to inspect one observation at a time. A pinned source frame appears only in Source. The normalized view keeps the crop of the current frame.

Use **Lens profile** to select a local JSON file. Supply the intrinsics for the displayed size and orientation. Use the Brown-Conrady model with radial coefficients k1, k2, k3 and tangential coefficients p1, p2. The following example is synthetic.

```json
{"width":640,"height":480,"fx":520,"fy":510,"cx":313,"cy":244,"k1":-0.17,"k2":0.035,"k3":0.001,"p1":0.002,"p2":-0.003}
```

A new source clears the manual selection. A [recorded calibration](camera-calibration.md) takes precedence. Reject an override or a manual profile for a different recorded mode. Without a profile, estimate both focal lengths as the longer image dimension. Use the frame center and zero distortion. The player identifies this estimate. Do not use it as measured calibration.

Run the host executable with `--check-normalization [--profile file.json] [--all] <path> ...`. The default check samples short sequences at the start, middle, end, the first two blink starts and the first two gaps in time order. Use `--all` for every frame. Each mode reports the valid count, minimum coverage, largest offset and maximum coordinate round-trip error. A source with no valid face fails the check. Coordinate error excludes resampling, detection and calibration error.

## Requirement: map stable anchors to a virtual camera

Invert lens distortion on the two physical camera rays. Assume equal distance to both anchors. The normalized sum of the unit rays gives the forward axis. Their normalized difference gives the right axis. The cross product of forward and right gives the down axis. Rotate directions with this orthonormal basis. Never apply depth scaling to directions.

For an angle θ between the rays, use the effective focal length `span / (2 tan(θ/2))`. This combines virtual focal length and distance scaling. The eye view uses a 256 × 128 canvas, a midpoint at (128, 64) and a span of 120 pixels. The face view uses a 256 × 256 canvas, a midpoint at (128, 96) and a span of 88 pixels.

### Scenario: compare Swift and NumPy

`NormalizationTests.trainingReference` and `test_swift_reference` check the same off-axis points, nonzero roll, unequal focal lengths, lens distortion and direction. `NormalizationTests.projectedAnchorsAndInverse` checks both views, the rotation and the inverse map.

### Scenario: sample an image

`NormalizationTests.metalUsesPhysicalCoordinates` checks a synthetic coordinate ramp against the inverse projection and checks partial coverage. `test_coverage_and_orientation` checks the NumPy sampler and its mask. These checks do not certify the complete composite against [Requirements, section 4.2](../REQUIREMENTS.md#42-rules).

## Requirement: keep observations separate across losses

The optional filter uses only the last accepted anchor pair and the current observation. Its cutoff increases with relative motion. Reset on a discontinuity, large jump, profile change, loss, or a time interval outside (0, 0.1] seconds.

### Scenario: blink, tracking loss and seek

`NormalizationTests.blinkAndTrackingLoss` checks the corner positions with open and closed lids and the filter reset. `test_sequence_preserves_loss_and_resets` retains each frame and yields no transform for a missing observation. `NormalizationTests.rejectInvalidGeometry` and `test_reject_invalid_geometry` check invalid intrinsics, missing contours and invalid anchors.
