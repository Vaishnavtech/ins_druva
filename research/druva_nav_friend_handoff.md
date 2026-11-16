**Druva Nav — UI and technical handoff for design and RL review**

**Superseded:** Use [the final revised plan](druva_nav_final_plan.md). It adds explicit GPS-assisted orientation, removes automatic doorway questions, and revises the UI/controller architecture. The text below is retained as an earlier proposal.

Prepared 16 November 2026. This brief is self-contained for a reviewer unfamiliar with the app. It describes the proposed architecture and product behavior. The new navigation engine, GPS integration, and trained RL controller are not implemented or field-validated yet; an interactive UI concept and research notes exist.

**1. Product context and objective**

Druva is an Android walking and navigation experiment built with Flutter/Dart UI and native Kotlin sensor/model processing. It uses the phone's inertial measurement unit (IMU: accelerometer and gyroscope), with compass information where available. Inertial navigation estimates movement from these sensors; pedestrian dead reckoning (PDR) estimates a person's changing position from walking motion. Both accumulate error without useful external constraints.

The project contains a conventional inertial navigation baseline and a RoNIN-based walking stream. RoNIN is a learned inertial motion estimator. The current indoor navigation screen already consumes the walking stream, rather than directly integrating the raw INS baseline. The proposal reuses that existing output. [RoNIN project and paper](https://ronin.cs.sfu.ca/)

The requested product split is:

- **Walk / main page:** retain the current Druva walking engine and behavior.
- **Navigation screen:** introduce a separate Druva Nav estimator that combines existing motion with optional GPS and map-based correction/recovery.

Do not feed navigation corrections back into the original walking engine, replace its model weights, or change its distance measurements. Minimal app-shell integration for a new screen, channels, and permissions is expected.

The first pilot is a single-floor, geographically calibrated map with an outdoor/open-sky walking section where GPS can be tested, followed by weak-GPS and doorway transitions. Multi-floor inference and background navigation are outside this first pilot. The local map and deployed models should operate on the phone without a cloud inference dependency.

**2. The problem being solved**

The reported failure is that the navigation marker stops beside a door after a small position or heading error, then asks the user to identify their location again.

Code inspection found that current guidance propagates one position and rejects movements that cross map walls. Around 0.9 m of accumulated rejected motion can set an anchor-required flag, after which position updates stop. Alignment loss and sensor gaps can also require reanchoring. This is consistent with the complaint; identifying the cause of a particular walk requires a recorded trace. The destination is retained by the existing reanchor logic, but navigation continuity is interrupted.

The target behavior is to keep the session and destination, retain multiple plausible locations, reconsider recent motion when necessary, and request a small targeted confirmation only when observations cannot resolve ambiguity. Do not promise uninterrupted accurate guidance through genuinely unobservable situations.

**3. UI plan**

| Screen or element | Required behavior |
|---|---|
| Main Walk page | Existing walking trace, metrics, and controls remain on the current engine. |
| Navigation setup | Select map and destination; show start-position/alignment readiness and the two assistance settings before Start. Offer manual initialization when automatic initialization is unavailable. A GPS position alone does not establish stationary heading. |
| Active navigation | Preserve the map-first layout: turn instruction above, route and navigation marker in the center, destination/trip summary below. Keep recenter, Assists, and manual location correction reachable while walking. |
| Assists sheet | Two independent switches: **GPS assist** and **Geographic recovery + RL**. Each has plain-language help and its current effective status. Pre-start and live controls share one settings store. |
| Position display | One main marker for the selected plausible mode, with an uncertainty area. If separated locations remain plausible, represent that ambiguity rather than averaging through a wall. Distinguish phone pointing from travel direction when both are displayed. |
| Recovery experience | Keep the destination visible. Show “Refining location” while recovering; continue instructions only when plausible locations agree. For unresolved alternatives, ask “Which doorway did you pass?” with useful map choices. Manual correction becomes a new localization anchor within the existing session. |
| Diagnostics | Optional original Druva trail, corrected navigation trail, GPS fixes/accuracy, correction history, and source/model status. Keep particle counts and ML details out of routine guidance. |

Use the current app's dark map surface, mint position/route accents, turn banner, and bottom trip strip as the visual starting point. Color must be accompanied by text or shape. Controls need readable labels, screen-reader states, and touch targets suitable for walking. Avoid frequent notices or constantly moving interface elements.

The normal screen should contain a compact effective-status row, such as “GPS weak · Map recovery active.” Show “Position refined” briefly for a meaningful correction. A correction must not be counted as distance walked. Make ETA approximate or unavailable while route progress is uncertain.

The switch value and runtime status are different:

- **GPS:** Off; Waiting for fix; Active; Weak; Approximate location; Permission needed; Location services off; Map reference missing.
- **Recovery:** Off; Ready; Recovering; Multiple locations possible. Separately disclose the controller as Standard recovery, RL active, or Standard recovery with RL unavailable/paused.

For example, “On · Waiting for GPS” is legitimate; “GPS active” is not legitimate before a usable fix is being applied. With recovery On and no model, show “Standard recovery · RL unavailable.” The combined recovery switch enables the available recovery capability; it does not imply that a trained model exists.

Proposed first-run preferences: GPS Off until the user enables it; geographic recovery On with standard recovery available. Remember preferences, then recompute availability each session. The UI concept may show GPS On to demonstrate its controls; that is not the proposed first-run default.

**4. Exact switch semantics**

Here, “geographic recovery” means map-based localization and recovery. It can work on a local metric floor plan without GPS. GPS fusion additionally requires a valid geographic reference for that map.

| GPS assist | Geographic recovery + RL | Future localization processing |
|---|---|---|
| Off | Off | Existing Druva motion propagated in the last established map frame. No new GPS or map corrections. |
| On | Off | Motion plus usable GPS corrections. No map-based localization correction or recent-path recovery. |
| Off | On | Motion plus map constraints and recovery, using RL only when validated and available. |
| On | On | Motion, usable GPS, map constraints, and recovery; eligible RL controls bounded recovery settings. |

In every mode, the map and route planner remain available. Routing still respects walls even when map-based localization correction is off. If an unaided position becomes implausible, expose uncertainty and withhold unsupported instructions rather than silently discarding all subsequent motion.

Switching Off stops future processing. It preserves the accepted position, destination, session, and earlier corrections. GPS Off removes the location listener and invalidates queued fixes. Recovery Off cancels recovery/RL work and prevents late results from committing. Use session IDs and settings-generation counters for asynchronous results. Both switches Off after earlier corrections is not an untouched benchmark baseline; evaluation needs a separate original trajectory from the same start.

**5. Technical architecture and boundaries**

```text
Existing Druva walking stream -> motion adapter -----------+
                                                          |
Android GPS -> quality checks -> geographic adapter -------+-> Navigation estimator
                                                          |      |
Metric map -> walkable geometry and doorway connectivity --+      +-> Recent-history recovery
                                                                 |          ^
                                                                 |   Standard / trained RL controller
                                                                 v
                                                   Pose hypotheses + uncertainty
                                                                 |
                                                   Guidance and rerouting -> UI

Destination is input to guidance, not evidence of the user's actual location.
```

Use one native motion subscription and distribute immutable observations. The current native walking stream replaces an existing session on another listen, so starting independent subscriptions is not a valid comparison strategy. Navigation corrections stay in the new estimator.

The proposed implementation consists of a navigation-only Kotlin GPS lifecycle/permission component, a Flutter channel adapter, a geographic adapter, a numerical particle localizer, a recovery controller, an optional RL policy runner, and a guidance adapter. Run substantial numerical work away from the UI thread, initially considering a Dart isolate and profiling on the target phone. Flutter receives compact immutable estimates, not the entire particle cloud at every update.

Important contracts:

- `MotionObservation`: timestamp interval, velocity/displacement, coordinate frame, epoch, validity/quality, and separate phone/body headings where available. Estimate uncertainty from replay data; the current live stream does not supply calibrated covariance.
- `GpsObservation`: monotonic fix timestamp, latitude/longitude, horizontal accuracy, available speed/course accuracy, and provider metadata.
- `NavSettings`: the two requested booleans.
- `NavEstimate`: time, map/floor identity, representative pose, alternative-mode confidence, uncertainty/quality, source status, recovery state, correction event, and settings generation.

The new guidance adapter consumes `NavEstimate`; it must not integrate the same velocity a second time. Keep session state, route state, and localization quality separate so an uncertain position does not erase the trip.

**6. Localization and GPS implementation**

Start with particle hypotheses `(x, y, headingOffset, logDistanceScale, region)`. Existing motion advances each candidate. Persistent heading/scale hypotheses account for drift. Enabled map constraints evaluate the actual movement segment and legal door connectivity. Preserve plausible off-route movements; the planned route is not a localization constraint.

GPS contributes a quality-weighted position likelihood. Use an explicit Android GPS-provider stream for the controlled pilot and record provider details; later provider choices can be compared on equivalent data. Validate permissions, freshness, reported uncertainty, and large disagreements. Apply delayed fixes at their measurement time using a bounded history, then replay to the present; reject fixes outside the supported history and avoid applying any fix twice.

Read `calibration.geographic` from the map JSON. Convert WGS84 coordinates to local east/north metres, then invert the exported rotation/translation to map `x,y`. The inspected railway map contains usable geographic metadata; the inspected courtyard sample does not. Geographic conversion was checked against exported control-point residuals, but real GPS accuracy has not been measured. Avoid treating map-fit residuals as a GPS performance result.

GPS course can constrain the motion-frame heading after informative movement. It is not phone orientation, and stationary coordinate jitter must not initialize yaw. Keep true north, magnetic north, map axes, and motion-frame axes explicit. Android reports horizontal accuracy as a 68% radius; an implementation must not silently treat it as a per-axis Gaussian standard deviation. [Android Location reference](https://developer.android.com/reference/android/location/Location)

Include uncertainty from map registration and temporally correlated GPS/motion errors. Overlapping RoNIN windows are not independent measurements. Use robust observation likelihoods and a documented outlier/relocalization policy instead of blindly snapping to each fix.

At a suspected missed door, revisit a short motion buffer and explore bounded heading/scale alternatives through legal connections. Account for map-conditioned proposal probabilities. Cluster different room/path modes and select a credible mode for display; an arithmetic average can put the user inside a wall. Keep a standard recovery path for particle collapse and degraded inputs. A real sensor outage must remain an unknown-motion interval, not fabricated measured movement.

**7. RL research plan**

RL is an optional learned controller of the filter/recovery process. It is trained before deployment, then used for on-device inference. Regular navigation does not automatically retrain the model. No trained Druva recovery policy exists today.

| RL component | Proposed definition for review |
|---|---|
| Observation | Motion quality, turn evidence, heading/scale uncertainty, particle spread, surviving probability mass, effective sample size, ancestry diversity, local door/corridor geometry, and GPS quality/availability. Ground truth is excluded from runtime observations. |
| Actions | Choose among bounded heading/scale noise settings, particle rejuvenation effort, and a finite recovery-history horizon. Start with a small discrete action set. |
| Reward | Improve reference position and correct room/door identification; penalize confidently wrong instructions, unrecovered tracking loss, excessive correction oscillation, and computation. Include a cost for unnecessary user confirmation without rewarding silence when uncertain. |
| Guardrails | Actions cannot change map connectivity, enable a disabled source, bypass user settings, or directly assign an arbitrary absolute position. |
| Deployment | A small policy model with versioned inputs, normalization, and action meanings. Choose the export/runtime after measuring compatibility and latency on the target Android device. Standard recovery remains available when the policy is missing, incompatible, failing, or rejected by validity checks. |

Train in a simulator/replay environment where actions change the estimator while the measured walk remains fixed. Use varied maps, realistic heading/scale errors, phone carrying modes, GPS outages/outliers, pauses, reversals, and timing gaps. Combine simulation with independently referenced real walks. Sparse manually marked checkpoints need explicit uncertainty and must not be represented as perfectly known continuous trajectories.

Split whole walks, people, devices, and buildings between training and evaluation where data permits. Do not leak adjacent windows of the same walk across splits. Reward may use reference truth during training; inference cannot. A walkable predicted path alone is not a sufficient reward because several wrong locations may all be walkable.

The supplied PFR paper, *Particle Filter Reinforcement via Context-Sensing for Smartphone-Based Pedestrian Dead Reckoning* (Shao et al., IEEE Communications Letters, 2021), motivates learning how broadly a particle filter explores directions. Our additional recovery actions are proposed extensions that require their own evaluation. HuMoLiRe is a separate map-aided PDR/particle-filter reference, not the PFR implementation or a drop-in Android engine. [HuMoLiRe author repository](https://github.com/anisghaoui/humolire)

Choose an RL algorithm after defining the observation/action spaces and reference-data pipeline. Compare the learned controller against fixed and adaptive deterministic controllers using the same motion inputs, maps, and compute budget. RL is shipped only if it improves held-out navigation outcomes. Gaussian process regression (GPR), magnetic fingerprints, and replacement inertial models remain separate later experiments rather than initial dependencies.

**8. Delivery order and evaluation**

1. **Capture and contracts:** add navigation recording, map/geographic adapters, time/frame validation, and replay. Record the existing doorway failure with a reliable reference.
2. **Controls and GPS pilot:** implement the two settings, real source lifecycle, effective statuses, manual initialization, and motion/GPS fusion on the single-floor outdoor pilot. Test permission denial, approximate location, missing geographic metadata, stale fixes, and toggle callbacks in flight.
3. **Map recovery:** implement multiple hypotheses, doorway topology, recent-history recovery, confidence-aware guidance, and targeted confirmation. Validate all four switch combinations before adding a trained controller.
4. **RL experiment:** train offline, compare against standard recovery, and verify model-unavailable and failed-policy fallbacks. Release a policy only after measurable benefit on held-out real walks.

Compare unchanged Druva motion, motion+GPS, motion+map recovery, the combined non-RL engine, and the combined engine with RL. Include missed doors, wrong turns, adjacent corridors, reversals, stationary phone rotation, carrying changes, GPS jumps/outages, and sensor interruptions.

Primary metrics: correct doorway/region, confidently wrong instructions, tracking-loss frequency, recovery success and time, and manual corrections per route. Also measure live position error, uncertainty calibration, latency, UI responsiveness, energy, and memory. Report online performance separately from retrospective corrected traces. Agree numeric release thresholds after collecting a representative baseline; no accuracy gain or runtime target has yet been demonstrated.

**9. Requested contribution from the reviewer**

For UI: produce navigation setup, active guidance, the Assists sheet, weak/unavailable-GPS states, recovery/ambiguous-location states, targeted correction, and optional diagnostics. Review whether the requested label “Geographic recovery + RL” is understandable; keep the two independent capabilities and explicit standard-versus-RL status even if wording improves.

For RL/localization: review state observability, map uncertainty, reference-data collection, the action set, reward failure modes, model size/runtime, evaluation splits, and whether RL adds enough value over an adaptive filter. Identify the minimum evidence needed to justify shipping it.

The desired result is a navigation layer that can recover from modest walking drift while preserving the trip, with honest uncertainty and reversible user controls. The current Druva walking engine remains the stable foundation.
