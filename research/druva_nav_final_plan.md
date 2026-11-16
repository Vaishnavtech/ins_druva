**ASTRA — final revised UI and technical plan**

**Current learning requirement:** The navigation engine is now named ASTRA. It must evaluate each completed walk for continual personal learning, including updates to a small personal RL controller when sufficient trustworthy feedback exists. This supersedes the earlier inference-only deployment assumption. Every walk is an opportunity to learn; measurable improvement or a policy update after every individual walk cannot be guaranteed. The design below remains proposed, not implemented.

16 November 2026. This is the current design brief and supersedes the earlier navigation handoff/control proposals wherever they differ. It incorporates the user's two decisions: GPS-assisted map/navigation orientation is required, and navigation must not ask which door the user passed. The supplied review was considered as design advice. This document describes planned work; it does not claim an implemented engine, trained RL policy, or demonstrated accuracy.

**1. App context and product boundary**

Druva is an Android walking/navigation experiment with a Flutter/Dart interface and Kotlin sensor/model processing. It contains an inertial-navigation baseline and a RoNIN-based walking stream. The existing indoor screen already consumes the walking stream. Small motion/heading errors can place its single position against a wall beside a doorway; rejected motion can eventually stop position updates and require reanchoring.

Keep the main Walk page and its current engine unchanged. Build a separate Druva Nav engine for the navigation screen, consuming existing motion observations without feeding corrected positions, alignment, or distance back into Druva Walk. Shell changes for navigation channels, permissions, and screen selection are allowed. Use one native motion subscription; do not start competing walking sessions.

The first pilot is one geographically referenced floor with an outdoor section and transitions into weak-GPS areas. Keep map data and inference local. Multi-floor inference and background navigation are later work. Sensor or model gaps must remain explicit unknown-motion intervals.

**2. GPS-assisted orientation is part of the baseline**

GPS assist covers position correction and alignment of the navigation motion frame to the geographically referenced map. It does not depend on RL. Distinguish three quantities:

- **Map-to-Earth transform:** the floor plan's location and orientation relative to true north, initially supplied by `calibration.geographic`.
- **Motion-to-map alignment:** the heading offset between Druva's motion coordinate frame and the floor plan. This can drift and will be corrected using informative GPS travel.
- **Display rotation:** the camera orientation used to show North up or Travel up. Changing this does not change map geometry or the estimated physical trajectory.

On a georeferenced map, convert timestamped GPS coordinates through WGS84/local ENU into map metres. Over a sufficiently informative walking interval, compare GPS travel direction with Druva displacement over that same interval. Robustly estimate a heading correction across several windows, accounting for reported uncertainty and correlation. A conceptual clockwise-bearing relation is:

```text
motionToMapYaw = wrap(gpsTrueCourse - mapUpTrueBearing - druvaMotionCourse)
```

The formula requires consistent axes and simultaneous nonzero displacement. Use a quality gate based on motion, heading uncertainty, and displacement relative to positional uncertainty; there is no promised fixed number of steps. A reliable provider course can also supply direction evidence. Account for dependence when course and position come from the same GPS observations.

