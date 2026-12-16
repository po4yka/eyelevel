# Agent guide

Eyelevel is a personal macOS application that redirects the gaze of one person in live video to a selected gaze target. Read [README.md](README.md) first.

## Current state

The repository contains documentation, the Python tool configuration, and the first part of the system prototype: a host application and a Camera Extension that publish camera frames through the Metal crop and composite, with the crop of the source as the generated image. [docs/specs/virtual-camera.md](docs/specs/virtual-camera.md) describes it. The only ML code is the export of untrained proxy graphs and a host mode that measures their calls: [docs/specs/proxy-graphs.md](docs/specs/proxy-graphs.md). There is no trained model. A proxy of the avatar render of candidate C draws Gaussians with no meaning in Metal, and a host mode measures it: [docs/specs/avatar-proxy.md](docs/specs/avatar-proxy.md). The recorder stores the frames of one camera without loss and shows fixation targets on the screen: [docs/specs/recorder.md](docs/specs/recorder.md).

## Swift checks

XcodeGen makes the Xcode project from `project.yml`. Git ignores `Eyelevel.xcodeproj`. Signing is automatic with the team in `project.yml`.

- Generate the project: `xcodegen generate`.
- Build: `xcodebuild -project Eyelevel.xcodeproj -scheme Eyelevel -derivedDataPath .build/DerivedData -allowProvisioningUpdates build`.
- Install: copy `.build/DerivedData/Build/Products/Debug/Eyelevel.app` to `/Applications`. macOS activates a system extension only from there. The user approves the extension in System Settings.
- Replace an active extension: increase `CURRENT_PROJECT_VERSION` in `project.yml`, build, install, select Activate in the host, then start the host again. Start no client of the virtual camera before the process of the old extension stops: wait 20 s after Activate. A client that connects in that time can stop the start of the new extension, and then only a new replacement with a higher version brings the camera back. A host process that saw the replacement does not find the new device.
- Test: `open -n -W --stdout <log file> -a /Applications/Eyelevel.app --args --check neutral` with the host stream stopped, and the same command with `live` with the host stream started. The check `slow` is a client that reads slowly, for a test with a second client.
- Local video without camera access: run the host executable with `--measure 3 --source synthetic --output local`. Use `build-gate -- Scripts/check-local-video.sh <host executable> <seconds per case> [<compiled proxy directory>]` for the matrix. The [local path](docs/specs/virtual-camera.md#requirement-run-the-video-path-without-camera-access) and [generated streams](docs/specs/recorder.md#requirement-write-and-verify-three-streams-together) need no installation.
- Test pattern: `open -n -W --stdout <log file> -a /Applications/Eyelevel.app --args --pattern <seconds>` publishes color bars with no camera, and the client check `pattern` compares each frame with them. The log file ends with `PASS` or `FAIL`.
- Capture selection: `--list-cameras` lists device IDs and candidate formats without starting capture. Add `--camera "<ID>" --format 1920x1080:<index>` to `--measure` or `--record`. Use the values from the current list. See [capture selection](docs/specs/virtual-camera.md#requirement-select-a-camera-and-capture-mode).
- Capture formats: `open -n -W --stdout <log file> -a /Applications/Eyelevel.app --args --capture-formats <seconds for each format>` reports the frame rate, the capture time, and the color of each capture format of each camera. It stores no frame.
- Camera functions: `open -n -W --stdout <log file> -a /Applications/Eyelevel.app --args --camera-functions` reports the camera functions that the host can read for each camera, and which of them the system reports as settable. It sets no function and stores no frame.
- Eye size: `open -n -W --stdout <log file> -a /Applications/Eyelevel.app --args --eye-size <seconds for each format>` reports the size of the eyes in pixels at each capture format of each camera. The user must be in front of the cameras. It stores no frame.
- Measure: `open -n -W --stdout <log file> -a /Applications/Eyelevel.app --args --measure <seconds>` with the host stream stopped. The log file gets the report. Use at least 60 seconds for one throughput window. Add `--proxies <repository>/models/proxy <compute units>` to put the proxy graphs into the frame path, or `--bypass` to publish the source frames. For a measurement, build with `-configuration Release` and install from `Build/Products/Release`.
- Record: `open -n -W --stdout <log file> -a /Applications/Eyelevel.app --args --record <repository>/data/recordings <seconds>`. A recording has the face of the user: run it only when the user tells you to. Add `--targets <count>` to show fixation targets on the complete main screen: the user answers with the arrow keys, and Escape ends the recording. `--verify <stream directory>` runs the bit-exact test on a stream.
- Extension log: `/usr/bin/log show --last 5m --info --predicate 'subsystem == "dev.po4yka.eyelevel.camera-extension"'`. In zsh, `log` without the path is a shell builtin.
- Unit tests: `xcodebuild -project Eyelevel.xcodeproj -scheme Eyelevel -derivedDataPath .build/TestData -destination 'platform=macOS' test`. The tests are in `Tests/`.
- Format: `xcrun swift-format format --in-place --recursive --parallel App Avatar Benchmarks Capture CameraExtension Recorder Render Runtime Shared Tests`. `.swift-format` holds the settings. swift-format comes with Xcode.
- Lint: `xcrun swift-format lint --strict --recursive App Avatar Benchmarks Capture CameraExtension Recorder Render Runtime Shared Tests` and `swiftlint lint`. `.swiftlint.yml` holds the SwiftLint rules. Install SwiftLint with `brew install swiftlint`. The pre-commit hooks run both. A SwiftLint warning does not stop the commit; an error does.
- The compiler treats Swift and Metal warnings as errors (`project.yml`).
- Do not install a build that the test action made. The test action adds test entitlements to the extension, and an extension with them stops at launch in the sandbox setup. Thus the tests use a different derived data path. Before an install, `codesign -d --entitlements - <extension>` must show no `temporary-exception` key.

## Python checks

The Python project is `Training/`: CPython 3.13, uv, Ruff, Pyright, pytest. `Training/pyproject.toml` holds the tool settings. PyTorch and the converters are not in it yet, because the environment split is an open decision ([docs/DATA_AND_TRAINING.md](docs/DATA_AND_TRAINING.md) section 12).

- Set up: `uv sync --project Training`, then `uv run --project Training pre-commit install`. Add `--group notebook` to the sync for JupyterLab.
- From `Training/`, lint and format with `uv run ruff check --fix` and `uv run ruff format`.
- From `Training/`, type check with `uv run pyright`.
- From `Training/`, test with `uv run pytest`. Tests go in `Training/tests/`. See [dataset input](docs/specs/dataset.md) for the local loader.
- The Core ML export is a second project, `Export/`, with PyTorch and coremltools. Set up: `uv sync --project Export`. From `Export/`, test with `uv run pytest`, type check with `uv run pyright`, and export the proxy graphs with `uv run python export_proxies.py`. Its Ruff settings come from `Training/pyproject.toml`.
- Measure the avatar proxy: `open -n -W --stdout <log file> -a /Applications/Eyelevel.app --args --measure-avatar <seconds for each configuration>`, with a Release build. It uses no camera.
- Measure the proxy graphs: `open -n -W --stdout <log file> -a /Applications/Eyelevel.app --args --measure-inference <repository>/models/proxy <seconds>`.
- All hooks: `uv run --project Training pre-commit run --all-files`. The hooks remove notebook outputs and Colab metadata, because an output can contain a face image (invariant 9).
- A notebook must have `metadata.language_info.name` set to `python`. Ruff skips a notebook without it, and a hook stops the commit.

## CI

`.github/workflows/ci.yml` runs on each push to `main` and on each pull request, on the GitHub `xcode-27` image. One job runs all pre-commit hooks except `spec-map`, and the Python tests. The other job builds without signing and runs the unit tests. The workflow pins Xcode, SwiftLint, XcodeGen, and uv. When you update a local tool, update its version in the workflow too. There is no release workflow: a build for another Mac needs Developer ID signing and notarization.

## Size limits

The linters limit the size of files, types, functions, parameter lists, and complexity, so that an agent can read and change one unit in one pass. The numbers are in `.swiftlint.yml`, `Training/pyproject.toml`, and `Scripts/check-file-length.sh`. A SwiftLint warning is the target, and an error is the hard limit. Ruff and the file length check have only the hard limit.

- When a unit is above a limit, split it by responsibility. Do not raise a limit or add a `swiftlint:disable` or `noqa` comment without the agreement of the user.
- When you change a file with a size warning, do not make the warning worse.

## Where information lives

Each fact has one home. Change the fact in its home and refer to it from other documents. Do not copy numbers between documents.

| Information | Home |
|---|---|
| Requirements, target numbers, acceptance tests | [docs/REQUIREMENTS.md](docs/REQUIREMENTS.md) |
| Design, contracts, fixed decisions | [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) |
| Recordings, splits, training, export, environments | [docs/DATA_AND_TRAINING.md](docs/DATA_AND_TRAINING.md) |
| Stages, open decisions, risks | [docs/ROADMAP.md](docs/ROADMAP.md) |
| Terms | [docs/GLOSSARY.md](docs/GLOSSARY.md) |
| Current behavior of one capability, with acceptance scenarios | `docs/specs/<capability>.md`, made with the first code of that capability |
| Decisions with a tradeoff that is not obvious, and their reasons | [docs/decisions/](docs/decisions/) |
| Detailed source research, in Russian, frozen | [docs/reference/](docs/reference/) |

Do not edit the files in `docs/reference/`. They are background, not a source of truth. Parts of them are cancelled: read [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) section 15 first. Do not take a contract or a number from them. If a necessary fact is only there, move it to its home document. If the code disagrees with a document, tell the user and correct the wrong one.

## Development approach

The project uses living specs and no spec framework. [docs/decisions/0001-living-specs-without-a-framework.md](docs/decisions/0001-living-specs-without-a-framework.md) gives the reasons. This section gives constraints. It does not give a procedure: plan the work yourself.

- Before you change the behavior of a capability, read `docs/specs/<capability>.md`. If the behavior changes, change the spec in the same commit.
- When you add the first code of a capability, add its spec in the same change. Do not write a spec for a capability that has no code.
- A spec states the intent, the invariants, the things that are not goals, and Requirements with Scenarios. Each Scenario is an acceptance criterion that names its test. A spec refers to the numbers in [docs/REQUIREMENTS.md](docs/REQUIREMENTS.md) and does not copy them.
- Do not change a spec to agree with an implementation that is wrong. If the code and the spec disagree, find which one is wrong. Tell the user when a commit changes code, its test, and its spec together.
- When the behavior does not change, add the commit trailer `Spec-Impact: none`.
- [docs/specs/MAP](docs/specs/MAP) links code paths to spec files. A pre-commit hook gives a warning when the code of a path changes and its spec does not. When you add a code path or a spec, add it to the map.
- Record a decision with a tradeoff that is not obvious in `docs/decisions/NNNN-title.md`: context, decision, consequences. Do not record an obvious choice. Do not change a recorded tradeoff without the agreement of the user.
- A plan is temporary. Keep it in plan mode or in `.plans/`, which Git ignores. Do not commit a plan.
- Only for an autonomous run of several hours or more: keep `.work/<task>/progress.md` in Git, with the goal, the criteria for done, the decisions, and the dead ends. Delete it in the change that completes the task.
- There are no task statuses and no archive step.

## Invariants

These rules protect correctness, privacy, and honest results. Do not break them to make a test pass or to meet a budget.

1. **Frame identity.** A generator result is composited only into the source frame with the same `sessionID`, `epoch`, and `frameID`. Discard a late result.
2. **Bounded work.** The scheduler holds one active frame and one pending frame. Do not add an unbounded queue, task, or buffer pool.
3. **Frozen weights.** Model weights do not change during a call. There is no online training.
4. **No RGB cross-fade of eyes.** A soft transition is a handover in a natural blink or a target trajectory that the generator renders. The system does not synthesize a blink to hide a handover. A hard cut is permitted only for the bypass shortcut, an invalid frame, and repeated missed deadlines.
5. **Strong correction stays on.** Do not decrease the correction, the composite mask, the edit region, or the frame selection to pass a criterion. A bypass on an applicable frame is a failure in the report.
6. **Independent denominators.** Loss regions, coverage, and test groups come from external labels that are fixed before the run. They do not come from model outputs.
7. **Session splits.** Frames of one session never go to two splits. Do not use the final test to select a model.
8. **Measured or not measured.** State each number as measured, simulated, placeholder, or not run. Do not present a design value, a mock, or a fixture as a measurement.
9. **Face data stays local.** Do not commit recordings, frames, checkpoints, exported models, or calibration files. Do not send them to a service. Do not put images in logs.
10. **One inference per frame.** The number of virtual camera clients does not change the number of inferences.

## Working rules

- Use the stack in [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) section 2: Swift, Metal, and Core ML for the application, PyTorch for training. Ask the user before you add a second language or a second backend.
- Read the current documentation of a framework before you use its API. The Apple inference APIs and the export tools changed recently, and the versions in the documents are candidates, not tested lock files.
- Train the generator only on controls from the control estimator that the application uses.
- Follow the stage order in [docs/ROADMAP.md](docs/ROADMAP.md). Do not build a later level before the earlier level shows a measured failure.
- When a decision in [docs/ROADMAP.md](docs/ROADMAP.md) section 3 blocks the work, ask the user. Do not select an answer silently.
- When you close an open decision, move it to [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) section 2 in the same change. If the tradeoff is not obvious, add a decision record too.
- When you change a contract, a number, or a term, update its home document in the same change.
- Do not create progress reports, ledgers, or status documents. The roadmap and the Git history are the record. The temporary `.work/<task>/progress.md` of a long autonomous run is the only exception.

## Writing rules

- Write documentation in English, in the style of ASD-STE100 Simplified Technical English: short sentences, active voice, one meaning for each term.
- Use the terms in [docs/GLOSSARY.md](docs/GLOSSARY.md). Add a new term there before you use it in a second document.
- Write each paragraph as one line. Do not add hard line breaks in paragraphs.
- Do not use emoji in code, logs, or documents.
- Use Conventional Commits. Do not add attribution trailers.

## Data and generated files

Local directories that Git ignores: `data/` for recordings and calibration, `runs/` for training runs, `models/` for checkpoints and exported models. Keep them out of commits. Check `git status` before each commit.
