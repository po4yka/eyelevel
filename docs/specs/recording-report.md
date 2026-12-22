# Automatic recording report

## Intent

Show the result of one [guided recording](scenarios.md) as soon as verification ends. Identify the steps that need another recording.

Use Continue to gaze calibration on a saved, usable pilot, grid or head training session or a fine evaluator session. A matching evaluator recording on another day can return to the [saved profile](gaze-calibration.md#scenario-evaluate-another-day).

Show the separate [lighting summary](lighting.md) next to the verified snapshot. Keep it out of the snapshot and the step outcomes. Check with `LightingTests.sessionBinding`.

Use [Export recording report](report-export.md) in the wizard or session library to save the results and step outcomes.

A [chat recording](chat-recording.md) adds a separate summary after verification. Use the original source indices and the same acceptance rules. Test: RecordingReportTests.repeatAfterDrop.

## Invariants

- Use the verified frame timestamps and the confirmed target log. Count frames during the checksum pass. Keep only the plan, events and counters for each step.
- Keep the report local. Do not include images. Do not use this snapshot as input to training or as a substitute for stream verification.
- Keep integrity, continuity, correct answers and usable intervals separate. A capture failure excludes all steps.

## Non-goals

This report cannot confirm gaze, eyelid state or head pose. It does not run a detector, measure tracker accuracy or recalculate collection coverage.

## Requirement: show the result of verification

#### Scenario: finish a guided session

Write recording-report.json once beside the wizard catalog. Flush a private temporary file and publish the report without replacing an existing file. Apply the [recorder rules for removable volumes](recorder.md#scenario-record-on-an-sd-card). Test `RecordingAuditTests.privatePublicationAndEmptyFolder` checks publication and cleanup. For a direct recording without a session day, write it in the dated session directory. Include the relative stream path, session ID, camera key, plan, capture statistics and ordered step results. Before display, check the wizard plan, original indices, camera key, stream path and session identity. If verification stops before a result is available, show the error and keep access to the folder. Test: `WizardTests.sessionHandoff`. The [session library](session-library.md) checks both locations against the catalog and the target log. Reject inconsistent start times, invalid frame counts and mismatched original indices.

#### Scenario: inspect an incomplete session

After a capture pause, show the remaining seconds and offer Resume capture for unfinished steps. Select optional sources again. Show the duration between frame timestamps, frame count, rate, gaps, drops, changes and display delay. Show missing steps first. Include the task, pose, applicable screen position, outcome and frame counts. Use the default [coverage](coverage.md) rules. Count from confirmed onset up to but excluding the stop decision. A correct answer can have no frames after the settling interval. A timed task needs frames near both ends. Tests: `RecordingReportTests.fixationBoundaries`, `RecordingReportTests.timedEdges`.

## Requirement: act on the result

#### Scenario: repeat only the missing steps

Open an intact stream in the player or show the report in Finder. Select Repeat missing to return to camera setup with the same conditions and the original indices of the failed steps. Select optional sources again and check the new time limit. If capture failed, repeat the entire recorded plan. Require a new preview and confirmation. Create a separate session. New session returns to scenario selection. Tests: `RecordingReportTests.repeatSelection`, `RecordingReportTests.repeatAfterDrop`, manual wizard check. The [player](player.md) derives step intervals from verified timestamps. It does not read the report as a source of labels.

#### Scenario: verify the snapshot again

`WizardTests.sessionHandoff` verifies a snapshot in either supported location. During library verification, repeat the visit scan with the checked target log and frame times. Compare the complete result with the saved report. Reject any difference. Do not rewrite the snapshot.
