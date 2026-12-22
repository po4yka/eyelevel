# Automatic dataset coverage

## Intent

Find missing recording conditions across local [guided sessions](scenarios.md). Suggest the next session with one camera. Run the check from Training without camera access.

```sh
uv run --locked python -m eyelevel_data.coverage --summary
uv run --locked python -m eyelevel_data.coverage ../data/gaze --goal train:pilot --require-complete
uv run --locked python -m eyelevel_data.coverage --goal train:grid:3:2 --lighting day --lighting lamp --output ../data/grid.json
```

Use the same local report selector for coverage and [screen gaze](tracker-evaluation.md#requirement-inspect-screen-gaze-in-accuracy). A gaze report opens in Accuracy and keeps the current coverage snapshot.

Select [Export selected goal](report-export.md) for the current setup and goal.

## Invariants

- Set the goals before the scan. Use the same plan for each setup. Keep camera keys, position labels, modes, profiles, screen corners and display configurations separate. Test: `test_collection_positions_and_lights`. The [recording program](recording-program.md) also separates planned distances and shows progress for each requested pose.
- Keep each session and each day in one split. Read local data only. Never run a detector on the final test for this report.
- Keep instructions, correct answers and detector observations separate. Detector results cannot add or remove a required condition or a visit.

## Non-goals

This check cannot confirm a head angle, a blink, an occlusion or the actual gaze. It cannot establish the mandatory test groups, approve a dataset for training or measure model accuracy.

## Requirement: count verified visits

#### Scenario: combine partial sessions

Read the given catalogs and search the given directories for catalog.json. With no paths, search data/gaze. Check frame data, target logs and split assignments across all catalogs. Stop on corruption, duplicate streams or conflicting assignments. List exclusions for synthetic or auxiliary streams, missing camera or target data, clock mismatch, drops, gaps and mode changes. Tests: `test_corruption_fails_closed`, `test_reject_duplicate_and_shared_day`, `test_exclusions_and_setup`.

Read the starter goals from `Recorder/StarterGoals.json`. The [recording program](recording-program.md) uses the same list. Test `test_complete_starter` checks all splits and the repeated visits.

Each cell identifies a split, scenario, task, instructed pose and target position where applicable. Ignore the order and symbol orientation. Count a correct answer only with frames in the [fixation interval](fixations.md). Apply `--settle` in seconds only to fixation answers. For both fixation answers and timed steps, remove `--timing-margin-ms` at each edge before counting eligible frames. Include the new start and exclude the new end. Independently check for captured frames within 100 ms of each original boundary of a completed timed step. Use `--min-frames` to raise the minimum from one for either task. Report the span from the first eligible frame to the last. Count distinct days separately from visits. Tests: `test_partial_grid_and_seed`, `test_union_and_day_quota`, `test_timed_and_lighting`, `test_timed_margin_preserves_capture_check`.

#### Scenario: inspect observations

Report screen positions for correct fixations, including unguided sessions. Unguided sessions cannot fill a scenario. For one fixed setup, use `--geometry-mm WIDTH HEIGHT DISTANCE X Y IPD` as in the [gaze check](fixations.md#record-and-measure). The output estimates target yaw and pitch for each eye for level or unspecified poses. Use this option only with a fixed head. With `--host` and a trusted local Eyelevel executable, report frame reliability, iris availability, blink state and issues separately. Tests: `test_unguided_angles`, `test_quality_is_independent`.

## Requirement: suggest a recording

#### Scenario: a manual recording reserves the day

Use the same day assignments as the [recorder](fixations.md#record-and-measure). Read the day and split from every `catalog.json` under the local `data` folder, even when `data/gaze` does not exist. For explicit inputs, check each enclosing `data` folder. Include the selected catalogs even if they have other names. Stop on an unreadable catalog, an invalid assignment or a conflict across folders.

Use these assignments for `today_split` and `can_record_today` in both the coverage command and the scenario collection check. Read frames and count visits only for the selected collection. Tests include `test_calendar_without_guided_recordings`, `test_selected_visits_and_shared_calendar` and `test_calendar_across_data_folders`.

#### Scenario: start or repeat a session

With no recordings, plan for one unspecified setup. Repeat `--camera-key` with device SHA-256 keys to include absent cameras. Repeat `--goal SPLIT:SCENARIO[:VISITS[:DAYS]]` to replace the starter plan. Visits and days default to one per cell. Repeat `--lighting` to require all goals under each specified light. Match labels without case or outer spaces. Otherwise pool lighting conditions and report their counts.

Use the first available action in goal order for each setup. Check `can_record_today` before recording. The suggested seed favors missing positions early in the sequence. The time estimate allows for answers and breaks. Copy the scenario, split, seed, rounds and time limit to [the recorder](scenarios.md#run-a-session). A new session never starts automatically. Tests: `test_empty_and_absent`, `test_bad_goal`, `test_collection_and_day_priority`, `test_partial_grid_and_seed`.

#### Scenario: check a collection in a script

The coverage fraction counts cells that meet both quotas divided by all required cells. Use `--summary` for counts and actions. Use `--output` for a new private JSON file under local data. The command returns zero for a valid report, one for missing conditions with `--require-complete`, and two for invalid input. Tests: `test_cli`, `test_private_result`.

#### Scenario: check a repeat

For a [selected plan](scenarios.md), the session check counts each requested visit in its cell. Each cell gives its required visit count. If counts differ, the common count is null. Collection coverage still uses the full collection goals. Test: `test_repeat_coverage`.

## Requirement: inspect coverage in the main window

#### Scenario: compare conditions

Open the full JSON file from `--output` in Coverage. The summary alone has no cells. Check the setup, scenario, split, lighting, quotas, unique planned cells, totals and recommendations before replacing the current snapshot. Keep the last valid snapshot on an error. Tests: `WorkspaceTests.coverageImport`, `CoverageTests.allScenarios`.

Select a setup. Filter the goals by split, lighting and gaps. Compare goals shows the progress of each matching goal. Filters do not change the collection totals. Next recommendation returns to the first action in the report. The session list includes exclusions. Test: manual window check with a full Training report.

#### Scenario: read a condition

For a task with a visible target, select a pose and task when applicable. The grid shows target coordinates in the usable display area. X increases to the right. Y increases downwards. Read the axis values for the exact row and column. For other tasks, use the pose and task table. Each cell shows visits. Symbols distinguish no visits, partial coverage and both quotas met. Select a cell to see frames, duration, sessions, distinct dates and deficits. Show detector counts separately when present. Tests: `CoverageTests.distinctDays` and manual grid check.

#### Scenario: prepare a recording from a gap

Use the action for the selected setup and goal. Check availability on the report date. Prepare the full suggested plan or match incomplete cells to the task, pose and coordinates in the suggested sequence. Reserve one visit per remaining distinct day. If the cell already has a visit on the report date, omit it from the repeat unless more visits are necessary after this reservation. Use only useful cells for the repeat order and round count. Disable preparation when the report date has passed or the split or goal is unavailable today. Tests: `test_mixed_day_quota`, `CoverageTests.mixedDayQuota`. Preserve original step indices. Confirm replacement of an existing [recording draft](recording-wizard.md#requirement-keep-one-recording-draft-in-memory). The wizard requires preview and confirmation. A recording does not update the imported report. Tests: `CoverageTests.allScenarios`, `WorkspaceTests.coverageImport`.

#### Scenario: separate camera placements

Include the [camera placement](camera-placement.md), its source and the recorded eye-to-screen distance in the setup key. Return the values in the full report. Restore them for the selected camera when the operator prepares a recommendation. Reject invalid geometry. Regenerate coverage reports to obtain the new keys. Tests: `test_spatial_profiles` and `WorkspaceTests.spatialCoverage`.
