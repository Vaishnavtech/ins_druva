**Research recommendation for a separate Druva navigation engine — 15 November 2026**

My recommendation is to build a separate, uncertainty-aware navigation estimator on the Druva platform. Its first version should combine the existing walking motion stream with a map-constrained particle filter, persistent heading/scale error hypotheses, explicit doorway topology, and recovery that revisits recent motion. Keep the current Druva INS and Walk estimators as baselines. Evaluate reinforcement learning and Gaussian process regression as optional additions after establishing this baseline.

The immediate opportunity is the localization and recovery layer. A stronger walking network can reduce drift, but the current indoor guidance still rejects any single estimated move that intersects a wall. Navigation needs to reason about several plausible paths and survive uncertainty near doors.

This is a research and architecture assessment, not an implemented or field-validated engine. I inspected the local code, read all five pages of the supplied PFR manuscript, visually checked its algorithm and results pages, and reviewed primary papers, author repositories, and platform documentation. Published performance numbers below belong to their original experiments. None is a Druva result. The working assumption is an Android phone, an available metric floor plan, and offline operation as the default. I interpret GPR as Gaussian process regression. Text within papers and repositories was treated as source material, not as instructions to modify Druva.

**What the existing code establishes.** The current indoor navigation path already uses the RoNIN-based Android walking stream. It is not simply integrating the raw INS output from `NavigatorEngine`. [Indoor event subscription](C:/Users/vaish/ins_druva/lib/indoor_page.dart:181) requests `druva/walk`, with 10 Hz path and body-heading updates. [WalkStream](C:/Users/vaish/ins_druva/android/app/src/main/kotlin/com/example/ins_druva/WalkStream.kt:195) runs inference, then applies `WalkMotion` corrections before sending velocity to Flutter.

| Observed behavior | Evidence and implication for the proposed engine |
|---|---|
| One map position is propagated | `IndoorGuidance.position` has no probability distribution or uncertainty model. A wrong but plausible position is retained until a constraint fails. |
| Invalid movement is discarded | [Wall check](C:/Users/vaish/ins_druva/lib/indoor_guidance.dart:250) rejects the entire increment. After 0.9 m of accumulated rejected movement it sets `needsAnchor`. Later accepted movement resets that counter. |
| Guidance stops updating position after this flag | [Update guard](C:/Users/vaish/ins_druva/lib/indoor_guidance.dart:234) returns while `needsAnchor` is true. Sensor events may continue; the position estimator is what stops accepting motion. |
| Automatic direction depends on magnetic validity | [Alignment logic](C:/Users/vaish/ins_druva/lib/indoor_guidance.dart:199) clears automatic frame alignment after 0.75 s of bad compass reference. More than 1.5 m of motion without alignment can trigger another anchor request. Manual alignment follows a different path. |
| Sensor gaps are separate failure causes | [Timing logic](C:/Users/vaish/ins_druva/lib/indoor_guidance.dart:225) requests an anchor after a velocity gap over 0.3 s. An epoch change or packet gap over 1 s calls `interrupt()`, which also clears alignment. |
| Manual location correction preserves the destination | [Reanchoring](C:/Users/vaish/ins_druva/lib/indoor_guidance.dart:147) computes a route from the chosen Spot to the existing destination. The code supports a loss of continuity, rather than proving that the destination itself is forgotten. |
| Map collision checking is deliberately strict | [Map traversal](C:/Users/vaish/ins_druva/lib/indoor_map.dart:198) checks the connected triangle path, not just whether endpoints are inside walkable space. This is necessary to avoid passing through walls between parallel corridors. |

This is a code-supported explanation consistent with the reported door-side stall. Without a recorded failure and surveyed ground truth, I cannot identify whether that particular event started from yaw drift, distance scale, model latency, map registration, a sensor gap, or a combination.

The sample map includes 1.25–1.9 m door widths. As a geometric illustration, 10 m of travel with a constant 5-degree direction error gives about 0.87 m of lateral displacement error; 15 m at 3 degrees gives about 0.79 m. Either is large relative to a narrow door. These are calculations, not measurements from a Druva walk. Raising the 0.9 m threshold would postpone the prompt while leaving rejected motion unaccounted for.

