# Detection of fixations and saccades

## Intent

Estimate periods of stable screen gaze and rapid shifts between positions. Use one causal detector for [live gaze](live-gaze.md) and [independent replay](tracker-evaluation.md).

The [gaze map export](report-export.md) includes detected movements that overlap the selected time interval.

The [player](player-gaze.md) maps fixation and saccade intervals to video frames.

## Invariants

- Measure both eyes in display pixels after calibration and head compensation, before display smoothing. Use the capture clock. Keep only the previous observation and running statistics in the detector.
- Never read target positions, instructions, response times or answer correctness in the detector. Keep the [target intervals](fixations.md) and their denominators unchanged.
- Keep live counts in memory. Start a separate detector for each replay session. Store only numeric measurements and event types in the local report.

## Non-goals

These are screen-space estimates. They cannot establish attention, clinical eye movement classes or the true peak speed between camera frames. A slow drift inside the dispersion limit can look like a fixation. Small or undersampled saccades can be missed.

## Requirement: detect a stable gaze interval

### Scenario: hold a position and resume after loss

Keep separate bounding boxes for the binocular midpoint, each eye and the vector between the eyes. Check their diagonals over the full candidate interval. Restart the candidate when any limit is exceeded. Confirm a fixation only after enough observations and elapsed capture time. Extend one event from the first stable sample. Report the mean position and box diagonal in pixels. Opposing movements of the eyes must not produce a fixation from a stationary midpoint. On loss of either eye, a blink, missing head geometry, a capture reset, a long gap or reversed time, discard the candidate and reacquire. Tests include `GazeEventTests.fixationAndLanding`, `GazeEventTests.opposingEyeMotion`, `GazeEventTests.alternatingEyeMotion` and `GazeEventTests.lossAndDiscontinuity`.

## Requirement: distinguish a short shift from noise

### Scenario: shift the gaze and hold the new position

Scale the motion thresholds by the display diagonal. Start a candidate when both eyes move together at high speed. Check net displacement, direction and elapsed time. Confirm on a subsequent sample below the lower speed threshold. End the event at the last moving sample. Report the start and end positions, amplitude in pixels and peak sampled speed in pixels per second. Reject an isolated spike, a reversal, sustained rapid motion or a candidate without a landing. Tests include `GazeEventTests.captureIntervals` and `GazeEventTests.rejectSpikesAndPursuit`.

## Requirement: review measured events separately from the target map

### Scenario: inspect a personal evaluation

In Accuracy select a session. The upper row shows fixations and the lower row shows saccades. Select a row near an event or step through the events. Show the inclusive frame indices and seconds from the first frame. Gaps include unavailable and unclassified samples. Show an empty state if no event was confirmed.

The session field `gaze_events` contains the frame count, paired count, capture span and an ordered array of events. A transition can share a boundary sample with a fixation. Replace updates to a continuing fixation with its latest observation, including at the end of the recording. Reject inconsistent times, overlapping intervals or impossible frame counts. Tests include `test_event_stream`, `test_reject_inconsistent_activity`, `AccuracyTests.detectedMovements` and the manual Accuracy timeline check.

Use the [gaze map](gaze-maps.md) to see the measured path during a selected event. The path also includes unclassified measurements in the full session.

The [area summary](gaze-areas.md) uses fixation intervals from the same session.
