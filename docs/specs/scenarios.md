# Guided recording scenarios

## Intent

Repeat a task with one camera at a time. Review the steps before capture. Keep the instructions with the frames so that an operator can check coverage and repeat a session.

## Invariants

- One session has one camera, one plan and one split. Start a new session to change any of them.
- The recorder never shows the camera image. Plan and rehearsal modes never request camera access or write a recording.
- An instruction gives no evidence of gaze direction, head angle, speech, eyelid state or occlusion. Only a correct fixation answer can supply a candidate [fixation](fixations.md).
- Use the [recorder](recorder.md) clock, display checks, storage limits and checksums for all steps. Do not label frames during a break.

## Non-goals

The scenarios do not verify compliance, measure lens position or replace real call recordings. They do not implement off-screen targets, smooth pursuit or changes of screen brightness.

The operator can select [audio sources](recording-audio.md) independently of the scenario.

## Run a session

Use the [recording wizard](recording-wizard.md) for native capture with a separate camera preview. The commands below also support collection checks.

Build the host as in [the recorder guide](recorder.md). Run these commands from Training. The first two commands use the local Debug build. Use `--host` to select another executable. Only the third command starts capture. It requires the current build in /Applications/Eyelevel.app. The launcher checks the plan with that build before camera selection.

```sh
uv run --locked python -m eyelevel_data.scenarios plan pilot --split train --seed 42
uv run --locked python -m eyelevel_data.scenarios rehearse pilot --split train --seed 42
uv run --locked python -m eyelevel_data.scenarios record pilot --split train --seed 42 --seconds 90
uv run --locked python -m eyelevel_data.scenarios check "$CATALOG"
```

