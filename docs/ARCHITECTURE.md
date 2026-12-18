# Architecture

This document describes the system design and the contracts between components. Requirements and target numbers are in [REQUIREMENTS.md](REQUIREMENTS.md). Terms are in [GLOSSARY.md](GLOSSARY.md).

**Status:** design. No component is implemented. A reference such as "v1.5 §4.2" points to [reference/gaze_correction_m2_architecture_ru.md](reference/gaze_correction_m2_architecture_ru.md), and "v1.6 §22.5" points to [reference/gaze_correction_m2_addendum_v1_6_ru.md](reference/gaze_correction_m2_addendum_v1_6_ru.md). Those documents give background. Section 15 lists the parts of them that are cancelled.

## 1. Overview

```mermaid
flowchart TB
  Camera["Physical camera"] --> Capture["Capture and scheduler"]
  Capture --> Estimator["Control estimator"]
  Capture --> Crop["Metal crop and color"]
  Target["Gaze target and mode"] --> Behavior["Gaze behavior"]
  Estimator --> Behavior
  Behavior --> Generator["Generator"]
  Estimator --> Generator
  Crop --> Estimator
  Crop --> Generator
  Estimator -.->|pose for the next crop| Crop
  Generator --> Composite["Metal composite into the same frame"]
  Capture --> Composite
  Composite --> Sink["CMIO sink"]
  Sink --> Extension["Camera Extension source"]
  Extension --> Clients["Video call applications"]
  Composite --> Preview["Local preview"]
```

The solid arrow from capture to the control estimator is the full frame for the low-rate Vision detection. The estimator network reads the binocular crop.

The host process contains capture, the control estimator, gaze behavior, inference, and compositing. The extension process only receives finished frames and publishes the virtual camera.

## 2. Fixed decisions

| Area | Decision |
|---|---|
| Model | Personal generator, trained only on recordings of the user with the supported cameras. The identity is stored in the weights |
| Camera independence | Three layers: the normalized crop, training for the image differences between cameras, and a device profile for each camera. The generator does not receive the identity of the camera. Section 5.10 |
| Recording | Use one camera per session. Record native iPhone depth separately. See [decision 0002](decisions/0002-single-camera-sessions.md) |
| Runtime input | RGB frames only. Depth is used only for recordings and scans |
| Formulation | Candidates A (inpainting), B (sees the source eyes), and C (render, then refine) are compared on the same data with the same criteria. Candidate A is the first one that is built, because it needs no 3D model |
| Gaze target | Any 3D point in camera coordinates. The model receives a target direction for each eye |
| Gaze axis | All gaze vectors use the visual axis. Section 5.1 |
| Gaze behavior | Natural mode is the default. Strict mode is for measurements |
| Handover | A soft transition to or from bypass waits for a natural blink. After the maximum wait, the handover has open eyes with a trajectory. A hard cut is only for the bypass shortcut, invalid frames, and overload |
| Training pairs | A personal 3D model renders exact pairs as the teacher. The same model is the avatar of candidate C. There is no synthetic Blender corpus. [DATA_AND_TRAINING.md](DATA_AND_TRAINING.md) lists the fallback paths |
| Control estimator | One shared network with several heads and one inference call for each frame. The same estimator weights supply controls in training and at runtime |
| Temporal state | The `state_in` and `state_out` tensors are in the contract from the start. Training with state starts after the first working generator |
| Network size | The largest model that meets the generator budget. There is no fixed parameter limit |
| Crop for each frame | One binocular crop from the predicted pose. The estimator and the generator use the same crop |
| Crop source | The binocular crop is taken from the capture frame at capture resolution, not from a downscaled frame |
| Application stack | Swift, Metal, and Core ML. One language. No cross-language boundary |
| Training stack | PyTorch on MPS or on a rented GPU |
| Backends | Core ML is the first backend. Core AI and Metal 4 ML are compared with it on the trained model |
| System path first | A system prototype measures the real cost of capture, Metal, and CMIO before the ML work. [ROADMAP.md](ROADMAP.md) stage 0 |
| Models at runtime | One generator checkpoint for all supported cameras. There is no second, lighter model |
| Glasses | Not supported in the first version. The user does not wear glasses |
| Runtime quality | Deterministic checks first. A learned quality estimator runs in shadow mode later |
| Weights during a call | Frozen. No online training |
| Bypass shortcut | One global shortcut that the host registers with the Carbon hot key API. It uses no Accessibility and no Input Monitoring permission. Section 10.2 |

## 3. Frame flow

### 3.1. Frame context

`FrameContext` links all data of one source frame. It contains:

- `sessionID`, `epoch`, and a monotonic `frameID`;
- the source presentation timestamp, the host time, and the camera identifier;
- the source `CVPixelBuffer` and its lifetime;
- orientation, mirroring, and color attachments;
- the transforms source → crop and crop → source;
- the geometry and its timestamp;
- the versions of the model, the preprocessing, and the profile.

The generator result and the masks have the same frame identity as the source frame. The system can discard a late result. The system never composites it into a newer frame. Each stage creates a new immutable snapshot. A tracking result keeps the frame and the timestamp of the observation that it comes from. Background: v1.5 §4.2.

### 3.2. Scheduler

- Capture uses `alwaysDiscardsLateVideoFrames`. The capture callback gives the buffer to the scheduler and returns immediately.
- The scheduler holds one active frame and one pending frame. A new frame replaces the pending frame.
- The active limit applies to all work in flight, including work from an old epoch. A cancelled job stays active until its completion is confirmed.
- A change of camera, format, model, or profile increases `epoch`. Results from an old epoch are discarded.
- A timestamp that goes back, repeats, or jumps starts a new clock generation and resets the temporal state.

