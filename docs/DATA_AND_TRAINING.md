# Data and training

This document describes the recorder, the recordings, the data splits, the training method, the export, and the environments. The model contract is in [ARCHITECTURE.md](ARCHITECTURE.md). Target numbers are in [REQUIREMENTS.md](REQUIREMENTS.md).

**Status:** stage 0. The project has a single-camera recorder and an export for untrained proxy graphs. It has no trained model. References "v1.5 §N" and "v1.6 §22.N" point to the documents in [reference/](reference/). They give background. [ARCHITECTURE.md](ARCHITECTURE.md) section 15 lists the parts of them that are cancelled.

## 1. Privacy rules

- All recordings contain the face of the user. Keep them in `data/` on this Mac or on a private local [SD card](specs/recorder.md#scenario-record-on-an-sd-card). In a checkout, Git must ignore that folder. Keep the card secure. On exFAT, the mount controls access. Another computer can read the files. Do not sync the directory with another machine or service. The recorder checks the volume and rejects known cloud storage paths. It cannot detect every custom sync rule.
- [Screen recordings](specs/screen-recording.md) can contain private windows and notifications. Keep them local. Do not include display frames in training or upload them to a rented GPU.
- [Recorded audio](specs/recording-audio.md) can include private speech and other applications. Get consent before capture. Keep the audio files and movies local. Exclude them from training.
- Do not commit recordings, frames, model checkpoints, exported models, or calibration files.
- Diagnostic logs contain timings, counters, and versions. They contain no images.
- Use of a rented GPU sends recordings to a third party. The user makes this decision for each case.
- Record development video only on an explicit command.

## 2. Recorder

The recordings need a project tool. QuickTime and other tools that store H.264 are not permitted, because the codec changes the eye pixels and removes the metadata. The recorder is a small Swift and AVFoundation tool. Stage 0 of [ROADMAP.md](ROADMAP.md) builds it together with the system prototype.

The recorder stores for each frame:

- the pixels of the capture buffer in the native YCbCr format;
- the presentation timestamp and the host time;
- the color attachments and the pixel format;
- the state of the macOS video effects;
- the fixation target that the screen shows, with a timestamp from the same clock.

Require a common host clock for camera presentation timestamps and confirmed target changes. Use the Metal presentation time for the start of a fixation. Use the key press as the exclusive end for a correct response. Do not infer an optical exposure time from a frame callback. Each complete stream identifies its session and records whether it has a target log. The stream checksum covers that identity and the target log checksum. See the [recorder format](specs/recorder.md#format).

Use [camera calibration](specs/camera-calibration.md) to measure a lens for each camera and mode before a calibrated session. Keep the source pattern session separate from the model splits. Record one camera per session. Each session has its own stream, session ID and, when applicable, fixation log. Verify each stream separately.

The recorder does not run Vision. Vision at 30 FPS during a lossless recording can cause dropped frames. A separate offline tool runs Vision on the stored frames, on the same MacBook, and stores the results with the Vision revision. When the Vision revision changes, the tool runs again and the video is not recorded again.

Raw 1080p frames in 8-bit 4:2:0 use approximately 93 MB for each second, which is approximately 220 GB for 40 minutes (calculations). The complete set of recordings can be larger than the internal disk of the reference machine. Thus the storage format is an open decision with these candidates:

| Candidate | Property |
|---|---|
| Lossless compression of the complete frame, for example a lossless video codec or a general compressor on each plane | All pixels are exact. The data rate depends on the scene |
| Hybrid: the face region without loss and the complete frame with a high-quality codec | Smaller. Only the face region is exact |
| An external disk | Removes the limit. The write speed must be sufficient |

The recorder can write to a local disk or a removable card. Both use LZFSE on each plane ([specs/recorder.md](specs/recorder.md)). See [stage 0E](ROADMAP.md#22-stage-0-measured-results) for a measurement with one camera and one card. The storage format decision stays open.

The bit-exact test checks the structure of the index and its SHA-256. It compares the decoded pixels with the hash of each captured frame. See [the recorder format](specs/recorder.md#format) for the file contract. It applies to all data that is stored without loss: the complete frame for the first candidate, the face region for the hybrid. The recorder reports explicit drops and checks capture continuity separately. The [recovery reader](specs/recorder.md#scenario-recover-an-interrupted-stream-without-completing-it) can read verified frames after an interruption. Keep these frames out of training.

### 2.1. Python input

The [dataset loader](specs/dataset.md) reads the recorder format and checks stream integrity. Assign each session a day and a split in one local catalog before use. Keep compressed movies and their automatic labels in a separate auxiliary dataset. Use them to exercise the input path. They do not qualify as training recordings or independent test labels.

## 3. Recordings

The Stage column gives the stage of [ROADMAP.md](ROADMAP.md) that needs the recording first. Use the separate camera sessions of section 3.4. Keep the state of the video effects and the camera functions constant, with Center Stage, gimbal tracking, and automatic framing off. The user does not wear glasses in any recording.

| Recording | Content | Use | Stage |
|---|---|---|---|
| Camera gaze | 30–40 minutes of gaze at the camera: different days, light, head rotations, speech, blinks | Training | 1 |
| Fixation targets on the screen | The user looks at targets that the recorder shows at known screen positions, with head motion | Training and test, in separate sessions | 1, more in 2 |
| Fixation targets off the screen | The user looks at physical targets at measured positions around the display | Training and test, in separate sessions | 2 |
| Fine targets | Targets at small offsets around the camera and around other gaze targets | Evaluator only | 1 |
| Eyelid calibration | A vertical series of targets, repeated at several head pitch angles: head level, head down, and head up. At each target the user holds the eyes fully open, then blinks, then squints | Eyelid calibration, blink closure control | 1 |
| Calls | Normal call recordings with free gaze | Test only. Also the source of the gaze distribution log | 1 |
| Screen brightness | The screen changes between light content and dark content during fixations | Training and test of corneal highlights | 4 |
| Occlusions | A hand and other objects near the eyes and in front of the eyes: a cup, a microphone, hair | Training and test | 1 |
| Second person | A different person comes into the frame behind the user | Test only, for the selection of the user | 7 |
| Smooth pursuit | The user follows a target that moves slowly on the screen. It covers the directions between the fixation targets. The label is less certain than a fixation label | Training only | 2 |
| Native iPhone depth | The iPhone records RGB, TrueDepth depth, and the ARKit face data in its own application | Personal head model, 3D model. Not generator training | 1 |
| Calibration | For each supported camera and mode: camera pattern, noise measurement, arrangement. Display geometry. Personal head scan | Geometry and device profiles | 1 |

Use the [guided recording scenarios](specs/scenarios.md) for the single-camera tasks. Keep the plan with the session. Treat the task and head pose as instructions. The fine positions are display coordinates. Check the arrangement before you interpret the upper group relative to the camera. A free gaze exercise does not count as a call.

### 3.1. Fixation compliance

A fixation frame has a known gaze label only if the user really looked at the target. No external eye tracker is available. The method is a design proposal:

- The target shows a small arrow in one of four directions. A high contrast border helps the user find the target. Only the center gives the direction. Check whether the user can read it without fixation before using the answers as evidence of compliance.
- The user answers with the four arrow keys, without a look at the keyboard. A free text answer is not used, because a person looks at the keyboard to type it, and the key presses shake the MacBook.
- A wrong answer rejects the fixation.
- Only frames in which the symbol is visible are used. Frames in a time window after the target appears are rejected, because the eyes are still moving. Frames from the moment when the symbol disappears or a key is pressed are rejected too.
- A fixation whose iris position is far from the other fixations at the same target is rejected and reviewed by hand. Use the [training fixation review](specs/fixations.md#scenario-review-repeated-training-fixations) to try a preset deviation limit. Keep the original counts for coverage. The trial does not close open decision 6.

Each label keeps an uncertainty. The screen coordinate of a target is not a 3D gaze vector until the camera, the display, and the eye rotation centers are calibrated. Background: v1.5 §13.1.

### 3.2. Targets off the screen

The camera does not see targets that are beside or behind the display plane. Thus the camera cannot measure their positions. The positions are measured by hand from the camera, as offsets to the right, up, and forward. A position error of 1 cm at a distance of 60 cm is an angle error of approximately 1° (a calculation). This is a large part of the accuracy budget. Thus:

- Off-screen targets are used for training of large angles, where an error of 1° is small relative to the redirection angle.
- Acceptance measurements of direction accuracy use screen targets. For the built-in camera, the display is the built-in display, where the geometry is rigid. For the other cameras, the arrangement is calibrated immediately before the session.
- A method that measures off-screen targets more accurately is an open decision. A candidate from the project discussion: scan the room with the LiDAR scanner of the iPhone, with printed markers at the targets and at the camera mount, so that the targets and the cameras are in one coordinate system. A calibration with a mirror is a candidate for the position of a display relative to a camera. The two methods are not tested.

### 3.3. Coverage

Log the distribution of the real gaze and head pose during calls before you fix the mandatory test groups. The range of gaze directions in the fixation recordings sets the largest target envelope that the model can support.

Use [automatic dataset coverage](specs/coverage.md) to check the collection plan. The starter plan in Recorder/StarterGoals.json covers training, validation, the independent evaluator and the final test. It is a planning aid. Set the required lights and cameras for each collection. Keep the final test independent of detector results.

The start values for the recordings come from the project discussion. They are design values:

| Item | Start value |
|---|---|
| Gaze range | Yaw ±35–40°, pitch ±25–30°, with more targets near the center |
| Head pose range | Yaw ±30°, pitch ±20° |
| Combinations | The gaze and the head pose change independently. If they always change together, the model cannot separate them |
| Sessions | 6–10 sessions on different days with different light: day, evening, and a desk lamp |
| Eyelids and face | Blinks, half-closed eyes, and speech at different vertical gaze angles |

The screen of a phone covers only a small range of angles at a short distance. Thus the fixation targets are on a large display, and targets off the screen cover the larger angles.

### 3.4. Camera sessions

A verified recording from one supported camera can enter the dataset on its own. Collect coverage for all supported cameras across sessions. Repeat the relevant tasks with each camera. Stop the recording before you change the camera, capture mode or arrangement.

- Select the device profile for the camera and mode. Check the camera position relative to the display before each session. Calibrate again if the arrangement changed.
- Use only the target events and calibration of that session to calculate its gaze labels. Repeated targets in different sessions do not give synchronized views of the same face.
- Use Continuity Camera for iPhone footage that represents runtime input. Record native iPhone depth in a separate session with the same phone.
- Keep the Insta360 gimbal fixed during a session.

The ARKit face data of the iPhone contains a gaze estimate. Its error is several degrees (a statement of the project discussion, not verified). It is an auxiliary signal. It is not a gaze label.

## 4. Splits

- A split unit is a complete session. Frames of one session never go to two splits. Assign all sessions from the same local day to the same split, even if the camera changes.
- Validation and the final test use different complete sessions from different days.
- Choose the training method, the hyperparameters, and early stopping on validation only.
- Use the final test one time after the candidate is fixed. If its errors guide later development, a new test split is necessary.
- The evaluator data is separate from the data of the generator, of the control estimator, and of the source gaze estimate.

Background: v1.5 §9.3.

## 5. Control estimator and personal calibration

The control estimator is built before the first generator training. The generator trains on the controls that the estimator supplies. If the generator trains on the output of Python detectors and the application uses a different estimator, the controls at runtime are different from the controls in training. [ARCHITECTURE.md](ARCHITECTURE.md) section 7 defines the structure.

### 5.1. Personal calibration

| Result | Data | Method |
|---|---|---|
| Camera intrinsics and distortion | Camera pattern, for each supported camera and each mode | Standard calibration with a pattern of known geometry, for example a ChArUco board |
| Personal head model | iPhone TrueDepth scan | 3D positions of the stable landmarks. Design proposal |
| Eye rotation centers and angle kappa | Fixation targets on the built-in display | A fit that minimizes the gaze error over all fixations |
| Eyelid calibration | Eyelid calibration recording | The opening of the fully open eye as a function of the vertical eye-in-head gaze angle and of the head pitch relative to the camera |
| Source gaze estimate | Fixation recordings | A personal mapping from the iris position and the head pose to a gaze direction |

Fit each calibration on sessions that are not test sessions.

**Head scan.** The scan uses the TrueDepth camera, not the LiDAR scanner. The LiDAR scanner is made for rooms and its depth is too coarse for a face (a statement of the project discussion, not verified). The procedure is a design proposal:

- The phone is on a tripod at 30–35 cm. The user turns the head slowly, with a neutral face and a closed mouth.
- The hair is under a cap, because dark hair reflects infrared light badly. Shine on the skin is removed.
- The depth frames are stored without the depth filter, with the camera calibration and a timestamp.
- The frames are registered on the rigid region only: forehead, nose, and cheekbones. The neck and the jaw move when the head turns.
- The cornea is a mirror for structured light. The scan has no valid eye surface. The eyeballs are parametric spheres, and the personal calibration finds their rotation centers.

A static mesh is not the goal. The scan supplies the stable landmark positions and a geometry start for the 3D model. The quality of the eyes comes from the RGB recordings and their coverage of gaze directions.

### 5.2. Labels of the estimator network

These label sources are design proposals. They are an open decision that must be closed in stage 1, before the first generator training.

| Head | Training labels | Independent test labels |
|---|---|---|
| Positions of the stable landmarks | The personal head model projected with the pose of an offline rigid fit to Vision landmarks at full rate | Reprojection residual on held-out sessions |
| Iris position | A subpixel fit of the iris border, calculated offline and reviewed | Manual labels on a sample of frames |
| Eyelid opening and blink | Landmark distances with manual correction | Manual labels of blink onset and offset |
| External occlusion mask | Cutouts of a hand and of other objects, composited on recordings of the user, which gives exact masks. Real occlusion recordings with masks that a tool proposes and a person corrects | Manual masks on real occlusion recordings from held-out sessions |

An eyelid, a blink, and an iris hidden by the gaze direction are not labeled as occlusions.

A real object near the camera is different from a sharp cutout. It is out of focus, it has motion blur, and it puts a soft shadow on the face. REQ-09 applies to each opaque object, not only to a hand. Thus the composited examples use defocus, motion blur, and shadow augmentations, and several objects: a hand, a cup, a microphone, and hair. Composited examples alone are not sufficient.

The estimator trains with the crop offset augmentation of [ARCHITECTURE.md](ARCHITECTURE.md) section 7.2.

### 5.3. Controls in training

- The offline pipeline runs the same estimator weights that the application uses.
- When the estimator weights change, calculate the controls again and check the generator again.
- Compare one generator checkpoint with the best offline controls and with the estimator controls. The difference is the cost of the estimator errors.
- The blink closure control uses the source gaze estimate. Measure the closure error that an error of the estimate causes.

Background: v1.5 §7.4 and §9.1.

## 6. Training formulation

### 6.1. Candidate A

Each frame with a known gaze direction is a training example. The input is the binocular crop with the input mask applied, the mask, and the controls. The target direction in the controls is the direction in which the user really looked. The target image is the unmasked frame. This is self-supervision with an exact ground truth and the real camera.

- Camera gaze frames teach the camera target.
- Fixation target frames teach the other gaze targets. Without them, the model can render only the camera target.
- The alpha of candidate A is a constant. The loss is calculated on `generated_rgb` before the composite. [ARCHITECTURE.md](ARCHITECTURE.md) section 8.4 gives the reason.
- The generator trains with the crop offset augmentation of [ARCHITECTURE.md](ARCHITECTURE.md) section 7.2.
- The eyelid control is the blink closure, not the raw eyelid opening. [ARCHITECTURE.md](ARCHITECTURE.md) section 8.3 gives the reason. The training data must contain blinks and partial closures at many vertical gaze angles. If not, the closure and the vertical gaze stay correlated, and the shortcut returns.
- At runtime, the image context around the mask comes from a frame with a different source gaze. This is a domain gap. The mask must cover the full region of eyelid motion, or a seam appears.
- The model must render small direction changes precisely, because natural mode and target trajectories use them.
- Candidate A does not see the corneal highlights of the source frame. The screen brightness recordings measure this limit.

### 6.2. Candidate B

Candidate B needs pairs: a source frame and a target frame with the same identity, camera, head pose, and light, and a different gaze. The changed region between the two images of a pair supervises alpha. Exact pairs come from the teacher or from a fallback path.

### 6.3. Candidate C

Candidate C needs the avatar: the personal 3D model of section 6.4, rendered in Metal. For each training frame the avatar renders the eye region for the target direction and the head pose of that frame. The refiner receives the render, the live crop, and the controls.

- With real frames, the target direction is the real gaze, and the target image is the real frame. The refiner learns to transfer light, texture, and noise.
- With pairs, the refiner learns the redirection, as candidate B does.
- The risk is that the refiner copies the live crop and ignores the render when the target direction is the real gaze. The pairs and the eyelid shortcut check detect this.
- A gaze loss from the source gaze estimate can guide the refiner. It is auxiliary, and the evaluator must be independent of it.

### 6.4. Personal 3D model

The personal 3D model is a head model with explicit eye rotation, of the class of GazeGaussian or Roll Your Eyes, for example a FLAME fit with separate eyeball elements that rotate rigidly and eyelids that depend on the gaze. It has two uses:

- **Teacher.** It renders exact pairs offline for strong angles, head poses, and gaze targets that the real recordings do not cover.
- **Avatar.** Candidate C renders it at runtime.

It is built offline on a rented CUDA GPU from separate camera sessions, the head scan, and the native iPhone depth recordings.

- Check its output for strong angles, identity, blinks, eyelid position at large vertical angles, visibility, and head preservation before use.
- An output with a wrong geometry is not a correct label.
- Record its `gaze_axis_definition` and convert its labels to the visual axis.
- Rendered frames that an observer can tell from real frames must not be the only source of a strong group. The blind comparison test of the requirements is the final check.
- Validation and test must include data that is independent of the 3D model.
- The student receives only inputs that exist at runtime.
- Read the terms of the code, weights, and training data before use. The personal status of the project removes distribution questions. It does not remove the terms of each artifact.

It is not confirmed that a model of this class can be built from these recordings. Known problems of such models are depth errors, an artificial surface, and wrong eyelids at large angles. Background: v1.5 §9.10 and §16.4.

### 6.5. Fallback paths

If the 3D model fails its checks, use these paths in this order:

| No. | Path | Result | Cost |
|---|---|---|---|
| 1 | Record separate sessions at wider camera angles | More views for the depth fit | Calibrate each position. Head pose and expression can change between sessions |
| 2 | Real pairs with a fixed head. The user alternates between an averted gaze and the gaze target while the head does not move. Register the pairs on stable face regions, not on the iris | Approximate pairs for candidate B in the range that a person can reach. No candidate C | A head support, which the user does not have. Pairs are approximate |
| 3 | Candidate A only. No pairs. Record more fixation targets at larger angles | A working system inside the recorded range | The strong groups and the target envelope are limited to the recorded range. This needs the agreement of the user |

Stages 1 and 2 do not depend on the 3D model. A rendered 3D eye on a real face is a possible fourth path. It is not evaluated.

### 6.6. Prior

If the personal model does not transfer to new light and head poses on held-out days, add pre-training on teacher pairs and public data. Do not add it before that failure is measured.

### 6.7. Camera independence

One generator serves all supported cameras. It does not receive the identity of the camera.

- Each training batch contains samples from separate sessions of all supported cameras. Keep each temporal sequence within one session.
- Augmentations imitate the image processing of a camera: noise, blur, downsampling, video and image compression, white balance, gamma, and tone mapping.
- The held-out camera test trains on two cameras and tests on the third camera, for each of the three choices. It is a diagnostic of camera independence. It is not an acceptance test, because the final generator trains on all three cameras.
- If one generator fails on one camera while it passes on the others, the options are more data of that camera or a separate checkpoint for each camera. A separate checkpoint changes REQ-19 and needs the agreement of the user.
- The control estimator, the source gaze estimate, and the evaluator are trained and measured for each camera too.

## 7. Evaluator

The [fixed-head screen check](specs/fixations.md#record-and-measure) measures source gaze on independent recordings. It uses the eye corners and iris positions. It does not compensate for head rotation. Use the [independent tracker evaluation](specs/tracker-evaluation.md) to compare source landmarks with manual marks and to fit a separate fixed-head instrument on fine targets. Reserve other evaluator days for its error and jitter measurements. The full evaluator below still needs head pose and personal geometry.

A known target label does not measure the direction of the synthesized image. The output direction needs an independent image-based evaluator. The evaluator runs offline. It has no time budget.

| Instrument | Method | Measures |
|---|---|---|
| Iris position | Subpixel fit of the iris border in the diagnostic output at capture resolution | Jitter, converted to degrees with the personal geometry |
| Direction | A personal mapping from the iris position and the head pose to a gaze direction, fitted on the fine target sessions | Direction error |

Rules:

- The evaluator and the source gaze estimate use the same class of method. They must be fitted on different sessions. The generator training must not use the evaluator as a loss.
- Measure the evaluator on real fixation recordings from held-out sessions: its error for each component and its own jitter. [REQUIREMENTS.md](REQUIREMENTS.md) section 4.2 sets the accuracy that confirms a threshold and the procedure when the evaluator cannot reach it.
- The evaluator measures before the client codec. The codec removes the detail that the measurement needs.
- Check that the evaluator separates eye rotation from head rotation and that it gives no valid gaze for a closed eye.
- Check identity inside the edit region too. The large unchanged part of the face must not hide a replaced iris.
- Public gaze estimators are possible additions. Their terms, their gaze axis, and their accuracy on the user are not checked. Background: v1.5 §17.1.

It is possible that a 1080p RGB image cannot confirm the jitter threshold. The requirements then use observer tests for that component.

Background: v1.5 §14.2.

## 8. Loss

Initial composition:

- reconstruction in the edit region and on its border;
- preservation of identity and iris texture;
- agreement of the two eyes on the common 3D target;
- separate supervision of blinks and eyelid position;
- for candidates B and C, alpha supervision from the pair labels, with protection from a zero mask;
- for candidates B and C, no-change examples;
- temporal consistency with motion compensation and visibility masks.

Rules:

- The loss region and its denominator come from ground truth or external labels. They do not come from predicted alpha, occlusion, or confidence.
- A gaze loss from an external estimator is auxiliary. The final evaluation uses independent signals.
- On closed eyes, the gaze loss is off. Blink, identity, and occlusion supervision stay on where valid.
- Add a perceptual loss or a local discriminator only after a working supervised baseline exists.

Background: v1.5 §9.9.

## 9. Temporal training

Temporal training starts after the first working generator. It uses short causal sequences and no future frames. It reproduces the state transitions of the runtime: reset, dropped frames, and the real interval between frames. Do not average RGB between frames, because that causes trails and stretched blinks. Background: v1.5 §8.2 and §9.12.

## 10. First checks before long training

1. Overfit 16–32 examples: large angles, blinks at different vertical gaze angles, and an external object. Check coordinates, the two eyes, and the borders.
2. Check that all pixels that must change are inside the binocular crop and the edit region.
3. Eyelid shortcut check. Take frames in which the user looks down. Render them with the camera target. The eyelid opening of the output must agree with real camera gaze frames, not with the source frames.
4. Export the candidate graph and measure it on the reference machine. Obey the rule for the state branch in [ARCHITECTURE.md](ARCHITECTURE.md) section 9.
5. Measure one complete training step: data loading, forward, all losses, backward, update. Record the batch size, the peak memory, and the time.

## 11. Export and parity

- The result of training is a checkpoint and a verified inference artifact. An active model is never changed in place.
- A new artifact becomes active between sessions or through a controlled stop with a new epoch. The temporal state resets.
- Parity covers all outputs, video sequences, resets, and dropped frames, for each compute unit.
- Run the control input with a known answer after each installation of weights.
- Repeat large angles, blinks, and occlusions after each optimization step.

Background: v1.5 §10.

## 12. Environments

These versions are candidates from v1.5 §20.6. They are not tested lock files, with one exception: the Core ML export environment is the project `Export/`, and `Export/uv.lock` is its lock file. coremltools 9.0 is tested by its authors with PyTorch up to 2.7.0. The proxy graphs of stage 0 export and run with these versions.

| Environment | Versions | Necessary from |
|---|---|---|
| Test machine | macOS 27.2.1, Xcode 27.2, Swift 6.4 | Stage 0 |
| Training | CPython 3.13.18, PyTorch 2.15.0 | Stage 1 |
| Core ML export | CPython 3.13, PyTorch 2.7.0, coremltools 9.0 | Stage 0 |
| Core AI export | CPython 3.13.18, PyTorch 2.13.0, coreai-torch 0.4.4, coreai-core 1.0.0 | Stage 6 |

The candidates need three PyTorch versions. The Core ML export version is much older than the training version, and Core ML is the first backend. Thus two environments are necessary from stage 1. Rules:

- Before the lock files are made, read the current documentation of the converters and find the newest PyTorch version that each converter supports. If training can run on the version of the Core ML converter, use one environment for the two. This is an open decision.
- The portable format between environments is the architecture code and a `safetensors` file of the tensor weights. A pickled checkpoint and a serialized compiler graph are not portable formats.
- The model code uses only layers and operators that exist in the oldest environment. A test in the export environment builds the model, loads the weights, and compares the outputs with the training environment on fixed inputs.
- A patch release of CPython can have no official macOS installer. Verify how to install the selected version before the lock file is made.
- Add the Core AI environment only in stage 6.

## 13. Run records

Each run stores the dataset manifest, the splits, the seed, the source commit, the estimator revision, the loss configuration, the tensor shapes, the coordinate conventions, the library versions, the checkpoints, and the validation results. Run records with images stay in `data/` or `runs/`, which Git ignores.
