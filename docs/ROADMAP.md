# Roadmap

This document lists the work stages, the open decisions, and the risks. Requirements are in [REQUIREMENTS.md](REQUIREMENTS.md). The design is in [ARCHITECTURE.md](ARCHITECTURE.md).

**16 December 2026. Stage 0 is in progress.** The host publishes camera frames. The recorder captures one physical stream. The local test path writes and verifies three generated streams. The proxy graphs and the avatar proxy measure cost only. There is no trained model or gaze correction. Repeat capture checks under controlled light and validate the two external cameras separately. In all three one-hour local runs, capture alone exceeded the publication age limit. The latest direct run had no input sequence gaps and two missing client receipts. The proxy generator met its steady-state limit with `cpuAndGPU` and missed it with `cpuOnly`. See sections 2.1 and 2.2.

## 1. Rule for stage order

Add each level of complexity only after the level before it shows a specific measured failure. Without this rule, it is not possible to know which level gave the quality.

A stage is complete when its exit condition is measured. A placeholder, a simulation, or an estimate does not complete a stage.

The system path is measured before the ML work. The ML work takes months. If the system path uses a large part of the frame budget, the generator budget is smaller, and that must be known before the generator is designed.

## 2. Stages

| No. | Stage | Work | Exit condition |
|---|---|---|---|
| 0 | System prototype | Section 2.1 | The cost of the system path is measured on the reference machine in a one-hour test with a call. The generator budget and the estimator budget are set from the measurement |
| 1 | Data, control estimator, and offline baseline | Make the stage 1 recordings with one supported camera per session. Cover all three cameras across sessions. Prepare the device profiles, the head scan, and the personal calibration of [DATA_AND_TRAINING.md](DATA_AND_TRAINING.md) section 3. Log the gaze distribution during calls. Train the control estimator. Build the evaluator and measure its error and its jitter on held-out fixations. Then train candidate A for the camera target. Do the first checks, including the eyelid shortcut check | On held-out days the output is the user, looks at the camera target, keeps blinks, and has open eyes for a downward source gaze, in the screen range of 5–25°. For each threshold of the direction accuracy, it is known if the evaluator can confirm it |
| 2 | Gaze targets and gaze behavior | Make the stage 2 recordings. Train candidate A with the fixation target recordings. Build the gaze behavior module and run it offline on recorded clips, with target trajectories and the two kinds of handover | The output looks at screen and saved targets. Natural mode, soft transitions, and the handover pass a review on replayed clips. The handover jump is measured |
| 3 | 3D model and pairs | Build the personal 3D model from separate camera sessions, the head scan, and the native iPhone depth recordings. It is the teacher and the avatar of candidate C. If it fails its checks, use the fallback paths of [DATA_AND_TRAINING.md](DATA_AND_TRAINING.md) section 6.5 in their order | The pairs pass the checks for identity, blinks, eyelids, and geometry. Or fallback path 3 is selected with the agreement of the user |
| 4 | Architecture comparison | Compare candidates A, B, and C with each supported camera. Run the held-out camera test. Cover large angles, noise and sharpness, corneal highlights with a change of the screen brightness, and occlusions | One candidate is selected on held-out sessions |
| 5 | Temporal training and size | Train with temporal state. Select the network width for the budget of stage 0. Distill if necessary | No flicker. Blinks are not worse |
| 6 | Export and backends | Export to Core ML, Core AI, and Metal 4 ML. Measure on the reference machine with parity for each compute unit | The generator meets its budget in thermal steady state |
| 7 | Application | Replace the proxies of the stage 0 prototype with the real estimator, gaze behavior, and generator. Add camera selection, device profiles, target presets, arrangement calibration and confirmation, the selection of the user, and the deterministic quality checks | The one-hour performance test passes under the test conditions of the requirements |
| 8 | Acceptance | Run the accuracy, quality, and naturalness tests on held-out sessions and in real calls, with each supported camera | The definition of done in [REQUIREMENTS.md](REQUIREMENTS.md) section 7 |

Stages 1 and 2 do not depend on stage 3. Candidate C needs the 3D model, and candidate B needs pairs. If stage 3 ends with fallback path 2, stage 4 compares candidates A and B. If it ends with fallback path 3, stage 4 has no comparison, and candidate A continues.

The earlier estimate for the work was two to three months. It was made before the requirements for arbitrary gaze targets, mandatory natural mode, and three supported cameras, and before stage 0 was added. The work is not estimated again.

After the first version: glasses, a camera without a device profile, a native iPhone application, gaze targets that move in time, a learned quality estimator, and the separate research project for head pose change.

### 2.1. Stage 0 work

Use the following order. The numbers in parentheses refer to the work table below. Keep the measured results of the earlier builds separate from checks of the current build.

| Step | Implementation and test | Exit condition |
|---|---|---|
| 0A. Select the capture mode (0.1, 0.9–0.11) | Select the camera and the device format for measurements and recordings. Check the active format, frame durations, delivered size and color. Keep the original resolution for recording and the crop. For higher resolution input, scale the complete composite or the bypass frame to the source profile | Each supported camera gives the selected mode in repeated runs. The recording retains the capture dimensions. A client receives the source profile in normal operation and bypass |
| 0B. Isolate capture delay (0.1, 0.10–0.12) | Investigate the remaining input delay and rare gaps in direct capture. Measure publication in the extension. Compare cold and warm starts, light, effects, resolution, eye size and memory. Check timestamps against a reference, Continuity Camera delay and direct USB capture from the Insta360 | Identify the cause of the variation or reproduce a device limit. Select a mode for each camera with the user |
| 0C. Test call clients (0.5, 0.6) | In each client of REQ-12, check discovery, color bars in each candidate format, effects, restart, bypass and screen sharing. Measure added delay with the protocol in REQUIREMENTS section 3.2 | Select the publication format with the user before the long runs. Record the delay for each client |
| 0D. Test failures and recovery (0.4, 0.7, 0.8) | Exercise preview, two clients, a slow reader, full queues, late work, camera changes, disconnect, sleep with active work and producer restart. Toggle Center Stage and use the shortcut with another application in front. Count allocations and inferences | Verify frame identity, bounded work, the next published frame in bypass and recovery. Repeat the epoch tests with model state when it exists |
| 0E. Verify the recorder (0.9, 0.13) | On explicit request, record one camera with and without targets. Check display timing, answers, pixel hashes, compression, disk rate and drops. Repeat separately for each camera | Verify each long trial without drops. Confirm storage and fixation compliance for each setup before collection. Test native depth in a separate session |
| 0F. Set the budgets (0.2, 0.3, 0.14) | Compare compute units in the frame path. Repeat the full call and screen sharing tests for each camera and power source under REQUIREMENTS section 3.1. Measure host, extension and ML memory separately, thermal state, frame gaps and delay | Agree on the estimator and generator budgets. Recheck the avatar estimate against that budget. Stop for a decision if the system path leaves too little time |

**0A implementation.** The command line supports camera and format selection. The host has a Metal path for a larger capture frame. The built-in camera passed the size and color checks in section 2.2. The other devices and original-size recordings still need verification. The default mode is provisional. No capture or publication decision is closed.

#### Camera-free work within stage 0

1. Share the frame input callback and sink contract.
2. Generate timed synthetic frames with pixel IDs.
3. Run the scheduler, Metal and optional Core ML proxies into a local sink.
4. Check the pixel IDs against the presentation times. Check the center too for the identity composite and bypass.

5. Measure scheduler wait, Metal queue and execution, proxy calls, copies, preparation and sink time. Report the first sample and window percentiles.
6. Stress replacement with bursts and changes of epoch.
7. Change bypass while a frame is active.
8. Exercise rejection, pool exhaustion and recovery.
9. Sample footprint and memory pressure independently of frame delivery. Check pool bounds and sustained growth.

10. Use one session ID and target digest for three independent stream writers.
11. Verify the complete session against each stream end and its pixel hashes.
12. Find two flash intervals and compare offsets and drift. The detector thresholds are provisional.
13. Replay a verified stream at its original time intervals through the local path.

14. Compare Metal color, transfer and downscale values with numerical references.
15. Compare proxy calls under the four compute settings. Check finite values and the actual memory layout.
16. Run the local matrix with `Scripts/check-local-video.sh` and the Release host. A run with no models covers Metal and bypass only.
17. Stamp the extension send and measure age there. Report client correlation only if the transport preserves the stamp. The built-in camera run confirmed stamp delivery in section 2.2.
18. Run local delivery and replay regression tests in the unsigned CI build.

The local path has no camera or extension. The implementations above have local checks. See section 2.2 for the installed extension and built-in capture. Real display flashes and hosted CI remain unverified. Local delivery does not close the call or capture criteria.

#### Stage 0 work references

