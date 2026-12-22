# Recording wizard

## Intent

Prepare and start a [guided session](scenarios.md) with one camera in the [main window](workspace.md). Inspect the image before the operator commits to a recording.

The [gaze calibration wizard](gaze-calibration.md) can prepare a grid or head movement session for training or evaluation, or a fine instrument session. Check the settings and start preview explicitly.

Enable [screen recording](screen-recording.md) under Local storage to record the main display. The wizard checks screen access before camera preview and names both sources at confirmation.

Use the optional [audio controls](recording-audio.md) to select sources. Check access before preview. Include the sources in the storage estimate and confirmation.

The [chat controller](chat-recording.md) can launch a guided session without the wizard. It uses a separate queue and does not change the wizard draft or start preview.

## Invariants

- Opening Record and changing a setting cannot start capture. Start camera preview requests access. The preview keeps only the current work and the newest pending sample. It writes no video.
- Stop preview and drain capture before starting the [recorder](recorder.md). Do not show the operator's image during a recording. Do not run preview and the live stream together.
- Use the same camera ID, indexed format, profile, zoom, screen measurements and scenario options for preview checks and recording. Never switch to another device after disconnection.
- Keep the preview diagnostics out of the stored frames, labels and coverage calculations.

## Non-goals

The checks do not measure true focus distance or fixation compliance. They do not prove a sustained recording rate or certify a camera calibration. The wizard does not run Python or recalculate collection coverage.

## Requirement: prepare one session

#### Scenario: choose the scenario and camera

