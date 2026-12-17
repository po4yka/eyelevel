# 0002. Record one camera per session

## Context

Simultaneous capture requires several devices, a common time reference and enough disk bandwidth for all streams. The user wants to record with one camera at a time.

## Decision

Accept one verified physical stream per session. Collect the supported cameras in separate sessions. Use the same iPhone for Continuity Camera and for a separate native depth session. See [camera sessions](../DATA_AND_TRAINING.md#34-camera-sessions).

## Consequences

Collection can start with one device. Each additional camera needs its own trials and calibration. Separate sessions cannot supply synchronized views of a blink or a facial expression. Stage 3 must check whether the separate views, head scan and depth data give sufficient geometry for the teacher.
