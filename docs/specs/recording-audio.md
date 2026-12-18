# Recording audio

## Intent

Record system audio and the default microphone on the camera clock. Keep the two sources separate until the operator saves a [video](gaze-video.md).

## Invariants

- Start with both sources off. Preview stores no sound. Record only the selected sources, including startup and Space prompts. A [capture pause](recording-program.md#requirement-take-a-break) closes the audio tracks. A microphone can also pick up sound from speakers.
- Keep all samples and exports in local [data storage](../DATA_AND_TRAINING.md#1-privacy-rules). Do not send audio to training, the virtual camera or a service.
- Use the camera host clock. Never align samples by callback order or by the nominal camera rate. Use one bounded serial storage queue per audio source. Keep the camera and display queues separate.
- Bind each file to the camera index through the audio list in camera.json. Each source can occur only once.

## Non-goals

The player preview is silent. Do not import sound from external movies, cancel acoustic echo, select an input device or process speech.

## Requirement: Select sources independently

In **Record**, select **System audio**, **Default microphone** or both. For the recording command, add `--system-audio` or `--microphone` or both. Use `--record-screen` only to store the main display. System audio uses ScreenCaptureKit and requires Screen Recording access. Exclude the recording process. The microphone uses a separate capture session and requires microphone access. Stop on permission, device, clock or storage failure.

### Scenario: Prepare a recording

`WizardTests.sessionHandoff` checks the default, the microphone alone, both flags and the storage estimate. Keep the source selection only within the [current draft](recording-wizard.md#requirement-keep-one-recording-draft-in-memory). Test: `RecordingDraftTests.repeatKeepsSubsetAndRequiresConsent`. The estimate includes uncompressed samples for each selected source.

## Requirement: Store and verify samples

Convert each presentation time to host time and round it to a tick at 48 kHz. Store interleaved little-endian Float32 stereo in `system.f32` and `microphone.f32`. Copy mono to both channels. Clip to the recording window. Write zeros for a gap of at most one second. Remove a partial overlap. Reject a longer gap, a block that makes no progress, invalid samples and an empty source.

Store the source, first tick, frame count, inserted silence count, trimmed frame count and SHA-256 digest. A frame contains one sample per channel. Require overlap with camera time. Reject a missing interval of more than one second at either end before closing the recording and during verification. Check the file type, length and digest during verification.

### Scenario: Keep audio independent of video storage

Reserve the stereo byte count before copying the input. Each source permits at most 1 MiB of queued stereo samples and 256 blocks. Include copies in progress and the active write in both limits. Stop the recording on overflow or a copy or write error. Stop both input callbacks and drain each queue before closing its file. Close all files on failure. Do not complete the camera index after a failure.

In `RecordingStorageTests.audioDuringVideoStall`, hold the camera writer with eight Full HD frames queued. Both audio sources must store all samples before the camera writer resumes. `RecordingStorageTests.audioLimitsBeforeCopy` checks both limits. `RecordingStorageTests.failedAudioPreparationReleasesReservation` checks cleanup after an invalid clock.

### Scenario: Stop before the time limit

Set one cutoff on the host clock when the operator requests a stop. Do this before waiting for display confirmation or device shutdown. Reject new callbacks at or after the cutoff. Clip queued audio blocks at the cutoff for both sources. Later shutdown steps cannot extend the interval. `VideoSoundTests.sharedStopBoundary` checks late blocks and a block across the cutoff.

### Scenario: Correct packet boundaries and detect damage

`VideoSoundTests.packetTiming` checks start clipping, mono conversion, silence, overlap, clock errors, missing samples, invalid values and a change to file contents.

## Requirement: Mix on the video timeline

In **Source**, select **Export video…**. Allow export before gaze calibration. Require **Include camera** if the recording has neither a display nor a gaze map. Start at full gain for one source or half gain for each of two sources. Let the operator mute or adjust each source. Omit the audio track if both gains are zero.

Read the selected time interval from each file. Put silence outside a track. Add the scaled samples and limit each channel to the range from −1 to 1. Encode one stereo AAC track at 48 kHz. Start it at movie time zero. Use the same end time as the last selected picture. Feed each encoder input independently to prevent a full queue from blocking the other input.

### Scenario: Export a delayed signal

`VideoSoundTests.synchronizedClip` opens a generated recording without a gaze report. It exports an A–B clip, decodes the AAC track and checks its duration and the delay between the two signals. `VideoSoundTests.isolateSource` checks the microphone level with system audio off. `GazeVideoTests.roundTrip` checks a silent movie.

### Scenario: Check physical synchronization

Manual test **Audio and picture on device** requires consent to record. Use headphones. Play a local movie with a simultaneous flash and tone at each end. Record the display, camera and both sources. Clap in view of the camera at each end. Verify the session. Export each source alone and both together. Compare each tone to its flash and each clap to hand contact at both ends and after an A–B cut. Check for drift, missing sound and leakage from the muted track.
