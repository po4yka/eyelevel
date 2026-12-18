# Live gaze

## Intent

Show the estimated position of each eye on the main display. Use the fixed maps from [gaze calibration](gaze-calibration.md) and one camera. The operator can also publish video to the [virtual camera](virtual-camera.md).

The [eye movement detector](gaze-events.md) uses the two original screen measurements. Show the current phase, counts for this run and the last confirmed saccade. A change of smoothing mode must not process a frame twice.

Expand [Recent gaze map](gaze-maps.md) to inspect the recent path and time on screen. Stop tracking to clear the history.

Use [areas of interest](gaze-areas.md) to compare recent gaze across regions. Stop tracking to clear fixation history. The area layout stays available.

## Invariants

- Start capture only after the operator selects Start tracking. Keep the profile fixed until stop. Never save frames, gaze points or a new profile.
- Use the same [iris detector](irises.md) as the player. Analyze one frame at a time. Keep only the newest pending frame. Use capture time on the host clock. Reset temporal state after capture loss, reversed time or a long interval.
- Run Python only to check the selected profile before capture. Keep detection and both maps in the host. Keep gaze marks out of the video.

## Non-goals

This view does not correct gaze, measure accuracy or estimate metric 3D head pose. Use [independent evaluation](tracker-evaluation.md) for accuracy. The midpoint is a display aid. The evaluator still scores the worse eye.

## Requirement: check the setup before tracking

#### Scenario: use the selected profile

Open Live Camera and select Set up gaze calibration. Choose a trusted Training folder and a personal calibration recording. Fit a profile or open a saved profile. Select Open Live Camera. Restore the original camera zoom, seat and head position. Select the matching camera and Start tracking. Check the file hash against the bytes selected in the wizard. Check the profile digest, recording index, session, camera, day, purpose and timing. Reject a changed file or an instrument profile. Check the display name, dimensions and top inset. Request the recorded format and check the active format, backend, effects and clock at startup. Tests include `test_profile_cli`, `LiveGazeTests.generatedFrames` and a manual camera check.

## Requirement: show current estimates

#### Scenario: move the eyes and blink

Apply the selected personal map to each visible eye. Show pixels from the top left of the full display. Draw the right eye as a circle and the left eye as a square. Show the midpoint ring only for two visible eyes. Keep off-screen coordinates in the text. Hide all points during a blink, with zero or multiple faces, or when the estimate expires. Show iris fit, the analysis rate, the capture-to-estimate interval and the counts of paired, processed and skipped inputs. Skipped inputs count replaced frames received by the host. Tests include `LiveGazeTests.screenCoordinates` and `LiveGazeTests.generatedFrames`.

#### Scenario: turn the head during a fixation

Select a [motion profile](gaze-calibration.md#scenario-calibrate-with-head-movement). Check that Live Camera shows Compensated. Apply the stored geometry terms from the current frame. On missing landmarks or a value outside the calibrated range, remove both estimates and show the reason. Resume with the next valid measurement. Never switch to the fixed map during loss. A grid or pilot profile shows Fixed head and uses only the iris coordinates. Tests include `LiveGazeTests.compensateMotion` and `LiveGazeTests.screenCoordinates`.

#### Scenario: stop and restart

Run locally without an extension. Stop, enable video publication and start again with the extension active. Check that the client gets video without gaze marks. Stop tracking on a display or effects change, a capture interruption, a detector error or main window closure. Discard old results across starts. Tests include `LiveGazeTests.restart` and a manual window and camera check.

## Requirement: stabilize the calibrated screen estimate

#### Scenario: hold a fixation and move to a new target

In Live Camera select Gaze smoothing. Balanced is the initial setting. Steady gives less weight to small movements. Off shows the original calibrated coordinates, including the iris detector filter. Change the setting without a camera restart. Select Show original midpoint to compare the cross and ring. The text shows both positions in display pixels. Keep off-screen values in the text. Never add these marks to published video.

Filter each eye after calibration and head motion compensation. Measure displacement as a fraction of the screen diagonal in pixels. Use the actual capture interval and a low-pass estimate of velocity to increase the response during pursuit. Give weak fits less weight at rest. Accept a large coherent binocular shift immediately. For an isolated large shift, keep the previous estimate for at most one measured frame. Accept continued large motion on the next frame. Never fill a missing eye. Tests include `GazeStabilizerTests.fixationAndSaccade`, `GazeStabilizerTests.outlierAndRecovery` and `GazeStabilizerTests.pursuitAndConfidence`.

#### Scenario: lose and recover an estimate

Clear the affected filter on loss. Clear both filters on a blink, an invalid head position, a capture reset, a long interval, a repeated or reversed timestamp, expiry, a mode change or a new run. Start with the next available measurement without interpolation from the previous track. Do not update the profile. Tests include `GazeStabilizerTests.resetAndClock` and `LiveGazeTests.stabilizeAfterCalibration`.

## Requirement: match measured conditions before the first gaze estimate

### Scenario: start with different lighting

Select [adaptive calibration](gaze-calibration.md#requirement-select-a-set-of-compatible-personal-maps). Use the face rectangle from the same landmark request as the eyes. Compare the current [lighting samples](lighting.md) with training session means under the [selection limits](../REQUIREMENTS.md#adaptive-calibration-limits). Exclude motion maps outside their head bounds. Select the closest supported map. Prefer the reference map on a tie. Show the active session and conditions. Withhold coordinates while matching or when no map qualifies. Test with `LiveGazeTests.adaptiveSelection` and `LiveGazeTests.compensateMotion`.

### Scenario: change the light after selection

Keep the selected map fixed. When the distance exceeds the tracking limit, hide the estimates and ask the operator to restore the lighting or restart. After loss, require a new window for the same map. Stop and start to match again. Test with `LiveGazeTests.adaptiveSelection` and `LiveGazeTests.restart`.