Background: v1.5 §4.3.

### 3.3. Clients

The virtual camera publishes one 720p30 stream. All clients receive the same processed stream. When there is no client, no preview, and no profile capture, the physical camera and inference stop. Background: v1.5 §4.4.

## 4. Image, color, and memory

### 4.1. Color

- Capture uses the native 8-bit bi-planar YCbCr format. Metal reads the planes through `CVMetalTextureCache`. The crop and the color conversion are one operation.
- The model works in SDR RGB with sRGB primaries and transfer. Normalization is `x / 127.5 - 1` and occurs exactly one time.
- Range, matrix, primaries, and transfer come from the pixel format and the frame attachments. A silent default is not permitted.
- Blending occurs in linear RGB. `generated_rgb` is straight RGB and alpha is linear coverage.
- The output buffer gets metadata that agrees with its pixels.

Background: v1.5 §5.2.

### 4.2. Composite in YCbCr 4:2:0

The system does not convert the complete frame to RGB.

1. Calculate the bounding box of the edit region in the frame.
2. Expand the box to even coordinates and even sizes, so that it contains complete 2 × 2 chroma blocks.
3. Convert only the box: YCbCr → linear RGB → blend → YCbCr.
4. Copy the luma and chroma planes outside the box without conversion.

The alpha mask is zero on the border of the box. Thus the conversion rounding of pixels in the box that are outside the edit region is the only change there. Requirement REQ-07 sets the result.

### 4.3. Capture resolution and output resolution

The output is 1280 × 720. The capture resolution is an open decision. The two cases are:

| Case | Path | Effect |
|---|---|---|
| Capture at 1280 × 720 | Composite in the source frame. Copy the planes | Pixels outside the box are unchanged. The eye region has fewer pixels |
| Capture above 720p | Composite in the capture frame, then downscale the complete frame one time | The eye region has more source detail. The complete frame is resampled |

The output pixel format of the virtual camera is an open decision too. Call clients can read formats differently. Stage 0 tests the candidates with each target client.

### 4.4. Memory

- Buffers come from bounded pools. A surface returns to the pool only after the GPU commands and all CMIO consumers are complete.
- When a pool or the sink is full, the frame gets an explicit failure status. The capture callback does not block.

Background: v1.5 §5.4.

## 5. Geometry and the gaze target

### 5.1. Coordinate frames and the gaze axis

All gaze vectors are 3D unit vectors. The direction is from the eye to the target. Camera coordinates have their origin at the lens center. Head coordinates are fixed to the head. The manifest records the axis conventions.

A gaze vector in this project is on the visual axis: the line from the rotation center of the eye to the point that the eye fixates. The optical axis of the eyeball is different from the visual axis by the angle kappa, which is typically some degrees and is personal. The rules are:

- The personal calibration estimates kappa for each eye from the fixation recordings.
- Each external source of gaze labels has a recorded `gaze_axis_definition`. Teacher output, public estimators, and datasets that use the optical axis are converted before use.
- An unconverted optical-axis label is a systematic direction error. It is not noise.

Background: v1.5 §6.2.

### 5.2. Gaze target

The gaze target is a point `T` in camera coordinates, in meters. For each eye with rotation center `E_i` and head rotation `R`:

```text
g_target_camera[i] = normalize(T - E_i)
g_target_head[i]   = transpose(R_camera_from_head) * g_target_camera[i]
```

The two eyes have different target directions. For a near target the eyes converge. The model receives the directions in head coordinates.

For the camera target, `T` is the lens center `C`, and the target offset then rotates the direction:

```text
g_target_camera[i] = rotate(yaw, pitch) * normalize(C - E_i)
```

The target offset is an angle only. It does not store a distance, because the distance between the eyes and the camera changes during a call.

A target in a direction only, without a known distance, is a point at a large distance.

### 5.3. Personal head model

A generic face template with one scale factor is not sufficient. A depth error of 10% for a near screen target gives a target direction error of 2–3°, which uses the complete accuracy budget before the generator runs. The system uses a personal head model:

| Item | Source |
|---|---|
| 3D positions of the stable face landmarks | A one-time scan of the user with an iPhone TrueDepth camera. Design proposal |
| Eye rotation centers `E_i` | The personal calibration fits them to the fixation recordings. The start value is approximately 13 mm behind the surface of the cornea |
| Angle kappa of each eye | The same personal calibration |
| Mapping from landmark indices to the 3D positions | Made and verified by hand for the selected Vision revision. Vision does not supply a public 3D mesh for its landmarks |

The head pose comes from a rigid fit of the personal head model to stable 2D landmarks. The stable landmarks are the corners of the eyes and the points of the nose bridge and the nose base. These parts are not stable and are not used for the fit: the pupils, the eyelids, the mouth, the jaw, the eyebrows, and the face contour. The mouth, the jaw, and the eyebrows move with speech. The visible face contour is a different 3D line for each head rotation.

The stable set is thus small, approximately 9–13 points in the center of the face. A fit to a small cluster is sensitive along the depth axis: an error of 1–2 px changes the estimated distance. The estimated distance is filtered in time. The depth error is a part of the error budget below.

A lateral position error `e` of a target at distance `d` gives an angle error of approximately `atan(e / d)`. For example, 1 cm at 60 cm is approximately 1°. An error budget for the complete geometry chain is not made. It is an open decision.

### 5.4. Calibrations and arrangement

