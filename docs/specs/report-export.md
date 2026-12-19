# Local report export

## Intent

Save report tables and figures for review outside Eyelevel. Use the existing measurements. Show a preview before the operator selects a file.

For a movie with gaze layers, use the [video export](gaze-video.md) in the player.

## Invariants

- Take a snapshot when the operator opens the preview. Never start capture, change a score or run an evaluation. Do not include camera frames, video paths or calibration files.
- Preserve missing values. Use a dash in the document and an empty field in the table. Do not substitute zero.
- Write only to the selected local file. Prepare a private file on the destination volume before the final rename. A failed write leaves the preview open.

## Non-goals

An export cannot replace a recording, the original evaluation JSON or an input to training. Do not record live gaze history. The application does not send exports to a service.

## Requirement: select the report

### Scenario: review recording quality or dataset coverage

Select Export recording report after verification or in Sessions. Check the capture result and each step. A failed capture has no eligible frames. In Coverage, select a goal and export it. The report includes the goal cells and a visits map for each spatial task and pose. Tests are `ReportExportTests.recordingFailure` and `WorkspaceTests.coverageImport`.

### Scenario: review a personal evaluation

In Accuracy, select Export accuracy. Check the pooled and per-session summaries, poses, target coordinates, coverage and errors. When available, include the fixed baseline, smoothing comparison and angular errors. The target maps use the selected eye, metric and statistic. Test with `AccuracyTests.accuracyExport` and the manual preview check.

Select Export gaze map for the current interval, eye, mode and radius. Include visible areas, distribution, directed transitions and detected movements clipped to the interval. Only the gaze map CSV includes frame coordinates. It contains the original frame index, capture time relative to session start, normalized X and Y for the selected eye or midpoint, and the reset flag. Keep off-screen values. Leave missing coordinates empty. Test with `ReportExportTests.selectedFramesAndAreas`.

### Scenario: compare sessions

In Compare gaze distribution, select Export comparison. Check the selected metric and the difference between B and A, the area layout and each session summary. The time charts show the selected area. Include its interval measurements for all sessions. Exclude individual gaze samples. When the observed time is zero, leave all area measurements empty, including interval dwell. Preserve the observed time and missing sample count. If the operator observed the display but never visited an area, keep the measured zeros. Test with `ReportExportTests.comparison` and `ReportExportTests.unobservedAreas`.

## Requirement: export the preview

### Scenario: select pages and file type

Use the page menu or arrows. Save PDF for all pages, PNG for the selected page at twice the preview document resolution, or CSV for data from all pages. In the manual preview check, compare the saved map and charts with the preview. Open the PDF and verify the page count, labels and Unicode text. Cancel the save panel and check that no file appears. Test file types, permissions, replacement and write errors with `ReportExportTests.paginationAndFiles`.

### Scenario: reject a nonlocal destination

Check the destination before the first write and before replacement. Reject a network volume, an unknown volume, an iCloud item, a known cloud storage directory or a symbolic link in the path. Keep the existing file on failure. The application cannot detect custom file synchronization rules. Test with `ReportExportTests.rejectUnsafeDestinations`.

### Scenario: read numerical data

Read CSV as UTF-8 with comma delimiters and double-quoted text. Each table value has a report, page, section, context, item and metric. Coordinates appear in extra columns on Trace rows of gaze map exports. Use decimal points and preserve the numerical precision of the source values. Escape quotes and prefix text that can start a spreadsheet formula with an apostrophe. Keep negative measurements numeric. Test with `ReportExportTests.safeCSV`.

### Scenario: export tracking conditions

In [Compare tracking conditions](tracker-evaluation.md#requirement-compare-tracking-accuracy-by-camera-angle-and-lighting), select Export conditions. Keep the selected scenario, pose, eye, metric and reference. Include the differences, coverage and denominators. Link the camera coordinates, session scores, measured brightness and calibration records to each condition. Keep missing measurements empty in CSV. Test with `AccuracyTests.conditionExport` for CSV, PDF and PNG.

## Requirement: include the setup recommendation in the condition report

### Scenario: export the comparison evidence

Use the same [recommendation](tracker-evaluation.md#requirement-recommend-a-camera-placement-and-lighting) as the comparison view. Add the ranked session statistics and applicable changes from the reference, or give the reason for no choice. Include excluded setups and reasons. Use the same report pages for PDF, CSV and PNG selection. The tests are `AccuracyTests.recommendationHandoff` and `AccuracyTests.conditionExport`.
