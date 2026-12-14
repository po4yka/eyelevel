# Virtual camera

This spec describes the current behavior of the virtual camera: the Camera Extension, and the host path that sends frames to it. The design is in [ARCHITECTURE.md](../ARCHITECTURE.md) sections 3, 4, and 10.1. This is the first part of [ROADMAP.md](../ROADMAP.md) work 0.1.

## Intent

A call client selects the camera "Eyelevel" and receives the video that the host publishes. In this part the host publishes each camera frame without a change. There is no ML.

## Invariants

- The extension contains no ML, no physical camera access, and no profile.
- The virtual camera has one source profile. Its values are in `Shared/VirtualCamera.swift`, and the host and the extension compile the same file. The pixel format there is a first candidate: it is open decision 3 of the roadmap.
- The sink accepts one producer: the first client that starts it. The extension does not verify that the producer is the host. This disagrees with [ARCHITECTURE.md](../ARCHITECTURE.md) section 10.1 and is open decision 29 of the roadmap. On macOS 27.2 with a development signature, `CMIOExtensionClient.signingID` is "unknown" for each client, and the sandbox of the extension refuses a code signature lookup by process identifier.
- When the host sends no frames, clients get a neutral frame. The extension does not repeat the last frame of the host.
- Work is bounded. The sink holds one frame. The output buffers of the host come from a pool with a limit. A frame that cannot get a buffer or a place in the sink is dropped and counted. The capture callback does not wait.
- The virtual camera is not a capture input of the host.

## Not goals of this part

- The Metal crop, the color conversion, and the composite. The host copies the planes on the CPU.
- The scheduler with one active frame and one pending frame, and the frame identity of [ARCHITECTURE.md](../ARCHITECTURE.md) section 3.1. The copy runs in the capture callback.
- The handshake and the ledger of `frameID` of [ARCHITECTURE.md](../ARCHITECTURE.md) section 10.1.
- The stop of the physical camera when there is no client.
- Measurements. The host shows stage times, but no number of this part is a measurement of the project.

## Requirements

The client check is a mode of the host: a second process of the host reads the virtual camera as a client. [AGENTS.md](../../AGENTS.md) gives the command. The scenarios below need the activated extension. The client check passed for `neutral` and for `live` on 14 December 2026 with the built-in camera, on the commit that added this spec.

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

### Requirement: one producer

#### Scenario: a second producer

- When one client is the producer and a different client starts the sink stream
- Then the extension rejects the start
- Test: none yet

#### Scenario: the producer exits

- When the producer process exits without a stop
- Then the sink accepts a new producer
- Test: manual. The host was stopped with `kill -9` while it published on 14 December 2026. A new host started, then client check `live`
