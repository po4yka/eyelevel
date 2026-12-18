# Camera calibration

## Intent

A [camera placement](camera-placement.md) records the location and orientation separately from lens calibration. The optional camera position label in [recording metadata](recorder.md) describes the placement. A label cannot supply a lens profile or measured screen corners. Check both after a move.

Measure one lens in the pixel grid of one [recorded camera mode](recorder.md#format). Use the same profile in the player and in Training. Keep recordings, marks and profiles under local `data/`.

The [display recording](screen-recording.md) in camera metadata is separate from the lens profile. Use only camera frames for lens measurements.

## Invariants

- Use the [normalization](normalization.md) convention. The first pixel center is (0.5, 0.5). Do not rotate, mirror or resize the stored grid.
- Use a flat pattern with square cells. Keep the camera, zoom and focus fixed. Move the board. Do not use a gaze evaluator or a final test session to fit a lens.
- Select the views, the fit group and the maximum error per view before calibration. Retain every selected view. Only the board pose can change during the check on held-out views.

## Non-goals

The tool does not measure the actual zoom setting, lens motion, hardware intrinsics, display pose or eye position. The user supplies the zoom setting and any display measurements. The lens fit does not measure gaze accuracy. It supplies the camera calibration part of a device profile. The noise profile and the fast arrangement procedure are separate work.

## Operation

Build and install the current host. Disable automatic framing and video effects. Use the device ID and format index from `--list-cameras`. Confirm the zoom setting on the device. Use `fixed` only for a fixed lens without digital zoom. Set ID, FORMAT and ZOOM before this example. This command starts a physical recording. Keep the board still for a short interval at each pose. Use tilts about both axes. Cover the center and the edges.

```sh
mkdir -p data
open -n -W --stdout "$PWD/data/board.log" -a /Applications/Eyelevel.app --args --record "$PWD/data/board" 45 --camera "$ID" --format "$FORMAT" --zoom-setting "$ZOOM"
```

Check for PASS. Set STREAM to the absolute stream path in the log. Read `sessionID` from its `camera.json`. Inspect the recording in the local player. Create `data/marks.json` with the session ID, the number of internal intersections across and down, the measured square side in millimeters and the zero-based frame indexes. Replace the example values. The first `trainViews` entries supply the lens fit. The other entries check it.

```json
{"sessionID":"REPLACE","columns":9,"rows":6,"squareMM":25,"trainViews":6,"views":[{"frame":60},{"frame":180},{"frame":300},{"frame":420},{"frame":540},{"frame":660},{"frame":780},{"frame":900}]}
```

Use 6 to 24 different frames in increasing order. Use at least four fit views and two check views. Each axis needs at least three inner corners. The grid can have up to 120 points. Set LIMIT to the maximum permitted RMS in pixels for each view. The tool does not set a product acceptance limit.

```sh
cd Training
uv run --locked python -m eyelevel_data.calibration "$STREAM" ../data/marks.json ../data/lens.json --max-rms "$LIMIT"
```

Click the four extreme **inner** intersections in this order — top left, top right, bottom right, bottom left. Check that each cyan circle is on the correct intersection. Use Reset to correct the marks. Accept the view or cancel the fit. For a run without a window, supply `"corners":[[x1,y1],[x2,y2],[x3,y3],[x4,y4]]` in each view. The output includes the clicks. Copy its `views` to the marks file to repeat the fit. The tool never overwrites a profile.

Use the same ID, FORMAT and ZOOM for the next recording. Supply `--camera-profile` with an absolute local path and `--zoom-setting` on every use. The [gaze command](fixations.md) accepts both options. A change of lens, crop, focus, zoom or automatic framing can invalidate the calibration. Repeat the pattern recording after a change.

## Requirement: fit and check one lens

### Scenario: recover a known lens

In `test_calibration_accuracy`, recover the focal lengths, principal point and distortion from known projections. Initialize a zero-skew pinhole camera from planar homographies. Refine the lens and board poses by damped least squares. Report the RMS pixel distance for each view and for each group. Reject an excessive error on a held-out view. In `test_degenerate_calibration`, reject duplicate views and a fit without sufficient tilt.

### Scenario: use actual stored planes

In `test_board_refinement` and `test_rendered_recording`, verify the recording and all pixels, interpolate the lattice from four marks and refine the intersections from local luma gradients. Reject missing contrast, damage and a failed fit. Store the source UUID, index digest, mode, board, views and residuals with the Brown-Conrady parameters. Check lens inversion across the image. Generated boards test the calculation only.

### Scenario: reuse the profile

In `CameraProfileTests.cameraModeBinding`, read a local profile and reject the wrong mode, zoom or per-view error. In `test_screen_target` and `CameraProfileTests.measuredScreen`, reject degenerate display axes and convert a fixation with the display inset to camera coordinates.

### Scenario: reject a malformed pattern digest

`CameraProfileTests.cameraModeBinding` requires exactly 64 lowercase hexadecimal characters in the pattern index digest. The recorder and the dataset reader use the same rule.

### Scenario: change the display light between sessions

Validate the lens and its projection grid once when preview starts. Compare the active video effects with the validated set on each sample. Edge Light changes the display illumination. A different Edge Light setting between recordings can use the same lens. Continue to record each effect state and reject changes during a recording. Keep the full mode check for gaze evaluation. Tests include `CameraProfileTests.screenLighting` and `test_screen_light_is_not_lens_geometry`.
