# Gaze video export

## Intent

Save a local MP4 movie with the gaze cursor, path, fixation rings and a time-weighted heat map. Use the [player alignment](player-gaze.md) and the selected eye. Preview the composition before writing the file.

## Invariants

- Use the open source video and its attached trace when available. A recording with audio also permits export without a trace. Do not start capture, run an evaluation, change a score or modify the source.
- Keep the camera image out of the composition unless the operator selects **Include camera**. Keep gaze in display coordinates. Never draw the screen coordinates on a face.
- Use the source presentation times and original playback speed. Include each selected frame once. Never include a future gaze sample.
- Encode one frame at a time with the writer's buffer pool. Wait for the encoder before decoding the next frame. Keep the output under the same [local storage rules](../DATA_AND_TRAINING.md#1-privacy-rules) as a recording.

## Non-goals

For [recorded audio](recording-audio.md), use the source levels in the export sheet. The movie does not include window controls, the inspector, a pinned frame, detector results, zoom or target diagnostics. The H.264 output is for review. Do not use it as a training source.

## Requirement: Preview the selected layers

In **Source**, attach a gaze report and select **Export video…**. Select the full video or the inclusive A–B range. The preview starts at the current frame within that range. Move the preview slider to inspect another frame. Select an eye or the binocular midpoint. Set the history length and toggle the layers independently. Radius is a percentage of the display diagonal.

For a [paired recording](screen-recording.md), use the display at each camera timestamp. For an aligned movie, use the full movie image. For a camera-only recording, use a plain display map. The optional camera pane appears to the right. Fit the images without stretching. Show the output size, frame count and duration.

### Scenario: Clip a path and a fixation

`GazeVideoTests.layers` checks the path, fixation ring, heat, camera pane and coordinate origin. The history starts at the first matched sample of the range or later. `PlayerGazeTests.delayedFirstMatch` checks this rule when the first frames of the selection have no match. Use the same history breaks and sample limit as the player. Apply the [heat map kernel](gaze-maps.md) to this visible history. Normalize to its peak for each frame. Make zero dwell transparent. Do not hold a cursor or a heat map when gaze is missing.

### Scenario: Check a paired composition

`PlayerReviewTests.verifiedSteps` exports and decodes a single frame from a paired stream. In the manual preview test, open a paired stream with a personal report. Scrub the preview, toggle the camera and save the display alone. Compare the decoded image with the preview at the same frame.

## Requirement: Preserve video timing

Start the output at zero. Use a time scale of 60000 ticks per second. Reject frame times that do not increase after conversion. End the clip at the next frame boundary. At the end of a movie use the video track end when available. For a recording use the last frame interval or the camera frame period if no interval is available.

### Scenario: Decode an exported interval

`GazeVideoTests.roundTrip` checks the decoded frame count, variable timestamps, duration, cursor position, missing measurement, permissions and absence of audio. `GazeVideoTests.movieAlignment` checks an offset movie and the first matched sample of a clip.

## Requirement: Protect the local file

Select **Save MP4…** and choose a new file in a local data folder. Show progress and permit cancellation. Write in a private temporary directory on the destination volume. Publish the completed movie with owner-only permissions and an exclusive rename.

### Scenario: Cancel or select an unsafe path

`GazeVideoTests.safeDestination` checks that cancellation leaves no partial output, an existing file retains its contents and the recorder rejects a destination outside a data folder.
