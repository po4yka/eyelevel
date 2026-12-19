# Proxy graphs

This spec describes the current behavior of the proxy graphs: their Core ML export, and the host mode that measures their calls. The rules for an export are in [ARCHITECTURE.md](../ARCHITECTURE.md) section 9. This is work 0.2 of [ROADMAP.md](../ROADMAP.md).

## Intent

A proxy graph has the tensors and the operators of a planned network, and weights with no meaning. The proxies show which operators Core ML supports on each compute unit, and what an estimator call and a generator call cost on the machine, before a network is trained.

## Invariants

- The proxy generator has the tensor names and shapes of candidate A in contract v0.2 ([ARCHITECTURE.md](../ARCHITECTURE.md) section 8.2). All tensors are FP16 multiarrays. Thus `source_rgb` is not an image as in the contract.
- Each output of the proxy generator depends on `state_in`, and `state_out` depends on the other inputs. Thus a compiler cannot remove the state branch.
- The proxy graphs use these operators only: convolution, ReLU, max pool, a fixed nearest resize, concatenation, split, elementwise add and multiply for the modulation from the controls, tanh, sigmoid, mean, and linear. They have no attention and no dynamic shape ([ARCHITECTURE.md](../ARCHITECTURE.md) section 8.1).
- The size of a proxy is a selection for the measurement. It is not a contract and not a limit for a trained network. The export report states the size.
- The exported models go to `models/proxy/`, which Git ignores. Their outputs have no meaning.
- The export environment is the project `Export/`. It is separate from `Training/`. Its versions are in [DATA_AND_TRAINING.md](../DATA_AND_TRAINING.md) section 12.

## Not goals of this part

- A contract for the control estimator. The outputs of the proxy estimator are placeholders: one vector and one mask in the crop.
- Candidates B and C, an image input for `source_rgb`, and the residual output.
- The proxies in the frame path of the host application with its window. Only the measurement mode has them.
- The rules for the temporal state in [ARCHITECTURE.md](../ARCHITECTURE.md) section 8.5. The state of the proxy generator is not reset at an epoch change and has no revision.
- The normalization of the crop in the graph or in a shader. The host converts the values on the CPU.
- Parity on video sequences with resets and dropped frames. The export compares one fixed input.
- The fixed cost of a call on the GPU and on the Neural Engine. Core ML puts the dispatch proxy on the CPU for each compute unit.
- The Core AI and the Metal 4 ML backends.

## Requirements

### Requirement: the export gives the proxy models and a report

`uv run python export_proxies.py` in `Export/` writes a package and a compiled model for the proxy generator, the proxy estimator, and the dispatch proxy. The dispatch proxy has the tensors of the generator and almost no calculation. For each model the report gives the count of parameters and of multiply-accumulate operations. For each model and each compute unit the report gives the largest difference of each output from PyTorch FP32, the device that Core ML prefers for each operation, and, for a graph with a state, a check that each output changes when `state_in` changes. The change must be larger than two times the difference between two calls with the same inputs.

#### Scenario: the export rejects a failed check

- When a package does not declare the required FP16 outputs, a prediction has the wrong shape, a difference is not finite, or the change from the state is too small
- Then the export fails and keeps the previous set of models. The exporter first writes all packages and compiled models to a temporary directory. It replaces the complete set in one operation on macOS. It refuses to replace a directory with unrelated files
- Tests: `test_state_signal_above_noise`, `test_invalid_outputs`, and `test_publish_complete_set` in `Export/tests/test_export.py`

#### Scenario: a previous export contains other data

- Given an empty directory or no directory, the exporter can publish the first set. It writes the paths of all directories and files and a SHA-256 digest of each file to `.export.json`
- When a later export finds a file in place of a package, a symbolic link, a missing inventory, or a change to a file or directory at any depth
- Then it refuses to replace the set. Move an old set without an inventory to another location before the next export
- If the previous set changes between the check and the exchange, the exporter keeps that set in the temporary directory and prints its path
- Tests: `test_preserve_unrelated_content`, `test_dangling_target`, and `test_concurrent_edit` in `Export/tests/test_export.py`

#### Scenario: the contract and the state branch in PyTorch

- When the proxy generator or the dispatch proxy gets the fixed inputs
- Then the outputs have the shapes of the contract, `generated_rgb` changes when `state_in` changes, and `state_out` changes when `state_in`, `source_rgb`, `input_mask`, or `control` changes
- Test: `Export/tests/test_proxy_graphs.py`

#### Scenario: the state branch in the compiled graph

- When the export runs
- Then the report shows `depends on state_in: True` for `generated_rgb` and for `state_out`, for each compute unit
- Test: the run of the export on the machine. No unit test runs the converter

### Requirement: the host measures the calls of the proxies