Use the catalog path that the recorder prints for CATALOG. Select a camera at the prompt or supply its exact ID with `--camera`. The format, profile, lighting, zoom, distance and display corner options are the same as for [gaze capture](fixations.md#record-and-measure). Allow time for instructions, answers and rest. The recorder rejects a limit that cannot fit even the timed steps and minimum pauses. A longer limit does not guarantee completion.

The native commands are `--plan-scenario NAME`, `--rehearse-scenario NAME` and `--record DIRECTORY SECONDS --scenario NAME`. Supply `--split` in all three modes. Do not combine a scenario with `--targets`. Use a 32-bit unsigned seed and 1 to 10 rounds. Both default to 1.

For an [SD card](recorder.md#scenario-record-on-an-sd-card), add `--volume /Volumes/SanDisk512` to the record command. Use the current mount path. The Python launcher uses the installed host to prepare the folder before camera selection. Test: `test_missing_recording_volume` and a manual check of the printed catalog path.

The check also applies the [dataset coverage](coverage.md) rules to each step and requires all planned rounds. Add `--dataset-coverage` to `record` or `check` to verify the collection under the parent of the session folder. This reads all sibling recordings and returns the starter plan with the next action. The exit status for a valid report describes the current session. Test: `test_collection_and_day_priority`.

## Requirement: repeat the same instructions

| Name | One round | Allowed split |
|---|---|---|
| pilot | Nine positions with a level head | train, validation, test, evaluator |
| grid | The complete recorder grid with a level head | train, validation, test, evaluator |
| fine | Two groups of nine small offsets near the top center and the center of the display | evaluator |
| head | Repeat the pilot positions with the head level, left, right, down and up | train, validation, test, evaluator |
| eyelids | At each vertical grid position, hold the eyes open, blink, then squint. Repeat with the head level, down and up | train |
| camera | Look at the lens, then speak while looking at the lens. Repeat with five head poses and natural motion | train |
| occlusions | Move a hand, cup, microphone and hair across the eye area in separate steps | train, validation, test |
| free | Look around without a target | test |

#### Scenario: inspect and repeat a plan

The host returns version 1, name, split, seed, rounds and all steps in order. Each step gives a block, task, head pose, duration in seconds and a target with a zero-based index. Zero seconds selects an arrow answer with the recorder timeout. The host uses SplitMix64 to shuffle each grid and select the arrow directions. The two readers regenerate the plan and reject a different order, position, pose or task. The catalog split must match the plan. Tests: `reproduciblePlans`, `test_plan_integrity`, `test_guided_fixations` and the CI host plan check.

## Requirement: control the session

#### Scenario: select recording sources from Python

In `eyelevel_data.scenarios record`, use `--camera-position` for the operator label and `--collection-id` for a recording program profile UUID. With a position label, use `--camera-placement` for the [spatial measurements or plan](camera-placement.md). Check the source, offsets and angles before capture and compare the recorded values before publication. Select `--record-screen`, `--system-audio` and `--microphone` separately. All three are off by default. Get consent before capture. Keep these files local and out of training. Include each selected source in the disk check before camera selection. Use the [screen](screen-recording.md) and [audio](recording-audio.md) storage estimates. Check the recorded sources, label and UUID before catalog publication. Tests: `test_scenario_record_options`, `test_selected_source_budget`, `test_scenario_placement`, `test_incomplete_scenario_placement`.

#### Scenario: rest or stop

The full-screen window shows the block number, instruction, pose and input method. Press Space to start a block. Press Space during a step to pause after that step. Press Space to resume. The prompt disappears before the usual pause. A loss of focus interrupts the current step. When the window has no keyboard focus and no symbol is pending or visible, show a message to click the window. Restore the block prompt when focus returns. Test: `RecordingScenarioTests.focusPrompt`. The camera and deadline continue through the prompts. In a wizard recording, press P for a [capture pause](recording-program.md#requirement-take-a-break). Escape stops the session. Tests: `blockPause`, `guideLayout` and the manual rehearsal command above.

#### Scenario: match the arrow key

Before a fixation block, show a fixed example of an arrow and its matching key. Do not use the planned direction for the example. Show the session mode, progress, pose, response time and key commands. Hide the guide before the stimulus. During timed steps, show the task duration in the guide and do not request an answer.

For a training plan, after a confirmed timeout with steps left, show a reminder before the next step. Space resumes at the next step. Keep the timeout in the log. The capture deadline does not change. Do not add this pause to validation, evaluator or final test plans. Tests: `RecordingScenarioTests.answerReminder`, `guideLayout`, `eyelidDot` and `LiveQualityTests.livePanelLayout`.

#### Scenario: review live quality

Include fresh scene brightness from the [lighting sample](lighting.md) with the normal eye statistics. During a recording, show [live quality](recorder.md#requirement-monitor-a-guided-recording-in-real-time) with the instructions. Show the next step, elapsed time and remaining capture time. Refresh the numbers four times per second. Keep the panel hidden during a step and during display confirmation. Space requests the next prompt. Capture and the deadline continue. Rehearsal has no quality panel. Tests: `LiveQualityTests.livePanelLayout` and `RecordingScenarioTests.guideLayout`.

For training only, request a prompt after the current step for a technical warning or three consecutive recent samples with the same serious face, eye visibility, exposure or contrast problem. Do not trigger an image pause for eyelid or occlusion tasks. Do not repeatedly pause for the same acknowledged problem. Space resumes tasks. Never change a target, answer or timestamp to show the warning. Keep automatic pauses off for validation, evaluator and final test sessions. Tests: `LiveQualityTests.warnOnlyBetweenSteps` and `LiveQualityTests.preservePlannedActions`. Manual check with camera permission: cover the lens during a training grid step. Check that the current target remains visible until its answer or timeout. Uncover the lens, check the next prompt and resume. Verify the stream and target log.

#### Scenario: separate timed tasks from answers

The recorder shows a dot without an arrow for the eyelid tasks and a neutral surface for the other timed tasks. For a neutral surface the target only identifies the step. The interval starts at the confirmed Metal presentation. Arrow keys have no effect. A completed interval ends with `completed`. Reject an early completion or an answer during a timed step. Tests: `eyelidDot`, `timedInstructions`, `scenarioLog`, `test_eyelid_interval`, `test_neutral_task`.

## Requirement: check coverage independently of file integrity

#### Scenario: inspect a partial recording

The target log header stores the full plan in `scenario`. The camera metadata counts all planned steps. The check reads all frames, verifies the log and reports counts by block. It exits with an error on capture gaps, missing steps, missing frames, incorrect answers, timeouts, interruptions or early stops. A valid partial stream retains its catalog. Repeat with the same options in a new session. A complete report only confirms the recorded intervals and answers. Tests: `test_guided_fixations`, `test_neutral_task`, `test_eyelid_interval`.

#### Scenario: repeat selected steps

Add `--repeat-steps 0,2,4` to a host or Python plan, rehearsal or recording command. The Python command checks the indices before launch. It rejects a returned plan with a different selection. Keep the same name, seed, split and rounds. Version 1 specifies the full plan. Version 2 stores a nonempty list of strictly increasing original indices in `sourceSteps`. Both readers reconstruct the plan and reject a mismatch. Number selected targets from zero and retained blocks from one. Keep each original task, pose, duration, position and orientation. A second repeat still uses indices from the full plan. Tests: `RecordingReportTests.repeatSelection`, `test_invalid_repeat`, `test_invalid_repeat_before_host`, `test_repeat_coverage`.

## Requirement: use the selected language between steps

#### Scenario: rehearse in Russian

In the manual rehearsal test, select Russian in Settings and rehearse a plan. Check the block number, pose, task and key instructions. Use Space and Esc as in English. Do not change the target, time, answer or plan fields. Use the same language for the quality panel during capture. See `InterfaceTests.translatedGuidance` and `LiveQualityTests.livePanelLayout`.
