# Avatar proxy

This spec describes the current behavior of the avatar proxy: a Metal render of Gaussians with no meaning, and the host mode that measures it. The avatar and candidate C are in [ARCHITECTURE.md](../ARCHITECTURE.md) section 8.1 and in [DATA_AND_TRAINING.md](../DATA_AND_TRAINING.md) section 6.4. This is work 0.14 of [ROADMAP.md](../ROADMAP.md).

## Intent

Candidate C renders the avatar for each frame, inside the generator budget together with its refiner. The personal 3D model does not exist yet, and its size is not known. The proxy shows what a render of a model of this class costs on the machine for a set of model sizes, before the model is built.

## Invariants

- The proxy is a splat render: for each frame it sorts the Gaussians from far to near on the CPU and draws one quad for each Gaussian with an alpha blend. The vertex stage projects a 3D covariance to the image, as 3D Gaussian splatting does.
- The Gaussians come from a fixed pseudo-random sequence. Each run has the same model. The image has no meaning.
- The number of Gaussians, the image size, and the spread of a Gaussian are selections for the measurement. They are not a contract and not a limit for the avatar.
- The report gives the measured number of quads that cover one pixel, because the fill cost depends on it and the personal 3D model can have a different number.
- The proxy uses no camera and stores no frame.

## Not goals of this part

- The personal 3D model, its eye rotation, and its eyelids.
- A color that depends on the view direction.
- The refiner of candidate C. Its call time is not in the measurement.
- The render in the frame path, together with the calls of the networks on the same GPU.
- A sort on the GPU, and a sort that is not done for each frame.

## Requirements

### Requirement: the draw order is from far to near

`SplatOrder.farToNear` gives the indices of the depths from the largest depth to the smallest. It is a counting sort with the depths in 65536 steps. Two depths in one step keep their source order.

#### Scenario: depths with equal values

- When the depths have equal values and values in no order
- Then the indices are from far to near, and equal depths keep their source order
- Test: `SplatOrderTests.order`

### Requirement: the quad follows the projected covariance

#### Scenario: the projected covariance is diagonal

- When a Gaussian has a larger variance on the horizontal or vertical axis
- Then the longer side of its quad follows that axis
- Test: `SplatAxisTests.diagonal` draws both cases with the Metal vertex shader and checks the pixels

### Requirement: the host measures the avatar proxy

The launch argument `--measure-avatar <seconds for each configuration>` starts the host without a window. A configuration is a number of Gaussians, an image size, and a spread. The image sizes are the crop size of the model contract draft and two times that size. For each configuration the host renders one frame at each frame interval of the source profile, with a model that turns between frames, and it waits for the GPU in each frame. The report gives the number of quads on one pixel, the count of frames, the count of late frames, and the p50 and p95 of the sort, of the encode, of the GPU time that Metal reports, and of the total time of a frame. The first second of a configuration is not in the statistics.

#### Scenario: the measurement has no valid window

- When the requested duration per configuration is not finite, is zero or less, or exceeds one day, the host exits with status 2
- When no frame starts in the window after warm-up, the host reports a failure and exits with status 1
- Tests: `BenchmarkDurationTests.duration` and `BenchmarkDurationTests.emptyWindow`

#### Scenario: a run on the machine

- When the measurement runs
- Then each configuration has a line with the values
- Test: the run on the machine. The results are in [ROADMAP.md](../ROADMAP.md) section 2.2