Open Record with Command–3. Select a scenario, split, seed and rounds. Rehearse without a camera if necessary. Press Command–Return to continue. Select a camera and a device format. Choose a local folder named data or select an [SD card](recorder.md#scenario-record-on-an-sd-card). Show the gaze path and free space for that selection. If the volume is missing, show a warning. A failed selection clears the wizard destination. Test: `RecordingIntegrityTests.recordingVolume` and a manual check in Local storage. Set the time limit in seconds. Allow time for setup, answers and rest. The suggested limit is an estimate. The storage check includes the recorder reserve. Tests: `WorkspaceTests.planHandoff`, manual window check at the minimum width. From [Coverage](coverage.md), use the selected goal to prepare the camera setup directly. If the specified device or indexed format is unavailable, select it explicitly. Check the calibration and screen geometry again.

Enter lighting and measured distance if known. Under Calibration and geometry, enter the zoom setting for a lens profile. For screen corners, enter nine comma-separated coordinates in mm for the top left, top right and bottom left. Use the [camera metadata contract](recorder.md#format). Reject unsafe paths, invalid metadata, a conflicting split for the local day and insufficient space before camera access. Tests: `WizardTests.sessionHandoff`, `CameraProfileTests.cameraModeBinding`, `RecordingReliabilityTests.reserve`.

## Requirement: keep one recording draft in memory

#### Scenario: go back and resume

Select a camera, format, folder, profile, geometry, conditions and optional sources. Enter 215 seconds. Select Back. Check the sources, time and storage estimate. Continue to camera setup. Open Overview and select Resume setup. Keep the same values and recorder arguments through both paths. Do not apply a new camera default or recommendation on return. If the device or format becomes unavailable, require a valid choice before preview. Test: `RecordingDraftTests.backPreservesDraft` and a manual window check without preview.

#### Scenario: change the plan

Use the time estimate from Coverage for its full plan. When the plan changes, calculate a new estimate. Keep a manual time limit, including incomplete input. Show a warning and disable preview if the limit is invalid. Select Use suggested limit to restore automatic calculation. Calculate storage from the current duration, format and sources. Test: `RecordingDraftTests.durationFollowsPlanUntilEdited`.

#### Scenario: replace or discard a draft

Keep the draft in memory until the operator quits, finishes the recording or discards the draft. Ask before replacing it from Sessions, Coverage, the [recording program](recording-program.md) or gaze calibration. Store the program and its progress separately from this draft. Keep draft is the default. Discard draft restores the default plan. New session keeps the base plan without repeat indices. Both actions keep the local data folder and clear the other camera setup fields. Start each new recording plan and repeat with display, system audio and microphone off. Tests: `RecordingDraftTests.discardRestoresInitialPlan`, `RecordingDraftTests.backPreservesDraft`, `RecordingDraftTests.repeatKeepsSubsetAndRequiresConsent` and a manual check of both confirmation choices.

## Requirement: check the image before recording

#### Scenario: inspect the camera

Select Start camera preview. Check the estimated yaw, pitch and roll. Review eye brightness, dark and bright pixel fractions, detail and the difference between eyes. Treat the estimates as guidance. Inspect the unmirrored frame and both eye crops. Check the face count, eye widths in pixels, iris states, light, detail, active effects, presentation rate and gaps. A slow analysis step skips old samples. Calculate cadence from all camera timestamps. A drop or a broken interval resets the rate window. Tests: `WizardTests.newestFrameAndCadence`, `WizardTests.diagnostics`.

The initial heuristics require one face, two measurable eye regions with usable contrast and exposure, no Center Stage and a stable rate. Require 31 consecutive timestamps within the recorder gap limit and a mean rate within 1 fps of 30 fps. Reject a sample one second old or older. Warn about weak iris evidence, possible blur and an eye brightness difference above 42 luma levels. These warnings permit capture. Test: `WizardTests.diagnostics`.

#### Scenario: position the face in the preview

Use Guides to show or hide the overlay on the unmirrored image. Show the planned placement, lighting and distance when available. Show the face height as a fraction of the frame. Keep the entered distance separate. Do not infer physical distance or placement. The dashed oval is the target. The solid frame follows one detected face. Show both measured eye regions in cyan. Use the same top-left image coordinates and scale for the frame and all marks. An arrow and text show where to move in the preview. Give separate cues for a missing face, multiple faces, clipping, apparent size and head angle. For a side or elevated camera, do not require a frontal pose. Hide stale measurements and disable review and start until a fresh sample arrives. The guide does not change the camera checks or start a recording. Tests: `PositionGuideTests.directionsInSourceCoordinates`, `PositionGuideTests.angledSetup`, `PositionGuideTests.guidanceIsSeparateFromConsent` and `PositionGuideTests.renderGuide`.

#### Scenario: return to the same position after a break

Select Remember position when the camera checks pass, the face is inside the frame and the stability indicator is full. Check continuous stability of the face center, size and available head angles against the start of the hold. Reset the hold after motion, a gap, a missing face or a failed check. Use the observed face rectangle, eye centers and head angles as a reference. Draw the reference eye centers as white rings. Keep one reference per setup in memory until replacement, reset or quit. After 100 setups, discard the oldest reference. Apply it only for the same folder, profile, camera, format, zoom, lighting, placement and distance. Allow a different scenario with that setup. Do not store images, write a reference file or change the calibration. Tests: `PositionGuideTests.requireContinuousHold`, `PositionGuideTests.angledSetup` and `PositionGuideTests.guidanceIsSeparateFromConsent`. Manual check with permission: save a side view, stop preview, return with the same setup and check the overlay. Change the camera or position and check that the default outline returns.

#### Scenario: cancel or start

Manual camera test with explicit permission: leave Record or select Stop preview. Check that capture stops and no session appears. Repeat and select Review recording. Check the split, time limit and destination. Cancel returns to preview. Only Start recording authorizes the separate recorder process. Keep the camera reserved until the child exits. Press Escape in the target window to finish early. Inspect the [automatic report](recording-report.md). Review the video or prepare a repeat. Use [coverage](coverage.md) to check the full collection. Test of the storage path without a camera: `WizardTests.sessionHandoff`. The [session library](session-library.md) refreshes after the recorder exits.

#### Scenario: inspect samples during recording

During a [guided recording](recorder.md#requirement-monitor-a-guided-recording-in-real-time), run the image check in the wizard process only. Check one stored frame at a time in a background task. Open the named stream under the private session folder without following links. Verify the plane checksum before image analysis. Check for a dark or bright scene, a missing or extra face, missing eye regions, low contrast, blur and uneven lighting. Use the preview landmark revision. Return the frame index, the result and optional scene brightness. Use [lighting samples](lighting.md) in preview and for the local summary. Keep unavailable checks separate from flagged samples. Do not display images, write image estimates to the catalog or use estimates as labels. Never start image checks for the final test. Tests: `LiveQualityTests.analyzeImmutableSampleWithoutCamera`, `LiveQualityTests.visionOnGeneratedFrame` and `LiveQualityTests.channelIsolation`.

#### Scenario: change the file after preview

`CameraProfileTests.cameraModeBinding` replaces the selected lens profile with a different valid profile for the same camera. Keep the SHA-256 digest of the bytes used in preview. Check it before creating the session folder. Pass it to the recording process with `--camera-profile-sha256`. Check it before camera access and again on the bytes that the recorder uses. Require a new preview on a mismatch.

### Scenario: Another recorder publishes a conflicting split

Apply the [catalog publication rule](fixations.md#requirement-check-catalog-publication-and-capture-quality) after capture. In `LibraryTests.conflictingPublication`, both requests pass the initial day check. The second publication fails without leaving a partial catalog.

## Requirement: keep setup independent of language

#### Scenario: change the display of a draft

In the [window test](workspace.md#scenario-change-the-language-during-setup), change the language and return to the draft. Show the selected step, camera checks and instructions in that language. Keep the setup values and the original split. Pass the language to the recorder even when image checks are off. See `InterfaceTests.translatedGuidance`.

#### Scenario: change camera placement

Open [Camera placement](camera-placement.md) in Session conditions. Apply a preset and return from Back. Check the offsets and angles. A change to the placement clears previous screen corners. Selecting another camera clears the spatial values. A program locks its placement. In preview use the default front angle check only for a centered and level spatial profile. Keep separate in-memory references when the operator moves between profiles. Test: `CameraPlacementTests.validatePlacement` and the manual wizard check in both languages.

### Scenario: cancel startup or quit the wizard

Check the planned end time before preview and before capture. Reject a session that would reach the next local day. Keep the date and split check at publication. Check all catalog.json files under the selected data directory, including manual catalogs. Allow a new directory with no catalogs. Stop on an unreadable catalog and identify it so the operator can repair it. Tests include `RecordingAuditTests.dayBoundary` and `RecordingAuditTests.catalogScopeAndFirstLaunch`.

If startup fails or the operator cancels, remove only the empty attempt folder. Keep all partial data. Bind the recording process to the wizard process ID even for the final test. If the wizard exits before startup, cancel capture. During a recording, loss of the wizard has the same effect as Escape. An independent command has no wizard owner. Tests include `RecordingAuditTests.privatePublicationAndEmptyFolder` and `RecordingAuditTests.wizardLifetime`. For the manual device check, quit the wizard during a permitted recording. Check that the child stops and verifies the segment.

## Requirement: prepare a recommended setup

### Scenario: repeat an evaluation from Accuracy

Use the camera from the comparison. Prepare a new evaluator draft with the recommended scenario, position, placement, distance and lighting label. Keep optional capture sources off. Do not start preview or recording. Use the default format and scenario settings. Ask the operator to verify the format, lens profile and screen geometry. When preview has a face measurement, show its difference from the recommended brightness only for the matching setup. Clear the goal on draft replacement. The test is `AccuracyTests.recommendationHandoff`.
