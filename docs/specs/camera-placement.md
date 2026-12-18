# Camera placement profiles

## Intent

Repeat a physical camera setup across sessions. Record one angle at a time. Use the same named placement with different lighting, scenarios and days.

## Invariants

- Keep the profile in the local data folder. Store the camera key, never the device selector or a face image.
- Keep planned and operator-measured values distinct. Keep the physical location separate from head angles and the eye-to-screen distance.
- Each session and collection profile owns a copy. Changes to the saved list cannot change past sessions or a recording program.
- Keep the measured screen corners and the lens profile separate. Never derive calibration from a preset.

## Non-goals

The host cannot detect a physical move, measure the optical axis automatically or certify the accuracy of the entered values. It does not change the pixels, estimate a 3D gaze ray or train a model.

## Requirement: describe the optical center and orientation

Use the center of the active display as the origin. From the seat, positive X points right, positive Y points up and positive Z points toward the operator. Use millimeters for the optical center. With all angles zero, the lens points along positive Z. Positive yaw turns the optical axis right. Positive pitch raises it. Positive roll rotates the camera clockwise as seen from the seat. Use degrees. The direction vector is (sin yaw × cos pitch, sin pitch, cos yaw × cos pitch).

Keep the label in `position`. The optional `placement` object in camera.json contains `source` (planned or measured), `x`, `y`, `z`, `yaw`, `pitch` and `roll`. The native recorder and the [Python scenario command](scenarios.md#scenario-select-recording-sources-from-python) accept the same fields in this order. Example: `--camera-position desk --camera-placement measured,-160,15,10,15,-1,0`. Follow the [input limits](../REQUIREMENTS.md#camera-placement-inputs).

#### Scenario: plan a side view

In Record, select the camera and enter the eye-to-screen distance if known. Open Camera placement. Select a grid position or a wider side angle. Presets put the lens in the display plane and aim at the point in front of the display center at the specified distance. With no distance, use the planning default only for this calculation. Round offsets to whole millimeters. The estimated lens-to-eye distance assumes centered eyes. Never store the estimate as a measurement. Changing the viewing distance later leaves the camera in place. Select a preset again to move it. Test: `CameraPlacementTests.presetsAndCoordinates`.

#### Scenario: enter measurements

Edit the six values and confirm the measurement switch only for known values. A numeric edit resets the switch. Select Apply to copy the values or Cancel to leave the draft intact. Reject incomplete, nonfinite or out-of-range values in the editor, recorder and dataset reader. Tests: `CameraPlacementTests.validatePlacement` and `test_validate_placement`.

## Requirement: reuse local placements

#### Scenario: save a template

In the wizard or recording planner, select a camera and a local data folder. Give the placement a name. Save placement writes a template to `placements.json`. Apply changes the draft separately. Reopen the editor and choose a saved entry for that camera. Remove a template only after confirmation. Reject symbolic links and stale edits. Tests: `CameraPlacementTests.savedPlacements` and the manual wizard test in [Recording wizard](recording-wizard.md#scenario-change-camera-placement).

#### Scenario: return to the same arrangement

Use [program progress](recording-program.md), [session details](session-library.md) or [coverage](coverage.md) to restore the setup. Recheck the camera and display before capture. Keep the same measurements for the [independent check](gaze-calibration.md). Tests: `CollectionProgramTests.placementRoundTrip`, `WorkspaceTests.spatialCoverage` and `GazeCalibrationTests.placementCompatibility`.
