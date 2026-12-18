# Iris position detector

## Intent

Locate each iris from eye pixels. Show the measured position in the [player](player.md) and read the same positions in [Training](dataset.md). Keep the result separate from the auxiliary reference.

The [player comparison](player.md#requirement-compare-eye-detectors-on-one-source-frame) uses the fitted center in source coordinates. It reports the Vision pupil separately.

[Live gaze](live-gaze.md) uses the same patch geometry, blink state and filtered fit. It supplies capture times and loss indicators directly.

## Invariants

- Use the [recorded camera key](recorder.md#format) for detector rows when present. A directory change keeps the same identity. Use the recorded lens for normalized iris positions.

- Use one unmirrored source in display orientation. Image left is the person's right eye. The source origin is the upper left edge. X increases to the right and Y increases down.
- Use eye corners for alignment. Do not pass iris labels, blink labels, gaze categories or target positions into the detector.
- Use only current and earlier frames. A missing estimate has no coordinates. Never copy the last position through loss or use the other eye to fill a gap.
- All images stay local. The host accepts one patch pair at a time. The output contains numbers and states only.

## Non-goals

The circle approximates the visible iris boundary. A highlight, external occlusion, eyelid, lens reflection or large gaze angle can change the fit. The quality score measures edge support. It is not a calibrated probability. The detector does not infer a gaze target, measure rotation in degrees or change the camera output. It does not establish the jitter criterion in [Requirements](../REQUIREMENTS.md).

## Operation

Select **Iris detector** in the [player](player.md) or under Detectors in the [main window](workspace.md). Vision must find one face with two eye contours. The player measures the width and opening of each eye. The magnified views follow the corners. Green circles show the fitted radius and crosses show the filtered center. Yellow outlines show the eye contours. Use **Labels** to compare with cyan auxiliary estimates. The panel shows the source center and radius in pixels, quality Q and the relative coordinates u and v. A missing eye has a state instead of coordinates. Use the player bookmarks to return to the same frame after changing the detector mode.

Run the host executable with `--check-irises [--sample] [--frames] <path> ...`. Supply movie files or recorder stream directories. The default scan covers all frames. The sample uses five evenly spaced groups of up to twelve consecutive frames. Overlapping groups share frames. Each file has a separate summary. Use `--frames` to write one JSON object per selected frame instead. Keep this output in a local ignored directory.

When one face has usable eye corners and a nose contour, the player includes `irises.head`. Its six values are the horizontal and vertical displacement of the nose contour mean from the eye midpoint in the eye basis divided by the eye span, the midpoint coordinates divided by image width and height, the natural logarithm of span divided by image width, and clockwise roll in radians. Use the same unmirrored image and observation as the iris fit. Omit the vector on loss. Tests include `LiveGazeTests.headGeometry` and `test_head_rows`.

Each row contains version 2, the session, camera, index, presentation time (pts divided by scale) and irises. Each eye has a reading and, when available, the source center, radius and projected center in the [normalized binocular crop](normalization.md). The projection uses the estimated lens and current anchors. The reading has a state, raw fit, filtered fit and optional displacement in eye widths since the previous frame.

From Training, run the following command with a trusted local build of Eyelevel.

```sh
uv run python -m eyelevel_data.irises --host /path/to/Eyelevel.app/Contents/MacOS/Eyelevel --auxiliary ../data/auxiliary/legacy
```

Use `--session` to select one clip. The default check verifies the movie hash and reads the player output. Add `--compare-patches` to compare it with a separate estimate from stored patches. Only this diagnostic path bypasses Vision. The two paths can differ because they use different eye contours and image samples.

## Requirement: measure the center and radius

### Scenario: recover a partly visible iris

`IrisTests.recoverArcs` checks different positions with a reflection and covered upper and lower arcs. Search for opposed intensity gradients on the two sides of a circle. Limit the contribution of each sample. Give the weaker lateral arc more weight to reduce one-sided fits. Refine the strongest candidate with a local weighted fit. Use the change in width between rows to estimate the vertical position. Retain fractional coordinates.

`IrisTests.sourceCoordinates` checks the conversion to the displayed image. Each patch has 96 columns and 64 rows. Pixel centers have integer indices. Subtract (47.5, 31.5) and divide by 64 to get (u, v) in eye widths from the corner midpoint. Both eyes use the same signs.

### Scenario: distinguish two competing arcs

In `IrisTests.rejectBrightDistractor`, locate the darker iris on either side of a brighter circular feature. Compare the mean luma of an 11 by 7 pixel region with the darkest region in the same band. Exclude saturated highlights from this mean. Require at least 55 samples below 247. Check the contrast inside and outside both arcs. Favor a radius near 15 patch pixels when the scores are close. Keep the full radius search range. Limit quality to the evidence from the edges. Reject competing peaks with similar support at distinct positions. See `IrisRobustnessTests.rejectAmbiguousArcs`.

### Scenario: follow vertical gaze behind fixed lids

Search the band of the current opening. Refine the left and right transitions separately on each row. Verify the luma difference on both sides of each transition. Use the median midpoint of the horizontal chords for the horizontal center. For a circle, the square of the half width plus the square of the row coordinate varies linearly with the row coordinate. Half the slope gives the vertical center. Use the median slope from separated rows and the median distance to the center for the radius. `IrisRobustnessTests.verticalGaze`, `dimArcs` and `noisyGazeSweep` move a synthetic iris behind fixed lids with a highlight, a lighting gradient or noise.

### Scenario: reject a straight edge pair

Require at least five aligned chords across at least six row intervals. Check that the middle chords are wider than an interpolation between the outer groups. Require at least two thirds of the aligned chords to agree with the radius within 1.1 patch pixels. Report weak support if the checks fail. See `IrisRobustnessTests.rejectParallelEdges` and `noisyDistractors`.

### Scenario: refine an off-axis center

In `IrisTests.refineForeshortenedEye`, compare the two corner spans in source pixels before normalization. Apply a horizontal adjustment only to the narrower eye. Increase the weight from zero at a span ratio of 1.06 to one at 1.12. Require a center toward the outer corner and a brighter region on the nasal side. Compare nine rows at 1.2 fitted radii on each side. Limit the adjustment to three patch pixels and the positive difference between 16 pixels and this eye’s fitted radius. Keep the measured height and radius. Check the adjusted center against the current lid contour before filtering. Do not adjust a pair with a missing span or a stored patch without source geometry.

### Scenario: suppress invalid measurements

`IrisTests.rejectWeakEyes` and `IrisTests.motionAndReset` check contrast, loss of one eye, a blink, motion, a seek and a gap. The states are missing, blink, narrow, weak and visible. Use the [blink detector](blinks.md) to suppress bilateral closure. Also reject a narrow opening or weak edge support for each eye. Filter position and radius with a larger response to fast motion. Reset at a stream change, discontinuity or loss. The first estimate after a reset has no motion.

In `IrisRobustnessTests.rejectInvalidVisionOpening`, exclude a Vision contour above the opening limit of the [blink detector](blinks.md). Keep the other eye available for a separate measurement.

### Scenario: check the current eyelid boundary

In `IrisTests.rejectFitBeyondLids`, intersect the vertical line through the center with the measured eyelid contour in patch coordinates. Reject a raw fit outside the opening. If only the filtered fit is outside, restart with the current raw fit and omit motion. Stored patches have no contour. In `IrisTests.narrowReopeningDoesNotRestoreFit`, wait for an opening of at least 0.22 eye widths during reopening.

## Requirement: prepare sequences and compare positions

### Scenario: process a window

Pass all lines from `--check-irises --frames` to `eyelevel_data.irises.with_irises(frames, rows)` before `windows`. Use `prepare_irises(window)` afterwards. In `test_player_iris_rows`, preserve the source center and radius from the player. Reject a different frame or a visible iris during closure.

For the diagnostic comparison only, use `with_patch_irises(frames, host)`. The host reads a little-endian time in seconds (float64), two opening ratios (float32, negative for missing), a reset byte and two row-major uint8 patches through `--check-irises --patches`. The frame labels must have both opening ratio columns: `test_packet_excludes_labels`. It returns one JSON line per request. The loader keeps source labels and adds `iris_detection`. Arrays start with time and eye in right, left order. The arrays xy, uv, raw_uv and motion have a final axis of length two. Missing values are NaN. Use valid for the center and check motion separately.

`test_packet_excludes_labels`, `test_project_and_mask` and `test_invalid_iris_reply` check the detector inputs, the transform, the mask and invalid results.

### Scenario: report agreement

`test_missing_reference_denominator` checks that a failed detection cannot remove a reliable reference. Count all visible estimates, all reliable references and the intersection by eye and frame. For the intersection, divide the center distance by the reference iris diameter. Report the median and 90th percentile. The Training report also counts estimates during labeled blinks. Auxiliary agreement is a diagnostic. It does not measure independent accuracy.
