# Recording program

## Intent

Collect a series of single-camera sessions with breaks. Show the next unfinished task and the requested conditions after a restart.

A [chat recording](chat-recording.md) can use the same condition review after verification. Keep the observations separate from the accepted steps. Test: CollectionProgramTests.missingFaceDoesNotChangeCoverage.

## Invariants

- Store the program under the selected local data folder. Never store face images, device selectors, permission choices or lens files in the program.
- Use [the session library](session-library.md) and its catalog checks. Keep each local day in one split. Do not change the stream or the target sequence to represent a break.
- Keep requested conditions, accepted visits and detector estimates separate. Never run the automatic image review on the final test split.

## Non-goals

The program cannot measure the physical camera placement or the distance to the display. It cannot diagnose fatigue or confirm the true gaze. It does not certify a dataset for training.

## Requirement: prepare a series

### Scenario: select the conditions

In Record, open Recording planner. Select a data folder or an [SD card](recorder.md#scenario-record-on-an-sd-card). Select a camera. Choose the starter program or add a custom profile. Set the lighting, camera position, distance in mm, split, seed and scenarios. Show only compatible scenarios. Store the profile UUID, camera key and plan in collection.json. Replace the file atomically. Reject links, invalid profiles and a stale edit. Confirm removal of a profile. Keep all recordings. Tests: `CollectionProgramTests.persistAndValidateProgram` and manual program window check.

### Scenario: continue on another day

Read the program again when the library opens. Count distinct accepted source indices from usable catalog reports for the same profile and scenario. Exclude failed verification. Do not merge different camera modes, lens profiles, screen corners or displays. Show the most complete matching setup. Show completed and required steps by condition, scenario and pose. Use the planner order for unfinished tasks that the current day permits. Keep the report available while the operator rests. Select Next or Continue program on the [recording dashboard](workspace.md#requirement-show-the-personal-recording-dashboard) to check the physical conditions and preview. Never start capture automatically. Tests: `CollectionProgramTests.resumeAfterRestart`, `CollectionProgramTests.separateSetupsAndRespectSplit`.

## Requirement: plan recordings by local day

### Scenario: schedule a scenario or a profile

Open Recording planner from Overview or Record. Plan shows seven local days, unfinished counts and estimated capture minutes. Exclude breaks from the estimate. Select a day to filter the queue. Search by scenario, light, camera position, distance or split. Filter by selected day, unscheduled, in progress, overdue or complete. Open a condition matrix cell in Coverage to select its scenario in Plan. Check the camera, conditions, progress by pose and time estimate. Use Settings to add profiles and set the rest interval. Manual test: open a starter program in an 800 by 520 window. Select a cell, assign a date with Plan for and Schedule scenario, then remove the date. Check the day counts and the selected row after each change.

Set a date for one unfinished scenario or confirm a move of all unfinished scenarios in that profile. Permit today and later dates. Store optional dates by scenario name in the profile in collection.json. Use local Gregorian dates in YYYY-MM-DD format. Omit the dates when no task has a date. Keep the profile ID, seed, accepted steps and completed tasks. Reject invalid dates, unknown scenarios, stale edits and conflicting splits without saving a partial update. Tests: `CollectionProgramTests.calendarAndQueue`, `CollectionProgramTests.rejectCalendarConflictsAtomically`, `CollectionProgramTests.resumeAfterRestart` and `CollectionProgramTests.completedDashboardTask`.

### Scenario: continue a planned day

Use the split that the [session library](session-library.md#scenario-check-all-split-assignments) found for today first. Otherwise use the split of today's unfinished plan. Among permitted tasks, choose the oldest overdue date first, then today, then tasks without a date. Keep program order for ties. Do not prepare a future task from the program until its date arrives or the operator changes the plan. Dates do not start capture. Tests: `CollectionProgramTests.calendarAndQueue` and `CollectionProgramTests.rejectCalendarConflictsAtomically`.

## Requirement: take a break

### Scenario: pause all capture

During a wizard recording press P. Stop advancing tasks. Wait for pending display confirmation and a stored camera timestamp that covers the last onset. Fail if the frame does not arrive within one second. Close all sources at the same host time. Verify the segment. Keep the remaining whole seconds. Select Resume capture or open Sessions later. Start a separate session with only the unfinished steps. Repeat a step that was interrupted. Review the limit and enable optional sources again. Space only suspends prompts and tasks. Escape finishes the session. Tests: `CollectionProgramTests.clockAndRest`, `CollectionProgramTests.waitForFrameBeforePause`, `RecordingScenarioTests.blockPause` and a manual camera check with explicit permission. For the manual check, pause during a target with all sources on. Verify both segments. Check that the break has no media or target labels.

### Scenario: rest between tasks

Set a rest interval from one to sixty minutes. Count capture time across short breaks while the application runs. At the limit, request a capture pause. Show elapsed rest time after verification. Outside the final test, suggest rest if at least three of the last five answers were wrong or late. Ignore unattempted steps. Test: `CollectionProgramTests.restSuggestionUsesAnswersOnly`. Mark tired eyes to defer continuation. Clear the check after resting. A minute between sessions resets the reminder. Test: `CollectionProgramTests.clockAndRest` and manual report check.

## Requirement: inspect recording conditions

### Scenario: compare the instruction with an observation

In preview and for each reviewed step, show Vision head angles, eye quality and a [lighting sample](lighting.md). In a saved usable report outside the final test, verify the stream and sample the middle eligible frame of each accepted visit. Use the first available level sample as a reference. Otherwise show camera-relative angles. Check the magnitude and axis of a turn or tilt. Do not infer left or right from an uncalibrated camera sign. Show missing measurements and exposure or detail warnings. Keep the counts independent of these observations. Tests: `CollectionProgramTests.headAxesAndMissingReadings`, `CollectionProgramTests.missingFaceDoesNotChangeCoverage` and manual review of a head movement session with explicit permission.

#### Scenario: repeat a spatial profile

Select [Camera placement](camera-placement.md) in a custom collection profile. Save and reopen the program. Restore the placement with each task. Match all offsets, angles and the measurement source before counting accepted steps. Changing a template must not change the program. Test: `CollectionProgramTests.placementRoundTrip`.

### Scenario: plan all data splits

Select **Add starter program for all splits** for one camera and one fixed setup. Read the same goals as [Coverage](coverage.md) from Recorder/StarterGoals.json. Save each goal's visit and day requirements with the profile. Use the full round count when generating source indices. For each task, pose and target, reserve one visit for each required future day. A repeat of an accepted source index cannot increase the visit count. Keep a task incomplete if the visits do not span the required local days. For each scheduled day, count only tasks with available steps. Estimate the time for those steps. At setup, use the time left after a pause only if it exceeds the minimum duration of the selected steps. Otherwise use the wizard estimate. Test with a saved subset and a short pause budget in `CollectionProgramTests.resumeMultiDaySelection`. The planner counts progress within each profile. Check Coverage for the complete dataset across profiles and setups.

Select **Add lighting series** for the separate training conditions. Custom profiles and this series use one round per scenario. Save the program in a private temporary file. Flush the file before atomic replacement. Tests include `RecordingAuditTests.starterUsesCoverageGoals`, `CollectionProgramTests.persistAndValidateProgram` and `test_complete_starter`.
