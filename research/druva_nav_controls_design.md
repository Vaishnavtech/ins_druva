**Druva Nav: technical design and assistance controls — 16 November 2026**

**Superseded:** Use [the final revised plan](druva_nav_final_plan.md). In particular, the current plan includes GPS-assisted orientation and no automatic doorway-identification prompts. The earlier controls and UI concept below are historical proposals.

This is a proposed implementation contract and UI design. The companion interactive example demonstrates control states only. It does not run localization, request location access, or contain a trained RL policy. The existing main walking engine and application source have not been changed by this design work.

The navigation screen will have two independent settings: `GPS assist` and `Geographic recovery + RL`. Here, geographic recovery means map-based localization correction and recent-path recovery; it can work on a locally calibrated floor map with GPS disabled. Only GPS-to-map conversion needs a geographic reference. The new engine consumes existing walking observations and owns its corrected state, without writing corrections into Druva Walk.

**The data pipeline.** Use one `druva/walk` subscription, decoded by a new motion adapter. Its observations drive a navigation estimator at the existing path cadence, initially 10 Hz. Preserve timestamp, epoch/frame identity, velocity, phone heading, body facing, and validity metadata. The adapter estimates displacement uncertainty from measured replay residuals. Overlapping neural predictions are correlated and must not be treated as independent position measurements.

