# Use image geometry for the personal screen map

## Context

The single-camera Head movement scenario repeats screen targets in five instructed positions. An instruction cannot tell the host how the person moved. Stage 0 has no calibrated personal 3D head model.

## Decision

Use the eye corners and nose from the same face observation as the iris fit. Fit an affine screen map for each eye with extra terms for the measured geometry. Penalize the geometry terms after scaling them. Keep a level-only map for a paired comparison. Freeze both maps and the range of geometry before evaluation.

## Consequences

The player and live host can use the same measurements with one landmark request per frame. The model can learn small changes around the recorded positions. Correlated movements can be hard to separate. The range check limits extrapolation along each feature but cannot detect every unseen combination. This estimate does not give a metric head pose or replace the rigid fit for rendering. Test each profile on a separate day.