| No. | Work | Result |
|---|---|---|
| 0.1 | A signed Camera Extension that publishes frames from the host: capture → identity crop and composite → CMIO sink and source, without ML | The signature and the activation work with the Developer Program membership. The cost of capture, color, copies, and transport is measured |
| 0.2 | A proxy generator graph and a proxy estimator graph with the shapes of the contract, exported to Core ML. The state branch must stay in the compiled graph | Operator coverage is known. The inference cost and the dispatch cost of two calls for each frame are measured |
| 0.3 | The proxies in the complete pipeline, with a call client, for one hour, on mains power and on battery power, and with screen sharing | The pipeline p50 and p95, the thermal behavior, and the memory are measured. The real budget for the generator and for the estimator is known |
| 0.4 | One and two clients, preview on and off, a slow consumer, full queues, a late completion, an epoch change, sleep and wake, a restart of the producer | One inference for each source frame. No mixed frames. Bounded allocations |
| 0.5 | The added video delay, measured with the protocol of the requirements in each target client | The pipeline p50 that the delay criterion needs is known |
| 0.6 | The output pixel format candidates in each target client. System video effects on the virtual camera output | The output pixel format is selected. The behavior of the effects is known |
| 0.7 | The API that reports the state of the macOS video effects, and the Center Stage block | REQ-18 is possible or needs a change |
| 0.8 | The global bypass shortcut without the Accessibility and Input Monitoring permissions | REQ-14 is possible or needs a change |
| 0.9 | The recorder of [DATA_AND_TRAINING.md](DATA_AND_TRAINING.md) section 2, with the bit-exact test | Stage 1 can make recordings |
| 0.10 | Eye region size in pixels at each capture format | The capture resolution is selected |
| 0.11 | Capture from each supported camera: the formats, the capture cost, the delay of Continuity Camera, and the raw UVC stream of the Insta360 camera | The capture mode of each camera is selected. The cost of each capture path is known |
| 0.12 | For each camera: which functions the host can set and read. Center Stage, automatic framing, zoom, and the pan and tilt angles of the gimbal | The rules of the architecture for camera functions are possible or need a change |
| 0.13 | Record separate sessions with different cameras. Load each verified stream by itself and then in one catalog | Each session has its own ID. No sequence crosses a session boundary. Each camera passes a long trial without dropped frames |
| 0.14 | A proxy render for candidate C: a model of the expected size, rendered in Metal for the eye region | The render time is known. Candidate C is possible inside the generator budget or it is not |

The Aspectus project publishes measurements of a similar system path on an M3 machine (v1.5 §16.6, reference R28). Read them before stage 0. They are not measurements of this project.

If the measured system path leaves a generator budget that is much smaller than the design budget, stop and decide with the user: a smaller generator, a lower frame rate, or a different pipeline structure. Do not start stage 1 training with a budget that is known to be wrong.

### 2.2. Stage 0 measured results

**Stage 0E, 22 December 2026.** The signed Release host ran on Mac16,7 with macOS 27.3.1 and mains power. A separate 60 s test of the built-in camera at 1920 × 1080 gave 30.0 FPS, no reported drops and a capture delay p95 of 75.9 ms. The survey could not confirm both frame durations. In a separate 8 GiB test on the exFAT SD card, sequential writes with a final flush averaged 65.89 MiB/s. The slowest 256 MiB block gave 20.60 MiB/s. Reads with a byte comparison averaged 89.18 MiB/s. All bytes matched.

The recorder confirmed both frame durations at 1/30 s. The 600 s run without targets stored 17,977 Full HD frames in 18.66 GiB at 31.89 MiB/s. The ratio of raw bytes to stored bytes was 2.79. All pixel hashes matched. The camera timestamps spanned 599.27 s at 29.997 FPS. There were no drops, irregular intervals or changes of format or effects. For the last 3,600 frames, the time from arrival to storage had a p95 of 262.15 ms and a maximum of 604.67 ms. Samples of the host process gave a mean CPU use of 87.2% of one core and a peak resident size of 246.4 MiB. Thermal state stayed nominal.

The peak reservation for encoded frames was 173.3 MiB. An earlier run at 38.49 MiB/s filled the smaller queue. The final run did not reproduce that load. See the [queue decision](decisions/0007-buffer-encoded-frames-on-removable-volumes.md). Some earlier attempts failed to set the frame rate or received no frames. Other cameras and recordings with targets still need tests.

**Stage 0A, 16 December 2026.** Signed Release host and active Camera Extension 14, Mac14,10, macOS 27.3, mains power, Low Power Mode off, one display, no call. The input was the built-in FaceTime HD Camera only. No frames or video files were saved. All seven device formats ran for 5 s each. The two candidate formats gave video-range 420v and Rec. 709 matrix, transfer and primaries. The device reported no Center Stage support.

The system measurements selected 1280 × 720 at index 1 and 1920 × 1080 at index 0. Each mode ran once with the identity composite and once in bypass. Both active frame durations were 1/30 s. The host verified the input sizes. The local virtual camera client matched all 599 frames from the four 5 s windows after warm-up. The capture delegate reported zero drops. The extension publication stamp reached the client in each window. This test does not check the size of eyes or recorded frames.

**Stage 0B, same setup.** The first Full HD survey had a capture p95 of 163.8 ms. A repeat before any timing change gave 77.9 ms. The survey now sets both frame durations before session start as the main stream does. It verifies the active format and distinguishes configured durations from measured delivery. A new survey without Metal, ML or the extension gave capture p95 of 70.4 ms at 720p and 70.5 ms at Full HD. Three other formats gave 23.2 to 27.4 FPS despite accepted durations.

Four fresh processes ran Full HD, HD, HD and Full HD in that order. The first published frame reached the capture callback after 50.53 to 58.47 ms from its timestamp. After 10 s of warm-up, the four 8 s windows gave capture p50 of 71.19 to 72.66 ms and p95 of 77.17 to 87.35 ms. Publication age p95 was 81.55 to 93.78 ms. The virtual client checked the profile and matched 960 of 960 frames. No camera effect was active at the window ends.

Capture alone exceeded the age limit in REQUIREMENTS section 3. The problem persists without downstream processing. The first Full HD outlier did not recur consistently. The measurements cannot separate sensor exposure, system processing and timestamp offset. Repeat with controlled light and an optical reference before choosing the capture mode. Do not subtract an estimated offset.

**Stage 0B, built-in camera delivery, 16 December 2026.** Two processes read the same 720p camera at the same time. One used AVFoundation and published in bypass. The other read the Core Media IO input queue. Each sampled one timestamp per second. In a stable interval of 31 samples per reader, median capture age was 76.94 and 74.99 ms respectively. Across 14 samples per reader after the jump, the medians were 144.82 and 70.31 ms. The samples cover the same time intervals. They are not matched frame pairs. This isolates an extra delay in the AVFoundation delivery path. It does not identify the internal macOS operation. The delay also occurred without the Metal compatibility request.

