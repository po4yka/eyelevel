# Recorder

This spec describes the current behavior of the recorder: the storage of camera frames without loss, and the bit-exact test. The requirements are in [DATA_AND_TRAINING.md](../DATA_AND_TRAINING.md) section 2. This is the first part of work 0.9 of [ROADMAP.md](../ROADMAP.md).

## Intent

The recordings for training need the exact pixels of the capture buffer and their metadata. The recorder stores each frame of one camera as it arrives, reports each frame that the capture session dropped, and can prove later that the stored data decodes to the captured data.

## Invariants

- A recording has the face of the user. It starts only on the explicit launch argument `--record`, and the user gives the directory. The user gives an absolute path of a directory that Git ignores, for example `data/` ([DATA_AND_TRAINING.md](../DATA_AND_TRAINING.md) section 1). The recorder does not check that Git ignores it. The files are readable only by the user. The recorder sends nothing and logs no image.
- The stored pixels are the rows of each plane of the buffer that the capture output gives, without the row padding. The capture output can scale or convert the camera format before that (see the not goals). Each plane is stored with LZFSE, or without compression when LZFSE does not make it smaller. The recorder adds no lossy step.
- Each frame has the SHA-256 of its plane rows before compression. The bit-exact test decodes each frame and compares the hash.
- The recorder stores the frames in the capture callback, on the capture queue. It has no queue of frames. When the disk is slow, the capture session drops frames, and the recorder writes each dropped frame to the index.
- A recording is never written over. A directory that has a file of a recording is refused.
- A complete stream ends with an end record. A stream that stopped at an error or before its end has none, and the bit-exact test fails for it.
- The recorder does not run Vision and does not change the frame.

## Not goals of this part

- The fixation targets on the screen and their events. Thus a recording of this part has no gaze labels.
- More than one camera at the same time, and the screen flash check. They are work 0.13 of the roadmap.
- The selection of the camera, the capture format, and the capture resolution. The recorder uses the first camera and the capture configuration of the virtual camera path.
- The selection of the storage format. LZFSE on each plane is the first candidate of open decision 5 of the roadmap. Its compression ratio and write speed are not measured.
- A hybrid format, a video codec, and packed pixel formats.
- A tool that reads a recording in Python. The attachments are text now and get a typed form with that tool.
- A report of frames that the camera did not supply. The index has the frames that the capture output dropped.

## Format

A stream is one directory with two files.

- `frames.bin`: the planes of all frames, one after the other.
- `index.jsonl`: one JSON object on each line, in capture order. An object has `frame` or `dropped`. The last line of a complete stream has `end`, with the count of frames, the count of dropped frames, and the size of `frames.bin`.

A `frame` has `index`, the presentation timestamp as `presentationValue` and `presentationTimescale`, `hostSeconds` (the host clock at the capture callback), `pixelFormat` (the four-character code as a number), `sha256`, `attachments` (the propagated attachments of the buffer as text, with the color keys), `effects` (the state of the macOS video effects on the camera), and `planes`. A plane has `width`, `height`, `bytesPerRow`, `offset` and `storedLength` in `frames.bin`, and `rawLength`. When `storedLength` is equal to `rawLength`, the plane has no compression.

A `dropped` has the presentation timestamp and the `reason` that the capture session gives.

## Requirements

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

#### Scenario: a recording is not written over and a packed format is refused

- When a second writer opens the directory of a recording, or a frame has the format 32BGRA
- Then the writer gives an error
- Test: `refusals` in `Tests/RecorderTests/FrameStreamTests.swift`

### Requirement: the host records the first camera on a command

The launch argument `--record <directory> <seconds>` starts the host without a window. It records the first camera to `<directory>/<start time>/<camera name>/`, then prints the count of frames and of dropped frames, the raw size and the stored size, the time to store one frame, and the result of the bit-exact test on the new stream. The launch argument `--verify <stream directory>` runs only the bit-exact test. The process ends with status 0 only when each frame passes, the stream structure has no fault, and the stream has a frame. A frame without an image buffer goes to the index as a dropped frame.

#### Scenario: a recording from the camera

- When the user runs the recorder with the built-in camera
- Then the report ends with `PASS`, and the index has one line for each frame and each dropped frame
- Test: the run on the machine, on a command of the user. It is not run yet
