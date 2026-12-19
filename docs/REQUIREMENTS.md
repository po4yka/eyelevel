# Requirements

This document is the only home for requirements and target numbers. Other documents refer to this document and do not repeat the numbers.

All numbers are requirements or design values. None is measured. A reference such as "v1.5 §13.2" points to [reference/gaze_correction_m2_architecture_ru.md](reference/gaze_correction_m2_architecture_ru.md). A reference such as "v1.6 §22.2" points to [reference/gaze_correction_m2_addendum_v1_6_ru.md](reference/gaze_correction_m2_addendum_v1_6_ru.md). Read [ARCHITECTURE.md](ARCHITECTURE.md) section 15 before you use those documents, because parts of them are cancelled.

## 1. Scope

| Item | Value |
|---|---|
| User | One person. The project is personal and is not distributed |
| Glasses | The user does not wear glasses on calls |
| Hardware | Apple M2 Pro, 32 GB unified memory. Reference machine: MacBook Pro 16-inch (Mac14,10) with a 12-core CPU and a 19-core GPU, which has fans |
| Supported cameras | The built-in camera of the reference machine. An iPhone through Continuity Camera. An Insta360 Link 2 Pro through USB. The first version supports all three |
| Devices for data capture | iPhone 18 Pro Max with a TrueDepth camera and a LiDAR scanner. They are used for recordings and scans only |
| Output | 1280 × 720, 30 FPS, SDR, published as a virtual camera |
| Load | The system runs at the same time as a video call application |

Out of scope for the first version:

- Glasses, lens reflections, and opaque frames.
- A native iPhone application. An iPhone is used only as a camera of the Mac.
- A camera that has no device profile. An estimate of the intrinsics of an unknown camera is not supported.
- Depth data at runtime. Each supported camera supplies only RGB frames to the Mac.
- A mode that changes the head pose. It is a separate research project.
- Gaze targets that move in time, for example a target that follows a window or the pointer.
- More than one corrected face, HDR, 1080p output, and 60 FPS.
- A second, lighter model for an overload condition.
- Distribution, notarization, and regulatory labeling.

## 2. Functional requirements

| ID | Requirement |
|---|---|
| REQ-01 | The output eyes look at the active gaze target. The source gaze does not set the output direction |
| REQ-02 | The gaze target is any 3D point in camera coordinates inside the target envelope. The camera target is the default |
| REQ-03 | The user selects the gaze target from presets in the UI: camera, a point on the screen, and saved points |
| REQ-04 | Natural mode is the default gaze behavior. Strict mode is available for measurements |
| REQ-05 | An observer cannot tell corrected video from real video of the user who looks at the same target. Section 6 defines the test |
| REQ-06 | Strong correction is the main function. A result for a large redirection angle is measured separately. The system does not silently decrease or disable the correction to pass a test |
| REQ-07 | The image outside the edit region is preserved. If the capture resolution is the output resolution, the pixels outside the composite bounding box are copied without conversion. If not, the complete frame has one documented resampling and no other change |
| REQ-08 | The output keeps the identity of the user, real blinks, the agreement of the two eyes, and corneal highlights that agree with the light of the scene |
| REQ-09 | Opaque objects in front of the eyes are preserved. The system does not draw an open eye on top of a hand |
| REQ-10 | Each soft transition is a handover in a natural blink or a target trajectory: enable, disable, a change of gaze behavior mode, a change of gaze target, and an exit from the target envelope. The system does not cross-fade RGB between real and synthesized eyes. A hard cut is permitted only for the cases of REQ-14 and REQ-17 |
| REQ-11 | All processing is local. The model weights are frozen during a call. The system does not record or send frames automatically |
| REQ-12 | The result is available as a system virtual camera. One source frame is processed one time for any number of client applications. The target clients are Zoom, FaceTime, and Google Meet in Chrome |
| REQ-13 | There are no unbounded queues and no accumulated delay. The eyes of one frame are never composited into a different frame |
| REQ-14 | A global keyboard shortcut switches to bypass in the next published frame, as a hard cut. It works while a different application has the keyboard focus. It does not need the Accessibility or Input Monitoring permission |
| REQ-15 | The system meets the performance criteria of section 3 on the reference machine |
| REQ-16 | The system corrects only the user. A different person in the frame never receives the synthesized eyes, and the track never moves to a different person |
| REQ-17 | An invalid frame, a tracking loss, a contract violation, or repeated missed deadlines cause a hard cut to bypass or to a neutral state. The system does not publish a result that it cannot verify |
| REQ-18 | When a video effect or a camera function changes the camera geometry, for example Center Stage or a digital zoom that has no device profile, the system does not correct. It shows the cause in the UI |
| REQ-19 | The system works with each supported camera. One generator checkpoint serves all supported cameras. The generator does not receive the identity of the camera |
| REQ-20 | The user selects the physical camera in the UI. A change of camera is a hard cut with a new epoch. Each camera has a device profile. Without a valid device profile the system does not correct |
| REQ-21 | When the gimbal of a camera moves, presets that depend on an arrangement are blocked. The camera target stays available, because it does not depend on the position of a display |

