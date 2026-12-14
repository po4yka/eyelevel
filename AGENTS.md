# Agent guide

Eyelevel is a personal macOS application that redirects the gaze of one person in live video to a selected gaze target. Read [README.md](README.md) first.

## Current state

The repository contains documentation and the Python tool configuration. There is no code yet. When the first build or test command for Swift exists, add it to this file in the same change.

## Python checks

The Python project is `Training/`: CPython 3.13, uv, Ruff, Pyright, pytest. `Training/pyproject.toml` holds the tool settings. PyTorch and the converters are not in it yet, because the environment split is an open decision ([docs/DATA_AND_TRAINING.md](docs/DATA_AND_TRAINING.md) section 12).

- Set up: `uv sync --project Training`, then `uv run --project Training pre-commit install`. Add `--group notebook` to the sync for JupyterLab.
- Lint and format: `uv run --project Training ruff check --fix` and `uv run --project Training ruff format`, from `Training/`.
- Type check: `uv run --project Training pyright --project Training`.
- Test: `uv run --project Training pytest`, from `Training/`. Tests go in `Training/tests/`.
- All hooks: `uv run --project Training pre-commit run --all-files`. The hooks remove notebook outputs and Colab metadata, because an output can contain a face image (invariant 9).
- A notebook must have `metadata.language_info.name` set to `python`. Ruff skips a notebook without it, and a hook stops the commit.

## Where information lives

Each fact has one home. Change the fact in its home and refer to it from other documents. Do not copy numbers between documents.

| Information | Home |
|---|---|
| Requirements, target numbers, acceptance tests | [docs/REQUIREMENTS.md](docs/REQUIREMENTS.md) |
| Design, contracts, fixed decisions | [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) |
| Recordings, splits, training, export, environments | [docs/DATA_AND_TRAINING.md](docs/DATA_AND_TRAINING.md) |
| Stages, open decisions, risks | [docs/ROADMAP.md](docs/ROADMAP.md) |
| Terms | [docs/GLOSSARY.md](docs/GLOSSARY.md) |
| Detailed source research, in Russian, frozen | [docs/reference/](docs/reference/) |

Do not edit the files in `docs/reference/`. They are background, not a source of truth. Parts of them are cancelled: read [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) section 15 first. Do not take a contract or a number from them. If a necessary fact is only there, move it to its home document. If the code disagrees with a document, tell the user and correct the wrong one.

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
- When you close an open decision, move it to [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) section 2 in the same change.
- When you change a contract, a number, or a term, update its home document in the same change.
- Do not create progress reports, ledgers, or status documents. The roadmap and the Git history are the record.

## Writing rules

- Write documentation in English, in the style of ASD-STE100 Simplified Technical English: short sentences, active voice, one meaning for each term.
- Use the terms in [docs/GLOSSARY.md](docs/GLOSSARY.md). Add a new term there before you use it in a second document.
- Write each paragraph as one line. Do not add hard line breaks in paragraphs.
- Do not use emoji in code, logs, or documents.
- Use Conventional Commits. Do not add attribution trailers.

## Data and generated files

Local directories that Git ignores: `data/` for recordings and calibration, `runs/` for training runs, `models/` for checkpoints and exported models. Keep them out of commits. Check `git status` before each commit.
