# Areas of interest

## Intent

Compare the time that the estimated gaze spends in named parts of the display. Use the same areas for [live gaze](live-gaze.md) and a personal report in Accuracy.

Use [Compare gaze distribution](area-study.md) to apply the same layout to multiple recordings.

Keep the areas visible in Accuracy to include the layout and distribution in the [gaze map export](report-export.md).

## Invariants

- Use the eye, time interval and connected measurements of the [gaze map](gaze-maps.md). Do not use the colors or the blur radius to assign gaze to an area.
- Assign each on-screen measurement to at most one area. Show all remaining on-screen time as Outside. Do not include missing or off-screen positions in the denominator.
- Keep only names, identifiers, shapes, bounds and priority order in local preferences. Keep the original report and the accuracy metrics unchanged.

## Non-goals

Gaze distribution describes observed screen positions. It cannot establish mental attention. Areas stay fixed on the display and do not follow windows or objects.

## Requirement: edit a layout

### Scenario: define regions for a display

Enable Areas of interest (AOI). Drag on the map or select Split in two for an empty layout. Select a rectangle or an ellipse, change its name and drag to replace its bounds. Select New area to add another region. Use the arrows to change priority. Delete removes the selected area. Keep up to 12 areas for each display resolution. Store coordinates relative to the top left. Clip the drag to the display and reject dimensions below 1% of the corresponding axis.

Use the first area in the list that contains the point, including the boundary. Reopen a map of the same resolution and check that it has the same layout. Tests include the manual Accuracy editor check and `GazeAreaTests.geometryAndPersistence`.

## Requirement: measure distribution and transitions

### Scenario: inspect a window that includes a gap

Use the time weights of the gaze map for dwell time. Divide each dwell time by the total connected time on screen. Show an empty state if there is no such time. Count a visit at the first sample with positive weight in a continuous segment and each time the assigned area changes. Measure the time to the first visit from the start of the selected interval. Count a directed transition only when two connected samples have different assignments. A gap starts a new visit without a transition. Tests are `GazeAreaTests.exclusiveDistribution` and `GazeAreaTests.gapsAndWindow`.

### Scenario: inspect a fixation across a boundary

Use the time intervals of the [detected binocular fixations](gaze-events.md) even when the map shows one eye. For each connected interval within a fixation, give half its time to the area at each end. Count each fixation once per area that receives time. A fixation can contribute to more than one count. In Live Camera, replace successive updates of one fixation and discard expired events with the history. Tests are `GazeAreaTests.liveHistory` and `GazeAreaTests.exclusiveDistribution`.

### Scenario: copy a summary

Select Copy JSON. Check that the clipboard contains the layout in priority order, display size, selected eye, capture interval in seconds, missing and off-screen counts and the distribution. The last row and column represent Outside. Each transition row gives counts from that source to each destination. Time values use seconds. Share is a fraction. An absent first visit has no `first` key. The summary contains no frames or gaze samples. Tests include the manual summary check and `GazeAreaTests.exclusiveDistribution`.
