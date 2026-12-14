# Data and training

This document describes the recorder, the recordings, the data splits, the training method, the export, and the environments. The model contract is in [ARCHITECTURE.md](ARCHITECTURE.md). Target numbers are in [REQUIREMENTS.md](REQUIREMENTS.md).

**Status:** design. No recording, training run, or export exists. References "v1.5 §N" and "v1.6 §22.N" point to the documents in [reference/](reference/). They give background. [ARCHITECTURE.md](ARCHITECTURE.md) section 15 lists the parts of them that are cancelled.

## 1. Privacy rules

- All recordings contain the face of the user. They stay on the local machine in `data/`, which Git ignores.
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

The recorder shows the fixation targets on the screen. Thus the target events and the frames have one time base.

The recorder does not run Vision. Vision at 30 FPS during a lossless recording can cause dropped frames. A separate offline tool runs Vision on the stored frames, on the same MacBook, and stores the results with the Vision revision. When the Vision revision changes, the tool runs again and the video is not recorded again.

Raw 1080p frames in 8-bit 4:2:0 use approximately 93 MB for each second, which is approximately 220 GB for 40 minutes (calculations). The complete set of recordings can be larger than the internal disk of the reference machine. Thus the storage format is an open decision with these candidates:

| Candidate | Property |
|---|---|
| Lossless compression of the complete frame, for example a lossless video codec or a general compressor on each plane | All pixels are exact. The compression ratio and the write speed are not measured |
| Hybrid: the face region without loss and the complete frame with a high-quality codec | Smaller. Only the face region is exact |
| An external disk | Removes the limit. The write speed must be sufficient |

The bit-exact test compares the decoded data with the captured buffer. It applies to all data that is stored without loss: the complete frame for the first candidate, the face region for the hybrid. The recorder reports each dropped frame.

## 3. Recordings

The Stage column gives the stage of [ROADMAP.md](ROADMAP.md) that needs the recording first. Make all recordings on the target MacBook with the built-in camera. Keep the state of the macOS video effects constant, with Center Stage off. The user does not wear glasses in any recording.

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
| Calibration | Camera pattern, display geometry, personal head scan | Geometry | 1 |

### 3.1. Fixation compliance

A fixation frame has a known gaze label only if the user really looked at the target. No external eye tracker is available. The method is a design proposal:

- The target shows a small symbol with one of four orientations, for example a Landolt ring. The orientation is readable only when the user fixates the symbol.
- The user answers with the four arrow keys, without a look at the keyboard. A free text answer is not used, because a person looks at the keyboard to type it, and the key presses shake the MacBook.
- A wrong answer rejects the fixation.
- Only frames in which the symbol is visible are used. Frames in a time window after the target appears are rejected, because the eyes are still moving. Frames from the moment when the symbol disappears or a key is pressed are rejected too.
- A fixation whose iris position is far from the other fixations at the same target is rejected and reviewed by hand.

Each label keeps an uncertainty. The screen coordinate of a target is not a 3D gaze vector until the camera, the display, and the eye rotation centers are calibrated. Background: v1.5 §13.1.

### 3.2. Targets off the screen

The camera does not see targets that are beside or behind the display plane. Thus the camera cannot measure their positions. The positions are measured by hand from the camera, as offsets to the right, up, and forward. A position error of 1 cm at a distance of 60 cm is an angle error of approximately 1° (a calculation). This is a large part of the accuracy budget. Thus:

- Off-screen targets are used for training of large angles, where an error of 1° is small relative to the redirection angle.
- Acceptance measurements of direction accuracy use screen targets on the built-in display, where the geometry is rigid.
- A method that measures off-screen targets more accurately is an open decision.

### 3.3. Coverage

Log the distribution of the real gaze and head pose during calls before you fix the mandatory test groups. The range of gaze directions in the fixation recordings sets the largest target envelope that the model can support.

## 4. Splits

- A split unit is a complete session. Frames of one session never go to two splits.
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
| Camera intrinsics | Camera pattern | Standard calibration with a pattern of known geometry |
| Personal head model | iPhone TrueDepth scan | 3D positions of the stable landmarks. Design proposal |
| Eye rotation centers and angle kappa | Fixation targets on the built-in display | A fit that minimizes the gaze error over all fixations |
| Eyelid calibration | Eyelid calibration recording | The opening of the fully open eye as a function of the vertical eye-in-head gaze angle and of the head pitch relative to the camera |
| Source gaze estimate | Fixation recordings | A personal mapping from the iris position and the head pose to a gaze direction |