The launch argument `--measure-inference <directory> <seconds>` starts the host without a window and without a camera. For each of the compute units `cpuOnly`, `cpuAndGPU`, `cpuAndNeuralEngine`, and `all`, the host loads the three compiled models and starts one frame each 1/30 s. A frame is one estimator call, then one generator call, then one call of the dispatch proxy. The `state_out` of a generator call is the `state_in` of the next one. The time of the estimator call and of the generator call includes the construction of its input provider. The dispatch proxy uses the provider of the generator. The report gives p50, p95, and the maximum of each call and of the first two calls together, the count of frames whose three calls are not complete at the next start, and the test conditions at the start and at the end of each compute unit. The measured values are in [ROADMAP.md](../ROADMAP.md) section 2.2. After a frame that ends after the start time of the next frame, the next start is the first start time that is not in the past, so the calls do not run as a series without a pause.

#### Scenario: the measurement has no valid window

- When the requested duration per compute unit is not finite, is zero or less, or exceeds one day, the host exits with status 2
- When no frame starts in the window after warm-up, the host reports a failure and exits with status 1
- Tests: `BenchmarkDurationTests.duration` and `BenchmarkDurationTests.emptyWindow`

#### Scenario: the host checks the outputs after the calls

- When the dispatch call finishes by the next start time but the output checks finish later
- Then the host counts the frame as on time. It reports the time of the checks separately. In the system path, the copy time includes only the input and output transfers and their format conversions
- Test: `BenchmarkDurationTests.proxyTiming`

#### Scenario: the generator has an invalid output

- When the generator or dispatch proxy omits an output or gives a wrong type, shape, element count, or stride for the image or state
- Then the inference measurement fails. In the frame path the host rejects that frame before it copies pixels or updates the state. Both outputs must be contiguous FP16 tensors in the order of the contract
- Test: `ProxyContractTests.tensors`

#### Scenario: a measurement of the four compute units

- When the measurement runs with the directory of the compiled proxy models
- Then the report has the times of each compute unit, and the process ends with status 0
- Test: the run on the machine

### Requirement: the proxies run in the frame path of a measurement

With the arguments `--measure <seconds> --proxies <directory> <compute units>` the host runs the proxies for each frame that the scheduler starts and that gets an output buffer and a crop. The renderer writes the crop of the source frame to a texture. The host copies the crop to the `source_rgb` tensor, calls the proxy estimator, calls the proxy generator, and copies `generated_rgb` to a texture. The renderer composites that texture into the same source frame. Thus the published frame has the output of the proxy generator in the box, and that output has no meaning. The proxy calls run on one serial queue with user-interactive priority, not on a Metal thread. The host fails the frame when `generated_rgb` is not FP16 planes without padding. The next frame starts only after the composite of this frame is complete. A failure of a proxy call fails the frame, and the frame is not published. The report of the measurement gives the time of each proxy call and of the copies ([virtual-camera.md](virtual-camera.md), requirement "the host measures the system path").

#### Scenario: the first frame uses a ready generator

- With `cpuAndGPU`, the host runs the loaded generator once on its initial tensors on the inference queue before the sink or source starts. It checks both outputs. A prediction or validation error stops startup
- The host discards the image and state. The first crop replaces the initial source tensor. The first frame uses the initial temporal state
- The report gives `startup generator` and `startup validation` separately. The first `generator` sample includes the call for the first frame. Other compute settings have no extra call
- Test: `Scripts/check-local-video.sh <host executable> 3 <proxy directory>` checks one warm-up and one generator call per submitted frame at both input sizes. The optional [delivery verification](virtual-camera.md#scenario-verify-every-delivery-on-a-slow-host) mode keeps these checks. Use the default mode for timing

#### Scenario: a crop for a generator outside the renderer

- When the renderer writes the crop to a texture of the caller, and then composites that texture
- Then the output is equal to the output of a render without a generated image
- Test: `cropForGenerator` in `Tests/RenderTests/FrameRendererTests.swift`

#### Scenario: a measurement with the proxies

- When the measurement runs with the proxies and the built-in camera
- Then the report has the lines of the proxy estimator call, the proxy generator call, the output checks, and the copies, and it shows `PASS`
- Test: the run on the machine. No unit test runs the proxy calls in the frame path

#### Scenario: check every output before use

- Reject nonfinite elements, incorrect shapes, incorrect types and non-contiguous active axes. A singleton axis can have an aligned stride because its only index is zero
- Tests: `ProxyContractTests.tensors` and `finiteValues`. Run `Scripts/check-local-video.sh <host executable> <seconds per case> <proxy directory>` to compare all compute settings with synthetic input. The calls use the actual compiled proxy graphs

### Requirement: isolate the proxy process footprint

#### Scenario: measure one compute setting without capture

- Start a fresh process with `--measure-proxy-memory <compiled directory> <compute units>`. Use only a zero crop. Load the two frame-path models and use the same generator warm-up as the frame path
- Measure the process footprint before loading the models and after each of 300 validated prediction pairs. Report the peak increase over the baseline. Include textures, runtime caches and intermediate data still resident at each sample. Do not interpret this difference as a peak inside a call or an exact allocation count for Core ML
- Test: the isolated runs for each compute setting in [ROADMAP.md](../ROADMAP.md)
