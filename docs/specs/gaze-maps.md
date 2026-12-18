# Gaze heat maps and paths

## Intent

Show where the user looked on the calibrated display and how the estimated position changed with time. Use the same view for live estimates and a personal evaluation.

Enable [areas of interest](gaze-areas.md) to compare regions in the selected interval.

For aligned time charts, use the [session comparison](area-study.md). It uses the full traces regardless of the selected map interval.

Select [Export gaze map](report-export.md) in Accuracy for the selected interval. The CSV includes the selected gaze coordinates.

For a path over local video, use [synchronized gaze playback](player-gaze.md).

The [video export](gaze-video.md) uses a transparent heat map over the selected history.

## Invariants

- Use the original calibrated coordinates after optional head compensation and before display smoothing. Use the capture clock. Keep the display aspect ratio and the top left origin.
- Use only local numeric data. Keep the live history in memory. Keep target labels and accuracy calculations independent of the map.

## Non-goals

The heat map does not measure attention or prediction error. The path does not reconstruct motion between frames. Colors alone cannot compare durations across maps.

## Requirement: build a path from measurements

### Scenario: inspect a session in Accuracy

Open a personal evaluation with eye movements. Select Full session, Trailing 5 s or Selected movement. For the time window, move the end frame. For one movement, use the timeline below the map to change the inclusive frame range. Select the right eye, the left eye or the midpoint of two available estimates. Path shows a ring at the first visible position and a dot at the last. Color changes from cyan to yellow with time. Overlay adds this path to the heat map.

The session field `gaze_events.trace` contains one entry per frame in capture order. Each entry contains `time` in seconds from the first frame, a Boolean `reset`, and `right` and `left`. Each eye has a normalized coordinate pair or a null value. Retain off-screen values. Validate the frame and pair counts, increasing times, capture span and event boundaries. If the report has no trace, show instructions to run another evaluation. Tests include `test_trace_before_display_filter`, `AccuracyTests.detectedMovements` and the manual Accuracy map check.

## Requirement: measure time on screen

### Scenario: lose an eye or leave the display

Break the path at a missing or off-screen position, a reset, a time reversal or a gap longer than 100 ms. Count missing and off-screen positions separately. Assign half of each connected interval to each end. An isolated point adds no time. Show the sum of connected intervals. In Heat, show an empty state if the sum is zero.

Apply a Gaussian with unit peak to the time at each occupied grid cell. Radius sets the standard deviation as a fraction of the display diagonal. Use equal distances along both axes. Scale the colors from zero to the largest result in the selection. Tests are `GazeTraceTests.continuity` and `GazeTraceTests.weightedHeat`.

## Requirement: limit live history

### Scenario: follow recent gaze in Live Camera

Expand Recent gaze map. Retain up to 10 seconds and at most 600 processed samples. Start a new history if time stops or goes back. Clear the history when the estimate expires or tracking stops. Test the limits with `GazeTraceTests.boundedHistory`. For the manual live check, stop tracking and start again. Verify that no mark from the previous run remains.
