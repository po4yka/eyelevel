# Select a frozen gaze map before tracking

## Context

A head turn and a change of camera placement can cause similar image changes. A change of light can also affect the iris estimate. Live frames have no independent target labels.

## Decision

Use the operator's camera placement and measured lighting to select a previously fitted personal map. Match before the first live estimate. Keep the map fixed until stop. Score each map independently on a different day.

## Consequences

The operator must record and fit each setup. A new setup can require another calibration. The host can reject a poor match without learning from its own output. A light change cannot cause a jump between maps during a fixation. A close match cannot establish tracking accuracy.