When the gaze target is outside the target envelope, the system makes a soft transition to bypass and shows the state in the UI.

## 3. Performance criteria

Source: v1.5 §3.2, v1.6 §22.8, v1.6 §22.11.

| Metric | Criterion | Measurement point |
|---|---|---|
| Generator | p95 ≤ 12 ms in thermal steady state | Full call with input and output |
| Generator, early selection | "Cold" p95 ≤ 8 ms | Design margin for thermal throttling |
| Frame preparation | p95 ≤ 25 ms | Capture callback to finished output buffer |
| Published frame age | p95 ≤ 50 ms | Capture timestamp to source publication |
| Added video delay | p50 ≤ 33 ms | Measured in a real client with the protocol of section 3.2 |
| Throughput | ≥ 29 new source frames per second | Each 60-second window at 30 FPS input |
| Gap between new frames | ≤ 150 ms | With stable input and active correction |
| Test duration | ≥ 60 minutes | Together with a video call |
| Host memory | ≤ 1.5 GiB steady, ≤ 2.5 GiB peak | Process footprint |
| Extension memory | ≤ 128 MiB | Process footprint |
| ML working set | ≤ 512 MiB | Model and intermediate data |
| Queue | One active frame and one pending frame | Scheduler invariant |
| Memory stability | No monotonic growth after warm-up | Complete long test |

Rules for these measurements:

- A repeated old frame is not a new frame.
- The sum of stage p95 values is not the pipeline p95. Measure the complete pipeline directly.
- A bypass on a frame that needs strong correction is a quality failure. High throughput does not compensate for it.
- Record the thermal state at the start and at the end of each measurement window.

The initial budget for one frame is: tracking and controls 4 ms, crop and color 2 ms, generator 12 ms, masks and composite 3 ms, scheduling 2 ms, reserve 2 ms. This is a budget, not a measurement. The tracking budget contains the complete control estimator and the gaze behavior module. Stage 0 of [ROADMAP.md](ROADMAP.md) measures the real cost of the system path. If the system path uses more than its part, the generator budget decreases and the total stays the same.

A client reads frames at the frame period of 33.3 ms. A frame that is late for one read waits for the next read. Thus the added video delay criterion needs a pipeline p50 that is much less than one frame period. The necessary value is a result of stage 0.

### 3.1. Test conditions

Source: v1.5 §3.4.

- Run the mandatory test with each supported camera. The capture path of each camera has a different cost.
- Run the mandatory test on mains power and on battery power, with Low Power Mode off.
- Low Power Mode is a separate profile. The criteria of this section are not promised for it.
- Run the test with a two-way video call. Then run a separate scenario with screen sharing.
- Record the call client and its version, the presence and the resolution of an external display, the power source, memory pressure, and swap growth.

### 3.2. Protocol for added video delay

This protocol is a design proposal. Stage 0 verifies it.

1. Use the local self-view of the call client, not the image at the remote party. The network delay of a real call is 20–100 ms and changes in time, so it hides the value.
2. Put a time display in the view of the MacBook camera: a device with a 120 Hz screen that shows a large counter or a time code as a bar pattern. A small millisecond number is not readable, because one camera exposure at 30 FPS blurs it.
3. Film the time display and the self-view window in one image with a second camera at a high frame rate.
4. In each filmed frame, the difference between the time on the display and the time in the self-view is the total delay. Collect many frames.
5. Do the measurement with the physical camera and then with the virtual camera, in the same client and with the same settings.
6. The added video delay is the difference between the two medians.

## 4. Direction accuracy

The direction error of an eye is the angle between its output direction and its target direction in the same frame. Run the acceptance measurement in strict mode, where the target direction points at the gaze target. Source: v1.6 §22.2.

| Component | Median | p95 |
|---|---|---|
| Horizontal error of each eye | ≤ 2° | ≤ 4° |
| Vertical error, upward | ≤ 2° | ≤ 4° |
| Vertical error, downward | ≤ 3° | ≤ 6° |
| Frame-to-frame jitter of direction during a fixation (standard deviation) | ≤ 0.5° | — |

### 4.1. Where and how to measure

In a 720p frame, 1° of eye rotation moves the iris center approximately 0.4–0.5 px (v1.6 §22.2, a calculation for a laptop camera). The value is different for each supported camera and each distance. The jitter threshold is approximately 0.2 px. A video codec removes detail of this size. Thus the instrument measurement and the perception test use different images:

| Measurement | Image | Instrument |
|---|---|---|
| Direction error | Diagnostic output at capture resolution, before the client codec | The evaluator of [DATA_AND_TRAINING.md](DATA_AND_TRAINING.md) section 7 |
| Jitter | Diagnostic output at capture resolution, before the client codec | Subpixel position of the iris center in the binocular crop, converted to degrees with the personal geometry. The jitter criterion applies in natural mode too, against the target direction |
| Visibility of errors to the remote party | The image after the client codec | Observers, section 5 and section 6 |

### 4.2. Rules

- The thresholds apply to each gaze target, not only to the camera target. The published perception data is for eye contact. For other targets the thresholds are design values.
- The binocular result uses the larger error of the two eyes. Report the two errors separately too.
- Before the evaluator is an acceptance instrument, measure its own error and its own jitter on real fixation recordings from held-out sessions.
- A threshold is confirmed only if the evaluator error for that component is not more than one half of the threshold. The factor is a design value.
- If the evaluator cannot reach that accuracy, report the component as "not confirmable by instrument". Its acceptance then comes from the observer tests only. Do not report it as passed by measurement.
- Resampling from the binocular crop to the frame must not move the image more than 0.25 px.
- A frame that the evaluator cannot measure is reported as unverified. It is not removed from the report.

### 4.3. Handover

The source gaze estimate cannot reach the jitter threshold. Thus a handover with open eyes always has a visible jump risk. The rules are:

- A soft transition to or from bypass waits for a natural blink of the user and puts the handover in it. [ARCHITECTURE.md](ARCHITECTURE.md) section 6.4 defines the procedure.
- If no blink occurs in the maximum wait, the handover has open eyes. The system does not synthesize a blink to hide it.
- A hard cut has no direction requirement.
- Report the count of handovers in a blink, the count of handovers with open eyes, and the size of each jump with open eyes. Their visibility is judged by the blind comparison test of section 6.1, which must contain soft enable and soft disable transitions of the two kinds.

## 5. Other quality criteria

Source: v1.5 §13.1 and §13.2.

| Area | Criterion |
|---|---|
| Blinks | Event F1 ≥ 0.95 on visible labeled blinks. Onset and offset tolerance: 66.7 ms |
| Eyelids | With downward source gaze and the camera target, the output eyes are open as in real camera gaze. A lowered eyelid from the source gaze is not copied |
| Coverage | ≥ 95% of applicable frames in each strong group |
| Strong groups | Each mandatory strong group has at least 20 real clips and an approval rate of at least 90%. The result of the complete set does not compensate for a failed group |
| Outside the edit region | REQ-07 |
| Frame identity | Zero cases of a result composited into a different frame |
| Wrong person | Zero frames with synthesized eyes on a person who is not the user |
| Temporal stability | No doubled iris, no jumping border, no repeated flicker |
| Corneal highlights | The position and the shape of the highlights agree between the two eyes, move with the head pose, and change with the light of the scene |
| Noise and sharpness | The noise, the sharpness, and the compression artifacts of the edit region agree with the pixels around it, for each supported camera. Observers judge this. Eyes that are cleaner than the frame around them are a failure |

Rules for strong groups:

- Render strong group clips in strict mode.
- A strong segment is a labeled time range, not a complete clip. The initial design minimum is 2 seconds of applicable strong redirection in a 10-second clip.
- Judge eye contact on the strong segment. Judge temporal quality on the complete clip. Easy seconds do not compensate for a failed strong segment.
- A clip is approved when its direction error meets section 4 and at least two observers rate it as free of visible artifacts. For the camera target, the observers must also rate it as eye contact. With two observers, the two must agree.
- Observers rate clips at normal speed, at the size and after the codec of the client.

The test matrix crosses these conditions:

- Redirection angle: 0–15°, 15–30°, 30–45°, 45–60°, where the pair is physically possible.
- Gaze target: camera target, screen points, and saved points across the target envelope.
- Head yaw, pitch, and roll.
- Two eyes visible, one eye visible, and partial occlusion by a hand.
- Blink, downward gaze, and squint.
- Light, including a change of the screen brightness, distance, and motion.
- Supported camera. Each mandatory group is tested with each camera.

The denominator of each metric comes from independent labels that are fixed before the test. It does not come from the confidence of the model. Do not remove difficult cases after you see the results.

[ROADMAP.md](ROADMAP.md) lists the open decision about the 45–60° group.

## 6. Naturalness and indistinguishability

Measure these criteria in natural mode.

### 6.1. Blind comparison test

The numbers in this table are design values. Fix them before the holdout test.

