# Gaze distribution across sessions

## Intent

Compare the distribution of measured gaze across [areas of interest](gaze-areas.md) in personal evaluation sessions. Show how the distribution changes during a recording and across dates.

Select [Export comparison](report-export.md) to save the selected metric and time charts with session summaries.

## Invariants

- Apply one ordered layout and one eye selection to all full recordings. Keep Outside as the last area. Count only connected time on screen. Do not pool frames across sessions.
- Read local reports only. Keep the original accuracy results and camera state unchanged. Do not persist a second report or export frame coordinates.
- Show missing measurements separately from measured zero values. Do not infer mental attention, statistical significance or a cause for a change.

## Non-goals

The comparison does not track moving screen content. Relative recording time does not synchronize target events. Equal display resolution does not guarantee equal content, geometry or calibration.

## Requirement: choose distinct sessions

### Scenario: combine reports in Accuracy

Open a personal evaluation and enable Compare gaze distribution. Use the saved area layout for the display resolution. If no layout exists, select Split in two or return to the map to draw one. Select Add report to include sessions from one other local personal evaluation. Use the same validation and size limit as Open report. Reject a different display resolution. Skip sessions without a trace of at least two frames. For a repeated session ID, keep the usable trace from the original report. A failed replacement must keep the previous selection. Remove drops the second report.

Order sessions by recording day and then by session ID. Use the first and last sessions as the initial pair. Selecting the other session swaps the pair. With one session, show its distribution and time chart without differences. Check the scenario and calibration warnings before interpreting any change. Tests include `AccuracyTests.detectedMovements`, `AreaStudyTests.duplicateAndInvalidIntervals` and the manual Accuracy comparison check.

## Requirement: compare measurements

### Scenario: inspect the difference between B and A

Select the share, dwell time, visit count, time to first visit, fixation count or fixation time. Show B minus A for each area. Calculate the difference before rounding. Use percentage points for the difference in shares. Show no difference if either measurement is absent. Show connected seconds, total duration and counts of missing and off-screen frames for context. Expand Transitions to compare directed counts. The date view shows the selected metric for one area in every session.

Copy comparison JSON includes the selected session IDs, layout, eye, display resolution, session summaries, transition matrices, interval seconds by area and differences for each metric. The order of the areas matches the layout, followed by Outside. An unavailable difference is null. Tests include `AreaStudyTests.alignedIntervals` and `AreaStudyTests.gapsAreNotZero`.

## Requirement: align time charts

### Scenario: compare different durations

Split each recording into 5, 10 or 20 equal time intervals. Assign the first half of each connected sample interval to the first position and the second half to the next position. Split these contributions at chart boundaries. The sum for each area must match its full duration. Divide by the observed seconds in each interval to get the share. A dash means no observed time. Select a column to inspect the corresponding time ranges, shares and observed seconds in both sessions. Tests are `AreaStudyTests.alignedIntervals` and `AreaStudyTests.gapsAreNotZero`.