| Calibration | Content | Validity |
|---|---|---|
| `CameraCalibration` | Intrinsics, distortion model, source of the values, reprojection residual | Fixed for one camera and one capture format. On macOS the system does not always supply intrinsics. The baseline is a calibration with a pattern of known geometry |
| Built-in display | Physical size of the display and its position relative to the camera | Fixed. The camera is in the lid, so the camera and the built-in display move together |
| Arrangement | Position of each external display and of each saved point relative to the camera | Changes when the lid angle changes or the MacBook moves |

A lid angle change of 2–3° or a MacBook shift of 2 cm makes an arrangement invalid. The system has no known public signal for these changes. The rules are:

- Each preset that depends on an arrangement stores the arrangement identifier.
- At the start of a session, the UI tells the user to confirm the arrangement or to calibrate it again.
- The camera preset and presets on the built-in display do not depend on an arrangement.
- The procedure for a fast arrangement calibration is an open decision.

Background: v1.5 §6.1.

### 5.5. Target presets

| Preset | How the user makes it | Definition of `T` |
|---|---|---|
| Camera | Always present | The lens center, with the target offset |
| Screen point | The user starts a pick mode and clicks a point on a display | The point converted to camera coordinates with the display calibration |
| Saved point | The user enters measured offsets from the camera: right, up, and forward | The point in camera coordinates |

The user changes the active preset and the gaze behavior mode from a menu bar item and with global keyboard shortcuts. These changes are soft transitions. The layout of this UI is not designed.

### 5.6. Target envelope

The target envelope limits the eye-in-head angle of the target direction. Outside the envelope, the required eye position is not comfortable for a person, or one eye is hidden by the nose. The system then makes a soft transition to bypass. The limit value is an open decision.

The supported envelope cannot be larger than the range of gaze directions in the training data.

### 5.7. Normalized crop and mirroring

The binocular crop is not a rectangle of the frame. It is the image of a virtual camera. This is the normalization method of the gaze estimation literature (Zhang, Sugano, and Bulling, 2018, as cited in the project discussion; the reference is not checked).

- The virtual camera has fixed intrinsics `K_n` and a fixed distance to the point between the two eye rotation centers. It points at that point. Its roll follows the head, so that the line between the eyes is horizontal.
- The warp from the frame of the physical camera `K_c` is a homography: `W = K_n * S * R * inverse(K_c)`, where `R` rotates the physical camera to the virtual camera and `S` scales the distance.
- The lens distortion of the physical camera is removed in the same resampling step. This is mandatory for a wide lens.
- All gaze vectors, head rotations, and target directions in the controls are in the coordinates of the virtual camera.
- The composite uses the inverse warp. The resampling limit of the requirements applies to the two warps together.

The generator sees the same geometry for each camera, each distance, and each position in the frame. The crop is fixed to stable parts of the face. It does not follow the iris. The pose that sets the warp is the predicted pose of section 7.2.

The preview can be mirrored. The model geometry and the published frame are not mirrored. Background: v1.5 §6.3.

### 5.8. Profile and device profile

The profile stores the personal settings: the personal head model, the eyelid calibration, the target offset, the saved gaze targets, and the gaze behavior parameters. It does not depend on the camera.

A device profile stores the data of one camera in one mode:

| Field | Content |
|---|---|
| Camera and mode | The camera identifier, the capture format, and the zoom setting |
| Camera calibration | Intrinsics and the distortion model for that mode |
| Arrangements | The position of each display and saved point relative to that camera |
| Noise profile | The measured noise of that camera, for the noise match of section 8.4 |
| Effect settings | The state of the video effects and camera functions that the recordings used |

The [offline camera profile](specs/camera-calibration.md) binds the lens to the device selector hash, active format, delivered grid, video effects and confirmed zoom. Exclude Edge Light only from the lens comparison. Retain it in the recording metadata and the checks for stable conditions. The recorder embeds a copy in each calibrated stream. The profile and the device profiles have versions. They contain no images and no model weights. A change of the profile, of the camera, or of the device profile increases `epoch` and resets the temporal state.

### 5.9. macOS video effects

macOS can apply Portrait, Studio Light, Edge Light, Center Stage, a background, and Reactions to camera video. The user turns them on in the system video menu. An application cannot refuse them. The exception is a format of 1920 × 1440 or more. The built-in camera of the reference machine is a 1080p camera, so for that camera the project cannot avoid the effects with a capture format. The other supported cameras have larger formats. Stage 0 checks what each camera permits. The rules are:

- The host reads the state of the effects at the start of a session and when it changes. Stage 0 verifies the API.
- Center Stage crops and zooms the frame dynamically. No calibration is valid for it. When Center Stage is active, the system does not correct and shows the cause in the UI (REQ-18).
- For the other effects, the session manifest records the state. If the state is different from the state in the training recordings, the UI shows a warning.
- The system can apply effects again to the 720p output of the virtual camera. Stage 0 tests this with each client.

Background: v1.6 §22.6.

### 5.10. Supported cameras

| Camera | Connection | Geometry relative to the display | Special conditions |
|---|---|---|---|
| Built-in camera | Internal | Rigid for the built-in display | Section 5.4 |
| iPhone | Continuity Camera | An arrangement. The iPhone is on a mount | Supplies RGB only. Center Stage must be off |
| Insta360 Link 2 Pro | USB, as a UVC camera | An arrangement. The camera is on an external display | Wide lens. Gimbal. Digital zoom |

These statements come from the project discussion and are not verified: Continuity Camera supplies no depth to the Mac, iOS has no system virtual camera, and the effects of the Insta360 camera are applied only in its own virtual camera. Stage 0 verifies each one that the design uses.

