# Recorder

This spec describes the current behavior of the recorder: the storage of camera frames without loss, the bit-exact test, and the fixation targets on the screen. The requirements are in [DATA_AND_TRAINING.md](../DATA_AND_TRAINING.md) section 2. It covers parts of work 0.9 and 0.13 of [ROADMAP.md](../ROADMAP.md).

## Intent

Use the [recording wizard](recording-wizard.md) to preview and then launch the recording command. Preview frames never enter the recorder. To inspect gaze after recording on separate days, open the [target map](tracker-evaluation.md#requirement-inspect-screen-gaze-in-accuracy).

The recordings for training need the exact pixels of the capture buffer and their metadata. The recorder stores each frame of one camera as it arrives, reports each frame that the capture session dropped, and can prove later that the stored data decodes to the captured data.

The camera selector follows the [capture rules](virtual-camera.md#scenario-use-only-the-built-in-camera). The built-in selector cannot fall back to another camera.

The [gaze calibration wizard](gaze-calibration.md) reads existing recordings offline. It sends new recording requests through the normal preview and confirmation steps.

For optional [screen recording](screen-recording.md), use `--record-screen`. The camera stream contains a separate display directory. Its checksum is part of the camera metadata.

For [recording audio](recording-audio.md), select each source separately. Verification also checks the selected audio files.

The [chat controller](chat-recording.md) uses `--chat-control` with a guided session day. Check for cancellation before capture. Read requests only in the current attempt directory. Use the same pause and stop paths as the target window. Test: ChatCaptureTests.scopedRequests.

## Invariants

- A recording has the face of the user. It starts only on the explicit launch argument `--record`, and the user gives the directory. The user gives an absolute local path without parent references ([DATA_AND_TRAINING.md](../DATA_AND_TRAINING.md) section 1). The recorder resolves symbolic links before it requests camera access. In a checkout, it accepts only a directory in the top-level `data/` tree that passes `git check-ignore`. Outside a checkout, it also requires a directory in a `data/` tree. The nearest existing directory must be on a known local volume. The recorder rejects iCloud items and known sync paths. It checks the path again after it makes the directory. Git ignores each recording file name in this project. Request owner access only. See the [privacy rules for removable storage](../DATA_AND_TRAINING.md#1-privacy-rules). The recorder sends nothing and logs no image.
- The stored pixels are the rows of each plane of the buffer that the capture output gives, without the row padding. The capture output can scale or convert the camera format before that (see the not goals). Each plane is stored with LZFSE, or without compression when LZFSE does not make it smaller. The recorder adds no lossy step.
- Each frame has the SHA-256 of its plane rows before compression. The bit-exact test decodes each frame and compares the hash.
- Copy visible rows, time, color attachments and effect state in the capture callback. Release the camera buffer after the copy. Write frames and drops in capture order. On fixed storage, use one queue for hashes, compression and writes. On a removable volume, use two compression workers and a [separate bounded writer](#scenario-absorb-short-stalls-on-a-removable-volume). Each [audio source](recording-audio.md) has its own bounded queue and reserves the stereo byte count and a block slot before the copy. Each video stream reserves up to 32 MiB for uncompressed pixels before copying. Charge at least 1 MiB per item, including drop records. The limit includes copies in progress. Keep the reservation until the write on fixed storage or until the transfer to the removable volume queue. Storage absorbs short stalls without retaining camera buffers. The live inference scheduler still permits one active frame and one pending frame. Exhaustion stops the session without an end record.
- A recording is never written over. A directory that has a file of a recording is refused.
- A complete stream ends with an end record. A stream that stopped before its end has none, and the bit-exact test fails for it. A capture error, an interruption, a storage error, a change of the fixation display, or a loss of focus that exceeds the limit stops the recording. The index gets no end record.
- When a recording completes, the recorder flushes each file to the storage device before it closes the file. The frame data is flushed before the end record is written. When the flush of an index fails, the recorder removes its end record, and when the flush of `session.json` fails, it removes that file. The flush asks the drive to empty its cache (`F_FULLFSYNC`). On a file system without that request it uses `fsync`, which does not. The flush of the directory entry is not requested. A stream that stopped before its end is closed without a flush.
- The recorder does not run Vision and does not change the frame.

## Not goals of this part

- The selection of the frames that have a gaze label. The recorder stores the events. A later step applies the rules of [DATA_AND_TRAINING.md](../DATA_AND_TRAINING.md) section 3.1: the answer, the time window after the symbol appears, and the iris position.
- The other recordings of [DATA_AND_TRAINING.md](../DATA_AND_TRAINING.md) section 3: smooth pursuit, targets off the screen, and the change of the screen brightness.
- The calibration of the display geometry. The target log has the size that the display reports, which is not a calibration.
- Optical measurement of pixel response, scanout at a particular row or camera exposure. Metal gives a display presentation timestamp. The camera supplies a frame presentation timestamp.
- Simultaneous physical capture and synchronization between cameras. The generated stream group below tests the file format only.
- The selection of the storage format. LZFSE on each plane is the first candidate of open decision 5 of the roadmap. See the [stage 0E measurement](../ROADMAP.md#22-stage-0-measured-results) for one camera and card.
- A hybrid format, a video codec, and packed pixel formats.
- Conversion of the text color attachments to a typed color profile.
- A count of frames that the camera never supplied. The verifier reports irregular presentation intervals separately from explicit drops.

## Format

A stream is one directory. The host writes the following files.

- `camera.json` for a single camera or the single synthetic test stream. Version 1 includes the session UUID, start time with offset, OS and app build, synthetic flag, device key, actual format and capture backend, output size and pixel format, effects, clock, requested duration, optional plan count and version, presentation rate when available, irregular intervals and mode changes. The target log supplies the display dimensions and the ratio of pixels to points on each axis. The generated three-stream group has no camera file.

- `frames.bin`: the planes of all frames, one after the other.
- `index.jsonl`: one JSON object on each line, in capture order. An object has `frame` or `dropped`. The last line of a complete stream has `end`, with the count of frames, the count of dropped frames, the size of `frames.bin`, the session UUID `sessionID`, `targetsSHA256`, and `indexSHA256`. The field `targetsSHA256` is the lowercase hexadecimal SHA-256 of the complete target file, including each LF, or the string `none` for a recording without targets. For `indexSHA256`, start with the exact bytes of all previous lines, including each LF. Append the exact bytes of `camera.json` when present. Append the uppercase UUID string, LF, the value of `targetsSHA256`, and LF as UTF-8. Calculate the SHA-256 of these bytes and use lowercase hexadecimal. Each line ends with LF. The reader rejects previous streams without these fields. The hash detects accidental changes. It does not authenticate the writer.

A `frame` has `index`, the presentation timestamp as `presentationValue` and `presentationTimescale`, `hostSeconds` (the host clock at the capture callback), `pixelFormat` (the four-character code as a number), `sha256`, `attachments` (the propagated attachments of the buffer as text, with the color keys), `effects` (the state of the macOS video effects on the camera), and `planes`. A plane has `width`, `height`, `bytesPerRow`, `offset` and `storedLength` in `frames.bin`, and `rawLength`. When `storedLength` is equal to `rawLength`, the plane has no compression.

A `dropped` has the presentation timestamp and the `reason` that the capture session gives.

A [guided recording scenario](scenarios.md) uses the same log. The session header includes the plan. A timed step starts with a confirmed surface and ends with `completed` when its duration elapses. Count each step once, including tasks without a visible target. Test: `scenarioLog`. The [player](player.md) reads the plan and events from the same verified log.

A session with fixation targets has one more file in the directory above the streams, `targets.jsonl`. Its first line has `session`: the same `sessionID` as the stream, the name of the display, its size in points, in pixels of the display mode, and in millimeters as the display reports it, the height in points of the camera housing at the top of the screen (`topInsetPoints`), the diameter of the symbol in points, the flag `captureTimestampsOnHostClock` set to true and `timingSource` set to `metal-presented-time-v1`. New logs identify the arrow and dot design with `symbolStyle` set to `arrow-v1`. Older logs without this field used the Landolt ring. Reject unknown styles. Tests: `FixationSessionTests.log` and `test_targets`. Each next line has `event`: `kind` (`shown`, `answered`, `timeout`, `interrupted`, or `ended`), `hostSeconds`, the `target` with its `index`, its center `x` as a fraction of the screen width from the left, its center `y` as a fraction of the screen height below the camera housing, from the top, and its `orientation`, and for an answer the `answer`. An answer is correct when it is equal to the orientation. An `answered`, a `timeout`, an `interrupted`, and an `ended` event remove the symbol. `interrupted` is the loss of the keyboard by the window with a symbol on the screen. `ended` is the end of the recording with a symbol on the screen. An `ended` event records the shared stop time in `captureCutoffSeconds`. A final answer or interruption also records this time if no camera frame reached the target onset. The last line of a complete log has `end` with the count of events.

The event field `hostSeconds` gives the control decision time or the time of the key press. Each event has a `timing` object. Its fields are `requestedSeconds` when the recorder submits the change, `presentedSeconds` from the [Metal drawable](https://developer.apple.com/documentation/metal/mtldrawable/presentedtime) and `confirmedSeconds` when the main thread handles the confirmation. Each value is in seconds on the host clock. A show event confirms the symbol. A removal event confirms the blank background. The index binds the complete log, including these times. Old logs without display confirmations cannot verify.

For the [coverage check](coverage.md), the reader assigns a frame to an active step from the first presentation up to the end event on the host clock. It excludes the end time and breaks. Test: `test_timed_and_lighting`.

## Requirements

### Requirement: synchronize target changes with camera frames

Keep one display change in flight. Submit an initial neutral surface to attach the new layer. After the initial surface or a refresh after idle time, wait for the display link to advance by at least three refresh periods and at least 80 ms. Start the pause at the presentation of that background. Each confirmed symbol starts the response timer. Each confirmed removal starts the next pause. Wait for the last removal before closing the log. Stop on a lost, out-of-order or invalid confirmation. The watchdog limit is two seconds. After at least 0.5 s without a change, submit the last confirmed image again and wait for the display link before the next change. This refresh must preserve the previous symbol or blank background. It has no event and cannot confirm a change. Keep the same watchdog for the complete request. A skipped initial surface has no label. Never substitute a timer, command completion or callback time for a presentation.

#### Scenario: check the display without a camera

Run the host executable with `--check-target-timing` on an active display. The check draws a neutral background and all four arrow directions in a small window. Each symbol has a blank frame after it. Wait 1.5 s before the first symbol and before its removal to test both changes after idle time. Require nine positive and increasing presentation times between request and confirmation. Print the delay in milliseconds for each transition. Do not start capture or publish video. `TargetRendererTests.arrowAtDisplayScale` checks all four directions, the dot for eyelid tasks, background, display scale and top inset on a rendered texture.

#### Scenario: receive input during a display change

Keep at most one arrow press while a symbol is pending. Compare the press time with the confirmed onset. Ignore an earlier key. A loss of focus invalidates the pending answer. Reject an overlapping submission, a stale callback and a zero presentation time. Check `TargetTimingTests.confirmedBoundaries`, `focusDuringPresentation` and `invalidPresentation`. Verify target overlap with frame presentation times in `RecordingIntegrityTests.targetOverlapUsesPTS`. Print p95 and maximum request-to-presentation delay with the target counts.

### Requirement: a stream stores frames without loss

The stream writer accepts the 8-bit and the 10-bit bi-planar YCbCr 4:2:0 formats, in video range and in full range. It refuses each other pixel format.

#### Scenario: stored planes are equal to the captured rows

- When the writer stores a frame of noise, a constant frame, and a 10-bit frame, in buffers with row padding
- Then the reader gives planes that are equal to the rows of each buffer without the padding, the noise plane has no compression, and the index has the timestamps, the pixel format, and the effects
- Test: `bitExact` in `Tests/RecorderTests/FrameStreamTests.swift`

#### Scenario: the bit-exact test finds a changed byte

- When one byte of `frames.bin` changes
- Then the bit-exact test reports the frame that has the byte, and no other frame
- Test: `bitExact` in `Tests/RecorderTests/FrameStreamTests.swift`

#### Scenario: a stream that is not complete fails

- When the index loses its end record or a frame line, or `frames.bin` loses its last byte
- Then the reader reports a fault of the stream structure
- Test: `incomplete` in `Tests/RecorderTests/FrameStreamTests.swift`

#### Scenario: invalid frame metadata or file ranges

- When a record is empty, has more than one kind, has a bad timestamp or has incorrect plane dimensions, lengths, format or offsets
- Then the reader rejects the record before it allocates memory for its pixels. It checks two planes, the row sizes of the format, and consecutive byte ranges within the file. It limits each dimension to 8192 pixels and each index line to 1 MiB
- The reader processes one frame at a time. It counts all failed frames and retains at most ten example indexes. A change to other frame metadata also fails the index checksum
- Test: `FrameStreamTests.invalidIndex`, `FrameStreamTests.bitExact`

#### Scenario: a recording is not written over and a packed format is refused

- When a second writer opens the directory of a recording, or a frame has the format 32BGRA
- Then the writer gives an error
- Test: `refusals` in `Tests/RecorderTests/FrameStreamTests.swift`

### Requirement: the recorder shows fixation targets and stores their events

With `--targets <count>` after the arguments of `--record`, a window on the complete screen that has the menu bar shows one symbol at a time on a gray background: a small arrow in a white disk with a high contrast border. The border is the same for all directions. Press the matching arrow key. A key that the user holds is one answer, and an answer after the timeout is a timeout. An answer or a timeout removes the symbol, and the next symbol comes after a pause. The Escape key or a quit from the Dock ends the recording, and the result is that of a recording that ended at its time. No target is shown while the window is not the key window: a symbol on the screen goes away with an `interrupted` event, and that target is not shown again. The recording fails when that state continues for a time that is a design value, because the answers go to a different application. The display does not sleep and the pointer is not visible during the recording. The recording ends after the last target or after `<seconds>`, the one that comes first. The positions are a grid with more positions near the center, in a random order, and each pass shows each position one time. The timeout, the pause, the grid, and the size of the symbol are design values in the code. The window shows no camera image.

#### Scenario: a plan covers the grid

- When a plan has more targets than the grid has positions
- Then each pass has each position one time, the plan has each orientation, and the positions have their fixed values
- Test: `plan` in `Tests/RecorderTests/FixationSessionTests.swift`

#### Scenario: one target at a time

- When the time passes and the user answers
- Then the session shows a target only after the pause, an answer has an event with the answer and removes the symbol, an answer without a symbol has no event, a target without an answer gets a timeout event, a late answer is a timeout, a window without the keyboard removes the symbol with an `interrupted` event, and the end of the recording removes a symbol with an `ended` event
- Test: `session` in `Tests/RecorderTests/FixationSessionTests.swift`

#### Scenario: the camera starts late

- When the pause before a target ends and the recorder has not stored a camera frame
- Then no target appears until the first frame is stored. A target that ends before the first frame would make the complete recording invalid. A rehearsal has no camera and does not wait
- Test: `FixationSessionTests.waitForCamera`. A late start of a physical camera is not run

#### Scenario: the target log is complete or gives an error

- When a log is written and read, and then loses its end record or an event line
- Then the first read gives the session and the events, each later read gives an error, and a second log in the directory is refused
- Test: `log` in `Tests/RecorderTests/FixationSessionTests.swift`

#### Scenario: a delayed key or an invalid target sequence

- Read host time before and after system uptime. Use the midpoint for the offset. Repeat the measurement up to three times if the interval exceeds one millisecond. Ignore an invalid arrow timestamp or an uncertain offset. Limit a future offset of at most one millisecond to the measured time. Always accept Escape. Test: `RecordingStopTests.keyClock`
- When a key press precedes the current symbol, the recorder ignores it
- When the log has a missing event, a different target in a pair, an invalid answer field, a time that goes backwards or an answer at or after the timeout, verification fails even if the count is correct
- Test: `FixationSessionTests.session`, `FixationSessionTests.malformedEvents`

#### Scenario: stop all sources together

Escape and Quit shorten the same recording interval for camera, display and [audio](recording-audio.md). Stop accepting samples before draining each source. Test: `VideoSoundTests.sharedStopBoundary`.

#### Scenario: stop during the last display change

On Escape, Quit or the deadline, freeze the shared cutoff immediately. Wait for display confirmation of the pending change and the final removal. Do not extend capture. The last target can appear after the last frame or even after the cutoff if the display request was in flight. Retain its confirmed times and the `ended` event. Do not count this step for coverage or training. Keep earlier valid visits.

Only the final removal can carry a cutoff. Require the show decision, the last camera timestamp and the last frame callback to precede it. For `ended`, require the removal decision to occur at or after the cutoff. For `answered` or `interrupted`, require the decision to precede the cutoff and the target onset to be later than the last frame. Keep at most one such removal pending until the next event or the final queue drain. Preserve the original response and times. Give no coverage or training credit to a step without frames. Reject every other interval outside the frame range. Check the same rules in both readers. Tests: `RecordingStopTests.terminalCutoff`, `RecordingStopTests.earlyRemoval`, `RecordingStopTests.invalidCutoff`, `test_terminal_cutoff`, `test_early_removal` and `test_invalid_terminal_cutoff`.

#### Scenario: the deadline occurs while a different window has the keyboard

- When the recording reaches its deadline, the timer ends the session before it checks focus or shows a new symbol. The deadline includes camera startup. The capture callbacks independently reject frames and drops from the deadline onwards
- When the window gets the keyboard again after the deadline, no new target appears
- Test: `FixationSessionTests.deadline`

#### Scenario: targets on the screen

- When the user runs a recording with targets
- Then each symbol is visible at its position with the arrow in the planned direction, each arrow key gives an answer, and the report has the counts of the targets and of the answers
- Test: the run on the machine, on a command of the user. It is not run yet

### Requirement: monitor a guided recording in real time

#### Scenario: check storage and continuity

For a scenario, publish a numerical snapshot after a successful write. Count stored frames and explicit drops separately. Use the writer continuity checks for irregular presentation intervals and changes to layout or effects. Use the latest 31 presentation timestamps for the rolling rate. Show no rate before the window is full. Report arrival-to-storage time and the reserved fraction of the camera queue at the latest frame write. Check free space on the recording volume at the first frame and then at the usual reserve checks. Display the results in the [scenario prompt](scenarios.md#scenario-review-live-quality). Do not show a camera image. Tests: `LiveQualityTests.compareWithVerification` and `LiveQualityTests.livePanelLayout`.

Warn about discontinuity, a second without a recent stored frame, less than twice the disk reserve, queue use at or above three quarters, a write delay of at least a quarter second or a rolling rate outside the preview tolerance. The warnings are advisory. Keep all failure rules, the deadline, end record and bit-exact verification unchanged. Tests: `LiveQualityTests.storageAndFreshness`, `RecordingReliabilityTests.overflowStopsCapture` and `RecordingReliabilityTests.failedWorkerCannotSeal`.

#### Scenario: offer a written frame to the wizard

Only the [wizard host](recording-wizard.md#scenario-inspect-samples-during-recording) can check an image during a guided recording. The recorder sends a small frame description after storage. Do not retain pixels for the check. Use one private nonblocking local channel per recording. Allow one outstanding request. Send at most two requests per second. Skip the request if half the queue is reserved or the latest write took at least a quarter second. A missing or late result cannot block storage. Expire a request after two seconds. Ignore replies for another index. Expire the optional scene brightness with its image result. Check with `LiveQualityTests.livePanelLayout`. Do not offer frames in the final test split. Tests: `LiveQualityTests.skipAnalysisUnderLoad`, `LiveQualityTests.compareWithVerification`, `LiveQualityTests.ignoreForeignAndDuplicateReplies` and `LiveQualityTests.channelIsolation`.

### Requirement: the host records the selected camera on a command

The launch argument `--record <directory> <seconds>` starts the host without a window, or with the target window when `--targets` or `--scenario` is given. Use the [capture selection options](virtual-camera.md#requirement-select-a-camera-and-capture-mode) to select a camera and format. The recorder writes the selected camera to `<directory>/<start time>/<camera name>/`, then prints the count of frames and of dropped frames, the raw size and the stored size, the time to store one frame, and the result of the bit-exact test on the new stream. The launch argument `--verify <stream directory>` checks integrity and capture continuity. When the session of the stream has a target log, the test reads it too. The process ends with status 0 only when each frame passes, the stream structure has no fault, the target log agrees with the end record, and the continuity check passes. A frame without an image buffer goes to the index as a dropped frame. For [paired display capture](screen-recording.md), count initial camera frames and drops before the first display timestamp separately. Preserve all later camera timestamps and drops. Tests: `RecordingStorageTests.pairedCameraStart` and `RecordingStorageTests.pairedStartRetainsDropsAndClockFailures`.

#### Scenario: record on an SD card

Select the root of a writable local removable volume. Create or reuse `Eyelevel/data` on that volume. Reject symbolic links and a folder on a different volume. The command `--prepare-recording-volume <absolute mount path>` applies the same checks and returns the data path as a JSON string. It does not start capture. Keep the program, recordings, reports and catalogs in the selected data folder. The format and verification rules stay the same. Check day assignments within this folder. Use one folder for the complete collection.

If the volume is missing, reject the destination. Do not use free space from the system disk or redirect the recording. A write failure stops capture. Where exclusive rename or hard links are unavailable, [create metadata files exclusively](../decisions/0006-exclusive-metadata-on-removable-storage.md). Never replace a report or catalog.

Tests: `RecordingIntegrityTests.recordingVolume`, `RecordingIntegrityTests.exclusiveMetadata`, `test_missing_recording_volume` and `test_no_hard_links`. Manual check on exFAT: prepare the volume, run `--synthetic-record` in a new directory under its data folder and run `--verify` there. Check the catalog with the dataset loader on a synthetic rig. A generated pattern cannot establish the sustained write rate for a camera.

#### Scenario: absorb short stalls on a removable volume

Give alternate frames to two workers. Each worker calculates the hash and compresses the planes. Collect the results in capture order. Keep only the encoded planes and their metadata in the [removable volume queue](../decisions/0007-buffer-encoded-frames-on-removable-volumes.md). Reserve at most 768 MiB per video stream and at most 512 items. Allocate space only for queued data. Charge the encoded size or 1 MiB, whichever is larger. Send dropped frame records through the same queue. The writer assigns stream offsets and frame numbers in order. Synchronize pixel data after each batch of at least 16 MiB. Keep the recovery markers and the final flush in their original order.

Count a frame only after the write succeeds. Include both queue delays in arrival-to-storage time. Show the higher queue utilization in live quality. Report the two peak reservations separately. Drain compression before the writer on stop or failure. A full queue or a failed write prevents the end record. Tests: `RecordingReliabilityTests.removableBacklogPreservesOrder`, `RecordingReliabilityTests.removableBacklogExhaustionStopsCapture` and `RecordingReliabilityTests.failedWorkerCannotSeal`.

#### Scenario: save a guided catalog

The Python launcher uses `--capture-day YYYY-MM-DD` for the date check and publishes its own catalog. The wizard passes `--session-day YYYY-MM-DD` with the scenario and a private session folder under data/gaze. Check split assignments across all catalog.json files in the selected data folder. Permit an absent gaze folder on first launch. Before permission requests and again before session creation, reject a duration that reaches the next local day. Check the local date and split again after verification. Request mode 0700 for new session and parent directories. Write a new private catalog.json only for a usable physical stream with a target log on the host clock. Keep the relative stream path, day, split, scenario, nominal rate, camera key, mode and planned step count. Do not replace an existing catalog. Tests: `WizardTests.sessionHandoff`, `RecordingAuditTests.dayBoundary`, `RecordingAuditTests.launchDate` and `RecordingAuditTests.catalogScopeAndFirstLaunch`.

#### Scenario: reject an unsafe recording before opening a camera

- Before the permission request, require space for the uncompressed planes at the selected size and nominal rate for the requested duration. Use the delivered pixel format. Each 8-bit sample needs one byte. Each 10-bit sample needs two bytes. The current camera output is 8-bit. Reject unsupported formats. Include the selected display and sound tracks. Add a reserve of 1 GiB. This is a conservative estimate. Check the reserve again when the sink starts. The storage queue checks it after each 30 frames before it writes the next frame. A failed check stops the recording.
- Test: `RecordingReliabilityTests.reserve`

#### Scenario: drain the writer before completion

- Stop capture and drain accepted writes before reading the counters or closing the stream. Synchronize the target log and frame data before committing the end of the index. Synchronize the index before success. On an index write or flush error, attempt to remove the end record and report failure.
- Retain the last 3600 arrival-to-storage durations. These include the copy, queue delay, compression, hashes and writes.
- Tests: `RecordingReliabilityTests.drainBeforeClose`, `overflowStopsCapture`, `transientStall`, `excessBytesRejectedBeforeCopy`, `failedWorkerCannotSeal`

#### Scenario: abort all sources on a failure

On a startup or capture failure, stop the camera, display and sound sources. Drain accepted work and close the files. Keep the first failure. Do not add an end record to the camera index or complete a pending target log. If display, audio or target finalization fails, finish cleanup and leave the camera index incomplete. A completed display file alone cannot validate the session. Test: `RecordingStopTests.failureDoesNotSeal`.

#### Scenario: distinguish intact pixels from continuous capture

- A continuous stream has at least two frames, no explicit drop, positive presentation intervals of at most 1.6 nominal frame periods and no change of size, pixel format or effects. This interval limit is a diagnostic for the selected capture rate. It cannot detect loss outside the first and last frame.
- The command reports separate integrity and capture results. A failure of either makes the final result FAIL. The player can still inspect intact frames across gaps. Neither check confirms fixation or training coverage.
- Test: `RecordingReliabilityTests.intactButUnusable`

#### Scenario: recover an interrupted stream without completing it

- After 30 frames and at each multiple of 1800 frames, synchronize the pixels and index. Write an exclusive owner-only `prefix-<frames>.json` file with the session, counts, byte boundary and index checksum. Use `incomplete` in place of the target digest. No marker goes in the index. Each marker covers the entire prefix. A partial marker does not change earlier markers.
- From Training, run `uv run python -m eyelevel_data.recovery <marker>` with the last intact marker. If the last marker or its data was cut short, select an earlier marker. The Python function `recover(path)` yields verified metadata and decoded Y and UV planes. It does not use target events, change the source, or admit incomplete data to training.
- Tests: `test_interrupted_prefix` and the camera-free recording check in CI.

#### Scenario: exercise the writer without a camera

- Run the host with `--synthetic-record <new local directory under data/> <whole seconds>`. A paced 720p pattern enters the recording sink. Compare the frame count, timestamps and decoded bytes after the last write. Prepare each buffer before the delivery deadline. Use a fixed clock for the deadlines. After a late wake-up, allow at most half a frame period of correction on the next interval. Report the wall-clock rate separately. Presentation timestamps are simulated. Storage duration is measured. The patterns do not establish the compression ratio of a face recording.
- Test: the camera-free recording check in CI.

#### Scenario: record at capture resolution

- When the capture size exceeds the publication size, the writer receives the complete capture buffer before any scaling. A size or pixel format mismatch fails the session
- Test: `CaptureModeTests.recording` checks both plane lengths and the bit-exact read. A recording with a physical camera requires an explicit user request

#### Scenario: the target file belongs to this recording

- When a target file is missing, unexpected, from a different session, or has a changed answer, verification fails
- When a target interval does not overlap the interval from the first frame presentation timestamp to the last, verification fails except for the [final target with a verified cutoff](#scenario-stop-during-the-last-display-change). The reader also rejects a position outside the grid, a second symbol before the pause ends, and a presentation time that goes backwards across frames or drops
- Test: `RecordingIntegrityTests.targetBinding`, `RecordingIntegrityTests.invalidSession`, `FixationSessionTests.malformedEvents`

#### Scenario: the recording fails after a frame

- When the camera disconnects, capture stops or stalls, or a write fails, the recorder stops at the next check. It checks on each target timer tick or at intervals of at most 50 ms without targets. It checks the final camera status and storage error after the last callback
- Then the command reports a failure and a later verification fails
- Test: `RecordingIntegrityTests.interruptedRecording`, `CaptureMonitorTests.health`

#### Scenario: the display or target window changes

- When the screen configuration changes, the recorder compares the display ID, display mode, dimensions, and top inset to the initial values. It also checks that the window still covers that display
- Then a mismatch stops the recording with a failure
- Test: `RecordingIntegrityTests.displayChange` checks the comparison. A change of the physical display during a recording needs a run on the machine

#### Scenario: the recorder checks the request before it asks for camera access

- When the duration is nonfinite, nonpositive or longer than one day, the target count is outside 1 through 10000, or the path is invalid, the recorder rejects the request
- The duration and count limits are design values that bound the timer and the target plan
- Test: `FixationSessionTests.limits`, `RecordingIntegrityTests.localStorage`

#### Scenario: a recording from the camera

- When the user runs the recorder with the built-in camera
- Then the report ends with `PASS`, and the index has one line for each frame and each dropped frame
- Test: the run on the machine, on a command of the user. It is not run yet

#### Scenario: release the capture and the writer

- When the owner releases a capture and its recording sink
- Then the callbacks keep neither object alive. The sink uses a weak reference to read effects
- Test: `RecordingSinkTests.lifetime` constructs the capture without starting a camera

### Requirement: write and verify three streams together

`--synthetic-rig <new directory>` writes three generated streams under an existing local data directory. The writers have a common session ID, one time base and one optional target log digest. Each producer writes synchronously. An error stops the group. Only the owner can close the group after the producers stop. The session end in `session.json` binds each stream name to its complete end record. Physical multi-camera capture is outside this mode.

#### Scenario: check alignment

- `--verify-rig <directory>` checks all three stream ends, hashes, frame counts, drops and target logs. It finds two complete bright pulses in sampled luma and gives the first edge offset and the change of offset relative to the first stream. The provisional detector rejects a single bright frame, a third pulse and an unfinished pulse. It assumes an initial dark interval
- Tests: `StreamGroupTests.roundTrip`, `incomplete`, `foreignStream`, `abortOnWriteError` and `ambiguous`. Accuracy on actual display flashes is unmeasured

### Requirement: replay one verified video stream locally

Use `--measure <seconds> --source replay --stream <stream directory> --output local` with the matching capture size. Verify the complete stream first. Read one frame at a time, restore visible plane rows and the three color keys, and rebase presentation times on the host clock. The duration limits the replay interval. Verification can take longer. The input must use the current capture pixel format. This mode does not publish video to other applications or reproduce camera effects.

#### Scenario: replay generated input

- A verified stream passes through the scheduler, renderer and local sink. In [delivery verification](virtual-camera.md#scenario-verify-every-delivery-on-a-slow-host), wait for capacity before taking each replay buffer. Require all frames in the selected interval. Reject a damaged stream before replay
- Test: `StreamGroupTests.roundTrip` and the local CI command

### Requirement: bind the camera to the recording

#### Scenario: verify a stream after a move

In `RecordingIntegrityTests.boundCameraMetadata`, check that the camera key is the lowercase SHA-256 of the UTF-8 device selector. Keep the selector out of the metadata. Check the effect state, layout and session. Reject a change or removal of the camera file. In `test_moved_camera_and_catalog_tamper`, move the stream and retain the key.

For the optional spatial fields, follow [Camera placement](camera-placement.md). Include them in the camera metadata checksum. Test: `CollectionProgramTests.placementRoundTrip`.

The host accepts optional `--camera-position <description>`, `--lighting <description>`, `--distance-mm <positive eye-to-screen distance>` and `--zoom-setting <setting>`. Treat these as user observations. The default zoom is unknown. For a measured lens, follow [camera calibration](camera-calibration.md). The profile text is part of the recording. Check the device and zoom before capture, the active format at startup and the delivered frame layout and effects before completion. With targets, the native host accepts `--screen-corners-mm` as one comma-separated list of nine values in the order in [fixations](fixations.md).

The [recording program](recording-program.md) passes its profile UUID with `--collection-id`. Store it as `collectionID` with the operator label `position` in camera.json. A capture pause also stores `remainingSeconds` in the camera metadata and report. Include these fields in the existing metadata and index checks. Test: `CollectionProgramTests.resumeAfterRestart`.

#### Scenario: finish a guided recording

A repeat from [Coverage](coverage.md) starts a separate session with its own plan and target log. Create the [recording report](recording-report.md) during verification. Keep the catalog gate independent of task completion. A later verification must not replace the report. Test: `WizardTests.sessionHandoff`. Verify in the [session library](session-library.md) runs the same read-only stream check.