Fit each calibration on sessions that are not test sessions.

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

### 6.3. Teacher

The teacher is a personal 3D head model with explicit eye rotation, of the class of GazeGaussian or Roll Your Eyes. It renders exact pairs for strong angles, head poses, and gaze targets that the real recordings do not cover. It runs offline on a rented CUDA GPU. It never runs during a call.

- Check teacher output for strong angles, identity, blinks, eyelid position at large vertical angles, visibility, and head preservation before use.
- A teacher output with a wrong geometry is not a correct label.
- Record the `gaze_axis_definition` of the teacher and convert its labels to the visual axis.
- Teacher frames that an observer can tell from real frames must not be the only source of a strong group. The blind comparison test of the requirements is the final check.
- Validation and test must include data that is independent of the teacher.
- The student receives only inputs that exist at runtime.
- Read the terms of the teacher code, weights, and training data before use. The personal status of the project removes distribution questions. It does not remove the terms of each artifact.

It is not confirmed that a teacher of this class can be built from recordings of one fixed webcam. Known problems of such models are depth errors, an artificial surface, and wrong eyelids at large angles. Background: v1.5 §9.10 and §16.4.

### 6.4. Fallback paths

The user has an iPhone with a TrueDepth camera and two or three phones or cameras. If the teacher from one webcam fails its checks, use these paths in this order:

| No. | Path | Result | Cost |
|---|---|---|---|
| 1 | Multi-view teacher. Record the user with the built-in camera and two or three phones at the same time, with a common time signal. Use the TrueDepth scan as the geometry start | A 3D head model with better depth. It renders pairs for the built-in camera | Synchronization and calibration of the cameras. The phones have different color and optics |
| 2 | Real pairs with a fixed head. The user alternates between an averted gaze and the gaze target while the head does not move. Register the pairs on stable face regions, not on the iris | Approximate pairs for candidate B in the range that a person can reach | A head support, which the user does not have. Pairs are approximate |
| 3 | Candidate A only. No pairs. Record more fixation targets at larger angles | A working system inside the recorded range | The strong groups and the target envelope are limited to the recorded range. This needs the agreement of the user |

Stages 1 and 2 do not depend on the teacher. A rendered 3D eye on a real face is a possible fourth path. It is not evaluated.

### 6.5. Prior

If the personal model does not transfer to new light and head poses on held-out days, add pre-training on teacher pairs and public data. Do not add it before that failure is measured.

## 7. Evaluator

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
- for candidate B, alpha supervision from the pair labels, with protection from a zero mask;
- for candidate B, no-change examples;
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

These versions are candidates from v1.5 §20.6. They are not tested lock files.

| Environment | Versions | Necessary from |
|---|---|---|
| Test machine | macOS 27.2.1, Xcode 27.2, Swift 6.4 | Stage 0 |
| Training | CPython 3.13.18, PyTorch 2.15.0 | Stage 1 |
| Core ML export | CPython 3.13.18, PyTorch 2.7.0, coremltools 9.0 | Stage 1 |
| Core AI export | CPython 3.13.18, PyTorch 2.13.0, coreai-torch 0.4.4, coreai-core 1.0.0 | Stage 6 |

The candidates need three PyTorch versions. The Core ML export version is much older than the training version, and Core ML is the first backend. Thus two environments are necessary from stage 1. Rules:

- Before the lock files are made, read the current documentation of the converters and find the newest PyTorch version that each converter supports. If training can run on the version of the Core ML converter, use one environment for the two. This is an open decision.
- The portable format between environments is the architecture code and a `safetensors` file of the tensor weights. A pickled checkpoint and a serialized compiler graph are not portable formats.
- The model code uses only layers and operators that exist in the oldest environment. A test in the export environment builds the model, loads the weights, and compares the outputs with the training environment on fixed inputs.
- A patch release of CPython can have no official macOS installer. Verify how to install the selected version before the lock file is made.
- Add the Core AI environment only in stage 6.

## 13. Run records

Each run stores the dataset manifest, the splits, the seed, the source commit, the estimator revision, the loss configuration, the tensor shapes, the coordinate conventions, the library versions, the checkpoints, and the validation results. Run records with images stay in `data/` or `runs/`, which Git ignores.
