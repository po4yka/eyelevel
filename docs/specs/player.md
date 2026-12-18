# Local video player

## Intent

Inspect the same frame with different algorithms. Use recorded video without a live camera, a system extension or a video call client.

For [iris export](irises.md), use the same landmark observation to measure the eyes and the nose. The [motion profile](gaze-calibration.md) uses this geometry without a second face detection pass. Use the same observation for the face rectangle in [adaptive calibration](live-gaze.md).

For a [paired recording](screen-recording.md), open the camera directory. Select both sources or one source in Source mode.

Select **Export video…** in Source to [save an MP4](gaze-video.md) from the current synchronized recording.

## Invariants

- Use the [recorded camera key](recorder.md#format) for detector rows when present. A directory change keeps the same identity.

- Read local files only. Keep images in memory. Do not write images to logs or publish frames to the virtual camera.
- Keep one active request and the last pending request. Discard a result after cancellation. Wait for the pipeline to finish before the next submission.
- Verify the [display times](recorder.md#format) before playback of a stream with targets. Reject a target log without confirmations or a shared clock.
- Use presentation time for playback and frame index for steps. Keep gaps. Slow playback when processing takes too long. Do not skip frames to catch up.
- Treat auxiliary labels as estimates. See the [dataset contract](dataset.md).

## Non-goals

The player does not play audio, change labels, train a model or measure live capture latency. Use the [local measurement path](virtual-camera.md#requirement-run-the-video-path-without-camera-access) for load tests.

For recordings with [audio](recording-audio.md), **Source** also permits MP4 export without a gaze report.

## Operation

In the [main window](workspace.md), select **Player** and then **Open Local Player**. Use **Detectors** to change the mode in that same window. Select **Open** and choose a movie or one stream directory, for example the directory `a` of a recording group. To start only the player, run the host executable with `--player` and an optional path.

Use **Gaze…** for [synchronized gaze playback](player-gaze.md). The event bar adds fixation and saccade navigation when a report is attached.

Press Space to play or pause. Use the arrow keys to step. Drag the timeline or enter a zero-based frame number and press Return. Set A and B at the first and last frames of an interval. Select **Loop** to repeat it. The speed control changes the interval between frames. Click an image to set the zoom anchor. The zoom control applies to both panes.

Select **Source** for the displayed orientation of the video. Cyan boxes show valid eye regions. Cyan circles show reliable iris estimates. Select **Vision** for yellow eye contours when Vision finds one face. Select **Metal** for the host crop and composite. **Compare** shows both images. **Core ML proxy** asks for the directory of [compiled proxy graphs](proxy-graphs.md) and shows their untrained output beside the source.

The player fits the source into the host output size with black margins. It converts this input to video-range Rec. 709. Decode time includes preparation of the source image. Process time includes conversion, algorithm work and preparation of the output image. Both times are wall time for one frame. They exclude the wait for display.

## Requirement: select frames by presentation time

### Scenario: play a variable-rate interval

`PlayerTests.variableTimeAndLoop` checks a nonzero start, unequal intervals, inclusive loop bounds, a single-frame loop and the end of the video. Reject an empty timeline and invalid or decreasing times.

### Scenario: change the playback position during a read

`PlayerTests.playbackCommands` issues several seeks, plays to the end and pauses a one-frame loop. On pause, let an active frame finish. On resume, start with the next frame and keep the detector history. When a second stream replaces the first, discard the previous result and reset the loop.

### Scenario: inspect a labeled movie

For a movie with an adjacent `frames.csv`, verify the movie hash in the dataset manifest. Check the frame numbers and times. Require the exact presentation time of the selected video sample at decode. The movie can start at a different time from the labels. An edit can shorten a marked gap. Keep the original intervals for playback. `PlayerTests.removedEditGap` checks that all other intervals and the frame count agree. For a movie without labels, index the video samples in presentation order. Apply the track transform before drawing the labels.

`PlayerTests.causalGapsAndChart` checks the [causal interval rule](dataset.md) and the time range of the chart at high frame rates. Only a declared gap can explain a shorter interval in the movie. `PlayerTests.blinkAndGap` checks blink starts, gaps and invalid times. `PlayerTests.reliableIrisOnly` checks the iris mask and invalid eye regions. The previous and next blink buttons select the first frame of a blink.

## Requirement: inspect a recording without publication

### Scenario: seek to a flash

`PlayerTests.seekAndVerify` opens a complete synthetic stream and checks flash and dark frames in both directions. Verify the stream before display. Verify the planes again after each seek. Reject a truncated stream even if the index is in memory.

### Scenario: compare the same frame

Run `--check-player <path> [<path> ...]` on the host executable. The check opens each video, steps forward, seeks to the middle and end, then returns to the start. It checks the output time and dimensions and runs Vision. CI uses the synthetic stream. To exercise the proxy instead of the crop alone, put `--proxies <directory>` immediately after `--check-player`. A missing face is a valid result.

## Requirement: inspect normalized eyes and face

### Scenario: compare the source and a normalized region

Use the [normalization modes](normalization.md) to inspect the current frame and its crop together. When Vision cannot supply both contours, show the source and a reason. The check `--check-normalization` exercises both modes without camera access.

## Requirement: inspect blink events

### Scenario: compare measurements with Vision

Select [Blink detector](blinks.md). Run **Scan Vision** and check the phase, graph and event navigation. Use **Cancel** during a second scan. The first complete result must remain available. Open another source and check that the old graph disappears. The manual test uses a local labeled movie. The command `--check-blinks --vision` runs the same scan without the window.

## Requirement: inspect both iris positions

### Scenario: compare the measured centers with the source

Select [Iris detector](irises.md). The magnified views and source must show the same centers. Turn off labels to hide the reference circles. The check `--check-irises` runs without camera access. A synthetic recording without a face must give no visible iris.

## Requirement: inspect predicted and measured eye positions

### Scenario: step through tracking loss

Select [Eye tracking](tracking.md) and inspect the source and crop together. A lost track must remove the crop and both pairs of markers. Step back or start a new loop to acquire a new track. The tests `TrackingTests.lossRecoveryAndSeek` and `TrackingTests.reacquireAfterGap` check the frame results.

## Requirement: inspect unreliable frames

### Scenario: inspect a lost track

Select [Frame reliability](reliability.md) to see the decision and the evidence for each eye. On loss, show the reason with the source and clear the crop. `ReliabilityTests.inspectBlankSource` checks the result for uniform images.

## Requirement: review individual frames and intervals

### Scenario: inspect a target on a recording

Open the inspector. Check the frame index, exact presentation timestamp, elapsed time, interval from the previous frame and image dimensions. For a recording, show the session ID and drops. Show the callback delay only when the timestamps share a clock. Use the verified target header and events. A frame belongs to a step from confirmed presentation up to but excluding the stop decision. Show the original step number for a repeat, task, pose, target in the usable display area when applicable, response and outcome. The position diagram describes the instruction. It cannot measure gaze.

Use the [recording report](recording-report.md) rules for the settling interval and timed tasks. Show usable intervals only for a continuous capture. Loop step and Loop usable set inclusive A and B bounds and pause at the first selected frame. Press Space to start playback. Tests: `PlayerReviewTests.verifiedSteps`, `PlayerTests.playbackCommands`, `RecordingIntegrityTests.targetBinding`.

### Scenario: find events and compare frames

Use the presentation timeline or enter elapsed seconds to seek to the nearest frame. A frame number selects a specific frame even when timestamps coincide. The upper strip shows task intervals. Teal marks candidate frames and red marks rejected steps. Orange lines show discontinuities. Purple lines show detected blink starts after a blink scan or auxiliary blink starts before a scan. Blue markers show bookmarks. Only steps with frames can be selected.

Choose an event type. Open the list beside the selector or use Option–Left and Option–Right to move between events. Press M to set or remove a bookmark. In Source, select Pin to compare with one fixed source frame. Both views use the same zoom and anchor. Other modes keep their own output. Opening another file or closing the window clears bookmarks, the pinned image and scans. Tests: `PlayerReviewTests.timeSeek`, `PlayerTests.playbackCommands`, manual timeline and zoom check.

### Scenario: inspect a sequential quality scan

Select Scan quality to run [frame reliability](reliability.md) from the start with independent detector state. Retain numeric decisions and issues without the images. The lower strip shows reliable intervals in teal, review intervals in orange and unreliable intervals in red. Select Quality issues to find the start of each review or unreliable interval. Tracking loss selects the first frame of each loss. Check the decision and causes in the inspector. Results from a seek can differ because a seek resets tracking. Cancel a second scan and check that the last complete scan remains. No detector result changes a target interval. Tests: `PlayerReviewTests.qualityIntervals` and `PlayerTests.playbackCommands`.

## Requirement: compare eye detectors on one source frame

### Scenario: inspect both eyes

Open a local stream or movie. Select Compare detectors. To open this mode directly, use `--player <path> --compare-detectors`. Use Pupil / iris to compare the Vision pupil with the fitted [iris center](irises.md). Use Eye anchors to compare the midpoint of the Vision lid corners with the measured [track](tracking.md). Use the same decoded image and upper left origin for both estimates. Accept one face for the full image landmark request. Assign a pupil only if exactly one candidate lies less than half the anchor separation from that anchor. Keep each eye separate. Do not substitute a prediction for a missing observation.

Check the plus and circle together or select Side by side. Click an image and change the zoom. Both views must keep the same frame and zoom anchor. Check the coordinates, magnified eye regions when available, phase and distances in the inspector. Show elapsed time for Vision, additional iris work and the tracking call. The tracker can run a reference request in the background. These times do not measure total compute cost. Tests: manual split and zoom check, `DetectorComparisonTests.compareSourceCoordinates` and `DetectorComparisonTests.matchPupilsByImageSide`.

### Scenario: review a range

Set A and B and select Scan A–B. Start with empty detector state at A. Process both pairs in order through B. Keep numeric results for the last complete scan of this file. On a seek inside that range, show those results with the original frame. Outside the range, use the current detector state. Cancel a second scan and check that the first scan remains available. Clear it on open or close. Test: `DetectorComparisonTests.scanAndReplay`.

Count available positions for each method over the full range. For anchor distances, exclude initial acquisition and reacquisition because they use Vision to start the track. Show the number excluded. For each eye, show the number of pairs, median and nearest-rank P95 of Euclidean distances in source pixels. Leave empty statistics unavailable. Jump to the largest distance or first missing pair. Use Missing pairs in Events to visit the start of each loss for either eye.

If the file has auxiliary labels, count all reliable iris centers per eye, including those without a detection. Show the match count and median distance to these centers separately for each method. Labels never enter the detectors. Pupil and iris centers can differ. Agreement with another detector or an auxiliary estimate does not establish gaze accuracy. Tests: `DetectorComparisonTests.agreementAndCoverage` and `DetectorComparisonTests.compareSourceCoordinates`.

## Requirement: use the window preferences

#### Scenario: change how the player shows a mode

In the [window test](workspace.md#scenario-change-the-language-during-setup), change the language and theme with the player open. Check the window title and mode menus. Keep the same mode and frame. Do not change the video or overlay coordinates.
