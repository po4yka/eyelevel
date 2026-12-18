# 0003. Use the local evaluator for offline gaze calibration

## Context

The main window could read independent gaze reports. The Python evaluator already verifies the catalogs, selects fixation intervals and computes errors. A second implementation in the host could select different frames or apply different weights to the same recording.

## Decision

Use the existing evaluator in a separate process for the [gaze calibration wizard](../specs/gaze-calibration.md). The operator selects a trusted Training folder and explicitly starts each calculation. Use its prepared virtual environment in isolated mode. Pass arguments directly without a shell. The evaluator asks the current Swift host to measure irises on recorded frames.

## Consequences

Calibration and command-line checks use the same numerical code. Fitting and evaluation require a local Training checkout and its dependencies. Reading a report still requires only the host. No Python code runs in the virtual camera frame path.
