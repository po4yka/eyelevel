# Eye tracking between frames

## Intent

Track the two eye anchors through a local video. Use the previous accepted positions to predict the next binocular crop. Measure motion in the pixels of that crop. Compare the prediction with the current observation. See [Architecture, section 7](../ARCHITECTURE.md#7-tracking-and-the-control-estimator).

The [player comparison](player.md#requirement-compare-eye-detectors-on-one-source-frame) uses measured anchors. It excludes acquisition and reacquisition from distance statistics.

## Invariants

- Use the [recorded camera key](recorder.md#format) for detector rows when present. A directory change keeps the same identity.

- Use the midpoint of the lid corners for each eye. Keep the person's right eye first. Use an unmirrored frame in display orientation. The origin is the upper left pixel edge. X increases right and Y increases down.
- Use past frames for prediction. Use one [normalized crop](normalization.md) from the current image. A late landmark observation can correct drift but cannot replace the current observation.
- Keep at most two small luma crops, eight accepted poses and one outstanding Vision request per tracker. Discard the pending result at a reset. Keep no queue of input images.
- Never use auxiliary labels, gaze targets or iris centers to select a track. On loss, show the source alone and return no crop or eye coordinates.
- Keep face data local. Never publish a tracked image to a camera or put pixels in the command output.

## Non-goals

This implementation tracks two-dimensional image geometry in the local player. It uses the recorded lens when available and an estimated lens otherwise. It uses sparse optical flow. It does not supply a trained head pose estimator, personal identity verification, absolute gaze or live camera correction. A similar face at the same location can remain ambiguous. The offline player can wait for a late check. Its times cannot establish the live frame budget.

Use [independent tracker evaluation](tracker-evaluation.md) for error against manually marked corners, availability and recovery time.

## Operation

Select **Eye tracking** in the [player](player.md) or under Detectors in the [main window](workspace.md). The left pane shows the source. The right pane shows the predicted binocular crop. Orange rings show the prediction. Green rings show the measured positions. The green outline on the source shows the crop. The cyan auxiliary overlay remains optional. Use Tracking loss in the player event list after a quality scan to find loss intervals. A seek starts a separate tracking history.

The panel shows the phase, use of Vision, number of supporting points, match quality Q and maximum anchor offset in crop pixels. Q is the sum of accepted match scores divided by the number of candidate matches. It is not a probability. A corrected frame shows the reference frame number and the drift as a fraction of the distance between the anchors. A lost frame shows the reason.

Run the host executable with `--check-tracking [--sample] [--frames] <path> ...`. Supply movie files or recorder stream directories. The default scan processes every frame. The sample uses five evenly spaced groups of up to 48 consecutive frames each. A jump between groups starts a fresh track. The summary counts frames with optical flow, acquisitions, recoveries, frames that request Vision and losses by reason. Offset statistics cover successful flow frames. Processing time excludes decoding. Each percentile uses the last 4096 samples of that metric at most. Counts cover the complete scan. See `TrackingTests.boundedStatistics`. A pending Vision detection can overlap other work.

Use `--frames` for one JSON object per frame. Each row carries version 2, session, camera, index, pts, scale and tracking. Time is pts divided by scale. The predicted and measured pairs use source pixels. The crop pair uses binocular crop pixels. A missing estimate has no pair. Use an ignored local directory for these numbers.

## Requirement: track movement without following the pupils

### Scenario: translate the face during a blink

`TrackingTests.motionAcrossBlink` moves a textured region by an odd number of pixels and covers the lids. Compare small patches around both eyes with zero-mean normalized correlation. Check the motion in both directions and refine the position to a fraction of a pixel. A flat image cannot supply a measurement.

### Scenario: change scale and roll

`TrackingTests.rejectOutliersAndUnilateralMotion` fits a translation, rotation and uniform scale to agreeing matches. Reject outliers and a fit with insufficient evidence on either side. Use the previous anchors in their own crop to map the new positions back to the source. Reject positions outside the frame and offsets above the search allowance.

## Requirement: bound prediction and correction

### Scenario: receive a delayed landmark result

`TrackingTests.delayedDriftAndBoundedHistory` checks the velocity predictor, age limit, history eviction and correction limit. Use Vision revision 3 at acquisition and request an asynchronous check at intervals of at least 0.25 seconds during tracking. Use the result two frames later. Compare it only with the accepted pair at its frame index. Reject excessive drift. Add a limited fraction of a small difference to the new measurement.

### Scenario: maintain the selected track

`TrackingTests.avoidFaceSwitch` checks initial selection, size, distance and ambiguous candidates. Start with the largest eligible central pair by anchor span. Reject spans below 40 pixels and contours too small for the iris geometry. Within a segment require both anchors to stay near their previous positions. After recovery, update the search area for the next recovery only after two consecutive motion checks. `TrackingTests.requireBothEyesNearSelection` and `TrackingTests.isolatedRecoveryCannotWalkToAnotherFace` check these limits. If Vision supplies no usable pair, require the current image to match both the preceding crop and the last confirmed crop. The keyframe phase expires after three seconds without confirmation. Never continue by prediction alone.

### Scenario: lose the track or change the source

`TrackingTests.lossRecoveryAndSeek` and `TrackingTests.reacquireAfterGap` check the delayed request, keyframe match, rejected blank image, recovery and seek. Cancel and await a pending reference before a new track starts. See `TrackingTests.resetDrainsPendingReference`. Clear motion at a gap, nonpositive time step or interval above 0.1 seconds. For a short loss, restrict recovery to the last position and size. After 250 ms of continuous loss, search the full frame. Require a single eligible central pair for three consecutive frames. Keep both anchors within 15 percent of the initial candidate span from their initial positions. Restart confirmation on motion outside this limit, absence, ambiguity or a gap. Start a new segment without motion history. This check cannot verify personal identity. See `TrackingTests.wideRecoveryNeedsStableUniquePair` and `TrackingTests.recoverOutsideLocalRegion`. A seek, source change, image size change or algorithm change clears the selection. The check `--check-tracking` on a synthetic recording without a face gives only missing observations.

## Requirement: join tracking to training frames

### Scenario: preserve frame identity and loss

Use the complete `--frames` output without sampling. Pass its lines to `eyelevel_data.tracking.with_tracking(frames, rows)` before window selection. Consume the iterator to check lengths. Use `prepare_tracking(window)` to get the predicted, measured and crop arrays in time, eye, coordinate order. The result also contains the offset, quality, validity mask and per-frame records. Missing values are NaN. Loss and acquisition start new windows. Original labels remain available. In `test_invalid_track`, reject an inconsistent crop offset, invalid support or excessive drift. A correction must refer to a request two frames earlier on the same track.

`test_tracking_windows`, `test_tracking_identity`, `test_invalid_track` and `test_truncated_track` check exact rational times, indices, session, camera, eye order, validity and the reference interval.

## Requirement: share track identity with frame checks

### Scenario: read a tracking row with extra observations

The [frame reliability](reliability.md) command includes the same tracking object and frame identity in each row. `test_reliability_identity_and_loss` checks that the common reader rejects a mismatched index before it attaches observations.