| Item | Value |
|---|---|
| Stimuli | 10-second clips at the resolution and after the codec of the client |
| Real clips | The user really looks at the gaze target |
| Corrected clips | The user looks at a different place and the system redirects the gaze to the same target |
| Matching | Real and corrected clips come from comparable sessions, light, clothes, and head poses |
| Count | At least 40 clips for each observer: 20 real and 20 corrected, in random order |
| Sessions | The clips come from at least 6 sessions on at least 3 days |
| Cameras | The test runs separately for each supported camera, with the counts of this table for each camera |
| Content | Clips with gaze targets other than the camera target, and clips with soft enable and soft disable transitions |
| Observers | At least two persons who did not take part in the recordings. The user is not an observer |
| Task | For each clip, answer "real" or "corrected" |
| Pass | The pooled rate of correct answers is 60% or less |

Report correct answers, total answers, the Wilson interval, and the result of each observer. Clips from one session are not independent trials. The user can do the test too. Report that result separately and do not pool it.

With 40 clips for each observer, the test cannot separate a 55% rate from a 65% rate. The test is an engineering gate, not a statistical proof.

### 6.2. Long clips

Observers rate clips of 60 seconds or more as "natural" or "frozen". The test uses at least 10 clips from at least 3 sessions. It passes when at least 90% of the clips are rated "natural" by each observer. The counts are design values.

### 6.3. Behavior limits

| Parameter | Initial design value | Source |
|---|---|---|
| Residual motion gain | 0.05–0.1 of the source eye motion | v1.6 §22.4 |
| Duration of continuous fixation on the gaze target before an aversion | 2–5 seconds | v1.6 §22.4, comfortable mutual gaze |
| Target trajectory duration for enable and disable | 150–250 ms | v1.6 §22.5 |
| Maximum wait for a blink before a handover | 5 seconds | Design value |
| Default target offset | Select (0°, 0°) or (0°, −2°) by blind comparison | v1.6 §22.3 |

Experiments select the final values.

## 7. Definition of done

The project is complete when one build with one model checkpoint passes all of these at the same time, with each supported camera:

1. The performance criteria of section 3 in a one-hour test with a video call, under the conditions of section 3.1.
2. The direction accuracy of section 4 and the quality criteria of section 5 on held-out sessions.
3. The naturalness tests of section 6.
4. A one-hour real call in which the remote party does not notice the correction and the performance criteria of section 3 still hold.

If only one group of criteria passes, the project is not complete. A component that is "not confirmable by instrument" is listed in the final report with that status.

### Camera placement inputs

For [camera placement](specs/camera-placement.md), accept finite offsets from −5000 to 5000 mm per axis. Yaw and pitch must be strictly between −90° and 90°. Accept roll from −180° to 180°. The nine grid presets use 0° and ±15° on each axis. Two more presets use ±30° horizontally. Use 600 mm as the planning distance when the operator supplies none. These are input limits and planning values. They do not specify tracking accuracy.

### Lighting estimates

Use these design values for [lighting samples](specs/lighting.md). Render a 128 × 72 sRGB image. Compute brightness as 0.2126 R + 0.7152 G + 0.0722 B on the 0–255 scale. Count shadows at 8 or less and highlights at 247 or more. Require a face rectangle of at least 8 × 8 pixels. Exclude 15% at each edge for face measurements. Require at least 10% of the frame outside the full face rectangle for the background.

Warn at mean brightness below 48 or above 215, or if the corresponding extreme fraction exceeds 30%. Use the face if available. Otherwise use the scene. Flag a background at least 48 units brighter than the face, a difference of at least 32 between face halves, an eye brightness difference above 42 or at least 5% highlights in either eye.

Keep at most 96 scene means from the last 3 seconds. Start again after a gap above 1.2 seconds or a non-increasing timestamp. Require at least 4 samples over at least 0.8 seconds to report the range. Flag fluctuations when the range is at least 24 and the samples cross between the bands within 6 units of each extreme at least 3 times.

### Adaptive calibration limits

For [adaptive calibration](specs/gaze-calibration.md#requirement-select-a-set-of-compatible-personal-maps), require at least five face samples and face measurements for at least half the measured scenes. Divide the differences in face brightness, scene brightness, horizontal balance, vertical balance and scene red minus blue by 36, 52, 40, 40 and 48 respectively. Use the Euclidean norm of the scaled differences. These scales and thresholds are design values.

Use the median distance over five consecutive lighting samples. Clear this window for missing samples, non-increasing times or a gap above 0.5 s. Accept a distance up to 1 for initial selection. Suspend estimates above 1.25 after selection.

### Setup recommendation limits

For a [setup recommendation](specs/tracker-evaluation.md#requirement-recommend-a-camera-placement-and-lighting), compare at least two eligible setups. In each selected session slice, require at least three distinct target positions, 30 frames with estimates for both eyes and 95% paired coverage. Require a difference of at least 0.01 degree or 0.01 pixel between the two lowest scores. Mark the result as preliminary until each eligible setup has evaluations on at least two distinct days. These limits are design values. They do not measure statistical significance.
