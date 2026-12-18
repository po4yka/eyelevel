# Glossary

Use each term with one meaning only. Add a term here before you use it in a second document.

| Term | Meaning |
|---|---|
| Recording program | A local list of collection profiles and the recording scenarios for each profile |
| Camera placement | The optical center and orientation of one camera relative to the active display, with the source of the values |
| Collection profile | The camera key, camera position, lighting, distance, split, seed and scenarios that the operator selects for a series of sessions |
| Capture pause | A stop that closes and verifies a session. The next session continues the unfinished steps with a new clock interval |
| Recording scenario | An ordered set of instructions for one camera session. A block contains steps with the same instruction and head pose |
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
| Arrangement | The measured positions of displays and saved points relative to one camera. It becomes invalid when the camera or the display moves, for example a lid angle change or a gimbal rotation |
| Blink closure | The eyelid control of the generator: the closure of an eye relative to its fully open state at the same vertical gaze angle and head pitch. 0 is open and 1 is closed |
| Eyelid calibration | The eyelid opening of the fully open eye as a function of the vertical gaze angle and of the head pitch |
| Profile | The stored personal settings: personal head model, eyelid calibration, target offset, saved gaze targets, and gaze behavior parameters. It does not depend on the camera. It contains no images and no model weights |
| Redirection angle | The angle between the source gaze and the target direction of one eye |
| Eye-in-head angle | The angle of an eye direction relative to the head. It is different from the redirection angle and from the head pose |
| Strong group | A set of test segments with a large redirection angle. Each strong group has its own acceptance threshold |
| Strict mode | Gaze behavior that holds the output gaze on the gaze target at all times. It is used for measurements |
| Natural mode | Gaze behavior that adds residual eye motion and gaze aversions. It is the default mode |
| Residual motion | A small part of the real eye motion that natural mode adds to the target direction |
| Gaze aversion | A short period in which the output gaze leaves the gaze target, as in normal conversation |
| Target trajectory | The path of the target direction in time during a soft transition |
| Binocular crop | The image of the two eyes and the eyelids in the virtual camera of the normalized crop. It is the model input |
| Normalized crop | The warp of the frame into a virtual camera with fixed intrinsics and a fixed distance to the eyes. It makes the model input independent of the physical camera |
| Supported camera | A physical camera that the first version must work with: the built-in camera, an iPhone through Continuity Camera, and an Insta360 Link 2 Pro |
| Device profile | The stored data of one camera in one mode: calibration, arrangements, noise profile, and effect settings |
| Edit region | The maximum image region that the system can change: eyes, the necessary part of the eyelids, and a small border |
| External occlusion | An opaque object in front of an eye, for example a hand. An eyelid is not an external occlusion |
| Controls | The vector of geometry, eyelid, occlusion, light, and time values that conditions the generator |
| Generator | The personal model that synthesizes the RGB image of the binocular crop. Candidate B also supplies an alpha mask |
| Control estimator | The component that supplies the controls and the signals of the source eyes. Its network has one shared backbone and several heads. The same weights run in training and at runtime |
| Evaluator | The offline instrument that measures the output direction from the image. It is independent of the generator and of the source gaze estimate |
| Recorder | The project tool that stores frames without loss, with metadata and fixation target events |
| Area of interest (AOI) | A named region of the display used to measure gaze distribution. |
| Dwell time | The total observed time assigned to an area of interest. |
| Gaze path | The sequence of estimated positions on the display, with breaks for gaps in the measurements. |
| Gaze heat map | A view that uses color to show the time near each display position. |
| Detected fixation | An interval of low dispersion of the measured screen gaze with both eyes visible. It does not prove that the person looked at a fixation target |
| Detected saccade | A brief, rapid change of measured screen gaze in the same direction for both eyes, confirmed after the movement slows |
| Fixation target | A symbol that the recorder shows at a known screen position, or a physical target at a measured position. The user looks at it, so that the frame can get a gaze label |
| Candidate A | The generator variant that receives the binocular crop with the input mask applied (inpainting) |
| Input mask | The binary mask of the pixels that are removed from the input of candidate A. It covers the complete edit region except external occlusions |
| Candidate B | The generator variant that receives the binocular crop with the source eyes visible |
| Pair | A source frame and a target frame with the same identity, camera, head pose, and light, and a different gaze |
| Personal 3D model | A head model of the user with explicit eye rotation. It is built offline |
| Teacher | The personal 3D model in its offline use: it renders exact pairs |
| Avatar | The personal 3D model in its runtime use: candidate C renders it for each frame |
| Candidate C | The generator variant that receives the binocular crop and a render of the avatar, and refines the render (render, then refine) |
| Temporal state | A small tensor that carries information from past frames into the generator |
| Frame identity | The tuple `sessionID`, `epoch`, `frameID` that links all results to one source frame |
| Epoch | A counter that increases when the camera, format, model, or profile changes. Results from an old epoch are discarded |
| Coverage | The fraction of applicable frames for which a new, valid corrected result is published |
| Bypass | Publication of the source frame without correction |
| Target client | A call client in which the virtual camera must work. REQ-12 of [REQUIREMENTS.md](REQUIREMENTS.md) lists the target clients |
| Test pattern | A frame of eight color bars with known values that the host publishes in place of camera video. It tests an output pixel format with no face in the frame |
| Session | One continuous recording from one camera. Data splits use complete sessions |
| Host | The main application process: capture, tracking, inference, and compositing |
| Extension | The Camera Extension process that publishes the virtual camera |
| Parity | Agreement between the training model and an exported inference artifact on the same inputs |
| Design value | A number chosen for the project that is not yet measured |
| Lighting sample | Image brightness, contrast and related estimates from one camera frame. The operator supplies the separate lighting label |
| Adaptive calibration | Selection of one frozen personal gaze profile for the camera placement and measured lighting before the first live estimate |
