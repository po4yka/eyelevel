# Synchronized screen and camera recording

## Intent

Record the main display with one local camera. Review both images and the [gaze trace](player-gaze.md) on the camera timeline. Use the same recording for independent personal evaluation.

The [video export](gaze-video.md) uses the paired display by default. The operator can add a separate camera pane.

## Invariants

- Capture the display only on explicit selection. Select [audio sources](recording-audio.md) separately. The entire main display can contain private information, including windows, menus and notifications.
- Use only the local [recording folder](../DATA_AND_TRAINING.md#1-privacy-rules). Keep the display out of the camera catalog, training frames and evaluation denominators.
- Use the camera presentation timestamp and the window server display time on the host clock. Never use arrival time, file creation time or a constant frame rate for alignment.
- Verify the two streams before publishing the guided catalog. Use a separate bounded storage queue for each stream.

## Non-goals

This mode does not record other displays or individual windows. It does not generate gaze coordinates during capture or assign coordinates to a session without a compatible personal evaluation. Protected content can be absent from the display image.

## Requirement: Request a paired recording

In **Record**, select **Record the entire main display with the camera**. Close private content before you start. Grant Screen Recording access when macOS asks for it. Review the camera preview and confirm both sources. Capture includes startup and breaks. Use Escape to end a guided recording. For the command line, add `--record-screen` to [the recording command](recorder.md). Select an evaluator scenario for the personal gaze workflow.

### Scenario: Select the recording sources

`WizardTests.sessionHandoff` checks that the command omits the option by default and includes it on request. The storage estimate adds the uncompressed upper bound for display frames and a startup allowance. The preview writes neither stream.

### Scenario: Capture the main display

In the manual device test, deny screen access and check that recording cannot start. Grant access and run a guided session with an approved camera and display. Check that `--verify` verifies both streams. Repeat with a display mode change and check that the session fails. This test needs separate consent for the camera and screen.

## Requirement: Store display changes

ScreenCaptureKit supplies 8-bit video-range 4:2:0 frames at up to 30 updates per second. Scale the full display to even dimensions with a maximum long edge of 1280 pixels. Wait for the initial display image before starting camera capture. Convert the display time from Mach absolute units. Keep the last image while the display is idle.

Use the [frame format](recorder.md#format) in the camera stream's `display/` subdirectory. The display index has the same session UUID and no target log. Close it first. In `camera.json`, the optional `screen` object contains the original `pixels` pair and the display `indexSHA256`. The camera index digest covers these fields. A capture failure prevents camera completion.

### Scenario: Keep the display out of training

In `test_screen_is_not_a_camera`, the [dataset reader](dataset.md#scenario-exclude-a-paired-display-from-a-manual-catalog) accepts the camera and rejects a catalog that selects the display directly. Reject the entry before the reader decodes any display pixels.

### Scenario: Start a paired recording with a warm camera

Start the paired interval at the first display time. A camera callback can supply a frame that predates the first display image. Count earlier frames and drops separately in the recording report. Keep the first camera timestamp at or after that boundary and all subsequent timestamps unchanged. A later clock reversal or drop must still fail verification. Do not apply this boundary to a recording without display images. Tests: `RecordingStorageTests.pairedCameraStart` and `RecordingStorageTests.pairedStartRetainsDropsAndClockFailures`.

Stop accepting display and system audio callbacks before draining either output. On failure, stop the display stream and drain accepted writes even if capture startup timed out. Do not complete the display index on abort.

### Scenario: Reject a broken clock or stream

`ScreenTrackTests.hostClock` checks the clock conversion, startup, idle, blank, suspended and stopped states. It rejects missing images, missing times, future times and duplicate times. `ScreenTrackTests.displayGeometry` checks landscape and portrait dimensions. `PlayerReviewTests.verifiedSteps` checks loss of a display file and changed pixel data.

## Requirement: Align the display and gaze on playback

Open the camera stream in **Source**. Choose **Both**, **Display** or **Camera**. For each camera frame use the last display update at or before its presentation time. Align gaze to the camera frame. Draw it only on the display. A static screen can have many different gaze positions.

After a personal evaluation, the calibration wizard stores the report UUID in `data/screen-gaze-<session UUID>.json` for each paired evaluation session. The player uses an explicit report, the current matching Accuracy report or the linked `accuracy-<report UUID>.json` in that order. Apply the [recording identity checks](player-gaze.md#requirement-verify-a-recorded-stream) on every load. Use **Gaze…** to select a different report. No report is required to review the two videos.

### Scenario: Seek across a display update

`PlayerReviewTests.verifiedSteps` exercises both camera-only and paired recording. It checks exact boundaries, delayed callbacks, static intervals, reverse seeks, the decoded display, report discovery by session, a missing report and rejection of another camera. For a manual replay test, reopen a paired evaluation session after a restart. Confirm that the player shows the gaze trace without an offset prompt and that the camera image has no screen coordinates.