Add a navigation-specific Android `NavigationLocation` component using `LocationManager` and the GPS provider for a controlled initial comparison. Carry fix time from `elapsedRealtimeNanos`, latitude/longitude, horizontal accuracy, speed and its accuracy if available, travel bearing and its accuracy if available, provider, and mock flag. Use a separate event channel, for example `druva/navigationLocation`, and a method channel for lifecycle and permission actions. Request location access only when the user enables GPS assistance. Android supports approximate-only permission even when precise access is requested; request coarse and fine together and expose the actual capability. Start with foreground-screen operation and release listeners on Off, navigation end, or leaving the foreground. Background navigation would require a separate lifecycle design. [Android runtime permissions](https://developer.android.com/develop/sensors-and-location/location/permissions/runtime), [LocationManager](https://developer.android.com/reference/android/location/LocationManager), [Location metadata](https://developer.android.com/reference/android/location/Location).

The navigation geographic adapter reads the original map JSON's `calibration.geographic` alongside the existing map geometry. Convert WGS84 to local ENU at the map origin, then apply the inverse exported rigid transform. Do not rescale map points that are already in metres. A local floor map without geographic calibration supports map recovery and manual alignment, but cannot use a GPS fix as a map coordinate. Reject malformed transforms with a visible reason.

For a map-to-ENU transform `e=c*x-s*y+te; n=s*x+c*y+tn`, the inverse is `x=c*(e-te)+s*(n-tn); y=-s*(e-te)+c*(n-tn)`. The separate railway-map audit already verified this interpretation. True-north and magnetic bearings need explicit frame tags. Use GPS travel over an informative baseline to constrain motion-frame yaw; never equate phone facing with travel, or infer stationary yaw from location jitter.

The initial particle state is `(x, y, yawOffset, logDistanceScale, region)`. Motion advances particles; GPS supplies a position likelihood when enabled and usable; map feasibility supplies a trajectory constraint only when geographic recovery is enabled. Persistent yaw/scale hypotheses are maintained across time. A future learned model can improve motion uncertainty without changing this interface.

In a simple Gaussian GPS model, use the residual between each particle and the converted fix. Under an explicitly isotropic Gaussian assumption, Android's 68% horizontal radius corresponds to per-axis sigma approximately `radius / 1.51`; it is not directly a per-axis standard deviation. Real multipath errors are not guaranteed Gaussian: use conservative floors, robust outlier handling, temporal correlation handling, and map-registration uncertainty. Fixes affect the estimator at their measurement time, followed by replay to the present. Do not apply the same fix twice, or separately count a course derived from those fixes as independent evidence.

When map constraints remove most plausible trajectories, recovery revisits a short motion buffer before the suspected missed portal. Explore bounded alternatives in yaw, distance scale, and legal portal sequences. Never permit arbitrary wall crossings as a recovery shortcut. Account for map-conditioned proposal probabilities when claiming a calibrated posterior. Cluster distinct room/path modes and avoid averaging their positions through a wall.

**RL is a bounded controller.** Its inputs can include motion quality, turn evidence, particle spread, surviving mass, effective sample size, ancestry diversity, local doorway geometry, and GPS availability. Its actions adjust uncertainty scales, rejuvenation effort, and a finite recovery horizon. It cannot alter map connectivity, override user settings, enable GPS, or output an unsupported absolute position. Deterministic limits apply around every action.

Train offline from independently labeled walks and controlled simulated perturbations. Reward correct location/region, useful recovery, and efficient execution; penalize confident wrong-door guidance. Keep validation/test buildings, users, and whole trajectories separate. A missing, incompatible, failing, or out-of-distribution policy falls back to standard adaptive recovery. The UI must say `Standard recovery · RL unavailable` or `Standard recovery · RL paused`, rather than claiming RL is active. No trained policy exists in this project yet.

**The two switches control future processing.** Requested settings and effective status are separate fields. Turning a switch off does not undo already accepted corrections, erase the destination, restart the sensors supplying Druva motion, or reset the trail.

| GPS assist | Geographic recovery + RL | New observations applied by Druva Nav |
|---|---|---|
| Off | Off | Druva motion only, in the last established map frame. No future GPS or map correction. |
| On | Off | Druva motion plus usable GPS position/yaw information. No map-driven localization correction or backtracking. |
| Off | On | Druva motion plus map constraints and recovery. RL is used only if ready; otherwise standard recovery is explicitly identified. |
| On | On | Motion, usable GPS, map constraints, and recovery; eligible RL controls bounded filter settings. |

Routing and map drawing remain available in every mode. Turning geographic recovery off disables localization correction, not the planner's prohibition on routing through walls. If an uncorrected position leaves walkable geometry, show increasing uncertainty and withhold unsupported route instructions; do not discard all motion and recreate the current wall-stall behavior. Both Off is not a fresh baseline comparison, because prior corrections remain. Evaluation requires a separate untouched shadow trajectory starting at the original initialization.

Turning GPS Off removes its location listener, clears pending fixes, invalidates outstanding requests, and prevents late callbacks from being fused. It does not merely hide a GPS icon. Turning recovery Off cancels pending recovery and RL work and prevents late results from committing. Use a session identifier and settings-generation counter on asynchronous results. Serialize state commits on the estimator worker. Preserve the last committed estimate and its uncertainty.

Turning GPS On checks map georeferencing, device capability, service availability, and permission before acquisition. Show specific waiting/unavailable reasons; do not repeatedly prompt after denial. A credible fix can initialize position, but yaw still needs manual/compass alignment or informative movement. On re-enable, evaluate fresh fixes against current hypotheses; old cached locations must not immediately reposition the user. Large disagreement should trigger bounded relocalization hypotheses or a confirmation, not unconditional snapping.

Turning recovery On seeds candidates around the current belief and uses only history with sufficient recorded uncertainty/provenance. It does not undo the original measured walking trace. Recheck RL model compatibility and map availability. Preserve preferences across navigation sessions, while recalculating eligibility and asking for permissions only in context. Proposed first-run settings are GPS Off until explicitly enabled and geographic recovery On, visibly using standard recovery until a validated policy exists.

**Screen representation.** Preserve the current floor map, turn banner, side controls, and bottom trip strip. Add a permanently reachable `Assists` control beside the existing navigation controls; it must remain accessible while walking. Before starting, include the same settings in route review. Both entry points bind to one settings store.

The Assists sheet has the two switches with descriptive text and live status beneath each. GPS can show Off, Waiting for fix, Active, Weak fix, Approximate location, Permission needed, Location services off, or Map reference missing. Recovery can show Off, Ready, Recovering, Multiple locations possible, Standard recovery with RL unavailable, or RL active. A user preference can be On while the effective status is Waiting. Never label that state Active.

A compact status row beneath the turn banner summarizes the effective GPS and recovery states. Avoid permanent technical metrics or particle counts in normal guidance. A correction may produce a brief `Position refined` notice, with the detailed reason in Diagnostics. Do not announce every GPS update or every policy action.

The map displays one main navigation-position marker. A translucent outline represents estimated position uncertainty only when appropriately calibrated; use a qualitative uncertain area otherwise. For multiple separated hypotheses, show separate candidate regions instead of one ellipse spanning a wall. Phone pointing and travel direction use distinct markers if both are shown. Navigation instructions follow credible position/motion, not camera rotation.

Diagnostics can optionally show raw Druva as a dashed trail, accepted GPS as hollow circles with reported accuracy, and the corrected navigation trajectory as a solid trail. Label each explicitly. The planned route remains a distinct line. Historical position refinements must not count as extra distance walked. Trace-display options affect drawing only and do not silently change fusion.

When plausible modes agree on an instruction, guidance may continue. When they disagree, the banner becomes `Refining location` or `Confirm which doorway you passed`, with the destination preserved. ETA should become approximate or unavailable when distance-to-route is not credible. A predicted route should never be treated as evidence that the user followed it.

**Proposed code boundaries.** These names describe future components, not existing files:

```text
NavigationLocation.kt          foreground GNSS stream and lifecycle
NavigationPermissions.kt       permission result and capability state
lib/navigation/motion_adapter.dart
lib/navigation/geographic_adapter.dart
lib/navigation/nav_engine.dart
lib/navigation/particle_localizer.dart
lib/navigation/recovery_controller.dart
lib/navigation/rl_policy.dart
lib/navigation/nav_settings.dart
lib/navigation/nav_estimate.dart
lib/navigation/assists_sheet.dart
lib/navigation/nav_status_strip.dart
```

Keep the numerical engine independent of Flutter painting, preferably using plain numeric geometry and immutable observations. Profile it off the UI thread; send compact estimates to the UI rather than a complete particle cloud every frame. Reuse the original map data through an adapter, preserving semantic doors and connectivity. The existing `IndoorGuidance` combines integration and instruction generation; the new guidance adapter must consume `NavEstimate` without integrating the motion a second time.

`NavEstimate` should expose timestamp, map/floor ID, representative pose, mode probabilities, uncertainty/quality, phone and travel headings, effective source states, correction event, and settings generation. `NavSettings` contains the two requested booleans. Keep model readiness, permissions, fix quality, and recovery activity as runtime state, rather than additional hidden settings.

Minimal shell changes will eventually be required to register the new location channel, declare location permissions, and select the new navigation screen/engine. Those integration edits do not change `NavigatorEngine`, `WalkMotion`, existing RoNIN weights, or the main Walk behavior. Current user edits in the indoor UI must be preserved during integration.

**Validation and delivery order.** First implement the geographic adapter, optional GPS stream, settings state machine, and recorder. Validate map round trips, reference conventions, permission denial, location disabled, approximate-only permission, stale fixes, timestamps, and switching Off with callbacks in flight. Then implement motion/GPS fusion and the new guidance contract, followed by map recovery and its Off semantics. Test the four switch combinations on identical replay data, including a missed doorway, wrong turn, reversal, GPS jump, GPS outage, and a long sensor interruption. A real sensor gap must not be filled with fabricated measured motion. Test stopping/restarting navigation and process restoration independently of toggles.

Only then train and ship an RL model after it improves held-out correct-door and recovery outcomes. Test missing/corrupt policy assets and fallback visibility. Use actual GPS acquisition state for UI tests; do not wire switches to decorative flags. The current interactive proposal is solely for reviewing these interactions, and changes no app settings.