Rules:

- The host captures the raw stream of the physical camera. It does not use the virtual camera of a camera maker.
- Camera functions that change the image geometry are off: Center Stage, automatic framing, and digital zoom outside the mode of the device profile. If the host cannot set or read such a function, the user confirms the setting at the start of a session.
- The gimbal tracking of the Insta360 camera is off by default. A gimbal rotation changes the position of the camera relative to the display, so each arrangement becomes invalid (REQ-21). The camera target does not depend on an arrangement and stays valid. The intrinsics do not change with a gimbal rotation.
- Support for a moving gimbal is an open decision. The candidates are: read the pan and tilt angles from the camera, if the camera reports them, or estimate the rotation from the background, which is related between frames by `H = K * R * inverse(K)` because the gimbal rotates the camera almost around its center.
- An arrangement of a camera that is not built in comes from a calibration. Candidates are a calibration with a mirror, and a calibration in which the user looks at points on the display and the source gaze estimate supplies the rays. The second method is limited by the accuracy of the estimate.

The cameras have different image processing, noise, compression, sharpness, and eye size in pixels. [DATA_AND_TRAINING.md](DATA_AND_TRAINING.md) section 6.7 describes the training for these differences.

## 6. Gaze behavior

The gaze behavior module calculates the target direction of each eye for each frame. It is deterministic code in the host. It has no model weights. It can run offline on recorded clips, which permits tuning before the application exists.

Inputs: the active gaze target, the mode, the runtime signals of the source eyes, the blink state, the head pose, and timers. Output: one target direction for each eye and the correction state.

### 6.1. Modes

| Mode | Behavior |
|---|---|
| Strict | The target direction is exactly the direction to the gaze target |
| Natural | The target direction is the direction to the gaze target plus residual motion, with gaze aversions |

Natural mode has two parts:

- **Residual motion.** The module adds a small part of the source eye motion to the target direction. Saccades and fixation drift stay visible.
- **Gaze aversions.** After a long continuous fixation on the gaze target, the module lets a real aversion of the user pass, or it synthesizes a short aversion.

The initial parameter values are in [REQUIREMENTS.md](REQUIREMENTS.md) section 6.3. Natural mode does not change the denominators of coverage and does not change the measurements of strict mode.

Natural mode is a design hypothesis from v1.6 §22.4. No experiment has tested it. The rule that selects when an aversion occurs, and how the module detects a real aversion of the user, is not designed.

### 6.2. Runtime signals of the source eyes

The module needs two signals from the control estimator.

| Signal | Kind | Used by |
|---|---|---|
| Source eye motion signal | Relative: the frame-to-frame change of the iris position in the binocular crop | Residual motion |
| Source gaze estimate | Absolute: the direction of each source eye | Target trajectories, the eyelid control of section 8.3 |

The source gaze estimate is a personal calibration: a mapping from the iris position and the head pose to a gaze direction, fitted to the fixation recordings. A monocular RGB estimate of this kind typically has an error of more than 1°. The design does not assume a better accuracy.

### 6.3. Target trajectories

A target trajectory changes the target direction in a set time. A soft transition uses a target trajectory, a handover in a natural blink, or the two together. The generator renders each intermediate direction. The system does not cross-fade RGB between real and synthesized eyes, because that shows two irises.

| Soft transition | Trajectory |
|---|---|
| Change of gaze target | From the direction to the old target to the direction to the new target |
| Change of mode | From the current target direction to the target direction of the new mode |
| Enable and disable | Section 6.4. A trajectory is necessary only when the handover has open eyes |

A separate hysteresis controls re-enable.

### 6.4. Handover and hard cut

A handover is the frame in which the published eyes change between real pixels and synthesized pixels. The source gaze estimate cannot reach the jitter threshold. Thus a handover with open eyes can show a jump, and the first choice is a handover in a natural blink of the user.

**Handover in a blink.** The module waits for the next natural blink, for a maximum time. During a real blink, the real eyelids and the synthesized eyelids are closed in the same frames, because the blink closure control follows the real blink.

| Transition | Before the blink | Frames with closed eyes | After the blink |
|---|---|---|---|
| Enable | Real eyes | The published eyes change to synthesized eyes. The target direction is already the direction to the gaze target | The synthesized eyes open and look at the gaze target. No trajectory runs |
| Disable, exit from the target envelope | Synthesized eyes | The published eyes change to real eyes | The real eyes open. The generator is off. No trajectory runs |

A change of gaze direction during a blink is normal for a person. Thus the result looks like a blink with a gaze shift.

**Handover with open eyes.** If no blink occurs in the maximum time, the handover has open eyes. A synthesized blink cannot hide it, because the real eyes stay open: the change between an open real eyelid and a closed synthesized eyelid is a jump of one frame.

| Transition | Procedure |
|---|---|
| Enable | The published eyes change to synthesized eyes that have the direction of the source gaze estimate. Then a trajectory runs from the estimate to the direction to the gaze target |
| Disable, exit from the target envelope | A trajectory runs from the current target direction to the source gaze estimate. Then the published eyes change to real eyes |

The jump at this handover is the error of the source gaze estimate. A design proposal is to put the handover in a saccade of the user, which the source eye motion signal detects. The eyes then move in the same frames, and a small jump is less visible. Each handover with open eyes is counted and its jump is measured. [REQUIREMENTS.md](REQUIREMENTS.md) section 4.3 gives the reporting rule.

During the wait, the system stays in its current state. For an exit from the target envelope, it continues to correct with the target direction held at the limit of the envelope.

