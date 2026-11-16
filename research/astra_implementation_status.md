**ASTRA implementation status — 16 November 2026**

The existing Indoor navigation entry now opens the ASTRA integration. The original Walk engine, WalkMotion/model processing, and walking measurements have not been edited. Existing user changes to the navigation HUD/page were retained.

Implemented in this first build:

- A separate portable C++ estimator, Android JNI worker, and Python replay binding.
- Deterministic bounded heading/scale hypotheses, connected-triangle wall checks, and bounded recent-motion recovery. This is an experimental multi-hypothesis estimator, not a calibrated probabilistic filter.
- Geographic map parsing and WGS84/ECEF/ENU conversion, foreground GPS permission/acquisition, stale/duplicate/weak-fix checks, conservative position updates, and direction alignment from informative movement.
- Independent GPS assist / Map recovery controls, effective status, North up / Travel up, qualitative uncertainty, and an optional Adjust location action. There are no automatic doorway questions.
- Session-preserving corrections, signal-gap uncertainty, suppression of unsupported guidance, and a separate estimator-to-guidance interface with no double integration.
- Persistent ASTRA preferences and opt-in local JSONL records under Android app-private `filesDir/astra/walks`. These survive normal same-package updates but not uninstall/clear-data. Recording is bounded to 20 files and roughly 8 MB per walk; records are flushed as they are written.
- An experimental offline episodic policy-gradient trainer with independent-reference inputs, whole-walk validation, bounded actions, and a non-deployable candidate output.

Still required before claiming the full approved learning/navigation design is delivered:

- Physical-device GPS, latency, battery, heading, and doorway validation. No Android device was connected during this implementation.
- Calibrated uncertainty, stronger delayed-observation smoothing, explicit multi-region display, and robust large-disagreement relocalization. Current GPS correction uses a conservative historical residual, not a full Bayesian fixed-lag smoother.
- Independent reference recordings for training and held-out evaluation, including correct-door/region outcomes. No trained ASTRA policy is included or active.
- Policy installation/inference, on-phone personal-model training, reference-quality gates, deployment/rollback checks, and export/restore of personal model data. Current local recording is not automatic model improvement.

**Run and test**

Use the normal `flutter run` command on Android, open Indoor navigation from Walk, select a route, and open Assists. The sample Courtyard map has no geographic reference, so it correctly reports “Map reference missing” for GPS. Import a geographically calibrated map for the GPS pilot. Initial GPS heading requires movement with adequate evidence; it is not stationary phone pointing.

```powershell
flutter test --no-pub
flutter build apk --debug --no-pub
g++ -std=c++17 -O2 native/astra/astra_test.cpp -o build/astra_test.exe
.\build\astra_test.exe
g++ -std=c++17 -O2 -shared -static native/astra/astra_api.cpp -o build/astra_replay.dll
python tool/astra_replay.py walk.jsonl --library build/astra_replay.dll --output build/replay.csv
```

The replay CSV uses sensor-clock seconds and local map metres. Optional independent reference input uses `time_s,x,y`. Replay reports causal reference errors; corrected historical paths are not counted as live accuracy.

Training requires a manifest with at least three training walks and two separate validation walks, plus reference CSVs with `time_s,x,y,sigma_m`. Read the module documentation in `tool/astra_train.py`. Its output is explicitly marked `deployable: false`; lower point error alone does not establish correct-door or phone performance. Do not substitute the estimator's own trajectory for independent references.

```powershell
python tool/astra_train.py walks.json --library build/astra_replay.dll --output build/astra-candidate.json
```

Verification completed: the 26 Flutter tests pass; native tests cover map connectivity, no reset on toggles, sensor gaps, persistent wall failure, coordinate conversion, and disabled/stale/duplicate GPS; Python replay matches the native straight-walk fixture. The Android debug APK builds. These are software checks, not field accuracy results.
