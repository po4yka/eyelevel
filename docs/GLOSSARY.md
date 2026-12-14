# Glossary

Use each term with one meaning only. Add a term here before you use it in a second document.

| Term | Meaning |
|---|---|
| Gaze target | The 3D point, in camera coordinates, that the output eyes must look at. The default gaze target is the camera target |
| Camera target | The gaze target at the camera lens center, with the target offset applied to the direction |
| Target offset | A small rotation of the direction from an eye to the camera lens center, stored in the profile as two angles. It corrects the perceived direction of eye contact |
| Target preset | A named gaze target that the user selects in the UI: camera, screen point, or saved point |
| Target envelope | The set of gaze targets that the system supports for the current head pose. It is limited by the target eye-in-head angle |
| Source gaze | The real direction of an eye in the captured frame |
| Target direction | The unit vector that the gaze behavior module commands for one eye in one frame. In strict mode it points from the eye center to the gaze target. Each eye has its own target direction |
| Direction error | The angle between the output direction of an eye and its target direction in the same frame |
| Source gaze estimate | The absolute direction of the source gaze that the system estimates at runtime. The enable and disable trajectories and the blink closure use it |
| Source eye motion signal | The frame-to-frame change of the iris position in the binocular crop. It is relative, not an absolute direction |
| Handover | The frame in which the published eyes change between real pixels and synthesized pixels |
| Soft transition | A change of correction state, mode, or gaze target that is a handover in a natural blink or a target trajectory. It is never an RGB cross-fade |
| Hard cut | A change to bypass or to a neutral state in the next frame, without a target trajectory. It is permitted only for the bypass shortcut, an invalid frame, and repeated missed deadlines |
| Visual axis | The line from the rotation center of an eye to the point that the eye fixates. All gaze vectors of the project are on the visual axis |
| Angle kappa | The personal angle between the optical axis of an eyeball and its visual axis |
| Eye rotation center | The point inside the eyeball around which the eye rotates. It is the origin of the gaze vectors of that eye |
| Personal head model | The 3D positions of the stable face landmarks of the user, the eye rotation centers, and the angle kappa of each eye |
| Arrangement | The measured positions of external displays and saved points relative to the camera. It becomes invalid when the lid angle or the MacBook position changes |
| Blink closure | The eyelid control of the generator: the closure of an eye relative to its fully open state at the same vertical gaze angle and head pitch. 0 is open and 1 is closed |
| Eyelid calibration | The eyelid opening of the fully open eye as a function of the vertical gaze angle and of the head pitch |
| Profile | The stored personal settings: camera and display calibrations, arrangements, personal head model, eyelid calibration, target offset, saved gaze targets, and gaze behavior parameters. It contains no images and no model weights |
| Redirection angle | The angle between the source gaze and the target direction of one eye |
| Eye-in-head angle | The angle of an eye direction relative to the head. It is different from the redirection angle and from the head pose |
| Strong group | A set of test segments with a large redirection angle. Each strong group has its own acceptance threshold |
| Strict mode | Gaze behavior that holds the output gaze on the gaze target at all times. It is used for measurements |
| Natural mode | Gaze behavior that adds residual eye motion and gaze aversions. It is the default mode |
| Residual motion | A small part of the real eye motion that natural mode adds to the target direction |
| Gaze aversion | A short period in which the output gaze leaves the gaze target, as in normal conversation |
| Target trajectory | The path of the target direction in time during a soft transition |
| Binocular crop | The normalized image region that contains the two eyes and the eyelids. It is the model input |
| Edit region | The maximum image region that the system can change: eyes, the necessary part of the eyelids, and a small border |
| External occlusion | An opaque object in front of an eye, for example a hand. An eyelid is not an external occlusion |
| Controls | The vector of geometry, eyelid, occlusion, light, and time values that conditions the generator |
| Generator | The personal model that synthesizes the RGB image of the binocular crop. Candidate B also supplies an alpha mask |
| Control estimator | The component that supplies the controls and the signals of the source eyes. Its network has one shared backbone and several heads. The same weights run in training and at runtime |
| Evaluator | The offline instrument that measures the output direction from the image. It is independent of the generator and of the source gaze estimate |
| Recorder | The project tool that stores frames without loss, with metadata and fixation target events |
| Candidate A | The generator variant that receives the binocular crop with the input mask applied (inpainting) |
| Input mask | The binary mask of the pixels that are removed from the input of candidate A. It covers the complete edit region except external occlusions |
| Candidate B | The generator variant that receives the binocular crop with the source eyes visible |
| Pair | A source frame and a target frame with the same identity, camera, head pose, and light, and a different gaze |
| Teacher | An offline personal 3D head model that renders exact pairs. It does not run during a call |
| Temporal state | A small tensor that carries information from past frames into the generator |
| Frame identity | The tuple `sessionID`, `epoch`, `frameID` that links all results to one source frame |
| Epoch | A counter that increases when the camera, format, model, or profile changes. Results from an old epoch are discarded |
| Coverage | The fraction of applicable frames for which a new, valid corrected result is published |
| Bypass | Publication of the source frame without correction |
| Session | One continuous recording. Data splits use complete sessions |
| Host | The main application process: capture, tracking, inference, and compositing |
| Extension | The Camera Extension process that publishes the virtual camera |
| Parity | Agreement between the training model and an exported inference artifact on the same inputs |
| Design value | A number chosen for the project that is not yet measured |
