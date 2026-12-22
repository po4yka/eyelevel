# Virtual camera

This spec describes the current behavior of the virtual camera: the Camera Extension, and the host path that renders frames and sends them to it. The design is in [ARCHITECTURE.md](../ARCHITECTURE.md) sections 3, 4, and 10.1. This is the first part of [ROADMAP.md](../ROADMAP.md) work 0.1.

## Intent

Use Live Camera in the [main window](workspace.md) for stream and bypass controls. Open Settings for extension controls. The [recording wizard](recording-wizard.md) reserves the camera during preview, handoff and recording. Stop a live stream before preview. Open the stream inspector for frame counts and stage times. Review of the [recording report](recording-report.md) and selection of steps to repeat do not reserve or start the camera. Browsing the [session library](session-library.md) does not open a camera or start the stream. Selecting a condition in [Coverage](coverage.md) does not start capture. The [player](player.md) runs quality scans and detector comparisons offline without publication. Opening a local [accuracy report](tracker-evaluation.md#requirement-inspect-screen-gaze-in-accuracy) does not start capture or publication.

A call client selects the camera "Eyelevel" and receives the video that the host publishes. In this part the generated image is the crop of the source frame, so the host publishes the camera frame, with a rounding difference of 1 at most in the composite bounding box. There is no ML.

The [gaze calibration wizard](gaze-calibration.md) runs iris export on stored frames without a camera client or an active extension.

[Live gaze](live-gaze.md) can use the same capture as video publication. Local tracking starts no extension stream. The video path never waits for a gaze estimate.

## Invariants

- The [target timing check](recorder.md#scenario-check-the-display-without-a-camera) opens only a display window. It does not start the virtual camera.

- After camera startup, expose the active format index, subtype, frame durations and backend to the [recorder](recorder.md#format).

- The extension contains no ML, no physical camera access, and no profile.
- The virtual camera has one source profile. Its values are in `Shared/VirtualCamera.swift`, and the host and the extension compile the same file. The pixel format there is a first candidate: it is open decision 3 of the roadmap.
- The sink accepts one producer: the first client that starts it. The extension does not verify that the producer is the host. This disagrees with [ARCHITECTURE.md](../ARCHITECTURE.md) section 10.1 and is open decision 29 of the roadmap. On macOS 27.2 with a development signature, `CMIOExtensionClient.signingID` is "unknown" for each client, and the sandbox of the extension refuses a code signature lookup by process identifier.
- When the host sends no frames, clients get a neutral frame. The extension does not repeat the last frame of the host.
- Work is bounded. The sink holds one frame. The scheduler of the host holds one active frame and one pending frame. A new frame replaces the pending frame, and the replaced frame is counted. The output buffers of the host come from a pool with a limit. A frame that cannot get a buffer or a place in the sink is dropped and counted. The capture callback gives the frame to the scheduler and does not wait for the GPU work.
- Each frame gets a frame identity when the scheduler receives it: `sessionID`, `epoch`, and a monotonic `frameID`. The output of a frame is published only when the scheduler confirms that the frame with this identity is the active frame and that its epoch is the current epoch.
- Each start and each stop of the camera increases the epoch. Each sleep and each wake of the system increases it too. A frame of an old epoch is not published and is counted as `stale`. It stays the active frame until its GPU work completes.
- The host publishes a frame only after the GPU wrote its output buffer.
- Before downscaling, the planes outside the composite bounding box are a copy without conversion. In the box, the composite adds only the change of the blend to the source values. Thus a pixel where the mask is 0 keeps its exact value.
- The color of a frame comes from its attachments. The range comes from the pixel format. Outside bypass, a frame without a supported pixel format, matrix, transfer function, and primaries is dropped and counted. There is no default.
- The virtual camera is not a capture input of the host.
- In bypass the host publishes the source without inference or color conversion. At the publication size it uses the capture buffer. For larger input it scales both source planes to the publication size. The bypass has two causes: the user, and Center Stage on the camera. The frame path reads the bypass state when it starts a frame and again when it publishes it. Thus a frame that was in work when the bypass started is published as its source too, and a frame that started in bypass stays the source.

## Not goals of this part

- The normalized crop. The crop is the composite bounding box at scale 1: a fixed box of the crop size in the center of the frame. The mask is a proxy with a soft border.
- Chroma interpolation and chroma location. Each luma pixel takes the chroma of its 2 x 2 block.
- A wider gamut than Rec. 709, and a matrix other than Rec. 709 and Rec. 601.
- The parts of the frame context of [ARCHITECTURE.md](../ARCHITECTURE.md) section 3.1 that have no code: the camera identifier, orientation, transforms, geometry, and versions.
- The clock generation of [ARCHITECTURE.md](../ARCHITECTURE.md) section 3.2. There is no temporal state to reset.
- A change of format during capture. Stop and start a new session to select a different format.
- The handshake and the ledger of `frameID` of [ARCHITECTURE.md](../ARCHITECTURE.md) section 10.1.
- The stop of the physical camera when there is no client.
- Measurements with a call client, on battery power, or for the test duration of [REQUIREMENTS.md](../REQUIREMENTS.md) section 3. The added video delay of section 3.2 is work 0.5 of the roadmap.
- The end of a bypass as a soft transition (REQ-10). The pipeline has no correction yet, so the switch in the window ends a bypass in the next frame.
- A shortcut that the user selects. The shortcut is a design value in the code.
- The stage times in the window of the host. They are not a measurement.

## Requirements

The client check is a mode of the host: a second process of the host reads the virtual camera as a client. [AGENTS.md](../../AGENTS.md) gives the command. The scenarios below need the activated extension. The client check passed for `neutral` and for `live` on 14 December 2026 with the built-in camera, on the commit that added this spec. The client check `live` passed again on the same day on the commit that added the Metal path.

### Requirement: the signed extension activates

The host application, installed in `/Applications`, asks macOS to activate the extension. System Integrity Protection stays on.

#### Scenario: activation

- When the user selects Activate in the host and approves the extension in System Settings
- Then `systemextensionsctl list` shows `dev.po4yka.eyelevel.camera-extension` as `activated enabled`
- Test: manual, with `systemextensionsctl list`

### Requirement: one source profile

#### Scenario: the session cannot start

- When a camera stays busy, suspended, or disconnected until the deadline for a format measurement, the host reports the cause and stops the attempt.
- Before each addition, the session must accept the input or output. If the session rejects the output, the host removes the input that it added.
- The host rejects an empty CMIO property array or one larger than 16 MiB. The capacity and the returned byte count must each contain complete elements. The returned count must fit the buffer.
- Tests: `CaptureSafetyTests.readiness`, `configuration` and `propertySize`.

#### Scenario: a client stops with a callback in progress

- When a check or measurement stops the client, it detaches the delegate and waits for the callback queue before it reads the report. A sample without an image fails the client check.
- Test: `CaptureSafetyTests.drain` checks the queue barrier.

#### Scenario: a client reads the device

- When a client opens the camera "Eyelevel"
- Then the device has one format with the size, the pixel format, and the frame rate of the source profile, and each frame has the size of the source profile
- Test: client check `neutral` or `live`. Each run checks the device format and the size of each frame

### Requirement: neutral frame without the host

The neutral frame has the Rec. 709 attachments for the matrix, the primaries, and the transfer function. A neutral frame has the time of its send, and a frame of the host has the time of its capture, which is earlier. Thus the first frame after a change between the two kinds has the time discontinuity flag of the stream.

#### Scenario: the host does not publish

- Given the stream of the host is stopped
- When a client reads the camera
- Then each visible luma and chroma byte is video range black. The matrix, primaries and transfer function must all be Rec. 709. A buffer that the client cannot read fails the check
- Tests: client check `neutral` and `NeutralFrameTests.neutral`

### Requirement: select a camera and capture mode

Use `--list-cameras` to list local device IDs and candidate formats. The list does not start capture. Use `--camera <ID>` and `--format <width>x<height>[:<index>]` with `--measure` or `--record`. The default is the first camera and the source profile size. The window uses its selected camera and the source profile size. The larger candidate is Full HD. The index is the position in the current device format list. List formats again after a device change. Without an index, the host selects the first format of that size that supports the exact frame duration. The format survey can also show rates near the target.

The host sets the active format and both frame durations under the configuration lock. It checks them after startup. The report gives the device subtype, active size, index, frame durations and the size and color of the first delivered frame. For AVFoundation, attach the video and drop delegate to its serial queue before starting the session. Test: `RecordingStorageTests.captureDelegateBeforeStartup`. The recorder and the host request video-range bi-planar capture buffers. The device subtype can differ from the output buffer format.

#### Scenario: use only the built-in camera

- With `--camera built-in`, restrict discovery to the built-in wide-angle device type. Reject an empty selection. Do not match a device by its display name or by an external ID that equals the selector
- The list, format survey and camera function report accept the same camera selector as the system measurement. With no selector these three commands list or examine all physical cameras
- Tests: `CaptureModeTests.builtInOnly` and the hardware run with `--capture-formats 5 --camera built-in`

#### Scenario: read the built-in stream without a conversion

- For live publication and system measurements, use the Core Media IO input queue when the selected camera is built in and its native pixel format matches the source profile. Match the device by its exact ID. Keep AVFoundation for the format survey, recorders that need drop callbacks, external cameras and format conversion
- Use AVFoundation if Center Stage, Portrait, Studio Light, background replacement or reaction gestures are enabled. If one becomes enabled during direct capture, stop delivery and tell the user to restart with the effect. Do not change system settings
- Coalesce queue notifications on the serial capture queue. Validate every buffer. When another buffer is already in the queue, count the older input as replaced before scheduling. Include it in capture timing. Send the newest buffer to the scheduler. The recorder does not use this path. On stop, stop the stream, remove the callback and drain the queue before the epoch changes. Treat device suspension as an interruption
- Check each original presentation timestamp against the Core Media IO host time in nanoseconds. Allow one timestamp tick up to 10 microseconds for rounding. Fail on a missing or inconsistent clock. Do not shift the timestamp
- Report the path and the count of missing input sequence numbers for direct capture. Report the count as unavailable if a sequence number is invalid or does not increase. For AVFoundation report delegate drops instead
- Match the input notification to the dequeued buffer by token. Use the host clock at callback entry and immediately after dequeue. Count missing matches and reversed times separately from valid durations. Report peak queue depth before dequeue, reads with more than one buffer and queue capacity. Include startup and drain. The histograms use 0.01 ms bins with a final bin for 200 ms or more. Keep no image in the timing data
- Tests: `LocalPipelineTests.queuedSuccessor`, `BuiltInStreamTests.notifications`, `queueDelay`, `BuiltInStreamTests.selection`, `clock`, `gaps`, `unavailable`, `CaptureMonitorTests.health` and the built-in camera measurements in [ROADMAP.md](../ROADMAP.md) section 2.2

#### Scenario: select a device with the same name as another device

- When an ID and a format index are given, use only that device and index. Reject unknown IDs, Eyelevel itself, unsupported sizes, a wrong index or a mismatch between the index and size
- Tests: `CaptureModeTests.selection` and `CaptureModeTests.invalid`

#### Scenario: publish a larger capture

- When the host receives a larger frame, it takes the crop and makes the composite at capture resolution. Metal scales each plane of the complete image once with a bilinear filter. One reusable buffer holds the large composite. The bounded output pool supplies the scaled buffers
- When processing starts in bypass, scale only the source. Otherwise prepare both views of the same frame so a late bypass can select the source at publication
- Tests: `FrameRendererTests.publicationScale` and `FrameRendererTests.scaledBypass`. Repeat `--measure` with each listed mode, with and without `--bypass`, and check the client profile with `--check live`. Hardware tests pending

### Requirement: the host publishes camera frames

#### Scenario: the host publishes

- Given the stream of the host runs with a physical camera
- When a client reads the camera
- Then the client gets camera frames, and no neutral frame
- Test: client check `live`. This test does not compare pixels with the source frame. The comparison is not built

#### Scenario: the camera gives a different format

- When a delivered image has the wrong size or pixel format, the capture monitor reports a failure and the host does not forward that image
- Test: `CaptureModeTests.recording` checks the size predicate. A physical camera that changes format during a run remains untested

#### Scenario: stop and start

- When the user stops and starts the stream of the host several times
- Then the host publishes again, and no frame is counted as `poolFull` or `sinkFull`
- Test: manual. Five starts on 14 December 2026, then client check `live`

#### Scenario: the host stops and starts quickly

- When the host stops and starts the stream several times with no pause
- Then the extension reads the sink again after the last start, and a client receives live frames
- The start and stop events can reach the extension in a different order than the requests of the host. Thus the extension reads the sink of the client that streams at the time of each event
- Test: twelve changes with no pause, then the client check `live`. There is no unit test: the logic uses the clients of the CMIO stream

#### Scenario: a session stops or has no frames

- When the user starts a stream, the host sets up and stops the camera on a separate actor. The window shows Running only after the first frame. The host checks the session each second
- During a system interruption the window shows Interrupted. After the interruption the host waits for a new frame
- On a runtime error, disconnection, session stop or ten seconds of awake time without a frame outside an interruption, the host stops the stream and shows the cause. The picker tracks camera connections. The user can select a camera and start again
- Test: `CaptureMonitorTests.health` checks the state changes. Manual test with a camera: disconnect and reconnect it, start again and check the shortcut during startup

#### Scenario: an old camera reports an effect or a frame has unknown color

- When a notification from a previous session arrives after a restart, or a more recent observation finishes first, the old value cannot change the bypass
- When the host rejects a frame for color, it logs only its pixel format and known color names. It hides other attachment values
- Tests: `CaptureMonitorTests.oldObservation` and `CaptureMonitorTests.colorPrivacy`

### Requirement: the composite preserves the frame outside the mask

These scenarios run without a camera, on synthetic frames. The tests are in `Tests/RenderTests/FrameRendererTests.swift`.

#### Scenario: identity on noise

- When the generated image is the crop of a noise frame
- Then each pixel outside the box, and each pixel in the box where the mask is 0, has its exact source value, and each other pixel in the box differs from the source by 1 at most
- Test: `identity`

#### Scenario: blend in linear light

- When the generated image is white, the frame is black, and the mask of a pixel is between 0 and 1
- Then the pixel has the luma of the blend in linear light
- Test: `linearLightBlend`

#### Scenario: a generated image

- When the generated image is gray
- Then the center of the box has the luma and the chroma of that gray, and no pixel outside the mask changes
- Test: `generatedGray`

#### Scenario: color on a reused output buffer

- When the capture marks a required color attachment for local use, the rendered buffer still carries the matrix, transfer function and primaries of the source. Clear old attachments first. Copy other source attachments only when they permit propagation.
- When a crop origin is outside the frame, reject it before coordinate addition can overflow.
- Tests: `FrameRendererTests.nonPropagatingColor` and `oddBox`.

#### Scenario: no color attachments

- When a frame has no color attachments
- Then the renderer rejects the frame
- Test: `missingColor`

#### Scenario: a box that is not even

- When the origin of the box is odd
- Then the renderer rejects the frame
- Test: `oddBox`

### Requirement: one active frame and one pending frame

These scenarios run without a camera. The tests are in `Tests/RuntimeTests/FrameSchedulerTests.swift`.

#### Scenario: frames arrive faster than the work completes

- When a frame is active and two more frames arrive
- Then the first of the two is replaced, and the second starts when the active frame completes
- Test: `activeAndPending`

#### Scenario: the epoch changes during the work

- When the epoch increases while a frame is active and a frame is pending
- Then the pending frame is dropped, the result of the active frame is not published, and a frame of the new epoch starts only after the active frame completes
- Test: `epochChange`

#### Scenario: the epoch changes during a publication

- When the epoch increases while the publication of a frame is in progress
- Then the change of epoch completes only after the publication
- Test: `epochChangeWaitsForPublication`

#### Scenario: no frame is pending

- When the active frame completes and no frame is pending
- Then the next frame starts at once
- Test: `idle`

### Requirement: the host measures the system path

The launch argument `--measure <seconds>` starts the host without a window. One process is the producer and a client of the virtual camera. The run fails when the capture timestamps are not on the host clock, so all times of a report are on one clock. The presentation timestamp links the times of the host and of the client for each frame. The report states the test conditions at the start and at the end of the window, and the thermal state after each minute and at the end. The arguments `--proxies <directory> <compute units>` put the proxy graphs into the frame path: [proxy-graphs.md](proxy-graphs.md). The argument `--bypass` starts the run in bypass. The measured values are in [ROADMAP.md](../ROADMAP.md) section 2.2.

The measuring client rejects a missing image, an incorrect publication size or a pixel format outside the source profile. The system report gives the first published frame capture delay and the capture delay distribution before the window separately. It counts input sequence gaps or capture delegate drops separately from host outcomes. It reserves timing storage before capture for up to an hour plus startup and drain time. A longer run can grow the storage. It samples the process footprint once per second and at the end. The process includes both the host and the measuring client. The count and samples include startup and shutdown.

#### Scenario: separate the cost of both proxy calls

- On each matched frame with a publication stamp, measure the interval from callback to extension send. Subtract the two call durations from the publication age of that same frame when both calls ran. Compute percentiles after subtraction. This arithmetic does not simulate a different load
- Time each output pool request separately. A request can reuse an existing buffer
- Test: `FrameMeasurementTests.pairedBudget` and the direct measurements in [ROADMAP.md](../ROADMAP.md)

#### Scenario: measurement inputs and window boundaries

- The modes `--measure`, `--pattern`, `--capture-formats` and `--eye-size` accept a finite positive duration of at most one day.
- Match the full presentation time, including the epoch. Equivalent fractions identify the same time. Each publication must have a unique numeric time. Repeat deliveries count only once.
- If a timestamp is invalid or the order of capture, callback, preparation, sink acceptance and first delivery is impossible, fail the run. Do not print negative latency statistics.
- Count complete windows by their absolute deadlines. A delivery at a deadline belongs to the next window. Read the video effects and conditions before the final wait for client frames.
- Tests: `BenchmarkDurationTests.duration` and `FrameMeasurementTests.duplicatePublication`, `preciseTimestamps`, `invalidOrder`, `absoluteDeadlines`, `endBeforeDrain` and `captureStart`.

#### Scenario: a measurement window

- When the measurement runs with the built-in camera
- Then the report gives p50, p95, p99, and the maximum of each stage, the new client frames in each window of 60 seconds, the longest gap between them or an edge of the window, the count of the records that the measurement holds, and the count of published frames that did not reach the client
- For a valid report, the times must pass the checks above. The client must receive at least one new frame in the window. Each new client timestamp in the window must match a publication in the run. A valid report shows `PASS` and returns status 0. An invalid report shows `FAIL` and returns status 1. This check does not certify the performance targets
- The stage lines of the published frames (`stage, ms`) use only the frames of the path that the run measures: the corrected frames, or the source frames when the run starts with `--bypass`. The report gives the count of the other frames in the window and keeps them out of these lines. The frame counts and the losses use all published frames. The table of the last 900 values of each host stage has all frames. Test: `FrameMeasurementTests.sourceFrames`
- When a frame of the run has the outcome `renderFailed`, `poolFull` or `colorUnsupported`, the report ends with a `FAIL` line with the count and returns status 1, also when the client check shows `PASS`. Test: `MeasurementWindowTests.exitStatus`
- Test: the run on the machine

#### Scenario: distinguish input delays from client losses

- Measure capture age at entry to the host callback for every input in the window. Include frames that the scheduler replaces. Include both window edges in the longest input gap. Keep the published frame statistics separate
- For each publication in the window without a receipt, match the first client drop notification by full presentation time. Count late frames, exhausted buffers, discontinuities and other reasons. Count missing publications without a matching notification separately. A discontinuity does not specify the number of frames lost
- After the run, list the first ten missing receipts in input order. Give the callback offset from the window start, capture age, time to sink acceptance and notification reason. Do not infer that the extension sent an unconfirmed frame
- A notification does not count as delivery. Ignore duplicate notifications and notifications for received frames. Store only times and reason categories
- Tests: `FrameMeasurementTests.allCaptures` and `FrameMeasurementTests.clientDrops`

#### Scenario: the statistics

- When the statistics get a list of values or of frame times
- Then the percentile is the nearest rank, frames are counted in complete windows only, and a repeated frame is not a new frame
- Test: `Tests/BenchmarksTests/FrameStatisticsTests.swift`. The stage times in the window also use nearest rank. Test: `MeasurementWindowTests.stageTimes`

#### Scenario: a frame crosses a measurement boundary

- When the first delivery of a published frame is in the window, count it for throughput and gaps even if capture was before the window. Include the start and exclude the end. A repeat does not change the first delivery time
- For latency and loss, select frames by the time of the capture callback. A delivery after the end can complete this match without changing throughput or gaps
- Tests: `MeasurementWindowTests.clientBoundaries`, `repeated` and `exitStatus`

### Requirement: a global shortcut starts the bypass

REQ-14 of [REQUIREMENTS.md](../REQUIREMENTS.md). The host registers one shortcut with the Carbon hot key API, which is the fixed mechanism of [ARCHITECTURE.md](../ARCHITECTURE.md) sections 2 and 10.2. The shortcut starts the bypass and does not end it. The window of the host shows the shortcut, or the status of the system when the registration fails, and has a switch for the bypass. The host counts each frame that it publishes in bypass as `bypassed`. The argument `--bypass` starts a measurement in bypass.

#### Scenario: the bypass changes during publication or shutdown

- A switch update and the final buffer selection with sink enqueue cannot overlap. After an update returns, the next publication uses the new cause or keeps the source if the frame started in bypass.
- At stop, reject new effect observations. Drain callbacks and invalidate the old frame epoch before clearing Center Stage.
- Tests: `BypassSwitchTests.atomicPublication` and `CaptureMonitorTests.stopOrder`.

#### Scenario: frames in bypass

- When a measurement runs with `--bypass`
- Then each frame of the host has the outcome `bypassed`, the GPU time is zero at the source profile size and includes only scaling for larger input, and each client frame has the timestamp of a published frame
- Test: the run on the machine

#### Scenario: the shortcut with a different application in front

- When a different application has the keyboard focus, the host has no Accessibility and no Input Monitoring permission, and the user presses the shortcut
- Then the host starts the bypass, and its log has a line for the shortcut
- Test: the run on the machine with the keys of the user. Measured on 14 December 2026: the registration gave the status 0, and the log of the host has one line for each of three key presses of the user. The log does not record which application was in front. The host did not ask for the two permissions; their state in System Settings was not read

### Requirement: Center Stage stops the correction

REQ-18 of [REQUIREMENTS.md](../REQUIREMENTS.md) and [ARCHITECTURE.md](../ARCHITECTURE.md) section 5.9. The host reads the state of the macOS video effects on the camera after the start of the capture and at each change that the system reports. The properties are those of `AVCaptureDevice`: Center Stage, Portrait, Studio Light, background replacement, and a reaction in progress, with Edge Light as a class property. The SDK headers give all of them as key-value observable, but not Studio Light, and the host does not observe the class property of Edge Light: a change of only one of those two can be seen only at the next change of a different effect or at the next start. The host reads the state before the capture session runs, so the first frame sees it, and the block ends when the capture stops. While Center Stage is active, the host publishes the source frame as in bypass and counts the frame as `blocked`, not as `bypassed`. The window shows the active effects and, for Center Stage, the cause. The block ends when Center Stage ends. The report of a measurement gives the active effects at the end of the window. The warning for an effect state that is different from the training recordings is not built: there are no training recordings.

#### Scenario: the causes of a bypass

- Given a bypass of the user
- When Center Stage starts and then ends
- Then the cause is Center Stage while it is active, and the bypass of the user stays after it
- Test: `BypassSwitchTests.causes`

#### Scenario: no effect is active

- When a measurement runs on the built-in camera with no video effect turned on
- Then the report says that no effect is active, and each frame has the outcome `published`
- Test: the run on the machine. Measured on 14 December 2026

#### Scenario: Center Stage is active

- Given the stream from a camera with a format that supports Center Stage
- When the user turns on Center Stage in the video menu of macOS
- Then the frames have the outcome `blocked`, and the window shows the cause
- Test: the run on the machine with a camera that supports Center Stage. Not run. On 14 December 2026 `isCenterStageSupported` of each format was read without a capture: no format of the built-in camera of the reference machine supports Center Stage, and each format of one connected external camera supports it

### Requirement: the test pattern reaches a client without a change

The launch argument `--pattern <seconds>` starts the host without a window and without a camera. It publishes the test pattern in the pixel format of the source profile, with the Rec. 709 attachments. The pattern has eight bars: white, yellow, cyan, green, magenta, red, blue, and black. The pattern formats are the candidates of open decision 3 of the roadmap: `420v`, `420f`, and BGRA. Client check `pattern` reads the frames in the pixel format of the device and compares the center of each bar with the pattern. A screen capture of a target client that shows the pattern has no face, so it can be compared with the bars.

#### Scenario: the sink accepts no pattern frame

- When the run ends without an accepted frame
- Then the report shows `FAIL` and the process returns status 1. An accepted frame indicates success at the sink only
- Test: `MeasurementWindowTests.exitStatus`

#### Scenario: the values of the pattern

- When the pattern makes a buffer in each candidate format
- Then white, red, and black have the Rec. 709 values of the range, and a changed pixel in a bar is found
- Test: `TestPatternTests.values`, `TestPatternTests.buffer`

#### Scenario: a client of this project reads the pattern

- Given the host publishes the pattern
- When client check `pattern` reads the camera
- Then each frame has the exact values of the pattern
- Test: the run on the machine. Measured on 14 December 2026 for `420v` with the committed extension, and for `420f` and BGRA with temporary builds of the extension that are not committed. Each of the three runs had the result PASS. Not run: a target client

### Requirement: the host measures each capture format

The launch argument `--capture-formats <seconds for each format>` starts the host without a window. For each physical camera it uses one capture format for each frame size: the first format that supports the frame rate of the source profile. It requests the source pixel format. It sets both frame durations before session start and checks the active format after start. The duration flag shows whether the device accepted and kept the settings at startup. Use delivered frame counts to check the actual rate. Before each format it waits until the camera is connected, not suspended, and not in use by a different application. The window of a format starts at its first frame. The report gives, for each format, the pixel format of the camera format, the frame size that the camera supplied, the frames in one second, the longest gap, the frames that the session dropped, the capture timestamp to the callback for the first frame and at p50 and p95 when the timestamps are on the host clock, and the matrix, the primaries, and the transfer function of the first frame. It stores no frame. The measurement of the eye size uses the same capture.

#### Scenario: a run with the cameras

- When the measurement runs
- Then each format of each camera has a line with the values, or with the cause when the camera gave no frame
- Test: the run on the machine. The results are in [ROADMAP.md](../ROADMAP.md) section 2.2

#### Scenario: the camera sends one frame and stops

- When the first frame arrives, include it in the window. Count drops only from that instant up to the end, exclusive
- Then the final gap extends to the end of the window. For one frame the gap is the full window
- Test: `MeasurementWindowTests.captureBoundaries`

### Requirement: the host reports the camera functions

The launch argument `--camera-functions` starts the host without a window. The report gives the Center Stage control mode and the system settings of the video effects. For each physical camera it gives the exposure mode, support for exposure lock and continuous auto exposure, the model, the maker, the transport type, the count of formats that support Center Stage with their zoom range for Center Stage, the active state of each video effect, and the display zoom multiplier. It then finds the CoreMediaIO device with the identifier of the camera and gives each stream and each control object of the device: the class, the name, and each control value that the object has, with the access that the system reports for the value. The mode sets no function, so it does not show that a set has an effect. It stores no frame.

#### Scenario: a run with the cameras

- When the report runs
- Then each camera has its lines, and a camera with no control object shows only its streams
- Test: the run on the machine. The results are in [ROADMAP.md](../ROADMAP.md) section 2.2

### Requirement: the host measures the eye size at each capture format

The launch argument `--eye-size <seconds for each format>` starts the host without a window. For each physical camera it uses one capture format for each frame size: the first format that supports the frame rate of the source profile. It finds the face landmarks of Vision, with an explicit revision, in the newest frame, and it stores no frame. The window of a format starts at its first frame. The report gives, for each format, the frame size that the camera supplied, the count of frames, the count of frames with one face, and the medians in pixels of the eye width, of the distance between the pupils, and of the box of the two eyes. A frame with no face, with more than one face, or with no eye landmarks gives no size, and the report counts each cause. The distance between the user and the camera is not measured.

#### Scenario: one face has no eye landmarks

- When Vision finds one face without usable eye landmarks
- Then the report counts one face and one missing set of landmarks. Only frames with eye sizes contribute to the medians
- Test: `MeasurementWindowTests.faceCounts`

#### Scenario: the size from the landmarks

- When the eye outlines and the pupil centers of one frame are known
- Then the eye width is the mean of the longest distances in the two outlines, and it does not change with the roll of the head
- Test: `EyeSizeTests.size`, `EyeSizeTests.roll`, `EyeSizeTests.noOutline`

#### Scenario: a run with the user in front of the camera

- When the measurement runs
- Then each format of the camera has a line with the medians
- Test: the run on the machine. The results are in [ROADMAP.md](../ROADMAP.md) section 2.2

### Requirement: one producer

#### Scenario: the sink starts before the client list changes

- Reserve the sink for the authorized producer. An empty list at start must not release the reservation. Observe changes of `streamingClients` and check the current list on the device queue
- Start one read loop when the authorized client appears. Ignore duplicate events. Invalidate the loop on departure. A stop with no streaming producer or a disconnect releases a pending reservation
- Tests: `SinkLifecycleTests.delayedClientList`, `stopAndDisconnect` and repeated runs of `--pattern` with `--check pattern`

#### Scenario: a producer frame does not match the source profile

- When a sink frame has no image, or a different size or pixel format
- Then the extension does not send it to clients and counts it in its log. The producer timeout then gives clients the neutral frame. The producer is not verified, so this check limits what an unknown producer can send. It does not replace the identity check of open decision 29
- Test: `SinkLifecycleTests.sourceProfile` checks the predicate. The path in the installed extension is not run

#### Scenario: the extension stops reading the sink

- Given the stream of the host runs
- When `SinkStall.limit` consecutive frames get no output buffer or no place in the sink, because the extension stopped or the system replaced it. The frames that the extension did not read can hold all buffers of the output pool before the sink refuses a frame
- Then the host stops the stream and shows the cause. It does not show a stream that runs while clients get no host frame
- Test: `SinkLifecycleTests.stall` checks the count. `LocalPipelineTests.stoppedConsumer` checks a consumer that holds the output pool at each capture size, and the reset after it reads again. A stop of the installed extension during a stream is not run

#### Scenario: a second producer

- When one client is the producer and a different client starts the sink stream
- Then the extension rejects the start, and the first producer publishes without a change
- Test: the run on the machine: a second `--measure` while a first one runs. On 14 December 2026 the second run ended with the status -4 of `CMIODeviceStartStream`, the extension log had the rejection, and the first run had the result PASS

#### Scenario: the producer exits

- When the producer process exits without a stop
- Then clients get the neutral frame, and the sink accepts a new producer
- Test: the run on the machine. On 14 December 2026 a `--measure` process was stopped with `kill -9` while it published. Then client check `neutral` had the result PASS, and a new `--measure` had the result PASS

### Requirement: the stream continues after sleep and wake

The host gets the power messages of IOKit on its own queue, with no run loop. It increases the epoch when the system starts to sleep and when the system has power again. Thus a frame that was in work or pending before the sleep is not published after the wake. The host answers the sleep messages at once and does not delay the sleep. The capture session of the system stops its frames at the sleep request and starts them again after the wake, with no start by the host. While the host publishes no frame, clients get the neutral frame, as with an absent host. The reset of a temporal state at a wake is not built: there is no temporal state.

#### Scenario: sleep during a measurement

- Given a measurement of 120 s
- When the system sleeps after 30 s of the window and the user wakes it
- Then the log of the host has a line for the sleep and a line for the wake, the host publishes camera frames again after the wake, each published frame reaches the client of the measurement, and each client frame between the sleep request and the wake is a published frame or a neutral frame
- Test: the run on the machine with `pmset sleepnow`. Measured in one run on 14 December 2026: the system was asleep for 2 minutes and 10 s after one dark wake of 10 s, the log had the two lines, and the host published 1366 frames in the 60 s window after the wake. The report has the result FAIL, as designed: it counts the neutral frames as client frames with an unknown timestamp. Not shown by the run: that each such frame was neutral, the time from the wake to the first camera frame, and a frame that the epoch change stopped. No frame was in work at the sleep, so each host outcome was `published`

### Requirement: the clients do not change the work of the host

REQ-12 of [REQUIREMENTS.md](../REQUIREMENTS.md). The host publishes each frame one time to the sink, and the extension sends it to each client. The host does not know the number of clients. A client that reads slowly loses frames itself: it does not delay the host or a different client. The client check `slow` is such a client: it holds each frame for 0.2 s.

#### Scenario: recover from delayed inference and a sink refusal

- Run `--measure 10 --camera built-in --proxies <directory> all --stress-path`. Start with bypass off. This mode requires the proxy graphs and is separate from performance measurements
- Hold the capture queue for 450 ms after input 120 during warm-up. Report peak depth, input gaps and replacements. Check that publication resumes
- Delay the return from prediction 330 by 110 ms on the inference queue. Refuse the sink submission for prediction 360. Switch to bypass during predictions 390, 410 and 430 before the sink. End each bypass after 30 accepted frames including the frame in work
- Require pending frame replacement, one refusal, all 90 bypass frames, and at least 30 more predictions after the last switch. Reject unexpected outcomes. The normal client checks still apply
- Tests: `LocalPipelineTests.stressSequence`, `switchDuringGPUCompletion`, `slowConsumer` and the hardware run above

Use `build-gate -- Scripts/check-built-in.sh <signed app path> <compiled proxy directory> clients` for the direct client and stress checks. Use `hour` in place of `clients` for a 3600 s measurement. The script requires a direct path and writes text reports only. Success of the hour command confirms the measurement and timestamp checks. Assess losses and the performance limits separately.

#### Scenario: a client stays connected across a producer restart

- Start `--check restart` during a live stream. Stop the producer and start it again within the same check
- Require 15 consecutive live frames, then 15 consecutive neutral frames and then 15 consecutive live frames in order in 40 s. Reject a format error in any period
- Tests: `LocalPipelineTests.restart` and the built-in camera restart in [ROADMAP.md](../ROADMAP.md)

#### Scenario: two clients

- Wait for an outcome for each input after capture stops. Include a late result from the old epoch in the stale count. Compare generator calls with published frames over the same complete run when all outcomes are published
- Given a measurement, which is the producer and one client
- When a second process reads the camera with client check `live`
- Then both have the result PASS, each published frame reaches the client of the measurement, and each outcome of the host is `published`
- Test: the run on the machine. Measured on 14 December 2026

#### Scenario: a slow consumer

- Given a measurement
- When one process reads with client check `slow` and a different process reads with client check `live`
- Then all three have the result PASS, and each published frame reaches the client of the measurement
- Test: the run on the machine. Measured on 14 December 2026. The clients were processes of this project, not call clients

### Requirement: run the video path without camera access

Use `--measure <seconds> --source synthetic --output local`. The host selects this path before device discovery. It does not request camera access, open a CMIO stream, or write images. The input can use either capture size with `--format`. The local sink always requires the publication size. The scheduler, Metal passes, optional `--proxies` and bypass logic are the same as in the camera path.

Use `--fps` for the input rate, `--delay-ms` for the simulated capture delay, `--drop-every` to omit a source frame at an interval or `--missing-color-every` to remove the color attachments at an interval. The source uses absolute deadlines. Input omissions are separate from losses after submission. The report fails on empty input, incomplete delivery, wrong pixel IDs or non-increasing presentation times.

The [proxy generator warm-up](proxy-graphs.md#scenario-the-first-frame-uses-a-ready-generator) finishes before the delivery clock starts. The first timing of each frame stage includes the first frame. The report lists this timing separately from the nearest-rank percentiles of the last 900 samples of each stage. Without proxies one command buffer combines the crop and composite. GPU queue time starts before commit. The host footprint includes the local source and sink. The sampled peak can miss short peaks. At the nominal input rate without simulated omissions, a run of at least one throughput window also checks minimum deliveries, gaps, preparation and generator percentiles, the sampled peak and the final footprint against section 3 of REQUIREMENTS. These checks use the last timing window and the complete delivery counts. The longest gap includes the wait for the first frame and the interval from the last delivery to the end. It cannot confirm camera delay, call performance or model quality.

#### Scenario: verify every delivery on a slow host

- Use `--verify-delivery <seconds>` in place of `--measure <seconds>` for a local integrity test. Reject a command with both options. The CI matrix uses `Scripts/check-local-video.sh --verify-delivery <host executable> 1` and a separate [replay](recorder.md#requirement-replay-one-verified-video-stream-locally).
- Keep the original presentation times. Before the local source takes the next buffer, wait for a free scheduler slot if the active and pending slots are full. Use the pipeline drain timeout. Count only actual submissions. A failed frame releases its slot but does not count as an accepted frame. Require complete delivery and the same identity checks as in a measurement.
- This test can take longer than the input interval. Do not use its timing for throughput acceptance. The default matrix, `--measure` and live capture do not wait for a free slot. They keep the newest pending frame during overload.
- Tests: `LocalPipelineTests.deliveryUnderGPUStall`, `deliveryCountsActualSubmissions`, `stress` and `StreamGroupTests.roundTrip`

#### Scenario: the source ID survives scaling

- Each synthetic frame carries the low bits of its presentation time in the luma plane outside the edit region. Reject a different ID or a repeated timestamp. A second ID in the center must agree after the identity composite or bypass. A proxy replaces the center, so only the outer ID is checked for proxy output
- Tests: `LocalPipelineTests.identity`, `wrongCrop`, `publicationAndRecovery` and `Scripts/check-local-video.sh`

#### Scenario: bounded work and recovery

- During a burst keep the newest pending frame. After a color failure the next valid frame can publish. A full pool refuses a new allocation. A switch during GPU completion selects bypass. A change of epoch discards old work
- Tests: `LocalPipelineTests.stress`, `pressureAndRecovery`, `switchDuringGPUCompletion`, `slowConsumer`, `deliveryBoundaries` and `boundedStatistics`

#### Scenario: color and scaling

- Compare saturated red for each matrix, sRGB gray and the phase of alternating luma stripes after scaling with independent numerical values
- Tests: `FrameRendererTests.saturatedRed` and `transferAndScale`

### Requirement: measure the publication time

The extension stamps producer samples with the host time immediately before the source send. It reports frame age and its own footprint in complete blocks of producer frames. The client joins stamps by presentation time. It reports missing stamps explicitly if CMIO removes attachments. Client matches exclude frames the client did not receive.

#### Scenario: the client receives a stamp

- Reject publication before frame preparation or after client arrival. With no stamp, report the metric as unavailable
- Test: `FrameMeasurementTests.publication`. The built-in camera run with extension 14 verified transfer to the measuring client
