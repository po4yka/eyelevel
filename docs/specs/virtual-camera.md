# Virtual camera

This spec describes the current behavior of the virtual camera: the Camera Extension, and the host path that renders frames and sends them to it. The design is in [ARCHITECTURE.md](../ARCHITECTURE.md) sections 3, 4, and 10.1. This is the first part of [ROADMAP.md](../ROADMAP.md) work 0.1.

## Intent

A call client selects the camera "Eyelevel" and receives the video that the host publishes. In this part the generated image is the crop of the source frame, so the host publishes the camera frame, with a rounding difference of 1 at most in the composite bounding box. There is no ML.

## Invariants

- The extension contains no ML, no physical camera access, and no profile.
- The virtual camera has one source profile. Its values are in `Shared/VirtualCamera.swift`, and the host and the extension compile the same file. The pixel format there is a first candidate: it is open decision 3 of the roadmap.
- The sink accepts one producer: the first client that starts it. The extension does not verify that the producer is the host. This disagrees with [ARCHITECTURE.md](../ARCHITECTURE.md) section 10.1 and is open decision 29 of the roadmap. On macOS 27.2 with a development signature, `CMIOExtensionClient.signingID` is "unknown" for each client, and the sandbox of the extension refuses a code signature lookup by process identifier.
- When the host sends no frames, clients get a neutral frame. The extension does not repeat the last frame of the host.
- Work is bounded. The sink holds one frame. The scheduler of the host holds one active frame and one pending frame. A new frame replaces the pending frame, and the replaced frame is counted. The output buffers of the host come from a pool with a limit. A frame that cannot get a buffer or a place in the sink is dropped and counted. The capture callback gives the frame to the scheduler and does not wait for the GPU work.
- Each frame gets a frame identity when the scheduler receives it: `sessionID`, `epoch`, and a monotonic `frameID`. The output of a frame is published only when the scheduler confirms that the frame with this identity is the active frame and that its epoch is the current epoch.
- Each start and each stop of the camera increases the epoch. A frame of an old epoch is not published and is counted as `stale`. It stays the active frame until its GPU work completes.
- The host publishes a frame only after the GPU wrote its output buffer.
- The planes outside the composite bounding box are a copy without conversion. In the box, the composite adds only the change of the blend to the source values. Thus a pixel where the mask is 0 keeps its exact value.
- The color of a frame comes from its attachments. The range comes from the pixel format. A frame without a supported pixel format, matrix, transfer function, and primaries is dropped and counted. There is no default.
- The virtual camera is not a capture input of the host.

## Not goals of this part

- The normalized crop. The crop is the composite bounding box at scale 1: a fixed box of the crop size in the center of the frame. The mask is a proxy with a soft border.
- Chroma interpolation and chroma location. Each luma pixel takes the chroma of its 2 x 2 block.
- A wider gamut than Rec. 709, and a matrix other than Rec. 709 and Rec. 601.
- The parts of the frame context of [ARCHITECTURE.md](../ARCHITECTURE.md) section 3.1 that have no code: the camera identifier, orientation, transforms, geometry, and versions.
- The clock generation of [ARCHITECTURE.md](../ARCHITECTURE.md) section 3.2. There is no temporal state to reset.
- A change of epoch for a change of format, model, or profile. These changes do not exist.
- The handshake and the ledger of `frameID` of [ARCHITECTURE.md](../ARCHITECTURE.md) section 10.1.
- The stop of the physical camera when there is no client.
- Measurements with a call client, on battery power, for the test duration of [REQUIREMENTS.md](../REQUIREMENTS.md) section 3, and with a camera other than the first one. The added video delay of section 3.2 is work 0.5 of the roadmap.
- The stage times in the window of the host. They are not a measurement.
- The time of the publication in the extension. The measurement gives the time at a client, which is later.

## Requirements

The client check is a mode of the host: a second process of the host reads the virtual camera as a client. [AGENTS.md](../../AGENTS.md) gives the command. The scenarios below need the activated extension. The client check passed for `neutral` and for `live` on 14 December 2026 with the built-in camera, on the commit that added this spec. The client check `live` passed again on the same day on the commit that added the Metal path.

### Requirement: the signed extension activates

The host application, installed in `/Applications`, asks macOS to activate the extension. System Integrity Protection stays on.

#### Scenario: activation

- When the user selects Activate in the host and approves the extension in System Settings
- Then `systemextensionsctl list` shows `dev.po4yka.eyelevel.camera-extension` as `activated enabled`
- Test: manual, with `systemextensionsctl list`

### Requirement: one source profile

#### Scenario: a client reads the device

- When a client opens the camera "Eyelevel"
- Then the device has one format with the size, the pixel format, and the frame rate of the source profile, and each frame has the size of the source profile
- Test: client check `neutral` or `live`. Each run checks the device format and the size of each frame

### Requirement: neutral frame without the host

#### Scenario: the host does not publish

- Given the stream of the host is stopped
- When a client reads the camera
- Then each frame is black
- Test: client check `neutral`

### Requirement: the host publishes camera frames without a change

#### Scenario: the host publishes

- Given the stream of the host runs with a physical camera
- When a client reads the camera
- Then the client gets camera frames, and no neutral frame
- Test: client check `live`. This test does not compare pixels with the source frame. The comparison is not built

#### Scenario: the camera gives a different format

- When a captured frame does not have the size and the pixel format of the source profile
- Then the host drops the frame and counts it as `formatMismatch`
- Test: none yet

#### Scenario: stop and start

- When the user stops and starts the stream of the host several times
- Then the host publishes again, and no frame is counted as `poolFull` or `sinkFull`
- Test: manual. Five starts on 14 December 2026, then client check `live`

#### Scenario: the host stops and starts quickly

- When the host stops and starts the stream several times with no pause
- Then the extension reads the sink again after the last start, and a client receives live frames
- The start and stop events can reach the extension in a different order than the requests of the host. Thus the extension reads the sink of the client that streams at the time of each event
- Test: twelve changes with no pause, then the client check `live`. There is no unit test: the logic uses the clients of the CMIO stream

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

The launch argument `--measure <seconds>` starts the host without a window. One process is the producer and a client of the virtual camera. The run fails when the capture timestamps are not on the host clock, so all times of a report are on one clock. The presentation timestamp links the times of the host and of the client for each frame. The report states the test conditions at the start and at the end of the window, and the thermal state after each minute and at the end. The arguments `--proxies <directory> <compute units>` put the proxy graphs into the frame path: [proxy-graphs.md](proxy-graphs.md). The measured values are in [ROADMAP.md](../ROADMAP.md) section 2.2.

#### Scenario: a measurement window

- When the measurement runs with the built-in camera
- Then the report gives p50, p95, and the maximum of each stage, the new client frames in each window of 60 seconds, the longest gap, and the count of published frames that did not reach the client
- The report is valid only when no client frame has a timestamp that the host did not publish. The report then shows `PASS`
- Test: the run on the machine

#### Scenario: the statistics

- When the statistics get a list of values or of frame times
- Then the percentile is the nearest rank, frames are counted in complete windows only, and a repeated frame is not a new frame
- Test: `Tests/BenchmarksTests/FrameStatisticsTests.swift`. The count of repeated frames has no unit test

### Requirement: one producer

#### Scenario: a second producer

- When one client is the producer and a different client starts the sink stream
- Then the extension rejects the start
- Test: none yet

#### Scenario: the producer exits

- When the producer process exits without a stop
- Then the sink accepts a new producer
- Test: manual. The host was stopped with `kill -9` while it published on 14 December 2026. A new host started, then client check `live`
