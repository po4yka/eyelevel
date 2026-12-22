# Eyelevel

Eyelevel is a personal macOS application that redirects the gaze of one person in live video. During a video call, the eyes in the output video look at a selected gaze target, usually the camera, while the person looks at a different place. The result is published as a virtual camera.

**Status:** stage 0 prototype. The host sends camera frames through a Metal crop and composite to the Camera Extension. The recorder stores frames and fixation events. The project also includes untrained Core ML proxy graphs, a Metal avatar proxy, and measurement tools. There is no trained model or gaze correction yet. See [ROADMAP.md](docs/ROADMAP.md) for measurements and their test conditions.

To save training recordings on an [SD card](docs/specs/recorder.md#scenario-record-on-an-sd-card), open **Record → Camera → Local storage** or **Sessions**. Select **Choose data folder or SD card…** and select the card itself. For example, select `/Volumes/SanDisk512`. Eyelevel creates `Eyelevel/data` on the card. Check the path and the available space before preview. Keep the card connected until verification ends. Eject it in Finder before removal.

For [recording control from chat](docs/specs/chat-recording.md), run `uv run --locked python -m eyelevel_data.chat status` from Training. Prepare a queue with operator notes. Start, pause or stop one attempt and read the verified report by ID.

In **Settings → Appearance and language**, select English or Russian and a light or dark appearance. Both settings follow macOS until you change them. Eyelevel saves the choices on this Mac.

In **Record → Camera → Session conditions**, use [Camera placement](docs/specs/camera-placement.md) to select an angle or enter measured offsets and angles. Select a camera and a local data folder to save reusable placements.

Start Eyelevel without arguments to open the [main window](docs/specs/workspace.md). The [recording dashboard](docs/specs/workspace.md#requirement-show-the-personal-recording-dashboard) shows program progress, activity by day, recording time and storage estimates. Select Continue program to prepare the next unfinished task. Use the sidebar or the Navigate menu to control the stream, prepare a recording and review local reports. Open the [session library](docs/specs/session-library.md) with Command–4. Choose the data folder to search, verify or repeat a recording.

Select **Detectors → Compare detectors** to [compare eye positions](docs/specs/player.md#requirement-compare-eye-detectors-on-one-source-frame) and scan a range for missing measurements.

Open the [local player](docs/specs/player.md) to step through a movie or a recorded stream and compare algorithms without camera access. The [normalization prototype](docs/specs/normalization.md) aligns the face or both eyes and shows the crop on the source. The [blink detector](docs/specs/blinks.md) shows eyelid motion and compares events with local labels. The [iris detector](docs/specs/irises.md) measures the center and radius of each iris from eye pixels. Use [eye tracking](docs/specs/tracking.md) to follow both eyes between frames and inspect prediction error. Select [Frame reliability](docs/specs/reliability.md) to inspect tracking loss, image quality and uncertain eye measurements. Use the timeline to review target responses and tracking loss. Pin a source frame to compare it with another frame.

To [record the main display and camera together](docs/specs/screen-recording.md), enable screen recording under **Record → Local storage**. After a personal evaluation, open the session in the player to see gaze on the recorded display.

Select **Gaze…** in the player to [synchronize the gaze path and fixations](docs/specs/player-gaze.md) with a recorded stream or a full-screen movie. Use a personal evaluation with frame coordinates.

In **Source**, select **Export video…** to [save a local MP4](docs/specs/gaze-video.md) with the gaze path, fixations and heat map. Preview the full video or an A–B clip. The camera pane is optional.

To [record audio](docs/specs/recording-audio.md), select **System audio** or **Default microphone** or both in **Record**. In **Player → Source → Export video…**, adjust each level or mute a source. You can save an MP4 with audio before gaze calibration.

Use the [recording wizard](docs/specs/recording-wizard.md) in Record to select a camera, check both eyes and start a session. In preview, follow the arrow toward the dashed outline. Select Remember position to reuse your own framing for the same setup until you quit. Check the physical distance manually. Only the preview and the recording use the camera in this workflow. Use the [automatic report](docs/specs/recording-report.md) to review the video and repeat missing steps.

Check **Measured lighting** in preview. Open **Lighting details** for face and eye measurements. In the session report, review [lighting samples](docs/specs/lighting.md) and warnings separately from the planned lighting.

For a fixation task, press Space to start the block. Look at the small arrow on the screen for about half a second. Press the matching arrow key without looking at the keyboard. For an eyelid task, look at the dot and follow the timed instruction.

During guided recording, press Space to see [live quality](docs/specs/scenarios.md#scenario-review-live-quality) after the current step. The panel shows the camera rate, drops, storage load and sampled image warnings. Training can pause tasks for a warning. Capture continues until you press P to rest in the wizard or Esc to finish. The final test uses technical checks only.

For a series of recordings, open **Record → Recording planner**. Choose a local data folder or an SD card. Select a camera and add the starter program for all splits, a training series for different lighting or a custom [collection profile](docs/specs/recording-program.md). In Plan, select a scenario and set a date with Plan for. Select Schedule scenario or Schedule profile. Select a day to see its tasks. Use Coverage to open a scenario from the matrix. Use Continue program on Overview and check the physical setup. During capture, press P for a rest. Wait for verification. Resume in a new session. Space pauses the instructions only.

Use [guided recording scenarios](docs/specs/scenarios.md) to preview a plan, rehearse without a camera, record one camera and check each block.

Check [dataset coverage](docs/specs/coverage.md) to find missing conditions and plan the next single-camera session. Open the full JSON report in Coverage with Command–5. Select a condition to inspect its visits and days. Prepare all steps or only the missing steps.

Use [independent tracker evaluation](docs/specs/tracker-evaluation.md) to mark eye landmarks without detector overlays, measure track loss and evaluate screen gaze across separate days. In **Accuracy** (Command–8), open the gaze JSON file to [inspect the target map](docs/specs/tracker-evaluation.md#requirement-inspect-screen-gaze-in-accuracy).

In **Accuracy → Calibrate gaze**, use the [gaze calibration wizard](docs/specs/gaze-calibration.md) to fit both eyes, save the profile and evaluate it on another day. Select the trusted Training folder after setup with `uv sync --locked --project Training`.

For [adaptive calibration](docs/specs/gaze-calibration.md#requirement-select-a-set-of-compatible-personal-maps), fit a personal profile for each placement and lighting condition. In **Live gaze → Adaptive calibration**, find local profiles and select the camera placement. The tracker matches the current lighting before it shows coordinates. Restart tracking to match again.

Open **Live Camera → Live gaze** to [track gaze](docs/specs/live-gaze.md) with a personal profile. Keep the same camera, zoom and display. For small turns and shifts, select **Accuracy → Calibrate gaze → Prepare head movement** and record all five positions. Fit and save this profile. Check it against the fixed-head map on another day. Pilot and Grid profiles require a fixed head. Select **Start tracking** for a local view. Enable video publication only if you also want the virtual camera. The host keeps the gaze marks private.

In **Live Camera → Gaze smoothing**, select Balanced for general use, Steady for less jitter or Off for the original screen estimate. Compare both midpoints during tracking. In the calibration wizard, select the same mode to [compare error and jitter on another day](docs/specs/tracker-evaluation.md#requirement-measure-smoothing-on-held-out-sessions).

Live Camera detects [fixations and saccades](docs/specs/gaze-events.md) with both eyes visible. Run a personal evaluation in **Accuracy** to review the event timeline. Select a bar to inspect times, frames and positions.

Open **Accuracy → Gaze map** in a new personal evaluation or expand **Recent gaze map** in Live Camera. Use [Heat, Path or Overlay](docs/specs/gaze-maps.md) to inspect time on screen and the order of positions for one eye or both eyes.

Enable [Areas of interest (AOI)](docs/specs/gaze-areas.md) on either map. Draw areas or split the display in two. Compare dwell time, visits, fixations and transitions. Select **Copy JSON** to copy the summary.

In **Accuracy → Compare tracking conditions**, [compare errors and coverage](docs/specs/tracker-evaluation.md#requirement-compare-tracking-accuracy-by-camera-angle-and-lighting) across lighting conditions or camera placements. Fit and evaluate each placement separately. Add the reports and select a reference condition. Eyelevel recommends a tested setup when the reports have comparable targets and sufficient paired coverage. Select **Prepare another evaluation** to check the result on another day.

In **Accuracy**, enable [Compare gaze distribution](docs/specs/area-study.md). Choose two sessions or add another personal report. Compare area metrics, select a time interval on either chart or review changes by date.

Use [Export](docs/specs/report-export.md) in the recording report, Coverage or Accuracy. Preview the pages. Save the full PDF, all table values in CSV or one page as PNG. A gaze map CSV also contains the selected frame coordinates. Keep it private.

Use the [single-camera gaze check](docs/specs/fixations.md#record-and-measure) to record fixation targets, calibrate each eye and measure screen error on a separate day. Keep the head still. Supply measured geometry for angular estimates.

## What the project must do

- Keep the synthesized gaze on the gaze target for a wide range of real eye directions.
- Accept any 3D point inside the supported range as the gaze target. The camera is the default target. The user selects presets in the UI.
- Look natural. An observer must not be able to tell corrected video from video where the person really looks at the target.
- Run locally at 1280 × 720 and 30 FPS on an Apple M2 Pro with 32 GB of memory, at the same time as a video call application.

The project is for personal use by one person, without glasses. It supports three cameras: the built-in camera of the MacBook, an iPhone through Continuity Camera, and an Insta360 Link 2 Pro. There is no public or commercial release.

## How it works

1. The host application captures frames from the selected physical camera.
2. The control estimator supplies the head pose, the eye positions, the eyelid state, the source gaze, and occlusions.
3. The gaze behavior module calculates a target direction for each eye from the active gaze target.
4. A personal generator model synthesizes the region of the two eyes and eyelids.
5. Metal composites the result into the same source frame.
6. A Camera Extension publishes the frame to video call applications.

The model is trained only on recordings of the user. The model weights do not change during a call.

## Documentation

| Document | Content |
|---|---|
| [docs/REQUIREMENTS.md](docs/REQUIREMENTS.md) | Requirements, numeric criteria, and acceptance tests. The only home for target numbers |
| [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) | System design, contracts, and fixed decisions |
| [docs/DATA_AND_TRAINING.md](docs/DATA_AND_TRAINING.md) | Recordings, data splits, training, export, and environments |
| [docs/ROADMAP.md](docs/ROADMAP.md) | Work stages with exit conditions, open decisions, and risks |
| [docs/GLOSSARY.md](docs/GLOSSARY.md) | Terms used in the documentation and the code |
| [docs/decisions/](docs/decisions/) | Decision records: decisions with a tradeoff that is not obvious |
| `docs/specs/` | Living specs: the current behavior of each capability. A spec is added with the first code of its capability |
| [AGENTS.md](AGENTS.md) | Rules for coding agents that work in this repository |
| [docs/reference/](docs/reference/) | Source research documents in Russian: architecture v1.5 and addendum v1.6 |

The documents in `docs/reference/` are frozen background: longer explanations, the research references, and the version audit. Parts of them are cancelled. [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) section 15 lists those parts. The other documents are the source of truth.

## Privacy

Keep face recordings on this Mac or on a private local SD card. Keep personal model weights and calibration data on this Mac. They are not committed to this repository. See [docs/DATA_AND_TRAINING.md](docs/DATA_AND_TRAINING.md).