**Hard cut.** A hard cut publishes the source frame, or a neutral state, in the next frame with no trajectory and no wait. It is permitted only for:

- the bypass shortcut (REQ-14);
- an invalid frame, a tracking loss, a contract violation, or repeated missed deadlines (REQ-17).

A hard cut can show a jump of the eyes. This is accepted, because the alternative is to publish a result that is wrong or that the user wants to stop.

Background: v1.6 §22.5.

## 7. Tracking and the control estimator

### 7.1. Outputs

`ControlEstimator` prepares all model inputs and all inputs of the gaze behavior module:

- the head rotation and the eye rotation centers, from the camera calibration, the personal head model, and stable landmarks;
- the eyelid opening and the blink probability of each eye;
- the iris position of each eye, with subpixel precision;
- the source eye motion signal and the source gaze estimate, both from the iris position;
- a scalar occlusion value for each eye and a per-pixel external occlusion mask;
- light features from visible skin regions.

Each field has a validity flag and an uncertainty outside the tensor. Invalid required controls cause a hard cut.

### 7.2. Structure

| Part | Rate | Path |
|---|---|---|
| Vision face and landmark detection | Low rate, asynchronous | Outside the per-frame path |
| Estimator network: one shared backbone on the binocular crop, with heads for the positions of the stable landmarks, eyelids, blink, iris position, and the occlusion mask | Each frame | One inference call |
| Rigid fit, source gaze estimate, light features, gaze behavior | Each frame | CPU code with small fixed cost |

Separate small networks are not used. Each inference call has a fixed dispatch cost, and several calls can use the complete tracking budget before any calculation. The tracking budget is not measured. Stage 0 measures a proxy of the estimator network in the full pipeline. If the budget is not sufficient, the frame budget is divided again inside the same total.

**One crop for each frame.** The estimator needs the binocular crop, and the crop needs the head pose. The design uses one crop:

1. The crop transform of frame N comes from the pose that is predicted from the accepted poses of the frames before N.
2. The estimator and the generator use this same crop. The occlusion mask and the iris position are thus in the coordinates of the generator input, and no second resampling is necessary.
3. The estimator finds the stable landmarks in the crop. The rigid fit gives the pose of frame N. This pose supplies the controls of frame N and the prediction for frame N+1.

When the head moves, the crop of frame N is not centered exactly. The eye rotation centers in the controls tell the generator the real position. The estimator and the generator are trained with a crop offset augmentation that has the measured distribution of this error. If the offset is larger than the trained range, the frame is invalid.

**Use of a Vision result.** A Vision result describes an old frame, for example frame N−2. It never replaces the current pose, because that moves the crop back in time. The rule is:

1. The estimator keeps a short, bounded history of its accepted poses.
2. The Vision result for frame N−k is compared with the estimator pose of the same frame N−k. The difference is the drift of the estimator.
3. A filter applies the drift correction to the current pose with a limited rate.
4. A difference larger than a limit is a tracking loss.

Vision also supplies the first detection of a session and the detection after a tracking loss.

The Vision API family, the algorithm revision, and the point mapping are set explicitly and recorded in the manifest. An OS update must not change the controls silently. Background: v1.5 §6.1.

### 7.3. Same estimator in training and at runtime

The generator trains on the controls that this estimator supplies. Thus the estimator is designed and trained before the first generator training, not at the application stage. The offline pipeline runs the same estimator weights on the recordings. An offline tool runs Vision on the recorded frames and stores the results, because Vision runs only on macOS. The recorder does not run Vision. A parity test compares the offline estimator and the Core ML estimator on the same frames.

### 7.4. Selection of the user

The system corrects one face: the user (REQ-16).

- At the start of a session, the tracker selects the largest face near the frame center.
- The track continues only while the position and the size change continuously.
- After a tracking loss, the tracker selects again only a face near the last position and size. If two faces are candidates, the state is Lost tracking.
- A check that the tracked face is the user, for example with a personal face descriptor, is a design proposal and an open decision.

## 8. Model

### 8.1. Candidates

| Candidate | Input image | Property |
|---|---|---|
| A | Binocular crop with the edit region masked, plus the mask | Trains by self-supervision on frames with a known gaze. Does not see the source eyes. Needs no 3D model |
| B | Binocular crop with the source eyes visible | Keeps real highlights, light, and eyelids. Needs exact pairs |
| C | Binocular crop with the source eyes visible, plus a render of the eye region from the avatar | The avatar supplies the geometry for the target direction and the head pose. A refiner network transfers the light, the texture, and the noise of the live frame |

The three candidates are compared with the same criteria. Candidate A is built first, because candidates B and C need the personal 3D model.

The network of each candidate is an encoder–decoder with skip connections, convolutions, simple activations, a fixed resize, and elementwise modulation from the controls. Heavy attention and dynamic shapes are not used. The basic decoder block must pass parity on each compute unit before long training. See section 9.

Known limit of candidate A: it does not see the corneal highlights of the source frame, and the light features are three scalars. Three scalars cannot describe the position of light sources or a change of the screen brightness. Candidate A will thus render averaged highlights from the training data. The highlight criterion of the requirements is a main criterion in the comparison of the candidates.

Known limits of candidate C:

- The avatar is rendered for each frame in Metal, inside the generator budget together with the refiner. It is not confirmed that a model of this class renders in that time on the reference machine. Stage 0 measures a proxy.
- The avatar has the light of its training recordings. The refiner must correct it, or a seam is visible.
- The avatar runs at runtime only as a renderer with fixed parameters. Fitting never runs during a call.