Several useful foundations already exist: local model execution, synchronized sensor capture, raw and adjusted velocity fields in recorded traces, separate phone and body headings, exported metric maps, and replay utilities. The current walk model consumes 200 samples at 200 Hz, producing overlapping predictions. [WalkModels](C:/Users/vaish/ins_druva/android/app/src/main/kotlin/com/example/ins_druva/WalkModels.kt:62) and [the replay tool](C:/Users/vaish/ins_druva/tool/replay_walk_trace.py:48) provide practical starting points for isolated experiments.

**What the supplied PFR paper actually contributes.** The manuscript is *Particle Filter Reinforcement via Context-Sensing for Smartphone-Based Pedestrian Dead Reckoning*, by Shao and colleagues, published in IEEE Communications Letters in 2021. The [CNR publication record](https://openportal.isti.cnr.it/doc?id=people______%3A%3Abb6f7b90caaa91bfb43c2b69003b11e0) verifies the publication and DOI. The detailed assessment here uses the supplied [local manuscript](C:/Users/vaish/Downloads/prod_457976-doc_177854.pdf), particularly pages 2–5.

PFR sits above step-based PDR. At each detected step, the filter moves particles using step length and a sampled direction. Particles entering unreachable map regions are removed, and survivors are resampled. A small policy network observes a particle-density image and a local walkability image. It chooses the direction dispersion for the next update. Training uses ground-truth positions to reward keeping particles near the true person, and penalizes complete tracking loss.

The reported setup uses 1,000 particles, a 121 × 121 pixel observation window representing about 10.13 m per side, and four direction standard-deviation choices: 1, 20, 40, and 60 degrees. The network changes how broadly the filter explores possible directions. It does not directly learn a universally accurate trajectory, supply a new absolute location measurement, or remove the need for a motion estimator.

The experiment involved seven volunteers in an office environment, holding the phone pointing in their walking direction. More than 1,000 user-entered ground-truth points were expanded into approximately 300,000 samples. The west portion of the testbed supplied training and known-area testing; the east portion supplied unseen-area testing. An unseen part of this testbed is a weaker generalization test than an entirely new building, device, and phone-carrying style. The authors report over 20% improvement at the 80th-percentile error comparison. That is neither 80% positioning accuracy nor a guaranteed 20% gain for Druva.

Its most useful lesson is adaptive uncertainty: tightly concentrated particles may all miss the true door, while excessively dispersed particles lose useful precision. This principle can first be implemented with a transparent adaptive rule and calibrated noise. An RL policy becomes worthwhile if it improves held-out navigation outcomes beyond that rule.

Replacing PFR's step displacement with RoNIN displacement is architecturally plausible. Reusing a policy unchanged is not established: RoNIN has different temporal correlation, carry-mode errors, update cadence, and signed motion. A compatible PFR-style controller would need to be trained and evaluated with the actual new motion interface. I did not verify an official released PFR checkpoint or runnable author implementation in this search.

**HuMoLiRe is a useful reference with a different identity.** [The author repository](https://github.com/anisghaoui/humolire) accompanies *Human Motion Likelihood Representation Map-Aided PDR Particle Filter*, IEEE Sensors Journal 23(1), 484–494, 2023, DOI 10.1109/JSEN.2022.3222639. It is not the PFR codebase. It provides Python PDR, map handling, particles, regeneration, and data, and states a CC BY 4.0 license. Its dependency list and entry points describe a research implementation rather than an Android library.

I inspected [ParticleFilter.py](https://github.com/anisghaoui/humolire/blob/main/humolire/PDR/ParticleFilter.py). Its update accepts step length and heading, filters wall-crossing particles, and supports regeneration from survivors. When the particle count reaches zero, it prints a warning and returns. Its representative position uses a weighted average, which the proposed Druva design should replace with a topology-aware mode estimate where multiple rooms remain plausible. This inspection did not include running its benchmarks. My recommendation is to use it as an algorithm and replay reference, then implement a bounded recovery strategy in the separate engine.

**The wider research changes which components deserve priority.** These are complementary research directions, not a single comparable accuracy leaderboard. Hardware placement, ground truth, map availability, trajectory length, alignment, and real-time versus retrospective evaluation differ.

| Work | Relevant evidence | Decision for Druva |
|---|---|---|
| [IONet, AAAI 2018](https://arxiv.org/abs/1802.02209) | Learns motion from windows of inertial data to address integration drift. | Foundational motion-estimation reference; not a complete map navigation solution. |
| [RoNIN, ICRA 2020](https://ronin.cs.sfu.ca/) and [code](https://github.com/Sachini/ronin) | Evaluates ResNet, LSTM, and TCN motion models; its dataset separates freely carried phone motion from body trajectory. | Keep the installed ResNet as the first controlled baseline. Do not replace signed travel direction with body-facing direction. |
| [TLIO](https://cathias.github.io/TLIO/) and [code](https://github.com/CathIAS/TLIO) | Predicts displacement and uncertainty and fuses them in an EKF estimating pose, velocity, and sensor biases. The original training uses a headset. | Borrow uncertainty modeling and temporal-estimation ideas. Phone-domain retraining and validation are required before treating it as a replacement. |
| [Vector Graph Assisted PDR, 2015](https://www.mdpi.com/1424-8220/15/3/5032) | Uses vector-map constraints and particles that include step-length and heading parameters. | Supports estimating persistent motion errors rather than only scattering position samples. |
| [Backtracking PF with floor detection, 2021](https://www.mdpi.com/1424-8220/21/13/4565) | Combines PDR, maps, Wi-Fi, clustering, and backtracking. Reported clustered median error is 3.0 m online versus 1.3 m in batch. | Recent-history correction is valuable, but retrospective accuracy must not be advertised as live guidance accuracy. The complete system also uses Wi-Fi and barometry. |
| [Learnable Spatio-Temporal Map Embeddings, IROS 2022](https://klabcmu.github.io/learned-map-prior/) and [code](https://github.com/KlabCMU/learned-map-prior) | Learns a map-and-motion prior used in a particle filter; reports improvement in its experiments. | A particularly relevant later alternative to hand-designed map likelihoods, without requiring RL as the learning method. |
| [IMUNet, IEEE TIM 2024](https://doi.org/10.1109/tim.2024.3381717) and [code](https://github.com/BehnamZeinali/IMUNet) | Targets efficient inertial regression on edge devices; provides Android-related implementation resources. | Candidate when measured phone latency or energy becomes the bottleneck. Replacing the network alone does not fix wall stalls. |
| [EqNIO, ICLR 2025](https://proceedings.iclr.cc/paper_files/paper/2025/hash/6554c4151c2ccbd36da2d55c015b2039-Abstract-Conference.html) and [code](https://github.com/RoyinaJayanth/EqNIO) | Uses equivariant frame handling for displacement and covariance, demonstrated with TLIO and RoNIN architectures. | Strong candidate for a later orientation-generalization experiment. It does not identify an otherwise ambiguous room by itself. |
| [M2EIT, ICCV 2025](https://openaccess.thecvf.com/content/ICCV2025/html/Li_M2EIT_Multi-Domain_Mixture_of_Experts_for_Robust_Neural_Inertial_Tracking_ICCV_2025_paper.html) | Combines spatial, temporal, and wavelet frequency experts for inertial tracking. | Research comparator after a map-aware baseline exists. Verify causal use, exportability, latency, and available weights before selection. |
| [UMLoc, Sensors 2026](https://pmc.ncbi.nlm.nih.gov/articles/PMC13030441/) and [code](https://github.com/m9alharbi/umloc) | Combines quantile uncertainty with map-conditioned generative trajectory prediction. Its own dataset reports 1.36 m ATE with maps versus 2.33 m without them. | Promising end-to-end comparator, not the first deployment. The reported GPU setup does not establish Android latency. The repository README still describes pretrained details as forthcoming. |
| [RoNIN + PF + GNSS, 2026 preprint](https://arxiv.org/abs/2601.22406) | Uses RoNIN with particle filtering and map priors on six urban walking routes. | Direct precedent for combining these component types; outdoor results are not evidence of indoor doorway reliability. |
| [Magnetic GP SLAM, 2022](https://arxiv.org/abs/2203.15866) | Uses motion and Gaussian-process magnetic maps in a Rao–Blackwellized PF, with a foot-mounted ZUPT estimator. | Supports GPR for magnetic-field observations. Foot-mounted performance cannot be transferred directly to a handheld phone. |
| [Map-constraint tolerance study, 2026](https://www.mdpi.com/1424-8220/26/11/3500) | A Movella DOT running-track experiment finds that tighter feasible boundaries can reduce accuracy. | Useful warning against overconfident map constraints. Its roughly 8 m tolerance is specific to that experiment and unsuitable as a doorway tolerance. |

**The proposed engine should have three separately testable responsibilities.** Motion estimates what changed since the last instant; localization estimates where that motion fits on the floor; guidance chooses an instruction that remains appropriate under the current uncertainty. A planned route is a destination-dependent suggestion, not a sensor measurement proving where the person walked.

```mermaid
flowchart TD
  A[Existing Druva walking stream or recorded trace] --> B[Motion adapter and quality model]
  B --> C[Particle localization with yaw and scale hypotheses]
  M[Metric map, connectivity, doors, geometry uncertainty] --> C
  O[Optional independent landmark or ranging observation] --> C
  C --> D[Recent-history recovery and mode selection]
  D --> E[Position hypotheses, uncertainty and tracking state]
  E --> F[Navigation guidance and rerouting]
  T[Destination] --> F
  D --> C
```

For the first prototype, make motion input explicit: timestamp interval, displacement or velocity, frame identity, epoch, source, and quality. Carry phone pointing, body facing, and travel course as separate quantities. The existing live packet has adjusted velocity and heading metadata, but not a calibrated covariance or raw neural velocity. Recorded captures do contain raw and adjusted velocity. Therefore, begin with offline comparisons and a conservative uncertainty model; do not pretend the current packet already provides all proposed fields.

Use one sensor subscription and distribute immutable observations to experiments. [WalkStream.onListen](C:/Users/vaish/ins_druva/android/app/src/main/kotlin/com/example/ins_druva/WalkStream.kt:23) cancels the existing native session before starting another. Two independent subscriptions are not a valid way to shadow two estimators. Existing indoor subscription options also omit `captureId`; a new experiment recorder should explicitly save its input packets and map/alignment state.

An initial particle state could be `(x, y, yawOffset, logScale, region, motionMode)`. This is a proposed design, not a requirement from a cited paper. A simplified update is:

```text
position[i,t+1] = position[i,t]
                + exp(logScale[i,t]) * R(yawOffset[i,t]) * motionDelta[t]
                + motionNoise[i,t]

yawOffset[i,t+1] = yawOffset[i,t] + slowYawNoise[i,t]
logScale[i,t+1] = logScale[i,t] + slowScaleNoise[i,t]
```

Define `R` consistently with the coordinate convention; the current map uses x-right/y-up and clockwise bearings from map-up. Test the transform with known straight walks and turns. Scale and heading offset should persist over time, because many errors are systematic. Independently randomizing a direction on every update can keep particles alive without learning the underlying drift. Initially keep velocity-bias states out unless residual analysis shows they are needed; every extra latent variable makes localization harder.

Estimate uncertainty using surveyed replay residuals, distinguishing along-travel and cross-travel errors, turning, low speed, different carrying modes, gaps, and compass changes. A small ensemble or a learned covariance head is a later option. Confidence must be calibrated against held-out error, including cases where all particles confidently occupy the wrong corridor.

RoNIN predictions from overlapping one-second windows are correlated. A 10 Hz prediction stream is not ten independent position measurements every second. Step estimates and body-heading predictions derived from the same IMU are also correlated with RoNIN. Prefer a mixture or a gated choice of motion models initially; do not multiply all their likelihoods as though they were independent confirmations. A stronger filter should account for residual autocorrelation or use conservative uncertainty inflation supported by replay data.

Keep a continuous local heading reference when magnetic heading becomes unreliable. Android's [game rotation vector documentation](https://developer.android.com/develop/sensors-and-location/sensors/sensors_position) explicitly notes that it excludes the magnetic field and has a drifting yaw reference. In the new engine, estimate the local-to-map yaw offset and increase its uncertainty through compass outages. Reliable magnetic information can be an optional correction, with innovation checks. An abrupt reference change must create an explicit transform or a discontinuity; silently switching orientation sources corrupts the motion frame. A backend also cannot fully repair an orientation jump that already distorted the neural network's input window, so raw-sensor replay is needed to assess that failure.

**Doorway recovery needs an explicit model.** Maintain both continuous walkable geometry and a graph of regions connected through legal portals. Existing door features and triangle adjacency are useful inputs, but semantic region membership and doorway associations should be compiled in a separate map adapter. Do not change the v1 map parser to require a new format during research.

For each motion increment, check the whole path through connected walkable space. Preserve hard topology for known solid barriers. Model surveyed uncertainty in doorway position, map scale/registration, and traversable boundaries separately. A small coordinate error is different from permission to cross any wall. A global wall dilation can accidentally join parallel corridors and should not be the recovery mechanism.

Particles near a door should represent several possibilities: still approaching, crossing the portal now, already beyond it, or walking past it. Retain these possibilities while subsequent motion is compatible with more than one. Avoid treating a route instruction to turn as an observed turn, and avoid treating a phone rotation as proof that the body turned.

When valid probability mass collapses, use a bounded recovery sequence:

1. Keep the last viable belief and the recent motion buffer; preserve the destination and session.
2. Revisit an earlier state before the suspected missed crossing, widening yaw, scale, or local registration hypotheses within physically justified limits.
3. Replay that history through connected nearby portal sequences. Prefer candidates supported by travel distance and motion shape, including the possibility that the walker ignored the planned route.
4. Evaluate the recovered hypotheses with the same observation model. If map-conditioned proposals are used, account for their sampling probabilities or clearly describe the result as a heuristic rather than calibrated Bayesian inference.
5. Retain multiple plausible outcomes. Seek an independent landmark or a focused confirmation only if the alternatives remain consequentially different.

Simply duplicating surviving particles cannot recover a doorway hypothesis that was entirely removed. Effective sample size is also insufficient on its own: equally weighted particles can all be wrong. Monitor surviving mass, unique ancestry, region diversity, heading/scale plausibility, and consistency of recent motion in addition to effective sample size.

For live output, choose a representative path from a dominant connected mode, with hysteresis. A global average of particles in two rooms can fall inside the wall between them. Even an average inside a single concave region may be invalid, so validate the displayed representative or use a medoid/MAP trajectory. Preserve separate mode probabilities rather than hiding all uncertainty in one covariance ellipse.

A short fixed-lag history is a reasonable first experiment: for example, compare 3, 5, and 10 seconds. Those values are starting hypotheses, not proven optimal settings. Later measurements may revise recent positions while the system continues producing a current provisional estimate. [GTSAM's fixed-lag smoother](https://borglab.github.io/gtsam/fixedlagsmoother/) is one possible reference implementation for continuous optimization. A factor graph alone does not solve the discrete choice between two similar doors; retain a PF or other multiple-hypothesis layer for those choices. Do not apply the same map evidence twice through both layers as independent information.

Consider a hypothetical 1.25 m door approached with 0.7 m lateral estimation error. Today's single estimate can hit the wall and stop. A distributed belief may already contain a portal-compatible path. If not, revisiting the preceding approach can recover a slightly different yaw/scale interpretation that passes through the real doorway. Subsequent travel can favor that interpretation. This remains inference from motion and map geometry: the system has not sensed the door crossing directly. With two equally plausible doors, it should preserve ambiguity until more evidence arrives.

**Navigation continuity should depend on decision confidence.** Use separate tracking states such as tracking, uncertain, recovering, and needs-reference. While the position is uncertain, retain the route context and continue collecting motion. Issue a maneuver if the credible hypotheses agree on it; defer a door-specific instruction if they disagree. A concentrated but unsupported wrong-room estimate is worse than an honest uncertainty indicator.

The UI can say that it is refining location without restarting navigation. If assistance is needed, a small question such as confirming whether a specific doorway was passed is more useful than asking the person to choose a new starting Spot. A confirmed observation should update the belief and recent history. It should not create a new destination or erase the original motion record.

Keep raw walking distance, corrected path length, and route progress as separate metrics. When smoothing revises a position, the displacement of that correction is not additional walking. Reversals and sidesteps must remain possible; body-facing direction should not force velocity to point forward. Map-derived arrival should also depend on region/portal confidence, not just Euclidean distance to a target across a wall.

**RL has a focused possible role.** Start by comparing a fixed-noise PF with an adaptive rule using turn rate, motion quality, particle survival, and map context. Then consider a PFR-style policy choosing bounded uncertainty scales, resampling/rejuvenation settings, or the recovery search budget. Require performance on held-out buildings, users, devices, and carry modes. Training on random windows from the same walk leaks near-identical motion across splits.

The reward should use independent ground truth and navigation outcomes: correct region/door, recovery, position error, excessive prompts, and computation. Particle survival alone rewards staying alive in the wrong corridor. A policy should not learn that progress toward the destination proves localization correctness. If real deployment has no ground truth, it does not magically acquire PFR's training reward through ordinary use. Train offline with real labeled traces and carefully randomized simulation; check the simulation-to-phone gap explicitly.

**GPR can help only with a defined prediction target.** A Gaussian process is a regression method, not an independent positioning sensor. Three plausible uses are a small supervised residual model for distance/yaw error, a magnetic-field fingerprint model, or a Wi-Fi signal map. The magnetic SLAM work above provides a concrete example of the second use. For magnetic matching, a location-associated anomaly can be useful even when magnetic north is unreliable, but phone pose, sensor calibration, height, environmental changes, and repeated similar signatures matter.

For a residual GP, use trusted training labels and a low-dimensional context, evaluate sparse/local approximations on the device, and fall back when the input is outside training support. Do not learn corrections from a map-snapped trajectory as if it were verified ground truth. That would teach the model to reproduce its own mistakes. A continuous-time GP motion prior in radar or visual odometry is a different use of GPs and does not supply a ready solution for phone-only global drift.

**Additional observations may produce a larger practical gain than a more complex motion network.** The preference ordering below is my engineering judgment for this app; it is conditional on deployment constraints.

| Option | What it adds | Main limit and suggested use |
|---|---|---|
| Step-based PDR fallback | Low-cost alternative motion proposal during regular gait | Needs travel heading and calibrated stride; share uncertainty with IMU-derived RoNIN rather than treating it as independent. |
| EKF/UKF or invariant filtering | Efficient estimation of continuous motion and bias states | A single Gaussian cannot represent several disconnected room hypotheses; useful inside a mode or as a front end. |
| Topological HMM/Viterbi | Reasons about region sequences and possible transitions | Useful companion to metric localization; a corridor centerline alone is restrictive in open lobbies. |
| QR, NFC, or explicit landmark confirmation | Independent, known map location | Interaction or installed landmarks required. Sparse reference points can be a practical pilot option. A point alone does not necessarily determine yaw. |
| Camera VIO or occasional visual relocalization | Visual motion and potentially a recognized place | Requires an exposed camera and suitable scene. [ARCore](https://developers.google.com/ar/develop/fundamentals) combines vision and IMU; local VIO still needs alignment to the floor map. Treat recognized-door identity as uncertain until verified. |
| Wi-Fi RTT | Range observations to compatible access points | [Android RTT](https://developer.android.com/develop/connectivity/wifi/wifi-rtt) requires compatible hardware; absolute positioning also needs AP locations and useful geometry. It is distinct from RSS fingerprinting. |
| Wi-Fi/BLE RSS fingerprints | Coarse room or corridor discrimination | Requires a usable signal map and site/device validation; environmental changes can degrade it. Useful for rejecting an incorrect room hypothesis. |
| UWB | Precise relative ranging where available | [Android UWB](https://developer.android.com/develop/connectivity/uwb) needs supported devices and peers. Map positioning requires anchored geometry; range precision is not automatically global-position precision. |
| Barometer and floor topology | Helps detect vertical transitions | Requires barometer availability, reference management, and stairs/lift modeling. The current map parser accepts a single floor, so this is a later extension. |
| Foot-mounted IMU with ZUPT | Strong gait-related velocity constraints | Changes the hardware and wearability assumptions; excellent reference research but not a drop-in handheld-phone method. |
| Magnetic fingerprints with a GP or another model | Independent place-related sequence evidence | Useful if signatures are repeatable and surveyed; compass quality and fingerprint usefulness are separate questions. |

A fundamental limit remains: in a long featureless corridor, map boundaries constrain cross-corridor position much more strongly than progress along it. Symmetric rooms or repeated doors can support several indistinguishable histories. No RL policy, GP, or neural motion network can guarantee the correct absolute room from evidence that does not distinguish those possibilities. The product can reduce unnecessary corrections substantially, but should retain a way to obtain an occasional independent reference.

**An evaluation plan should decide the design.** First record the reported failure with a surveyed doorway and independent timestamps. Capture raw sensors, both available rotation vectors, raw and adjusted velocities, epochs, sensor gaps, initial alignment, map version, destination, rejected increments, and user corrections. Add ground-truth checkpoints with known uncertainty. ARCore can help collect development data, but its drift is not an exact reference unless checked against surveyed landmarks or a stronger reference system.

Run each recorded walk through controlled variants: current indoor guidance; RoNIN plus fixed PF; PF with persistent yaw/scale; adaptive noise; portal topology; recent-history recovery; optional learned map prior; optional RL; optional extra reference sensor. Compare raw RoNIN and existing `WalkMotion` output as separate inputs before selecting either. Changing several layers together would obscure why performance improved.

| Evaluation measure | Why it matters |
|---|---|
| Correct doorway and correct region rate | Directly tests the user's navigation problem. |
| Confident wrong-door instruction rate | Detects dangerous false certainty hidden by low average error. |
| Route completion without manual reanchor | Measures continuity; report alongside correct destination/region, not by itself. |
| Manual corrections per 100 m and per route | Captures interaction burden without favoring very short routes. |
| Recovery success, delay, and trajectory revision size | Measures whether an apparent stall can resolve without a restart. |
| Online median, 90th, and 95th percentile position error | Exposes tail errors; keep retrospective smoothed error separate. |
| Confidence coverage and wrong-mode confidence | Tests whether uncertainty is meaningful. |
| Runtime, energy, memory, thermal behavior | Establishes feasibility on the target phone instead of relying on desktop inference claims. |

Include straight corridors, closely spaced doors, parallel corridors, large lobbies, repeated loops, wrong turns, backward walking, sidesteps, phone rotations without body turns, pocket/bag/hand carry, magnetic disturbances, map offsets, missing/closed doors, and sensor interruptions. Use complete trajectories and buildings as split units. For stochastic filters, repeat seeds and report variability. Set the ground-truth origin and heading at the actual start; whole-trajectory best-fit alignment can hide the very map-registration error that causes a doorway miss.

Select release thresholds from the intended building and guidance use, then freeze them before the final evaluation. A useful early decision rule is that recovery must reduce manual corrections without increasing confident wrong-door guidance. Suggested particle counts of 500, 1,000, and 2,000 and fixed-lag windows of 3–10 s are profiling sweeps, not accuracy promises. Benchmark geometry lookup as well as filtering: the current map query scans triangle candidates, and multiplying that operation by thousands of particles may require a separate spatial index.

**A staged implementation can preserve the core.** Stage one is an isolated replay prototype under a new navigation experiment package, consuming existing captures and the exported map. No production estimator changes are needed. Stage two is a shadow evaluation of the chosen new estimator using a single motion feed, with separate outputs and logs. Stage three is a separately selectable navigation engine on the Druva platform, with explicit confidence and recovery behavior. Optional learned components come only after a documented ablation shows benefit.

Use additive components such as a motion adapter, map adapter, particle localizer, recent-history recovery, and belief-aware guidance. Keep the existing `NavigatorEngine`, RoNIN assets, `WalkMotion`, free-walk behavior, and saved original traces intact. Version any new model and its preprocessing independently. Core independence means the new system owns its localization state; it does not quietly write corrected coordinates or revised calibration back into the old engine.

Model availability and permitted use are part of feasibility. The installed RoNIN pretrained model terms restrict use to the specified noncommercial purposes, also noted on the [author project page](https://ronin.cs.sfu.ca/). Before a commercial release, resolve the model/data permissions or use appropriately licensed training data and weights. A repository's code license does not automatically cover its dataset and checkpoints. This does not prevent the requested research comparison.

My proposed research contribution is **doorway-aware recovery for neural pedestrian navigation, with calibrated uncertainty and guidance that respects competing location hypotheses**. Combining RoNIN, a PF, and maps alone already has precedent. A stronger contribution would demonstrate fewer failed doorway transitions and fewer manual corrections on unseen buildings while controlling false certainty, latency, and battery use. That is the advancement I would pursue first on Druva.

**GPS-assisted single-floor pilot update — 16 November 2026.** The user identified geographic map calibration and asked to include GPS for outdoor orientation and correction. Inspection found a real georeferenced, single-floor export at [railway.druvamap.json](C:/Users/vaish/Downloads/railway.druvamap.json). Its `calibration.geographic` contains a WGS84 origin, planar rotation, translation in east/north metres, five control points, fit errors, and an independent check error. The bundled Courtyard map has `geographic: null`; this does not imply that the user's other maps lack geographic references.

The present app parses magnetic map-up calibration but does not consume the geographic transform. The inspected Android manifest has no coarse/fine location permissions, and no live GPS location feed was found in the app sources. Geographic coordinates in an exported map describe its location on Earth; live phone GPS observations are an additional input that must be implemented separately.

I numerically checked the railway transform using WGS84 geodetic-to-ECEF conversion followed by a local east/north/up rotation at the exported origin (zero ellipsoidal height for both origin and controls). With exported rotation `(c, s)` and translation `(te, tn)`, the compatible interpretation is:

```text
east  = c*x - s*y + te
north = s*x + c*y + tn

x =  c*(east-te) + s*(north-tn)
y = -s*(east-te) + c*(north-tn)
```

Map coordinates are already metres; do not multiply them by `metresPerDrawingUnit` again. The rotation has unit norm, and forward/inverse round trips passed for all five controls. The first four controls reproduce the recorded approximately 0.786 m fit RMS and 1.023 m maximum residual; the fifth reproduces the approximately 0.456 m independent check. This establishes the coordinate interpretation, not independent surveying accuracy or live GNSS performance. A simple spherical conversion gave different residuals, so the pilot should use the verified ellipsoidal conversion consistently.

The geographic transform implies map-up at approximately 80.031 degrees clockwise from true north; the separately stored magnetic map-up is approximately 79.064 degrees. These reference frames must not be mixed. GPS-derived displacement aligns travel to the geographic frame; it does not measure the phone's facing direction. Android documents bearing as direction of travel, provides optional bearing uncertainty, and reports horizontal accuracy as a 68% confidence radius. Use monotonic fix timestamps to align corrections with the motion history. [Android Location documentation](https://developer.android.com/reference/android/location/Location)

The revised pilot architecture is Druva motion + GPS observation adapter + geographic map adapter + probabilistic map localization + recent-history recovery, with a bounded RL controller evaluated later. The original walking engine remains an independent source of motion observations.

1. Load the single-floor map and its verified geographic transform. Convert fresh GPS fixes into map metres. Keep the floor fixed for this pilot; do not infer floor from GPS altitude.
2. Use fresh, sufficiently informative GPS observations for initialization and subsequent probabilistic position correction. Include both GNSS uncertainty and map-registration uncertainty. Check innovations, fix age, and repeated consistency; a poor observation near a building must not force a wall crossing or an immediate jump to another region. A large discrepancy may trigger competing relocalization hypotheses instead of an unconditional correction or permanent rejection.
3. Estimate motion-frame yaw from reliable travel over a sufficiently long baseline relative to location uncertainty, or from valid bearing with adequate reported accuracy. Match GPS and Druva displacement over the same interval. Do not derive heading from noisy stationary fixes or assume travel bearing is body facing. Avoid treating course derived from the same fixes as an independent second measurement without accounting for correlation.
4. Continue inertial/map tracking through GPS outages with growing uncertainty; reassess when credible fixes return. Preserve route and session state. Compare raw Druva, GPS-only, and fused navigation on an outdoor loop with turns, stops, a phone rotation, and a partially covered section. Score independent checkpoints and return-to-start error; the same GPS observations used for fusion cannot also serve as exact ground truth.

This turn verified map conversion and updated the pilot design. No GPS acquisition or fusion code was installed, and no physical outdoor walk was performed. An ADB device check failed because the local daemon could not start, so no connected-phone or live-fix assessment was possible. A field trial still requires implementing the navigation-specific foreground location feed, runtime permission handling, and fusion, followed by recording a real walk.
