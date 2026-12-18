# Automatic lighting measurement

## Intent

Help the operator repeat a lighting setup or investigate a change in eye visibility. Use the [image estimates](../REQUIREMENTS.md#lighting-estimates) from the selected camera.

## Invariants

- Keep the operator's label, collection profile, acceptance checks and data splits independent of the estimates.
- Keep only numbers and warning counts after analysis. Use the existing bounded preview and stored frame checks. Do not sample final test recordings.
- Use separate counts for each metric. Show a dash when a region or time window is unavailable.

## Non-goals

The estimates cannot measure lux, color temperature or lamp frequency. A bright area can indicate a reflection. It cannot identify glasses. Motion, exposure control and objects in the scene can change these estimates.

## Requirement: inspect illumination before capture

### Scenario: check the planned setup

Show scene brightness, contrast (standard deviation), shadow and highlight fractions and the mean red minus blue value. For one usable face rectangle, show face statistics and signed differences between the halves in source image coordinates. Compare the background with the face. Use the existing eye patches for brightness, contrast, detail and extreme fractions. Show the absolute difference between the eyes only when both are available. Give advice for each warning. Check with `LightingTests.regionsAndEyes` and `LightingTests.renderLighting`.

### Scenario: separate repeated swings from one adjustment

Use capture time for the recent scene brightness range. Clear the history when the clock restarts or samples stop. Do not report fluctuations for a single brightness change. Check with `LightingTests.repeatedSwings`.

## Requirement: review one recording

### Scenario: monitor stored samples

Use the [recording wizard](recording-wizard.md#scenario-inspect-samples-during-recording) channel. Return rounded scene brightness with a fresh result. Show it between tasks with the normal eye checks. Keep the same pause rules. Check with `LiveQualityTests.analyzeImmutableSampleWithoutCamera`, `LiveQualityTests.livePanelLayout` and `LiveQualityTests.channelIsolation`.

### Scenario: reopen the summary

After successful verification of a usable wizard session with measurements, create a private `lighting-report.json` in the recording folder. Store the version, session ID, camera key, relative stream path, check count, metric counts, means, extrema and warning counts. Weight each available sample equally. Sampling depends on recorder load. The counts do not measure elapsed time.

Read the file only for the matching recording. Keep the verified recording report independent. Show an unavailable summary if the file is missing or invalid. For individual accepted steps, use the separate [condition review](recording-program.md) even if the summary is unavailable. Check with `LightingTests.sessionBinding` and `CollectionProgramTests.missingFaceDoesNotChangeCoverage`.