An open option for candidates B and C is an output that is a residual on the live crop, not a complete image. A residual keeps the noise and the texture of the live frame.

### 8.2. Contract v0.2 (draft)

This contract is a draft. The first training run fixes it. Logical tensors use NCHW order.

| Name | Shape and type | Candidate | Purpose |
|---|---|---|---|
| `source_rgb` | RGB image, 256 × 128 | All | The binocular crop. For candidate A the pixels in the input mask are set to zero after normalization |
| `input_mask` | FP16 `[1,1,128,256]` | A | Binary. 1 where the pixels of `source_rgb` are removed |
| `render_rgb` | FP16 `[1,3,128,256]` | C | The avatar render of the eye region for the target direction, in the normalized crop |
| `control` | FP16 `[1,32,1,1]` | All | Geometry, eyelids, occlusion, light, and time |
| `state_in` | FP16 `[1,16,16,32]` | All | Temporal state |
| `generated_rgb` | FP16 `[1,3,128,256]` | All | Synthesized image in `[-1,1]` |
| `alpha` | FP16 `[1,1,128,256]` | B and C | Proposed mask in `[0,1]` |
| `state_out` | FP16 `[1,16,16,32]` | All | Next temporal state |

The `appearance` input and the `reliability` output of v1.5 contract v0.1 are removed. The input size is an open decision.

For candidate A the input mask is binary:

```text
input_mask = 1 where periocular_mask > 0 and external_occlusion_mask < 0.5, else 0
source_rgb = normalized_crop * (1 - input_mask)
```

The input mask covers the complete support of the soft `periocular_mask`, including its soft border. Thus no weakened source eye pixel reaches the network, and the composite region is always inside the removed region. An object in front of the eyes stays visible to the network.

### 8.3. Controls

| Control channels | Content |
|---|---|
| 0–5 | Head rotation: the first two columns of the rotation matrix |
| 6–11 | Target direction of each eye in head coordinates, from the gaze behavior module |
| 12–15 | Eye rotation centers, projected into the normalized crop |
| 16–17 | Blink closure of each eye, compensated for gaze: 0 is open, 1 is closed |
| 18–19 | Blink probability of the source frame, for each eye |
| 20–21 | Scalar external occlusion of each eye |
| 22–24 | Light features |
| 25–27 | Face scale, `delta_t`, state validity |
| 28 | Reserved |
| 29–30 | Pose confidence, state age |
| 31 | Reserved |

Channels 6–11 carry the gaze target, the target offset, natural mode, and target trajectories. Pose and blink controls can stay FP32 if FP16 is not stable.

**Blink closure.** The raw eyelid opening of the source frame must not be a control. In self-supervised training the source gaze and the target direction are the same, so the raw opening is exactly the correct eyelid position, and the network learns to copy it. At runtime the user looks down with a lowered eyelid while the target is the camera. The network then draws half-closed eyes that look at the camera. Thus the control is the blink closure:

```text
opening  = eyelid gap / distance between the two corners of the same eye, in the crop
expected = max(open_opening(vertical gaze, head pitch), floor)
closure  = clamp(1 - opening / expected, 0, 1)
```

- `opening` is a ratio of two lengths in the same image. Thus it does not change with the face scale or the distance to the camera.
- `open_opening` is the personal eyelid calibration: the opening of the fully open eye as a function of the vertical eye-in-head gaze angle and of the head pitch relative to the camera. The head pitch term corrects the projection of the eyelid gap.
- The vertical gaze comes from the source gaze estimate. When the eyelid covers the iris, the estimate is not valid. Thus the vertical gaze is held at its last valid value while the blink probability is high or the iris is not visible. The hold has a maximum time. After that time the control is invalid.
- The clamp prevents a negative closure when the eye is wider than the calibration.
- For a large downward gaze, `open_opening` is a few pixels and the ratio amplifies noise. The floor limits this. Below the floor, the ratio is not used and the closure comes from the blink probability. Stage 1 measures the downward angle at which this occurs. That angle limits the supported source gaze.

The generator derives the eyelid position from the target direction and the closure. The source gaze estimate is thus necessary before the first training of candidate A. The eyelid criterion of the requirements tests the result.

The v1.5 channel for the correction strength was a constant and is removed.

### 8.4. Edit region and alpha

```text
A = alpha * periocular_mask * (1 - external_occlusion_mask)
output = composite_in_linear_light(source, generated, A)
```

- `periocular_mask` is the maximum edit region. It is built from stable face anchors and a verified envelope of eyelid motion, with a soft border. It is not limited to the source eye contour.
- The mask must contain all pixels that change for each supported gaze target, including downward gaze. Check this before training.
- `external_occlusion_mask` comes from the estimator head with its own labels. An eyelid, a blink, and an iris hidden by the gaze direction are not external occlusions.

The source of `alpha` is different for the two candidates:

| Candidate | `alpha` | Reason |
|---|---|---|
| A | Constant 1. The composite mask is the soft `periocular_mask` and the occlusion mask only | The network does not see the masked pixels, so all of them must be replaced. A learned alpha has no ground truth in single-frame training, and a loss after the composite would be zero for `alpha = 0` |
| B and C | A network output | Supervised with the changed region between the two images of an exact pair |

For candidate A, the reconstruction loss is calculated on `generated_rgb` before the composite, in the masked region and in a border ring around it. For candidates B and C, the loss region and its denominator come from the pair labels, not from predicted alpha.

Background: v1.5 §7.4.

