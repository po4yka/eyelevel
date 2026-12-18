# Recording program

## Intent

Collect a series of single-camera sessions with breaks. Show the next unfinished task and the requested conditions after a restart.

## Invariants

- Store the program under the selected local data folder. Never store face images, device selectors, permission choices or lens files in the program.
- Use [the session library](session-library.md) and its catalog checks. Keep each local day in one split. Do not change the stream or the target sequence to represent a break.
- Keep requested conditions, accepted visits and detector estimates separate. Never run the automatic image review on the final test split.

## Non-goals

The program cannot measure the physical camera placement or the distance to the display. It cannot diagnose fatigue or confirm the true gaze. It does not certify a dataset for training.

## Requirement: prepare a series

### Scenario: select the conditions

In Record, open Program and coverage. Select a data folder and a camera. Choose the starter program or add a custom profile. Set the lighting, camera position, distance in mm, split, seed and scenarios. Show only compatible scenarios. Store the profile UUID, camera key and plan in collection.json. Replace the file atomically. Reject links, invalid profiles and a stale edit. Confirm removal of a profile. Keep all recordings. Tests: `CollectionProgramTests.persistAndValidateProgram` and manual program window check.

### Scenario: continue on another day

Read the program again when the library opens. Count distinct accepted source indices from usable catalog reports for the same profile and scenario. Exclude failed verification. Do not merge different camera modes, lens profiles, screen corners or displays. Show the most complete matching setup. Show completed and required steps by condition, scenario and pose. Choose the first unfinished task that the current day permits. Keep the report available while the operator rests. Select Next or Continue program on the [recording dashboard](workspace.md#requirement-show-the-personal-recording-dashboard) to check the physical conditions and preview. Never start capture automatically. Tests: `CollectionProgramTests.resumeAfterRestart`, `CollectionProgramTests.separateSetupsAndRespectSplit`.

## Requirement: take a break

### Scenario: pause all capture

During a wizard recording press P. Stop advancing tasks. Wait for pending display confirmation and a stored camera timestamp that covers the last onset. Fail if the frame does not arrive within one second. Close all sources at the same host time. Verify the segment. Keep the remaining whole seconds. Select Resume capture or open Sessions later. Start a separate session with only the unfinished steps. Repeat a step that was interrupted. Review the limit and enable optional sources again. Space only suspends prompts and tasks. Escape finishes the session. Tests: `CollectionProgramTests.clockAndRest`, `CollectionProgramTests.waitForFrameBeforePause`, `RecordingScenarioTests.blockPause` and a manual camera check with explicit permission. For the manual check, pause during a target with all sources on. Verify both segments. Check that the break has no media or target labels.

### Scenario: rest between tasks

Set a rest interval from one to sixty minutes. Count capture time across short breaks while the application runs. At the limit, request a capture pause. Show elapsed rest time after verification. Outside the final test, suggest rest if at least three of the last five answers were wrong or late. Ignore unattempted steps. Test: `CollectionProgramTests.restSuggestionUsesAnswersOnly`. Mark tired eyes to defer continuation. Clear the check after resting. A minute between sessions resets the reminder. Test: `CollectionProgramTests.clockAndRest` and manual report check.

## Requirement: inspect recording conditions

### Scenario: compare the instruction with an observation

In preview, show Vision head angles and eye quality. In a saved usable report outside the final test, verify the stream and sample the middle eligible frame of each accepted visit. Use the first available level sample as a reference. Otherwise show camera-relative angles. Check the magnitude and axis of a turn or tilt. Do not infer left or right from an uncalibrated camera sign. Show missing measurements and exposure or detail warnings. Keep the counts independent of these observations. Tests: `CollectionProgramTests.headAxesAndMissingReadings`, `CollectionProgramTests.missingFaceDoesNotChangeCoverage` and manual review of a head movement session with explicit permission.
