# Blink detector

## Intent

Find natural blinks in a local movie or a recorder stream. Inspect the closure of each eye, compare events with auxiliary labels and supply time-aligned estimates to [Training](dataset.md).

The [player comparison](player.md#requirement-compare-eye-detectors-on-one-source-frame) shows the blink phase from the iris detector. It does not change the event scan.

## Invariants

- Use the [recorded camera key](recorder.md#format) for detector rows when present. A directory change keeps the same identity.

- Use a separate detector for each stream. Process openings in time order. Use only the current and previous openings. Keep at most 32 recent samples. The player can retain a numeric index for review.
- The order is the person's right eye and left eye in an unmirrored source. Measure the lid gap normal to the line between the corners. Divide by the width of the same eye.
- Never use a blink label, iris reliability, gaze category or future opening to detect an event. Do not infer an open eye from a missing observation.
- Confirm an event only when both eyes reopen. Do not assign confirmation to an earlier frame. Keep measurements and labels local.

## Non-goals

This prototype does not control a handover or change the video. Relative closure is an estimate of lid motion. It is sensitive to gaze, partial occlusion, glasses and the initial pose. It is not a probability or a calibrated generator control. The auxiliary labels and stored openings share a measurement pipeline. Agreement with these labels cannot establish the acceptance result in [Requirements, section 4.4](../REQUIREMENTS.md).

## Operation

Select **Blink detector** in the [player](player.md) or under Detectors in the [main window](workspace.md). The player reads stored opening ratios if available. Otherwise it runs Vision during playback. Select **Scan Vision** to process all frames from pixels. A scan stops playback. Cancel keeps the previous complete index. A seek during unindexed playback can require a new baseline.

The chart covers two seconds on each side of the cursor at any frame rate. See `PlayerTests.causalGapsAndChart`. Orange shows right closure and blue shows left closure. Green intervals show confirmed events. Cyan marks show auxiliary labels. Select **Previous blink** or **Next blink** to visit a detected onset. Select **Peak** to inspect maximum mean closure. The chart shows the result of the complete scan. Frame indices start at zero. The player timeline marks blink starts across the full video. It distinguishes detector results from auxiliary labels.

Run the host executable with `--check-blinks [--vision] [--frames] <path> ...`. Use a movie file or a recorder stream directory. The default check uses stored openings if available. The option `--vision` forces a new scan. The report gives the number of frames with a closure estimate and the event count for each input in order. With auxiliary labels it also gives precision, recall and F1. An empty denominator gives `n/a`.

Use `--frames` to write one JSON object per frame to standard output. Each row contains version 2, session, camera, index, presentation time as pts divided by scale, input and reading. The reading contains phase, optional closure and optional event. The event gives onset, peak and first reopened frame (offset), duration in seconds and peak mean closure (depth). An unlabelled movie uses the file stem as its session key. Keep the output under a local ignored directory.

## Requirement: detect bilateral motion

### Scenario: follow a blink at different frame rates

`BlinkTests.confirmOnReopening` and `BlinkTests.distinctProfilesAndDoubleBlink` check timing, peak depth, confirmation and adjacent events. A rapid drop in both eyes starts a candidate. Freeze the recent open reference until the eyes reopen or the closure lasts too long. Vision can leave a gap between closed lids. Use a separate relative depth threshold for its contours. For stored ratios also check the absolute gap.

### Scenario: require bilateral evidence in one frame

Select both recent openings from one frame. Rank each pair by the smaller opening. With at least three recent frames, use the second pair if the largest value exceeds the second by a factor greater than 1.5. Do not combine the two eyes from different frames. Require the mean closure, closure of each eye and absolute opening to reach their limits in the same sample. Keep the peak time at the largest mean closure. See `BlinkRobustnessTests.isolatedWideContour`, `mismatchedOpenings` and `simultaneousDepth`.

### Scenario: reject unreliable events

`BlinkTests.rejectNonBlinks` checks slow narrowing, one-sided motion and prolonged closure. `BlinkTests.contoursUseEyeAxis` checks roll, scale, eye order and missing contours. `BlinkTests.discardIncompleteEvents` and `BlinkTests.resetAtTimestampGap` check loss, discontinuities and a truncated blink. Discard pending events at a seek, a drop, a change of frame layout, a nonpositive time step or a long gap. Use the [causal interval rule](dataset.md). In `BlinkTests.openAtProlongedBoundary`, show open lids immediately when the first open frame comes after the event time limit. Do not confirm a prolonged closure.

### Scenario: recover after a change in the open reference

In `BlinkTests.recoverOpenReference`, reject a Vision opening above 0.55 eye widths. When a prolonged closure ends with both openings at least 0.18 and a mean of at least 0.21, clear a stale reference and the recent peak history. In `BlinkTests.reopenBelowClearThreshold`, also end it when both openings are at least 0.15 with a mean of at least 0.19, and the lowest mean opening of the closure is at most 0.57 of the current mean. Keep a true sustained closure until the eyes reopen.

In `BlinkTests.rejectRelativeDropInOpenEyes`, require a recent opening of at least 0.15 on each side and a mean of at least 0.19. Check the minimum mean opening as well as relative depth. The limit is 0.18 for Vision and 0.11 for stored openings. Require a mean opening of at least 0.15 on confirmation. Retain short bilateral blinks.

## Requirement: compare events independently of detection

### Scenario: use an auxiliary stream

`BlinkTests.ignoreAuxiliaryDecisions` detects a blink with no positive label. `BlinkTests.matchBothBoundariesOnce` checks one-to-one matching. Compare the onset and the last frame before reopening with the first and last frames of each labeled interval. Apply the tolerance in Requirements section 4.4 to both times. Count each unmatched detection as extra and each unmatched label as missed.

## Requirement: prepare causal inputs

### Scenario: attach the host output

Use `with_blinks(frames, rows)` from `eyelevel_data.blinks` before `windows`. In `test_separate_depth_and_bilateral_evidence`, reject a confirmation if no sample meets both relative closure limits at once. In `test_event_history`, reject a duration or depth that conflicts with the observed candidate. Supply the JSON lines in the same order as the input streams. Consume the complete iterator to check its length. Use `prepare_blinks(window)` to get float32 closure and a valid mask of shape (time, 2), a confirmation mask of shape (time,) and the readings. Missing closure is NaN. The tests `test_blink_window`, `test_invalid_blink_row` and `test_event_cannot_cross_loss` check identity, values, ordering and missing data.

### Scenario: compensate for downward gaze with personal calibration

Use one `eyelevel_data.eyelids.LidControl` per eye for the offline calculation in [Architecture, section 8.3](../ARCHITECTURE.md). Supply an open-eye table with head pitch on rows and vertical eye-in-head gaze on columns. Use degrees on both axes. Supply a floor, a maximum hold time and an independent blink probability. Reset at stream boundaries and gaps. Use bilinear interpolation only inside the table. Hold the last visible gaze when the iris is hidden or the probability reaches 0.5. Return NaN after the hold expires. Below the floor use the probability. The tests `test_downward_gaze`, `test_hold_then_invalidate` and `test_invalid_grid` use synthetic calibration. The player cannot supply the required angles or probability.