The host now [reads the native input queue](specs/virtual-camera.md#scenario-read-the-built-in-stream-without-a-conversion) for eligible built-in streams. It retains the capture timestamp and checks it against the host time. The format survey still measures AVFoundation. The following Release runs used the built-in FaceTime HD camera, extension 15 and a local client. Each run started with 10 s of warm-up. The measurement window was 60 s except for the 120 s run with `cpuAndGPU`. No frame or video was saved.

| Input and path | Capture p50, ms | Capture p95, ms | Publication age p95, ms | Matched frames |
|---|---:|---:|---:|---:|
| 720p AVFoundation, bypass, before | 150.41 | 167.00 | 170.27 | 1796 / 1796 |
| 720p Core Media IO, bypass | 70.97 | 75.45 | 78.71 | 1799 / 1799 |
| 720p Core Media IO, untrained proxies with `cpuOnly` | 71.37 | 75.19 | 95.75 | 1799 / 1799 |
| Full HD Core Media IO, identity composite | 71.42 | 75.26 | 82.62 | 1799 / 1799 |
| 720p Core Media IO, untrained proxies with `cpuAndGPU` | 71.37 | 75.26 | 94.77 | 3599 / 3599 |

The four initial direct runs had zero missing input sequence numbers, scheduler replacements and unknown client timestamps. The largest capture delay was 79.20 ms in the three 60 s windows and 91.64 ms in the 120 s window. A separate 6 s Full HD bypass check reached 187.09 ms and had two scheduler replacements in the complete run. The direct path removed the sustained extra delay in these tests. It does not prevent every stall.

**Direct queue timing, 16 December 2026.** The Release host ran four fresh processes in the order below with the built-in camera, direct input, extension 15, untrained proxies and `cpuAndGPU`. Each process had a 10 s warm-up and a 30 s window. Queue times cover the complete process, including startup and drain. The first column of times uses the first published input. The last two columns use the window. No image was saved.

| Input | First callback age, ms | PTS to CMIO notification p95, ms | Notification to dequeue p95 / max, ms | Publication age p95, ms | Matched / published |
|---|---:|---:|---:|---:|---:|
| 720p index 1 | 65.18 | 75.19 | 0.04 / 0.096 | 94.81 | 900 / 900 |
| 1080p index 0 | 39.73 | 75.36 | 0.04 / 0.130 | 96.62 | 900 / 900 |
| 720p index 1 | 45.05 | 75.30 | 0.04 / 0.072 | 94.58 | 900 / 900 |
| 1080p index 0 | 45.55 | 75.29 | 0.04 / 0.075 | 96.17 | 899 / 899 |

All 4,869 sample tokens matched notifications. Each original timestamp agreed with the host time attachment. The queue had capacity 10 and peak depth 1. There were no input sequence gaps. The reader already got the newest available buffer. Discarding queued frames could not reduce the measured delay in these runs. Most of the age was present when the system called the host. Neither clock agreement nor queue depth measures sensor exposure or buffering inside the device. The runs compare a new host process with its warm window. They do not establish a cold hardware start.

The built-in device reported no support for exposure lock or continuous auto exposure through AVFoundation. The macOS SDK does not expose the exposure duration on this path. The survey found no adjustable CMIO control. No video effect was active at the end of any window. System settings and lighting did not change by request of the host. The effect of a change in light or effects is unmeasured.

**Stage 0B stays open.** Capture alone still exceeds the publication age limit in [REQUIREMENTS](REQUIREMENTS.md) section 3. The one-hour direct run below confirmed stable median publication age but had occasional stalls. Check system effects and suspend and resume on the machine. Use controlled light and an optical reference to separate exposure, device processing and timestamp offset. No physical lower bound or capture mode decision follows from these tests.

**Stage 0D, same setup with the untrained proxies and `all`.** The host published 854 frames with 854 generator calls. A second local client read 87 frames. With a slow reader, the slow and normal clients read 49 and 86 frames. All three checks passed. The measuring client matched all 538 frames in its 18 s window. After a stop and restart at Full HD the measuring client matched all 150 frames in 5 s. A second client read 89 live frames. Three checks with the producer off each received 90 neutral frames. No call client ran.

A separate [stress run](specs/virtual-camera.md#scenario-recover-from-delayed-inference-and-a-sink-refusal) delayed one prediction and refused one sink submission by design. The scheduler replaced two pending frames. The host published 583 normal frames and 30 bypass frames. It resumed inference. The measuring client matched 296 of 296 publications in its 10 s window. The longest gap was 144.9 ms. This run simulates a refusal. The local pool test exhausts the buffer pool. Neither proves saturation of the physical CMIO queue.

**Direct restart and fan-out, 16 December 2026.** With `cpuAndGPU` at 720p, two short readers got 88 live frames each. The slow reader got 49 in 10 s. The measuring client matched all 570 publications in 19 s. Its longest gap was 48.8 ms. The complete run had 888 publications, 888 estimator calls and 888 generator calls. One reader stayed connected for 40 s. It saw live video, neutral output and live video again after a restart at 1080p. It got 1,192 frames including 141 neutral frames with no format errors. A separate check between producers got 89 neutral frames. The new producer had 558 publications and 558 generator calls. All 240 publications in its window reached the measuring client.

The first direct stress run with `cpuAndGPU` delayed one inference, rejected one sink submission and switched to bypass three times. The host counted 644 normal frames, 90 bypass frames, two replacements and one refusal. The measuring client matched 417 of 417 publications. The longest gap was 148.7 ms. The tests for an old epoch used generated buffers and the real Metal completion path. The next stress test held the reader for 450 ms during warm-up. Before and after the fix, the queue reached 10 of 10 buffers. Three input sequence numbers were missing. The old reader started work on the oldest buffer. The maximum capture age of a published frame in warm-up was 492.47 ms. The new reader counts all inputs and replaces the nine with a newer buffer already in the queue. The maximum fell to 192.54 ms in the repeat. The full queue still blocked new input during the pause. Each 15 s window after warm-up matched 447 of 447 publications. The repeat counted 11 replacements including two during the separate inference delay. This is a fault test. It does not change the normal latency limit.

**Stage 0F startup failure, build 14.** The sixth minute test at 720p with `all` failed. At sink startup the extension logged zero streaming clients immediately after authorization. It did not start the read loop. The host submitted six frames, then reported 2109 pool refusals. The client received only neutral frames in the window. This was a sink startup failure. The generator ran only six times. Exclude this run from backend comparisons.

**Stage 0F, build 15, 16 December 2026.** The extension now observes the [streaming client list](specs/virtual-camera.md#scenario-the-sink-starts-before-the-client-list-changes). It keeps the authorized producer while the first list is empty. The pool limit is unchanged. Eight separate pattern producers and clients passed. The 720p run with `all` then matched all 1800 frames in its window. The failure did not recur in the matrix.

The signed Release build used the same machine, camera, power and display as stage 0A. Each row is one 60 s window after 10 s of warm-up. Times are measured p95 in ms. Capture ends at the host callback. Preparation ends when the output buffer is ready. Age ends at the extension send. Client age ends at first receipt. Deliveries count new frames by client time. Gap is the maximum in ms. Peak is the sampled footprint of the host and measuring client together in MiB. The generator column uses untrained proxies.

| Input | Mode | Capture | Preparation | Generator | Age | Client age | Deliveries | Gap | Peak |
|---|---|---:|---:|---:|---:|---:|---:|---:|---:|
| 1280x720 | bypass | 160.75 | 0.03 | — | 163.93 | 164.87 | 1796 | 46.9 | 310 |
| 1280x720 | identity | 155.25 | 2.86 | — | 159.12 | 161.73 | 1798 | 116.4 | 303 |
| 1280x720 | cpuOnly | 75.76 | 16.36 | 10.38 | 91.54 | 92.41 | 1800 | 55.2 | 313 |
| 1280x720 | cpuAndGPU | 139.39 | 16.92 | 9.02 | 154.58 | 156.24 | 1799 | 133.8 | 335 |
| 1280x720 | cpuAndNeuralEngine | 78.30 | 29.84 | 2.88 | 103.09 | 105.36 | 1800 | 67.7 | 319 |
| 1280x720 | all | 69.26 | 28.88 | 14.29 | 97.33 | 98.77 | 1800 | 69.7 | 337 |
| 1920x1080 | bypass | 80.98 | 2.36 | — | 85.82 | 87.84 | 1799 | 47.6 | 309 |
| 1920x1080 | identity | 80.50 | 6.20 | — | 87.68 | 89.66 | 1800 | 53.4 | 318 |
| 1920x1080 | cpuOnly | 71.27 | 20.05 | 8.29 | 91.55 | 92.58 | 1799 | 65.2 | 322 |
| 1920x1080 | cpuAndGPU | 72.57 | 33.71 | 19.28 | 106.00 | 107.36 | 1799 | 69.6 | 343 |
| 1920x1080 | cpuAndNeuralEngine | 75.23 | 37.76 | 2.26 | 110.49 | 112.47 | 1799 | 72.7 | 345 |
| 1920x1080 | all | 77.07 | 31.66 | 2.89 | 105.55 | 107.60 | 1799 | 68.9 | 333 |

The measuring client matched all 21,584 publications selected by host arrival. Window edges explain the difference from the delivery counts. No capture delegate reported a drop. The extension reported a maximum footprint of 6,603,232 bytes across 24 samples. With `cpuAndGPU`, startup prediction took 61.024 and 79.700 ms. The first frame took 4.742 and 4.635 ms in the generator at HD and Full HD respectively.

All rows missed the publication age limit. The input delay varied even in bypass. Other builds ran on this machine. System swap increased by 2,808,676,352 bytes in the Full HD `cpuAndGPU` run. The Full HD `cpuAndNeuralEngine` run ended in the fair thermal state. Do not use these single runs to select the production backend. For the stability test use 720p with `cpuOnly`. It had the lowest preparation p95 among the 720p proxy runs and met the generator time limit.

**One-hour local run with AVFoundation, build 15, 16 December 2026.** The built-in camera supplied 720p to the untrained proxies with `cpuOnly`. The clock ran for 3600 s after a 10 s warm-up. The measuring client matched 107,654 of 107,654 publications in the window. There were no repeated or unknown timestamps, capture delegate drops or scheduler replacements. The mean was 29.90 FPS. All 60 complete minute windows met the throughput minimum with 1765 to 1801 new deliveries. The longest gap was 137.3 ms.

| Stage | p50, ms | p95, ms | p99, ms | Maximum, ms |
|---|---:|---:|---:|---:|
| Capture timestamp to callback | 57.06 | 155.22 | 164.42 | 204.87 |
| Proxy estimator | 2.59 | 3.37 | 3.89 | 16.18 |
| Proxy generator | 6.62 | 12.45 | 15.07 | 19.90 |
| Preparation | 11.37 | 18.35 | 21.52 | 40.66 |
| Prepared buffer to extension send | 2.13 | 3.65 | 4.07 | 27.22 |
| Capture timestamp to extension send | 72.83 | 170.43 | 181.09 | 215.39 |
| Capture timestamp to client | 73.66 | 171.27 | 181.91 | 216.64 |

All 61 thermal readings were nominal. The host and client process used 294 MiB at the window start and 327 MiB at the end. Its sampled peak was 350.3 MiB. The sampler saw zero pressure events and at most five consecutive increases. The extension reported 6,455,776 to 6,701,536 bytes in 119 complete blocks of 900 publications. The process includes timing records for the full run. These figures do not isolate the host or the ML working set.

**Result.** Preparation, throughput and gap met their limits. Generator p95 and publication age p95 exceeded the limits in [REQUIREMENTS](REQUIREMENTS.md) section 3. In the same session, the median publication age in a block changed from about 159 ms to about 67 ms without a process restart. There was no light measurement or optical reference. The timestamp check validates agreement between the host, extension and client only. Keep the budget decision open. Repeat with controlled light and reduced competing load before any change to the model or frame rate. The local run does not cover a video call, screen sharing, battery power or the other cameras.

**One-hour direct capture, 16 December 2026.** Release host `f67f085` and extension 15 ran on Mac14,10 with macOS 27.3 and mains power. The built-in FaceTime HD camera supplied 1280 × 720 at index 1 through Core Media IO. The host used untrained proxies with `cpuAndGPU` and no bypass. The local client read the virtual camera. The window lasted 3600 s after 10 s of warm-up. No frame or video was saved.

| Stage | p50, ms | p95, ms | p99, ms | Maximum, ms |
|---|---:|---:|---:|---:|
| Capture timestamp to callback for published frames | 71.92 | 75.25 | 76.09 | 139.81 |
| Proxy estimator | 3.86 | 4.71 | 5.06 | 14.96 |
| Proxy generator | 7.15 | 8.58 | 9.00 | 15.92 |
| Preparation | 14.99 | 16.80 | 17.41 | 32.34 |
| Prepared buffer to extension send | 2.84 | 4.39 | 4.73 | 11.60 |
| Capture timestamp to extension send | 90.04 | 94.51 | 95.76 | 155.53 |
| Capture timestamp to client | 91.78 | 96.10 | 97.72 | 204.36 |

The client matched 107,940 of 107,943 host publications selected by capture time. Three had no receipt. There were no unknown or repeated client timestamps. By first delivery time, the client received 107,941 new frames in the window (29.98 FPS). The [window rules](specs/virtual-camera.md#scenario-a-frame-crosses-a-measurement-boundary) explain the different counts. All 60 minutes met the throughput limit with 1797 to 1800 new frames each. The longest delivery gap was 120.6 ms. Across the complete run the input sequence had no gaps and the scheduler replaced three pending frames. These replacements precede publication and are separate from the three missing receipts.

All 61 thermal readings were nominal. The process that ran the host and client used 253 MiB at the start and 239 MiB at the end. Its sampled peak was 258.5 MiB with no pressure events. The extension reported 6,586,848 to 6,717,920 bytes across 120 blocks of 900 publications. Median publication age per block stayed between 88.98 and 90.71 ms. The earlier sustained jump did not recur. Both the capture path and compute units changed since the earlier hour.

**Result.** The generator, preparation, throughput and delivery gap met their steady-state limits. The first generator call during startup took 36.89 ms. Publication age still exceeded the limit. The run did not measure a real call, screen sharing, battery power or the separate ML working set. Keep the budget decision open.

**Measurement changes after the hour.** A synthetic test inserted 108,300 pairs of timing records. At index 98,304, table growth took 8.60 ms on publication and 8.82 ms on receipt under the shared lock. With storage reserved before capture, the largest insertion times in the repeat were 0.03 and 0.04 ms. The earlier report cannot link these pauses to specific losses. The [updated measurement](specs/virtual-camera.md#scenario-distinguish-input-delays-from-client-losses) also includes inputs without publications and matches client drop notifications to missing receipts.

**Direct capture after the measurement changes.** A 420 s repeat with the same camera, format, proxies and compute units counted 12,594 input callbacks. The client matched all 12,594 publications. The input sequence had no gaps. There were no replacements or client drop notifications. Capture age p95 before scheduling was 75.28 ms. Publication age p95 was 94.61 ms. The longest input and client gaps were 46.35 and 47.7 ms respectively. This shorter window does not prove that rare losses are gone. The next run used the new counters.

**Direct compute comparison, 16 December 2026.** Each row uses 720p at 30 FPS, mains power and a 60 s window after warm-up. All four runs matched 1,799 of 1,799 publications. The last time column subtracts both calls on each matched frame before the percentile calculation. The host peak includes the local client. The isolated increase is the peak sampled after each of 300 pairs in a new [proxy process](specs/proxy-graphs.md#scenario-measure-one-compute-setting-without-capture) less its baseline. It includes runtime and texture memory. It does not measure temporary allocations inside a prediction.

| Compute units | Estimator p95, ms | Generator p95, ms | Preparation p95, ms | Publication p95, ms | Age less calls p95, ms | Host peak, MiB | Isolated increase, MiB |
|---|---:|---:|---:|---:|---:|---:|---:|
| `cpuOnly` | 4.03 | 11.77 | 18.69 | 95.62 | 81.72 | 239.3 | 3.31 |
| `cpuAndGPU` | 4.60 | 8.65 | 16.81 | 94.54 | 83.13 | 261.0 | 28.84 |
| `cpuAndNeuralEngine` | 23.32 | 19.69 | 29.30 | 101.19 | 77.38 | 246.1 | 6.36 |
| `all` | 22.58 | 19.11 | 28.68 | 100.51 | 77.23 | 247.5 | 6.39 |

Without proxies the identity composite matched 899 of 899 publications in 30 s. Publication age p95 was 80.79 ms. This leaves no positive model budget for the current publication limit. Keep the limit and the compute decision open. In a separate 60 s run with `cpuAndGPU`, two additional synthetic pipelines ran at 30 FPS with 720p `cpuOnly` and 1080p `cpuAndGPU`. Each delivered 2,310 of 2,310 frames in 77 s. The camera client matched 1,799 of 1,799 publications. Its longest gap was 47.3 ms. Generator, preparation and publication p95 were 9.37, 16.57 and 91.88 ms. Capture p95 also changed. Do not infer that load improved latency.

In the four compute runs the extension reported 6,668,768 to 6,750,688 bytes in eight blocks. Each run made 2,117 pool requests. Across the four final 900-frame samples, request p95 was at most 0.076 ms and scheduler p95 at most 0.023 ms. A request can reuse a buffer. These counts do not cover all heap allocations.

**One-hour repeat after queue recovery changes, 16 December 2026.** The signed Release host and extension 15 used the same direct 720p setup with `cpuAndGPU`, mains power, no bypass and one local client. No frame or video was saved. Over the complete run, 108,264 tokens matched notifications. The input sequence had no gaps. Queue depth reached two once. The host counted four replacements including that queued input. It made 108,260 calls to each proxy and accepted 108,260 publications at the sink. Capture to notification p95 / maximum was 75.30 / 151.754 ms. Notification to dequeue was 0.04 / 0.351 ms.

In 3,600 s after warm-up, 107,947 inputs gave 107,943 sink submissions. The client matched 107,941 of them with no duplicate or unknown timestamp. Neither missing receipt had a drop notification. The extension log covers blocks and cannot identify the two frames. The report now lists individual missing receipt times for future runs. By delivery time the client received 107,940 new frames (29.98 FPS), with 1,794 to 1,800 per minute. The longest input and client gaps were 114.37 and 128.2 ms. Capture, estimator, generator, preparation, callback to publication, publication age and client age p95 were 75.37, 4.65, 8.57, 16.74, 20.31, 94.63 and 96.63 ms. Publication age less both calls was 83.19 ms at p95. The host and client process went from 266 to 259 MiB with a sampled peak of 266.9 MiB and zero pressure events. All 61 thermal readings were nominal. Across 120 blocks, extension footprint ranged from 6,603,232 to 6,750,688 bytes and median age from 82.60 to 91.17 ms. Throughput and gap passed. Publication age failed. A real call and an optical reference remain open.

**Local synthetic input, 15 December 2026.** Release host built without signing. The local sink received all frames in 12 short runs of 3 s each. Each capture size ran with the identity composite, bypass and the four compute settings of the untrained proxies. A first validation check rejected the aligned stride of a singleton axis on the Neural Engine path. The repeated runs used the corrected check. No camera, extension or call client ran. No capture or backend decision follows from these results.

A second matrix overlapped a separate local test. The 720p `cpuAndGPU` run delivered 69 of 90 frames. The first generator call took 736.710 ms. Its p95 was 7.502 ms. The scheduler replaced 21 frames. In a third matrix without a concurrent Eyelevel run, all 12 cases delivered all 90 frames each. The first 720p generator call with `cpuAndGPU` took 53.239 ms. The tests below isolate the cost of the first prediction. They do not explain the full duration of the 736.710 ms outlier.

A 65 s local Release run with synthetic Full HD input and `all` delivered 1950 of 1950 frames, including 1800 in the complete minute. The last 900 samples gave p95 of 8.507 ms for preparation and 3.406 ms for the generator call. The sampled peak process footprint was 33,342,112 bytes. This run has no real capture, CMIO or call load. The subsequent gap calculation also includes the first and last intervals.

**Generator startup, 16 December 2026.** On Mac14,10 with macOS 27.3, three separate processes ran the compiled `cpuAndGPU` generator alone on fixed tensors. Model loading took 53–106 ms. Input provider construction took less than 0.08 ms. The first Core ML prediction after loading took 41.8–61.3 ms. The next three predictions per process took 2.9–8.4 ms. The delay occurs inside the first prediction even without a crop, estimator or scheduler. These timings do not identify a specific Core ML operation.

The [generator warm-up](specs/proxy-graphs.md#scenario-the-first-frame-uses-a-ready-generator) moves this cost to startup. The unsigned Release host ran three separate 3 s synthetic streams at each input size before and after the change. Before the change, the first generator call in the stream took 39.462–74.361 ms. The local sink received 539 of 540 frames. After the change, startup prediction took 41.484–46.017 ms. The first frame took 3.813–11.799 ms in the generator. The sink received all 540 frames.

All 12 cases of `Scripts/check-local-video.sh` delivered all 90 frames each. During a separate synthetic Full HD stream with `all`, two successive 720p runs with `cpuAndGPU` each delivered 120 of 120 frames. The first frame took 40.949 ms in the generator before the change and 5.717 ms after it. The concurrent run did not reproduce the earlier outlier.

The 65 s synthetic 720p run with `cpuAndGPU` delivered 1950 of 1950 frames and 1800 in the complete minute. Startup prediction took 42.317 ms. The generator took 5.304 ms for the first frame. For the last 900 frames, p95 was 10.039 ms for the generator and 16.551 ms for preparation. The local checks passed. No camera, recording, extension or call client was in use.

**Initial experiments, 14–15 December 2026.**
- Work 0.9 is started: the recorder stores the frames of one camera without loss and has the bit-exact test. It shows fixation targets on the screen and stores their events. At that time, no camera recording had run.
- Work 0.8 is started: the host registers a global shortcut with the Carbon hot key API and publishes the source frame in bypass. The registration succeeds on the reference machine. The host received three key presses of the user, who was to have a different application in front; the log does not record the application in front. The user closed the decision about the mechanism: [ARCHITECTURE.md](ARCHITECTURE.md) section 2.
- Work 0.7 is started: the host reads the state of the video effects with the properties of `AVCaptureDevice` and their key-value observation, and it publishes the source frame while Center Stage is active. A measurement on the built-in camera reported no active effect. No run had an active effect, so a change of the state and the Center Stage block are not tested on the machine. The formats of the built-in camera do not support Center Stage; one connected external camera has formats that support it.
- Work 0.4 is started. With the built-in camera, runs of 10 to 20 s, and clients that are processes of this project: a second client and a slow consumer did not change the result of a measurement, in which each published frame reached its client and each host outcome was `published`; a second producer was rejected with no effect on the first; after a `kill -9` of the producer, clients got the neutral frame and a new producer started. In runs with a sleep of the system during a measurement, the host published camera frames again after the wake; between the sleep request and the wake the host published no frames, and the clients got other frames, which the extension sends as the neutral frame. The host increases the epoch at a sleep and at a wake; no run had a frame in work at the sleep. Not run: a call client and a count of allocations. The preview and the generator state at an epoch change have no code.
- Work 0.6 is started: the host can publish a test pattern, and a client of this project received it with no changed value in each candidate format: `420v`, `420f`, and BGRA. Thus the path through the extension does not select between the candidates. The target clients are not run.
- Work 0.12 is started: the host reports the camera functions that it can read, and three cameras are reported: section 2.2. No camera gave a zoom, a pan, or a tilt control. The Insta360 camera was not connected, and no set of a function is tested.

**Work 0.1, system path without ML, 14 December 2026.** Conditions: Mac14,10, macOS 27.2.1, application build 8, FaceTime HD Camera, 1280 × 720, mains power, Low Power Mode off, one display, no call client. The client is the measurement process itself. Window: 300 s after 10 s of warm-up. Thermal state: nominal at the start and at the end. Other work ran on the machine and was not controlled: the load average of 1 minute was 6.9 at the start and 4.8 at the end. The host published 8997 frames in the window, and each of them reached the client one time.

| Stage | p50, ms | p95, ms | Maximum, ms |
|---|---|---|---|
| Capture timestamp to capture callback | 42.87 | 50.88 | 82.91 |
| Frame preparation: capture callback to finished output buffer | 1.38 | 2.25 | 5.59 |
| Of the frame preparation, GPU time of the crop and the composite | 0.15 | 0.39 | 2.58 |
| Finished output buffer to accepted by the sink | 0.06 | 0.12 | 0.48 |
| Capture timestamp to accepted by the sink | 44.40 | 52.58 | 84.60 |
| Transport: accepted by the sink to client callback | 3.67 | 6.40 | 29.73 |
| Complete: capture callback to client callback | 5.20 | 8.33 | 31.18 |
| Frame age at the client: capture timestamp to client callback | 48.36 | 57.76 | 90.62 |

- New client frames in each window of 60 s: 1800, 1799, 1799, 1799, 1800. The longest gap between new frames was 68.9 ms.
- The footprint of the measurement process, which is the host and the client together, was 293 MiB at the start of the window and 255 MiB at the end. The memory of the host alone and of the extension is not measured.
- The published frame age of [REQUIREMENTS.md](REQUIREMENTS.md) section 3 ends at the publication in the extension. That time is not measured. It is between the sink time and the client time, so the published frame age was between 52.58 ms and 57.76 ms at p95. The criterion was not met in this run, with no ML in the path. The capture path of the built-in camera used 42.87 ms at p50 before the host received the frame.
- The capture time is not stable between runs. A run of the same length 8 minutes before, with thermal state fair at its start, had 120.21 ms at p50 for the capture timestamp to the capture callback, 1.44 ms at p50 for the frame preparation, and 6 of 8921 published frames that did not reach the client. The cause is not known. Work 0.11 measures the capture path of each camera and its capture modes.
- Not measured: a machine with no other work, battery power, a call client, screen sharing, the other two cameras, a window of the test duration, and the added video delay.

**Work 0.2, proxy graphs, 14 December 2026.** The method is in [specs/proxy-graphs.md](specs/proxy-graphs.md). Export with PyTorch 2.7.0 and coremltools 9.0, FP16, deployment target macOS 15. The size of each proxy is a selection for this measurement and not a contract.

| Proxy | Parameters | Multiply-accumulate operations of the weight layers for one call |
|---|---|---|
| Generator, candidate A, contract v0.2 | 836 879 | 2.13 × 10⁹ |
| Estimator, placeholder outputs | 300 865 | 0.43 × 10⁹ |

- Operator coverage: Core ML prefers the Neural Engine for each of the 78 operations of the proxy generator and each of the 24 operations of the proxy estimator, with `cpuAndNeuralEngine` and with `all`. With `cpuAndGPU` it prefers the GPU for each operation of the generator and the CPU for each operation of the estimator. The operators are convolution, ReLU, max pool, nearest resize, concatenation, split, add, multiply, tanh, sigmoid, mean, and linear.
- The state branch stays in the compiled graph: `generated_rgb` and `state_out` change when `state_in` changes, with each compute unit.
- The largest difference from PyTorch FP32 on one fixed input. Generator, outputs in `[-1,1]`: 0.0052 with `cpuOnly`, 0.0003 with `cpuAndGPU`, and 0.0021 with `cpuAndNeuralEngine` and `all`. Estimator: 0.0004 or less with each compute unit. This is not the parity test of [ARCHITECTURE.md](ARCHITECTURE.md) section 9.

Call times, measured in the host process with no camera and no render. Conditions: Mac14,10, macOS 27.2.1, application build 8, mains power, Low Power Mode off, thermal state nominal at the start and at the end of each compute unit, other work on the machine not controlled (load average of 1 minute 4.5 to 6.2). Each compute unit: 1800 frames at 30 frames per second after 5 s of warm-up. A frame is one estimator call, then one generator call, then one call of the dispatch proxy. A frame is late when its three calls are not complete at the start of the next frame. Each cell is p50 / p95 / maximum in ms.

| Compute units | Estimator | Generator | The two calls | Late frames |
|---|---|---|---|---|
| `cpuOnly` | 3.06 / 4.18 / 18.32 | 9.72 / 14.14 / 27.43 | 13.13 / 17.18 / 43.64 | 2 |
| `cpuAndGPU` | 3.76 / 6.64 / 9.39 | 6.19 / 8.61 / 26.79 | 10.48 / 14.66 / 35.43 | 2 |
| `cpuAndNeuralEngine` | 1.30 / 1.76 / 8.01 | 2.68 / 3.03 / 4.77 | 3.97 / 4.79 / 10.73 | 0 |
| `all` | 1.38 / 1.85 / 2.49 | 2.69 / 3.08 / 4.85 | 4.07 / 4.87 / 6.54 | 0 |

- The dispatch proxy has the tensors of the generator and almost no calculation. Its call, in each frame directly after the generator call: 0.23 / 0.41 / 1.74 ms with `cpuOnly`, 0.56 / 0.94 / 4.05 ms with `cpuAndGPU`, 0.67 / 0.89 / 5.18 ms with `cpuAndNeuralEngine`, and 0.61 / 0.93 / 4.61 ms with `all`. The compute plan gives the CPU as the preferred device of the dispatch proxy for each compute unit. Thus these values are the fixed cost of a call on the CPU, and the cause of the difference between the compute units is not known. The fixed cost of a call on the GPU and on the Neural Engine is not measured. On the Neural Engine it is not more than the complete estimator call.
- With `cpuAndNeuralEngine` and with `all`, the p95 of the two calls together is below the criterion that [REQUIREMENTS.md](REQUIREMENTS.md) section 3 gives for the generator alone, for proxies of this size. This is not a result for a trained network and not a result in the frame path.
- Not measured: the proxies in the frame path with the camera and the render, a call client, a long run, thermal steady state, battery power, memory of the models, candidates B and C, and an image input. They are work 0.3.

**Work 0.3, proxies in the frame path, first part, 14 December 2026.** The method is in [specs/proxy-graphs.md](specs/proxy-graphs.md), requirement "the proxies run in the frame path of a measurement". Conditions: Mac14,10, macOS 27.2.1, application build 8 in the Release configuration (the report does not record the configuration), FaceTime HD Camera, 1280 × 720, mains power, Low Power Mode off, one display, no call client, the client is the measurement process. Three runs, one after the other. Each run: 300 s after 10 s of warm-up, thermal state nominal at the start and after each minute. Other work on the machine was not controlled: the load average of 1 minute was between 2.8 and 10.5. Each cell is p50 / p95 / maximum in ms.

| Stage | No proxies | Proxies, `all` | Proxies, `cpuAndGPU` |
|---|---|---|---|
| Capture timestamp to capture callback | 135.38 / 165.40 / 186.91 | 72.77 / 81.74 / 194.66 | 73.49 / 80.74 / 90.03 |
| Frame preparation: capture callback to finished output buffer | 1.76 / 2.50 / 8.86 | 25.51 / 30.97 / 64.71 | 13.29 / 16.38 / 51.76 |
| Of that, proxy estimator call | none | 19.89 / 25.32 / 30.04 | 3.65 / 4.97 / 21.97 |
| Of that, proxy generator call | none | 1.85 / 13.05 / 34.67 | 6.31 / 8.20 / 24.63 |
| Of that, copies between textures and tensors | none | 0.65 / 1.16 / 9.01 | 0.60 / 0.87 / 3.31 |
| Of that, GPU time of the crop and the composite | 0.16 / 0.29 / 2.90 | 0.18 / 0.55 / 4.81 | 0.19 / 0.44 / 2.77 |
| Transport: accepted by the sink to client callback | 4.23 / 6.95 / 56.60 | 4.19 / 6.65 / 59.05 | 3.87 / 6.34 / 15.90 |
| Frame age at the client: capture timestamp to client callback | 141.82 / 172.06 / 219.99 | 102.65 / 112.86 / 230.05 | 90.10 / 100.01 / 133.68 |

| Result | No proxies | Proxies, `all` | Proxies, `cpuAndGPU` |
|---|---|---|---|
| Published frames in the window | 8476 | 8488 | 8623 |
| Published frames that did not reach the client | 3 | 0 | 1 |
| New client frames in each window of 60 s | 1692, 1691, 1695, 1698, 1697 | 1696, 1699, 1697, 1698, 1697 | 1697, 1698, 1697, 1731, 1799 |
| Longest gap between new client frames, ms | 118.8 | 104.4 | 71.6 |
| Frames that the scheduler replaced, complete run | 0 | 0 | 1 |
| Footprint of the measurement process at the start and at the end, MiB | 300, 253 | 308, 251 | 317, 277 |

- A second run with `all`, 13 minutes after the runs of the tables, with the same conditions and with a later build that adds a check of the output layout: capture timestamp to capture callback 126.90 / 145.08 / 176.93, frame preparation 8.22 / 17.67 / 42.98, proxy estimator call 1.46 / 6.55 / 33.46, proxy generator call 2.75 / 4.74 / 30.76, copies 0.79 / 1.20 / 4.75, frame age at the client 139.39 / 170.48 / 211.71. Published frames 8815, each received by the client. New client frames in each window of 60 s: 1797, 1800, 1720, 1759, 1738.
- The frame preparation criterion of [REQUIREMENTS.md](REQUIREMENTS.md) section 3 was met at p95 with `cpuAndGPU`. With `all` it was not met in the first run and was met in the second run.
- With `all` the time of the first call of a frame is not stable between runs. In the first run the estimator call, which is the first call, was 19.89 ms at p50. In the second run it was 1.46 ms, near the 1.38 ms of the same call outside the frame path. A test run of 15 s between them, with a second estimator call directly after the first one, gave 19.34 ms for the first call and 0.95 ms for the second one, at p50. In each run with the slow first call the capture time was near 73 ms at p50, and in each run with the fast first call it was near 127 ms. The compute plan of work 0.2 prefers the Neural Engine for these graphs with `all`, but the device of a call is not recorded. The cause is not known. The system setting for reaction effects was on when it was read after the first runs, and its effect is not tested.
- With `cpuAndGPU` the proxy calls in the frame path had the times of the calls outside the frame path.
- The scheduler replaced one frame in total in the three runs with proxies, so the proxies did not decrease the throughput. The camera supplied fewer than 29 frames for each second in most windows, also with no proxies, so the throughput criterion was not met for a cause in the capture path.
- The capture time is not stable between runs and is the largest part of the frame age: 135.38 ms at p50 in the run without proxies and near 73 ms in the two runs of the tables with proxies, with the same build. The slow run is the only run without proxies, and one run for each configuration cannot show if the frame path has an effect. The run of work 0.1 without proxies had 42.87 ms. The cause is not known. Work 0.11 measures the capture path.
- Not measured: a run of one hour, thermal steady state, a call client, battery power, screen sharing, the memory of the host alone, `cpuAndNeuralEngine` and `cpuOnly` in the frame path with a long window, and the rules for the temporal state.

**Capture frame rate in low light, 14 December 2026.** Conditions: Mac14,10, FaceTime HD Camera, 1280 × 720, application build 13, mains power, evening room light that was not measured, runs of `--measure 10`. In two runs the camera supplied 165 frames in the window of 10 s, and the host published each of them. With the minimum and the maximum frame duration of the camera set to the frame duration of the source profile, the next run had 299 frames in the window. The capture now sets the two durations. This explains a frame rate below the criterion in low light. It does not explain the capture time: capture timestamp to capture callback was 55.64 ms at p50 before the change and 58.70 ms after it. The light of the runs of work 0.1 and work 0.3 is not known, so the cause of their frame rate is not shown.

**Work 0.10, eye size at each capture format, 14 December 2026.** The method is in [specs/virtual-camera.md](specs/virtual-camera.md), requirement "the host measures the eye size at each capture format". Conditions: Mac14,10, FaceTime HD Camera, application build 12, Vision face landmarks revision 3, one run, a window of 3 s for each format, the user at the working position. The distance between the user and the camera was not measured. Each frame that was read had one face. The values are medians in pixels of the frame.

| Capture format | Frames | Eye width | Distance between the pupils | Box of the two eyes |
|---|---|---|---|---|
| 1920 × 1080 | 82 | 71.5 | 169.6 | 235.0 × 32.6 |
| 1280 × 720 | 88 | 47.5 | 112.5 | 155.8 × 22.8 |
| 640 × 480 | 80 | 25.8 | 61.2 | 84.9 × 12.9 |
| 1760 × 1328 | 79 | 71.3 | 168.6 | 233.7 × 35.0 |
| 1552 × 1552 | 79 | 70.0 | 166.0 | 230.9 × 35.9 |
| 1080 × 1920 | 82 | 71.1 | 168.6 | 233.7 × 34.2 |
| 1328 × 1760 | 76 | 70.3 | 167.3 | 231.7 × 37.1 |

- The format 1920 × 1080 gives 1.5 times the eye width of 1280 × 720, which is the ratio of the frame widths. Thus the two formats have the same field of view, and capture at 1920 × 1080 gives 2.25 times the eye pixels.
- The formats that are not 16:9 have the pixel scale of 1920 × 1080.
- The position of the user was not held between the formats, so a difference of 2 % between formats is not a result.
- Continuity Camera of an iPhone: the iPhone did not point at the user. In three runs, some formats supplied no frame in the window, and some supplied frames of a size that is not the size of the format. The cause is not known. Work 0.11 measures that capture path.
- The Insta360 camera was not connected. Its software camera was in the list of cameras and had no face in its frames.
- In a run with no user, Vision reported a face with an eye width of 4.6 pixels in 31 of 85 frames of one format. A report is valid only when the user is in front of the camera.
- Not measured: the Insta360 camera, the iPhone, a known distance, and the memory at each capture resolution. Open decisions 2, 22, and 24 stay open.

**Work 0.11, capture formats, 14 December 2026.** The method is in [specs/virtual-camera.md](specs/virtual-camera.md), requirement "the host measures each capture format". Conditions: Mac14,10, application build 13, mains power, thermal state nominal, evening room light that was not measured, two runs, a window of 5 s for each format, frames in `420v`, frame durations set to the frame duration of the source profile.

FaceTime HD Camera. Each camera format is `420v`. No frame was dropped by the session. Each frame had the Rec. 709 primaries and transfer function. The matrix was Rec. 709, except at 640 × 480, where it was Rec. 601.

| Capture format | Frames in 1 s, run 1, run 2 | Capture timestamp to callback, ms, p50 / p95, run 1 | Run 2 |
|---|---|---|---|
| 1920 × 1080 | 30.0, 30.0 | 106.6 / 112.1 | 53.5 / 63.6 |
| 1280 × 720 | 30.0, 29.8 | 55.3 / 65.6 | 59.9 / 67.8 |
| 1080 × 1920 | 29.8, 29.8 | 64.7 / 69.7 | 64.3 / 68.5 |
| 1760 × 1328 | 29.6, 29.4 | 64.2 / 74.8 | 66.7 / 91.7 |
| 640 × 480 | 29.6, 29.6 | 65.0 / 79.4 | 63.4 / 74.0 |
| 1328 × 1760 | 29.8, 29.8 | 65.1 / 79.0 | 59.3 / 71.4 |
| 1552 × 1552 | 29.8, 29.8 | 64.5 / 75.5 | 62.5 / 75.5 |

- With the frame durations set, each format gave 29.4 to 30.0 frames in one second in this light.
- The capture time of 1920 × 1080 was 106.6 ms at p50 in one run and 53.5 ms in the next run, 4 minutes later, with the same build except for a wait before each format. So a higher capture resolution does not show a higher capture time, and the capture time is not stable between sessions for a cause that is not known.
- iPhone with Continuity Camera, run 1: 640 × 480 gave 30.0 frames in one second, with 2.6 ms from the capture timestamp to the callback, the Rec. 709 matrix, and no attachment for the primaries and the transfer function. The renderer does not accept a frame without them. The next format gave no frame in 10 s, and the session could not use the camera for the two formats after it. The host now waits before each format until the camera is ready. The iPhone was not in the list of cameras in run 2. Run 3, 15 December 2026, with the wait: 640 × 480 gave 27.4 frames in one second and 1280 × 720 gave 19.0 frames in one second, with 35.9 ms and 35.1 ms from the capture timestamp to the callback at p50, and the session could not use the camera for 1920 × 1080 and 1920 × 1440. So the wait is not sufficient, and the cause is not known: the state of the iPhone was not observed during the run.
- The Insta360 camera was not connected. Its software camera has BGRA formats and frames without the attachments for the primaries and the transfer function, and gave 18 to 20 frames in one second at its two largest formats.
- Not measured: the Insta360 camera and its raw UVC stream, each iPhone format, the delay of Continuity Camera against a reference, a long window, and light as a controlled condition. Open decision 22 stays open.

**Work 0.12, camera functions, 15 December 2026.** The method is in [specs/virtual-camera.md](specs/virtual-camera.md), requirement "the host reports the camera functions". Conditions: Mac14,10, application build 13, one run, read only. Each value is measured, except the statement about the SDK, which comes from the headers of the SDK.

| Camera | Transport | Formats that support Center Stage | CoreMediaIO control objects |
|---|---|---|---|
| FaceTime HD Camera | built in | 0 of 7 | none |
| Insta360 Virtual Camera, the software camera of the maker | virtual | 0 of 15 | none |
| iPhone with Continuity Camera | other | 8 of 8, zoom range for Center Stage 1.0 to 1.0 | none |

- The host can read the state of Center Stage and of the other video effects for each camera. No effect was active. The Center Stage control mode was the user mode, in which the user sets Center Stage in the system and the host only reads it. The host did not set a control mode.
- The macOS SDK marks the zoom factor properties of `AVCaptureDevice` as not available on macOS. Thus AVFoundation gives the host no zoom value to read or set.
- Each camera had one stream object in CoreMediaIO and no control object. Thus CoreMediaIO gave no zoom, pan, tilt, or automatic framing value for these cameras.
- Not done: the Insta360 camera on USB. Its zoom, its automatic framing, and the angles of its gimbal are not read. If CoreMediaIO gives no control object for it too, the next candidate is a UVC control request on USB, which has no code. Open decision 23 stays open.

**Work 0.14, avatar proxy, 15 December 2026.** The method is in [specs/avatar-proxy.md](specs/avatar-proxy.md). Conditions: Mac14,10, Release build of application build 13, mains power, thermal state nominal, load average of 1 minute 7.5 at the start, one run, a window of 5 s and 150 frames for each configuration, no late frame. The Gaussians have no meaning: only the times are results. The table has the image of 256 × 128 with spread 1.0. The times in milliseconds are p50 / p95.

| Gaussians | Quads on one pixel | Sort on the CPU | GPU | Total for a frame |
|---|---|---|---|---|
| 25 000 | 36.4 | 0.80 / 1.66 | 0.44 / 0.56 | 2.14 / 3.39 |
| 50 000 | 46.5 | 1.49 / 2.60 | 0.80 / 0.88 | 3.33 / 4.65 |
| 100 000 | 64.9 | 2.94 / 4.57 | 1.53 / 2.24 | 5.40 / 7.42 |
| 200 000 | 99.5 | 6.22 / 9.48 | 2.80 / 3.53 | 9.70 / 13.04 |
| 400 000 | 166.1 | 11.02 / 15.49 | 4.56 / 6.92 | 16.91 / 21.65 |

- The time increases with the number of Gaussians. The image of 512 × 256 and the spread of 0.5 changed the total time at p50 by less than 2 ms in each row: the other 15 configurations are in the log of the run, which is not in Git.
- A second run, with windows of 2 s, gave total times at p50 that were 0.2 to 2.2 ms lower in the rows of the table. So the times change between runs by this quantity.
- The sort on the CPU is the largest part: it is one thread and runs for each frame. A sort on the GPU, or a sort that does not run for each frame, is not measured.
- With the generator budget of [REQUIREMENTS.md](REQUIREMENTS.md) section 3: the render of 400 000 Gaussians is longer than the budget. The render of 200 000 Gaussians uses most of the budget at p50 and is longer than the budget at p95. The render of 100 000 Gaussians or less leaves a part of the budget for the refiner.
- Not measured: the refiner of candidate C, and the render together with the calls of the networks on the same GPU. The size of the personal 3D model is not known. So the result does not show that candidate C is inside the generator budget: it shows that the avatar must have approximately 100 000 Gaussians or less in the eye region with this render, or a faster sort.

### 2.3. Implementation order after stage 0

Use the exit conditions in section 2. Keep all streams of a session in one split. Use validation sessions for selection. Reserve the final test for the fixed candidate.

| Stage | Order of work |
|---|---|
| 1A. Training input | Resolve the training and export environments. Read and verify recorded streams in Python. Load sequences by session and day. Make transforms reproducible. Save and restore checkpoints. Measure a complete training step |
| 1B. Geometry | Calibrate intrinsics and distortion for each mode. Build device profiles, head pose, eye centers, target projection, the normalized crop and the edit mask. Check the same transforms in training and runtime |
| 1C. Data | Process a pilot session through the complete label path before bulk recording. Collect the head scan, calibration and coverage of DATA_AND_TRAINING section 3 across days. Keep evaluator data separate |
| 1D–1E. Controls and evaluation | Train the estimator for pose, eyes, gaze, closure and occlusions. Check downward gaze against blinks. Measure independent evaluator error and jitter. Identify thresholds the instrument cannot confirm |
| 1F. First correction | Use runtime controls for candidate A. Run the small overfit, mask, eyelid, export and training cost checks of DATA_AND_TRAINING section 10. Then train for the camera target and review unseen days |
| 2. Targets and behavior | Calibrate the arrangement. Project screen and saved targets for each eye. Test convergence and the target envelope. Replay fixations, saccades, aversions, changes of target and both handovers. Measure jumps and preserve natural blinks |
| 3. Personal model | Check the teacher terms. Combine calibrated views and depth. Check identity, eyelids, blinks, reflections and geometry of pairs. Follow DATA_AND_TRAINING section 6.5 if the model fails |
| 4. Selection | Compare eligible candidates on the same validation sessions. Test a held-out camera, large corrections, occlusion, brightness, noise, sharpness, memory and latency. Select one architecture |
| 5. Video | Train on sequences. Compare flicker, pupil jitter, fast motion and blinks. Test state reset after loss or a camera change and recovery after missed frames. Adjust width and distill only if measurements require it |
| 6. Deployment | Check parity against the training model for each precision and compute unit. Verify state and weight changes. Compare backends on the trained model, including copies and thermal steady state |
| 7. Application | Integrate the selected model. Verify the producer and the user. Add preview, profiles, arrangement confirmation, target and mode controls, and visible reasons for blocking correction. Test gimbal motion, overload and recovery |
| 8. Acceptance | Freeze one build and one checkpoint. Apply REQUIREMENTS sections 3–7 to each camera. Include blind comparisons, long clips and a real call. Identify any result the evaluator cannot confirm |

## 3. Open decisions

| No. | Decision | Information that closes it | Close before |
|---|---|---|---|
| 1 | The division of the frame budget between the system path, the estimator, and the generator | Stage 0 measurements | Stage 1 training |
| 2 | The capture resolution and the model input size. Capture above 720p gives more eye pixels and resamples the complete frame | Work 0.10 and the memory measurement | Stage 1 recordings |
| 3 | The output pixel format of the virtual camera | Work 0.6, before the one-hour test of work 0.3 | End of stage 0 |
| 5 | The storage format of the recorder | The bit-exact test and the disk space | Stage 1 recordings |
| 6 | The method for fixation compliance without an eye tracker | A trial session with the proposed method | Stage 1 recordings |
| 7 | The labels of the estimator heads | A trial of the proposed label sources on one session | Stage 1 training |
| 8 | The source of the personal head model, the set of stable landmarks, and the error budget of the geometry chain, with the depth error of the rigid fit | The error of screen targets with the TrueDepth scan and with a generic template | Stage 1 training |
| 9 | The source of camera intrinsics | A test of what the camera supplies on the reference machine | Stage 1 calibration |
| 10 | The geometry of the mask for candidate A | The check that all changed pixels are inside the edit region | Stage 1 training |
| 11 | Can training and the Core ML export use one PyTorch version? | The current converter documentation | Stage 1 |
| 12 | The limit of the target envelope | The fixation recordings and a visual check of large angles | Stage 2 |
| 13 | Is the 45–60° redirection group mandatory? At this angle with a free head, a person usually turns the head | The gaze distribution log of stage 1 | Stage 3 |
| 14 | The procedure for an arrangement calibration of each camera, and the method to measure targets off the screen. Candidates: a mirror, fixation points with the source gaze estimate, a LiDAR room scan with markers | A trial with the Insta360 camera on an external display | Stage 2 |
| 15 | The parameters of natural mode, the rule for gaze aversions, and the default target offset | Blind comparison on recorded clips | Stage 7 |
| 16 | The moment of a handover with open eyes: in a saccade of the user, or at the smallest difference between the source gaze and the target direction | The jump measured on replayed clips, then blind comparison | Stage 7 |
| 17 | Which teacher code is usable under its terms? Can the 3D model be built from separate camera sessions, the head scan and native depth? | A read of the code and terms before a GPU is rented. Then the checks of stage 3 | Stage 3 |
| 18 | The check that the tracked face is the user | The second person recordings | Stage 7 |
| 19 | The numbers of the blind comparison test and of the long clip test | A decision of the user | Stage 8 holdout test |
| 20 | The layout of the UI for target presets and modes | A design with the user | Stage 7 |
| 21 | The inference backend | The measurements of stage 6 | Stage 7 |
| 22 | The capture mode of each supported camera: format, zoom, and frame rate | Work 0.11 and 0.10 | Stage 1 recordings |
| 23 | Support for a moving Insta360 gimbal, or tracking always off | Work 0.12 | Stage 7 |
| 24 | The intrinsics and the distance of the virtual camera of the normalized crop | Eye region size of each camera, work 0.10 | Stage 1 training |
| 25 | The method of the noise match | Review of composites on the noisiest camera | Stage 4 |
| 26 | Complete image or residual as the output of candidates B and C | A comparison in stage 4 | Stage 4 |
| 27 | Can one generator meet REQ-19 on every camera? A separate checkpoint requires an agreed change to REQ-19 | The held-out camera test and the results for each camera | Stage 5 |
| 29 | The check that the sink producer is the host. [specs/virtual-camera.md](specs/virtual-camera.md) gives the two methods that do not work | A method that works in the sandbox of the extension on the test OS, tested with a Developer ID signature too | Stage 7 |

Record each closed decision in [ARCHITECTURE.md](ARCHITECTURE.md) section 2 and remove it from this table.

## 4. Risks

| Risk | Detection | Action |
|---|---|---|
| The system path uses most of the frame budget | Stage 0 | Divide the budget again before the generator is designed |
| The estimator network does not fit its budget | Work 0.2 and 0.3 with a proxy | One shared backbone, a smaller crop for the estimator, a new budget division |
| A late frame waits for the next client read, and the added delay is more than one frame period | Work 0.5 | Lower pipeline p50 |
| The generator copies a lowered eyelid from the source frame | The eyelid shortcut check | Blink closure control, more blinks at different vertical angles in the data |
| The blink closure is wrong because the source gaze estimate is wrong | Closure error against manual labels | Better eyelid calibration, a filter on the estimate |
| The lowered eyelid during downward gaze is read as a blink | Clips with targets below the camera | Eyelid calibration against the vertical gaze angle and the head pitch |
| Context gap: candidate A trains on real gaze frames and runs on frames with a different source gaze | Review on real averted gaze | Larger mask, pairs, candidate B |
| Candidate A renders averaged corneal highlights | Screen brightness recordings | Candidate B |
| The model renders only the camera target | Test on screen and saved targets | More fixation target sessions, pairs |
| Screen targets have a direction error from wrong geometry | Fine target recordings around a screen target | Personal head model, eye rotation centers, angle kappa |
| Labels on the optical axis are used as labels on the visual axis | A systematic offset of several degrees against real fixations | Record `gaze_axis_definition` and convert |
| The lid angle or the MacBook position changes and an arrangement is wrong | The user confirms the arrangement at the start of a session | Fast arrangement calibration |
| Center Stage or a different effect changes the input | Effect state in each session | Block for Center Stage, warning for the others |
| The eyes jump at a handover with open eyes | Count and size of open-eye handovers | Handover in a natural blink where one occurs |
| The user does not blink during the wait | Wait time log | Handover with open eyes and a trajectory, in a saccade |
| The crop is late when the head moves | Crop offset on clips with head motion | Pose prediction, crop offset augmentation |
| A late Vision result moves the pose back in time | Pose jumps at the arrival of Vision results | Drift correction through a filter |
| The blink closure is unstable during a blink or for a large downward gaze | Closure against manual labels on blink frames | Hold of the vertical gaze, clamp, floor |
| The rigid fit has a depth error because the stable landmarks are few | Distance against the TrueDepth scan and a measured distance | Time filter, error budget |
| The recordings do not fit on the disk, or the recorder drops frames | Dropped frame report, disk use of a trial session | Lossless compression, external disk |
| The occlusion head works only on sharp composited hands | Real occlusion recordings | Augmentations, more objects, real masks |
| The overloaded pipeline waits for a blink | Gap between new frames | Hard cut for repeated missed deadlines |
| The evaluator cannot confirm a threshold | Evaluator error on held-out fixations | Report as "not confirmable by instrument". Use the observer tests |
| The personal 3D model fails its checks | The checks of stage 3 | Fallback paths |
| Teacher frames look artificial | Blind comparison | Do not use teacher frames as the only source of a group |
| Natural mode looks artificial or periodic | Long clips and the blind comparison test | Tune residual motion and aversions on replayed clips |
| The source eye motion signal is noisy and adds jitter | Jitter in natural mode on fixation clips | Filter the signal, lower the residual motion gain |
| A correct gaze looks frozen | Clips of 60 seconds or more | Natural mode |
| The synthesized eyes go to a different person | Second person recordings | Track continuity rules, a check of the user |
| The global shortcut needs a permission that the project does not use | Work 0.8 | Menu bar item, a change of REQ-14 with the agreement of the user |
| The Camera Extension signature or activation fails | Work 0.1 | Correct the signing setup before other work |
| The Neural Engine returns a wrong result without an error | Parity for each compute unit | Change the decoder block or the compute unit |
| The compiler removes the state branch of an untrained graph | Compare the compiled graph with the source graph | Make the outputs depend on the state |
| The backend runs old weights from a cache | Control input after each installation | Rebuild the cache, verify again |
| The training model uses an operator that the export environment does not have | The load test in the export environment | Change the layer |
| Thermal throttling after 5–30 minutes | Thermal state in each measurement window | "Cold" margin, one-hour test |
| The personal model memorizes one light or one session | New sessions and days in the test | More sessions, the prior of the training document |
| Strong correction turns off silently | Metrics by redirection angle group, bypass counters | Count as a failure. Correct the data and the loss |
| Old eyes are composited into a new frame | Frame identity assertions and replay | Strict link of each result to its source buffer |
| The generator works on one camera and fails on a different camera | Results for each camera, held-out camera test | Normalized crop, image augmentations, more data of the weak camera |
| The eyes are cleaner or sharper than the frame around them | Review on the noisiest camera | Noise match, residual output |
| Wrong intrinsics or distortion of a camera mode | Reprojection residual of the pattern, error of screen targets | Calibrate each mode. Block modes that have no device profile |
| The gimbal moves and an arrangement is wrong | Gimbal state, background motion | Tracking off, block arrangement presets |
| A camera function changes the framing without a signal to the host | Work 0.12 | Confirmation by the user at the start of a session |
| The avatar of candidate C does not render inside the budget | Work 0.14 | Smaller model, or remove candidate C from the comparison |
| The refiner of candidate C ignores the render | Pairs, eyelid shortcut check | Loss on pairs, weaker live input |
| The 3D fit assumes identical poses in separate sessions | Check head pose and eye geometry on independent views | Use the fallback paths in DATA_AND_TRAINING section 6.5 |
| The three-camera data is larger than the storage | Disk use of a trial session | Lossless compression, external disk, hybrid format |
| Continuity Camera adds delay or drops frames | Work 0.11 | A wired connection, a separate performance result for that camera |