Android location bearing describes device travel, not phone pointing. A stationary fix does not establish heading. Location and sensor events expose boot-relative monotonic timestamps; verify synchronization in device recordings. [Android Location](https://developer.android.com/reference/android/location/Location), [SensorEvent timestamps](https://developer.android.com/reference/android/hardware/SensorEvent#timestamp)

After alignment, retain the last accepted transform through a GPS outage and let the estimator track growing yaw uncertainty. When GPS returns, accept supported corrections without restarting the trip. Turning GPS Off stops both GPS position updates and GPS-derived yaw updates; it preserves the last accepted alignment.

**Correcting the map calibration itself:** GPS can support a new map-to-Earth rotation/translation estimate when there are independent correspondences between known map locations and geographic observations. Use multiple well-separated references with uncertainty and held-out checks. A single location cannot determine map rotation. A GPS trail and an independently drifting inertial trail do not identify both map rotation error and inertial heading error separately without another constraint. Therefore keep the exported map calibration as the reference during ordinary navigation; do not silently rotate/rewrite it to absorb every motion error. Actual map recalibration is a separate map-authoring/calibration operation, with a versioned result. It is not a doorway question during a walk.

The inspected railway map already has geographic calibration; the inspected courtyard sample does not. A non-georeferenced map can use local map recovery and manual alignment. It cannot claim GPS-to-map alignment until a geographic registration exists.

**3. Final navigation UI**

Preserve the app's dark map-first layout and mint accents. Use clear text and shapes in addition to color, large touch targets, and one-handed access to important controls.

| Area | Behavior |
|---|---|
| Main Walk | Existing engine, trace, and metrics. No navigation corrections feed into it. |
| Setup | Choose map/destination. Show Map, Position, and Direction readiness. GPS may establish position before direction is ready. Where appropriate, show “Walk to align direction”; readiness depends on evidence rather than a step countdown. Retain manual starting position/alignment as an optional setup path. |
| Turn banner | Confidence-aware guidance as described below. No doorway-identification questions or compulsory reanchor dialogs. |
| Map | Planned route, one main navigation marker, travel chevron, and honest uncertainty. Show phone pointing separately only when reliable and useful. |
| Orientation control | North up / Travel up. North up uses the geographic map transform. Travel up uses credible travel direction; when it becomes unreliable, retain the last display rotation and show direction uncertainty. Smooth display rotation without changing estimator state. |
| Status row | Compact effective states such as “GPS weak · Map recovery active” and “Direction aligned.” Detailed controller information stays in Assists/Diagnostics. |
| Assists | A half-height sheet with the map visible behind it and the two switches below. Accessible during walking and before Start. |
| Trip strip | Destination remains visible through recovery. Hide or qualify ETA when route progress is uncertain; announce arrival only with adequate location confidence. |
| Optional correction | A user-invoked “Adjust location” action with an accessible map selection and Undo. It never automatically opens or requires identifying a door. Treat the selected location with documented uncertainty. |
| Diagnostics/review | Original motion versus corrected navigation trail, GPS observations, direction alignment, recovery events, uncertainty, and policy status. Review feedback is optional and is not automatically exact training ground truth. |

The guidance ladder is:

1. **Tracking:** show the normal turn instruction.
2. **Uncertain but instruction agrees:** continue only guidance supported by all material location modes. Show a quiet “Checking position” status.
3. **Recovering with conflicting instructions:** retain map, trip, and destination; show “Refining location” and suppress unsupported turn/arrival cues. Do not tell the user to keep walking merely to resolve the estimator.
4. **Still unresolved:** show “Position uncertain · precise guidance paused.” Keep recovery running and the optional Adjust location control available. No forced question, repeated pop-up, or session reset.

The session remains continuous even when precise guidance must pause. This does not promise that ambiguous observations can always be resolved automatically.

**4. Two switches and their actual effects**

Use **GPS assist** and the plain-language title **Map recovery**. Map recovery is the same requested geographic recovery capability; its details disclose “Controller: Standard / Learned / RL” as applicable. It works without GPS. A trained controller is optional, not implied by the switch being On.

| GPS assist | Map recovery | Future processing |
|---|---|---|
| Off | Off | Druva motion in the last accepted navigation frame; no new GPS or map corrections. |
| On | Off | Motion plus usable GPS position and direction-alignment corrections. No map-based localization/recovery. |
| Off | On | Motion plus map constraints and recovery, with an eligible learned controller if installed. |
| On | On | Motion, GPS position/orientation alignment, map constraints, and recovery. |

Both Off does not undo earlier accepted corrections. Routing and map drawing remain available in all modes; route planning still respects walls. A GPS-assisted camera orientation retained after Off must not be labeled as freshly GPS-aligned.

Requested state and effective state are separate. GPS examples: Off, Waiting, Position active/direction pending, Active, Weak, Permission needed, Services off, Map reference missing. Recovery examples: Off, Ready, Recovering, Position uncertain; details identify Standard recovery / Learned controller / RL active / fallback. An enabled switch is not evidence that the source or model is available.

First-run defaults: GPS Off until enabled; Map recovery On using standard recovery. Persist preferences and recompute runtime eligibility. GPS Off unregisters every navigation location listener and invalidates queued fixes and yaw updates. Recovery Off cancels queued map/recovery/policy work. Neither resets the destination, original walking sensors, or accepted pose. Use session and settings-generation IDs to reject late results. No hidden secondary provider may continue collecting under GPS Off.

For the foreground pilot, request location permission in context when GPS is enabled and expose denial or approximate access without repeated prompts. Release location listeners on navigation end or backgrounding. Starting a new session rechecks permissions, geographic registration, and fresh measurements.

**5. Estimator and recovery architecture**

```text
Existing motion -> frame/time adapter ----------------------+
GPS -> quality gates -> geographic + orientation adapter ---+-> Particle localizer
Map -> geometry, uncertainty, doorway connectivity ---------+         |
                                                            Bounded history/recovery
                                                                     |
Standard / tuned / learned controller -> bounded parameters ----------+
                                                                     |
                                                      NavEstimate -> guidance -> Flutter
```

Use one deterministic, seeded estimator implementation with a pure event contract: `(state, event) -> (state, estimate)`. Events include motion, GPS, settings, initialization, and explicit user adjustments. Keep randomness, calibration versions, model versions, and clock/frame identities in the replay record.

The planned shared implementation is a portable C++ navigation library, with an Android JNI wrapper on a dedicated worker and Python bindings for replay/training. This is a new component; original Kotlin walking/model processing remains unchanged. The shared core adds build/interop work, but avoids separately evolving phone and training estimators. Start by proving Android/Python parity on small recorded traces before building the full filter. Flutter receives compact estimates; it does not execute particle updates or reintegrate velocity.

Start with particle state `(x, y, yawOffset, logDistanceScale, region)`. Motion advances hypotheses. GPS supplies a robust position likelihood and supported alignment information. Map geometry constrains legal transitions. Retain alternatives off the planned route. Resample based on particle degeneracy and preserve diversity; particle count and recovery effort are bounded by measured device cost.

Represent measured wall/door uncertainty explicitly. A limited soft boundary likelihood can express uncertain geometry; confirmed walls do not become traversable merely to retain particles. If candidates collapse, broaden/revisit prior hypotheses and recover through legal portals. Keep sensor propagation/history alive even if no credible map pose remains. Particle rejection is not permission to freeze the whole navigation state.

Use checkpointed bounded history to insert delayed observations at their measurement time and replay forward. Fix identifiers prevent duplicate updates. Handle correlated overlapping motion windows, GPS correlation, and map registration uncertainty conservatively. Retain distinct room/path modes and apply hysteresis before switching the displayed mode or rerouting. Calibrate confidence before using numerical probabilities to gate guidance.

Standard recovery first performs a bounded search over recent heading/scale hypotheses and valid portal sequences. Benchmark its actual latency and success; do not assume that an illustrative segment-test count proves phone performance.

**6. Rendering and accessibility rules**

Keep the static map separate from moving overlays, using Flutter CustomPainter/RepaintBoundary where appropriate. Interpolate presentation between compact estimates; do not rebuild the full map for every sensor event. Rate-limit status announcements and avoid idle animation.

Show uncertainty derived from the current belief. With map recovery enabled, map-conditioned uncertainty can follow corridors and split into regions. Do not cosmetically clip an unconstrained distribution to the floor plan when recovery is Off; that would falsely imply map certainty. Use an outline and fill for visibility and a deadband to reduce jitter. Uncalibrated uncertainty is qualitative, not an invented accuracy percentage.

Smooth ordinary motion only along supported geometry. A relocalization is a correction, not a measured journey between two positions. Use a short cross-fade or clearly identified correction transition for large/ambiguous changes; do not animate a fabricated walk through doors. Correction displacement never increments walked distance. Respect reduced motion, use accessible control targets, and offer optional voice/haptics for useful guidance events rather than every estimator update.

**7. Controller progression and RL**

The engine must work before RL training. Use this progression:

1. Bounded recovery search and transparent deterministic rules.
2. Offline tuning of parameters against reference walks.
3. A small supervised controller trained on replay-derived action comparisons if it improves speed or quality.
4. RL only if sequential recovery decisions produce an additional measurable benefit.

Candidate observations include motion/GPS quality, heading/scale spread, particle survival/diversity, nearby geometry, time since reliable alignment, and phone-orientation changes. Actions adjust bounded uncertainty, regeneration effort, and recovery horizon. They cannot enable a disabled source, overwrite the map, cross confirmed walls, or directly assign arbitrary coordinates.

Use reference position/region correctness and calibrated uncertainty in the objective. Penalize confidently wrong instructions, tracking loss, excessive precision-guidance suspension, correction oscillation, and computation. There is no door-question action. Avoid an objective that rewards the system for hiding all instructions or reporting unlimited uncertainty.

Train on simulated perturbations plus independently referenced walks with timestamp uncertainty. Split whole trajectories, users, devices, and buildings where data permits. GPS alone and sparse self-reports are insufficient as exact doorway ground truth.

A shared replay core allows paired action comparisons on fixed observations and controlled random seeds. These are counterfactual estimator responses conditional on that recorded walk; they are not exact predictions of how a person would behave under different guidance. Supervised labels and RL rewards may use future reference information during training, but policy inputs and online evaluation remain causal.

A deployed policy is a versioned small model, fixed during each active navigation session and eligible for personal updates between walks as specified below. Missing assets, incompatibility, latency overruns, invalid actions, or detected degraded filter health trigger standard recovery. Good internal metrics cannot prove the position is correct, so a watchdog is a fallback mechanism rather than a guarantee. RL currently has no trained ASTRA policy. GPR and new inertial models remain later optional studies.

**Continual learning after each walk.** Preserve the initial validated model and the original Druva engine. ASTRA owns a separate personal calibration profile and a small trainable policy head. Personal distance-scale/heading-error calibration is an estimation task; changing recovery action selection requires actual policy-parameter training. Do not label calibration alone as RL learning.

After each completed walk, run this pipeline:

1. Save a bounded local experience record: motion observations, enabled-source observations, settings, policy actions, uncertainty, timestamps, and calibration/model versions. GPS Off still prohibits location collection; learning must not secretly enable it. Navigation does not upload walks by default.
2. Assess feedback quality. Accurate outdoor GPS segments can support coarse displacement and alignment objectives with their uncertainty. Independently known landmarks can support stronger location evaluation. The estimator's own corrected path, map feasibility, route destination, or confident prediction is not ground truth. GPS noise cannot supply exact doorway labels. Segments lacking a credible reward remain unlabeled and do not drive position/recovery-policy training.
3. Update bounded personal calibration where it is observable. With sufficient eligible experience, train a candidate small personal RL head using replay, conservative parameter changes, and a mixture of recent and older eligible experiences. This is real model training after the walk, not only logging. Initial base-policy training still precedes reliable personal RL updates.
4. Compare the candidate with the current model on separate reference replays, including older routes excluded from training. Check position/region outcomes, wrong instructions, guidance suspension, uncertainty, and cost. Training loss or filter survival alone cannot authorize promotion. A single new walk may not provide enough evidence; retain the candidate or accumulate more data rather than claim an improvement.
5. Activate a passing candidate at the next session boundary. Keep the previous model and standard controller for rollback. Never change policy weights midway through an active navigation session.

RL requires feedback about action outcomes; using recorded experience for policy learning does not remove the need for useful rewards or solve distribution shift automatically. [RL concepts](https://spinningup.openai.com/en/latest/spinningup/rl_intro.html), [offline RL tutorial](https://arxiv.org/abs/2005.01643)

The deployment target is lightweight on-device post-walk training of the personal head, scheduled while idle with an energy/time budget. Verify a trainable implementation and Android/Python gradient/update parity explicitly; an inference-only exported model does not establish training support. If the device budget or evidence is insufficient, defer the update and keep the current model. Large base-model training remains a separate development workflow.

In post-walk review, optional learning status can read “Walk reviewed,” “Learning queued,” “Personal model updated,” or “No reliable update this walk.” Never show “Improved” merely because a walk was recorded. No doorway questions are introduced. Provide a separate learning preference with clear recording behavior, local-data deletion, and personal-model reset; the two navigation assistance switches retain their original meanings. Stored personal parameters are applied only within the capabilities currently enabled.

**8. Delivery and release evidence**

1. Implement capture/replay, shared-core parity, map/coordinate adapters, and settings cancellation semantics.
2. Validate GPS position and orientation alignment outdoors on the single-floor map, including stationary starts, slow walks, phone rotation, bearing wraparound, weak fixes, and missing geographic metadata.
3. Implement standard map localization/recovery and the no-question guidance ladder. Exercise all four switch combinations and GPS loss/reacquisition without resetting the trip.
4. Add tuned/supervised controllers and the initial RL model with comparative evaluation. Implement the post-walk personal-learning pipeline, trainable-head parity, held-out promotion checks, rollback, data controls, and battery limits. Compare every stage on the same reference walks and compute budget; evaluate personal improvements chronologically on future walks, not on the training walk alone.

Measure orientation error separately from position error. Primary navigation outcomes are correct room/door, confidently wrong instruction rate, recovery success/time, time without precise guidance, and voluntary manual corrections. Also measure latency, energy, memory, uncertainty calibration, reroute stability, and accessibility. Evaluate live outputs separately from retrospective corrected trails.

Use per-walk paired comparisons and uncertainty intervals on held-out routes. Require demonstrated benefit without increasing confidently wrong guidance across representative conditions. Include bad map registration, parallel corridors, missed turns, all-particle failure, GPS jumps/outages, device rotation, and sensor gaps. Establish numerical thresholds from pilot evidence rather than claiming an unmeasured accuracy improvement.

The deliverable for design is setup, active navigation, Assists, orientation/alignment states, the guidance ladder, optional Adjust location, and diagnostics. The deliverable for localization/RL is a reproducible baseline and evidence that any learned controller improves it. The central product requirement is automatic recovery with honest guidance, GPS-assisted orientation, and preservation of the original Druva walking engine.
