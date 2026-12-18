# Synchronized gaze playback

## Intent

Review a local video with the [gaze path](gaze-maps.md) and [eye movements](gaze-events.md) from a personal evaluation. Select **Gaze…** in the [player](player.md). Open a local Accuracy JSON file or use the current Accuracy report.

For a [paired recording](screen-recording.md), use the recorded display instead of the inset. The player can attach the corresponding personal report automatically.

The [video export](gaze-video.md) uses the same matching, history and fixation rules. History for a movie starts with its first matched sample. Ignore unmatched frames at the start when you find this sample.

## Invariants

- Use the frame that the player shows. Do not advance the overlay on a separate clock. Do not draw on a pinned reference or a detector result.
- Keep the display coordinates and the top left origin. A camera image and a display have different coordinate systems.
- Keep all data local. Do not change the video, report or calibration.

## Non-goals

The player does not record the screen, correct clock drift, infer a movie identity or transform coordinates for a cropped display.

## Requirement: Verify a recorded stream

Match the session UUID, camera key, display pixel dimensions and frame count. Compare each elapsed capture time with the trace to within one microsecond. Show the display in an inset over the source image. **Large inset** enlarges the display.

### Scenario: Reject a different recording

`PlayerGazeTests.recordingIdentity` checks session, dimensions, count, time, gaps and rejection of manual alignment for a stream. `PlayerReviewTests.verifiedSteps` opens a synthetic stream, rejects another camera, attaches a matching report and seeks into a loop. A new open clears the overlay and rejects the previous result even for the same file.

## Requirement: Align a full-screen movie

Select the session and enter the report time at movie start in seconds. Use zero for equal starts. A positive value skips the start of the trace. A negative value delays the trace. **Start gaze here** sets trace time zero at the current frame. Use an uncropped recording at original speed. The relative aspect ratio difference must be less than 0.5 percent.

### Scenario: Use different frame rates

`PlayerGazeTests.delayedFirstMatch` checks a delayed trace when the first matching movie frame skips several samples. `PlayerGazeTests.differentFrameRates` checks both offset signs and irregular presentation times. Use the latest sample at or before the adjusted frame time within the trace. Hide samples older than 100 ms. Reject a nonfinite offset, incompatible dimensions or no overlap.

## Requirement: Review movement at the current frame

Select an eye or the binocular midpoint. Select 0.5, 1, 2 or 5 seconds of history. Show at most 600 positions. Stop at a reset, a recording gap, a sample interval above 100 ms, a missing position or a position outside the display. Use the reported binocular events for all eye selections. Center each fixation ring on the mean of the visible positions in that fixation. Size it by the visible duration. The event label gives the total duration.

### Scenario: Seek back during a fixation

`PlayerGazeTests.seekAndHistory` checks the partial ring, event starts, eye selection and breaks in the path. A seek cannot show future positions.

### Scenario: Inspect the overlay in the application

In the manual playback test, start the host with `--player <local path> --gaze-report <report.json>`. Confirm the alignment. Play, pause and step in **Source**. Toggle **Path** and **Fixations** separately. Jump to a fixation and a saccade on the event bar. Check that zoom moves the overlay with a screen movie and keeps the display inset separate on a camera stream. Detach the report and check that the video stays open.
