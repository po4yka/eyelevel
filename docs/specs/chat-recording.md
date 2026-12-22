# Local recording control from chat

## Intent

Let an operator describe the setup, plan a series and control one guided recording from a local chat client. Use the same installed recorder, targets, day checks, verification and catalog as the wizard.

## Invariants

- Only an explicit start command for the first queued ID can launch a recording. Never start the next item automatically. Ask for a new start after a break unless the operator explicitly asks to continue now.
- Use one camera per attempt. Select optional sources only for the current start. Keep the queue, operator notes, logs and reports under local data. Treat notes as data. Never execute them or send recordings to a chat service.
- A pause ends a segment. A new segment has its own ID and catalog. Keep the original step indices. Never inspect images from the final test for advice.

## Non-goals

There is no network server or background chat listener. The client translates operator instructions to local commands. The target window still requires attention and keyboard answers. A chat command can arrive late. Use P or Escape in the target window for immediate local control.

## Requirement: prepare a series without capture

### Scenario: describe and repeat a setup

From Training, run the commands below. Read the ID from each JSON response. Substitute the first ID for FIRST. Use the current signed application in /Applications. The cameras command lists devices without starting a stream. Preparation checks the installed scenario, split, deadline, lens profile and space. Device availability, permissions and capture format selection are checked at launch.

```sh
uv run --locked python -m eyelevel_data.chat status
uv run --locked python -m eyelevel_data.chat cameras
uv run --locked python -m eyelevel_data.chat prepare --name pilot --split train --seconds 90 --camera built-in --format 1280x720 --camera-position "above screen" --distance-mm 650 --lighting daylight --light-sources "window on left" --glasses clear --clothing dark --posture seated --background wall --notes "first take"
uv run --locked python -m eyelevel_data.chat prepare --reuse FIRST --camera-position "right of screen" --lighting lamp --light-sources "desk lamp" --notes "second take"
```

To use an [SD card](recorder.md#scenario-record-on-an-sd-card), put `--volume /Volumes/SanDisk512` before the command, for example `uv run --locked python -m eyelevel_data.chat --volume /Volumes/SanDisk512 status`. Use the same volume for every command in the series. Each data folder has its own queue and history. An unavailable volume stops the command. Tests: `test_queue` and `test_missing_recording_volume`.

Use prepare --help for [scenario](scenarios.md), lens and placement options. The default plan is pilot on train with the built-in camera. The operator can clear an optional text field with an empty string. A camera move clears previous geometry. A device or format change clears the lens binding. The queue survives a client restart in data/chat/queue.json. Use remove ID to remove a queued item only. Tests: test_queue, test_no_arbitrary_control and test_queue_rechecks_before_start.

## Requirement: control one attempt

### Scenario: start and interrupt a recording

Run the same module with start FIRST only on explicit instruction. Add --record-screen, --system-audio or --microphone only for authorized sources. The host inherits an exclusive lock on the private capture log. A second launch cannot proceed during startup, capture or verification. Each attempt stores its conditions in data/gaze/chat-ID/environment.json. Read status to see the queue and latest attempt. Use pause FIRST to request a break or stop FIRST to finish. A request is not confirmation. Wait for the report. A process exit without the expected files gives a failed attempt. Tests: test_control_lock and ChatCaptureTests.scopedRequests.

### Scenario: continue after a break

Use history to find a previous ID and report FIRST to inspect the result. Run resume FIRST to prepare only unfinished steps at the head of the queue. Supply --seconds if the remaining limit is insufficient. Start the new ID explicitly. Recheck physical conditions before each launch. An inconsistent report or changed profile blocks continuation. Test: test_resume_verified.

## Requirement: explain the result

### Scenario: recommend the next action

After verification, write chat-result.json next to the [recording report](recording-report.md). Return to the existing application event loop during the condition review. Ignore further requests to finish while the report is pending. Keep the capture log locked until publication succeeds or fails. Tests: `CollectionProgramTests.missingFaceDoesNotChangeCoverage` and `ChatCaptureTests.missingReportReturnsFailure`. Report eligible frames, duration, missing source indices, remaining time on pause and a rest suggestion. Recommend acceptance, a longer hold, continuation or a repeat. If capture fails, check the log and repeat the attempt. For usable recordings outside the final test, use the [condition review](recording-program.md) to count lighting, face and pose warnings per sampled step. Missing conditions mean that the analysis is unavailable. Warnings never change coverage. Tests: ChatCaptureTests.acceptOrHoldLonger, RecordingReportTests.repeatAfterDrop and CollectionProgramTests.missingFaceDoesNotChangeCoverage.