**Noise match.** A generated eye region is cleaner than a noisy frame around it, and an observer sees the difference. After generation, the composite adds noise that agrees with the local noise of the frame. The noise profile of the device profile supplies the start values. The method is an open decision. A residual output decreases this problem for candidates B and C.

### 8.5. Temporal state

The state uses only past frames. Its key contains the session, the epoch, the track, the profile, and the model.

- A request receives an immutable snapshot with `state_revision`. `state_out` is accepted only if the session, the epoch, the track, the model, the profile, and the revision agree.
- A late callback, a cancelled job, or a failed job does not change the state.
- If an inference is accepted but its RGB is not published, the state is not rolled back.
- `delta_t` is measured from the source timestamp of the last accepted state.
- A change of camera, profile, or model, a tracking loss, a crop jump, or a large time gap resets the state.

Explicit `state_in` and `state_out` tensors are preferred to in-place Core ML `MLState`. Background: v1.5 §8.2.

## 9. Inference and export

- Export the complete graph with real shapes, controls, and state before long training. If an operator is not supported, change the architecture first.
- An export of an untrained graph must use `state_in` in the calculation of the outputs and must return a `state_out` that depends on the inputs. If not, the compiler can remove the state branch as dead code, and the measured time is too low. A graph with constant outputs does not represent the cost of the trained network.
- Compare `.all`, `.cpuAndNeuralEngine`, and `.cpuAndGPU` by the delay of the complete application during a video call.
- Measure parity separately for each compute unit and for each output. Include video sequences with resets and dropped frames.
- After each change of weights, run a control input with a known answer. This detects a backend that still uses old weights.
- FP16 is the starting precision. Quantization is applied only after measurement on the reference machine.
- Training and export use separate environments. See [DATA_AND_TRAINING.md](DATA_AND_TRAINING.md).

A forum report describes wrong results without an error on the Neural Engine for nearest 2× upsampling followed by a 3 × 3 convolution in FP16, and for GroupNorm with large inputs. The report is single, is not from an M2, and is not reproduced. Background: v1.6 §22.7 and v1.5 §10.

These items never run in the per-frame path: a Python interpreter, CUDA code, iterative fitting, diffusion steps, model compilation or loading, and an LLM.

## 10. Virtual camera and platform

### 10.1. Camera Extension

- The extension contains a provider, one device, a sink stream from the host, and a source stream for clients. It contains no ML, no physical camera access, and no profile.
- The sink accepts one authorized producer: the host. A second producer is rejected.
- A handshake fixes the protocol version, the producer session and epoch, the format revision, and the clock convention. A bounded ledger links each source `frameID` to a CMIO sequence number.
- The first source profile is 1280 × 720 at 1/30 s with one pixel format. Other requests are rejected explicitly.
- The system excludes its own virtual device from the capture inputs.
- Publication occurs only after the commands that write the output buffer are complete.
- If the host stops, the extension shows a neutral state or stops the stream. It does not repeat the last face.

Background: v1.5 §11.1.

### 10.2. Prerequisites and permissions

| Item | State |
|---|---|
| Apple Developer Program membership | Necessary to sign and activate a system extension while System Integrity Protection is on. The user has a membership |
| Camera permission | The host requests it. The extension does not open the physical camera |
| System extension approval | The user approves the activation in System Settings |
| Screen Recording | Optional main display or system audio capture |
| Microphone | Optional default input for [recording audio](specs/recording-audio.md) |
| Accessibility, Input Monitoring | Not used |

The bypass shortcut must work without the Accessibility and Input Monitoring permissions while a different application has the focus. The mechanism is the Carbon hot key API. Work 0.8 of [ROADMAP.md](ROADMAP.md) ran it on the reference machine: the host received the key presses of the user. A conflict with the shortcut of a different application is not tested. If the system refuses the registration, the host shows the status, and the switch in its window starts the bypass.

Background: v1.5 §11.2.

## 11. Application states

| State | Behavior |
|---|---|
| Ready | The model and the profile are prepared. There is no stream |
| Tracking | The geometry updates. Source frames are available |
| Correcting | New corrected frames are published |
| Waiting for handover | A soft transition waits for a blink. The previous state continues |
| Blocked | A condition prevents correction: Center Stage is active, the camera has no valid device profile, the gaze target is outside the target envelope, or the arrangement is not confirmed or is invalid after a gimbal motion. The UI shows the cause. Source frames are published |
| Load warning | Frames are still on time, but the deadline margin is small or the thermal state is high. The system makes a soft transition to bypass and shows the state. There is no lighter model |
| Overloaded | Deadlines are missed repeatedly, or the gap between new frames is more than its limit. Hard cut to bypass. The system does not wait for a blink |
| Lost tracking | Generation stops until observation returns. Hard cut |
| No producer | The extension shows a neutral state or stops the stream |
| Error | The error is shown. The last face is never repeated without end |

Before the system goes to Load warning, it decreases the preview rate and the rate of the full Vision detection. Each interruption of correction is counted in the metrics. Sleep, wake, camera removal, format change, denied access, and a blocked sink each have a handler. Background: v1.5 §12.1 and §12.3.

## 12. Runtime quality checks

The first version uses deterministic checks: frame identity, deadline, format, tracking validity, occlusion, the selection of the user, the effect state, the device profile, and the target envelope. A model score cannot permit a contract violation.

A learned quality estimator is added later in shadow mode, when generator errors exist to train it. Its scores do not control publication until an independent test shows a benefit. It never decreases the edit region or a test denominator.

## 13. Model manifest

The manifest describes one immutable model artifact. Minimum fields:

```text
model_id, model_version, model_sha256
contract_version, candidate, preprocessing_version
control_schema_version, control_estimator_revision, estimator_sha256
input_names_shapes_dtypes, output_names_shapes_dtypes
color_space, normalization, crop_transform_convention
pixel_range, transfer_primaries_matrix, chroma_siting
normalized_camera_intrinsics, normalized_distance, supported_cameras
camera_axes, head_axes, gaze_vector_direction, gaze_axis_definition
vision_api_family, vision_revision, landmark_mapping_version
edit_region_version, occlusion_contract_version
temporal_state_shape, reset_policy, supported_dt, state_commit_policy_version
compute_profiles, deployment_target, inference_backend, backend_version
training_lock_hash, export_lock_hash, converter_version, sdk_build
compiled_artifact_hash, parity_report_id
training_data_manifest, source_code_revision, license_provenance
quality_report_id, benchmark_report_id
```

The profile, the session data, and the run records are separate from the model manifest. A model and a profile with versions that do not agree do not run together.

## 14. Planned modules

Code exists for a first part of `App/`, `Runtime/`, `Capture/`, `Render/`, `CameraExtension/`, `Benchmarks/`, `Recorder/`, and `Export/` only. This list sets responsibilities, not a required number of libraries.

| Module | Responsibility |
|---|---|
| `App/` | UI, menu bar item, shortcuts, target presets, permissions, profile capture, lifecycle |
| `Runtime/` | Scheduler, epoch, frame ownership, recovery |
| `Capture/` | Camera selection, camera session, buffers, clocks, effect state, gimbal state |
| `Recorder/` | Lossless recording of frames, metadata, and fixation targets. A separate offline tool adds the Vision results |
| `Tracking/` | Vision adapter, control estimator, selection of the user |
| `Geometry/` | Coordinate frames, personal head model, device profiles, normalization, gaze target conversion |
| `GazeBehavior/` | Modes, residual motion, aversions, target trajectories, handover |
| `ModelContract/` | Versions, tensor names, preprocessing, coordinate rules |
| `Inference/` | Backend adapter: load, warm-up, prediction, temporal state |
| `Render/` | Metal normalized crop, color, masks, noise match, composite |
| `Avatar/` | Metal render of the personal 3D model, for candidate C only |
| `CameraExtension/` | CMIO provider, device, source, and sink |
| `Training/` | Data tools, PyTorch training, teacher pairs |
| `Export/` | Core ML export in its own environment, proxy graphs |
| `Benchmarks/` | Capture replay, timings, quality matrix, reports |

## 15. Reference documents

The two documents in [reference/](reference/) are frozen background. They are not a source of truth. A fact that the project uses is stated in this document, in [REQUIREMENTS.md](REQUIREMENTS.md), or in [DATA_AND_TRAINING.md](DATA_AND_TRAINING.md). A "Background" note points to the longer explanation.

### 15.1. Cancelled parts of v1.5

Ignore these parts when you read v1.5:

| Part of v1.5 | Sections | Replaced by |
|---|---|---|
| General model for many persons, reference encoder, `appearance` input, profile as an appearance cache | §7.1, §7.2, §8.1 | Personal generator, sections 2 and 8 |
| Personalization levels P0–P3, adapters, LoRA | §9.7, §9.8 | None |
| Synthetic Blender corpus | §9.2 | Teacher and real recordings |
| Raw eyelid opening as a control, correction strength channel | §7.3 | Section 8.3 |
| `reliability` output | §7.2, §7.6 | None |
| Comparison of Swift, Rust, C, and C++, and the cross-language boundary | §2.2, §2.3, §2.5, experiment E0-F | Swift only |
| Isotropic direction thresholds of 5° and 10° | §13.2 | [REQUIREMENTS.md](REQUIREMENTS.md) section 4 |
| Acceptance by three observers with a 90% rule for all clips | §13.2 | [REQUIREMENTS.md](REQUIREMENTS.md) sections 5 and 6 |
| Degraded state with a lighter generator | §12.1, §12.2 | Section 11 |
| Glasses in the test matrix | §13.1 | Out of scope |
| QualityEstimator and DecisionController as first-version components, learned router | §7.6, §12.4, §12.5, §13.6, §14.3 | Section 12 |
| LLM or VLM assistant | §12.6 | None |
| Bundle descriptors with rollback, notarization | §10.6, §11.2, §11.3 | None |
| Camera target as a fixed constant, gaze independent of any target point | §6.2, FR-01 | Sections 5.2 and 5.5 |

The cancelled regulatory section of v1.6 is §22.10.

### 15.2. Background map

| Topic | Location |
|---|---|
| Frame context, scheduler, clients | v1.5 §4 |
| Color, model I/O, memory ownership | v1.5 §5 |
| Tracking, intrinsics, crop | v1.5 §6 |
| Edit region, occlusion mask, blinks | v1.5 §7.4, §7.5 |
| Temporal state | v1.5 §8.2 |
| Loss functions, teacher rules | v1.5 §9.9, §9.10 |
| Backends and export | v1.5 §10, v1.6 §22.7 |
| Camera Extension, installation | v1.5 §11 |
| System prototype experiments | v1.5 §14.1 |
| Quality matrix and protocols | v1.5 §13 |
| Research and product references | v1.5 §16–§18 |
| Tool versions and environments | v1.5 §20.2, §20.6 |
| Perception thresholds, target offset, natural gaze, transitions | v1.6 §22.2–§22.5 |
| macOS video effects, thermal behavior, audio delay | v1.6 §22.6, §22.8, §22.11 |
