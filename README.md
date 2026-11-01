# INS DRUVA

An offline Android inertial-navigation experiment. Run `flutter run` with a physical Android phone that has an accelerometer and gyroscope. Open Diagnostics to check sensor capabilities. Start a run on Navigate and hold the phone still through calibration. Stop to review the current run. A new run replaces the previous trace.

## Frames and integration

Android body axes are right, toward the top edge, and out of the screen in the device's natural orientation. Acceleration is specific force in m/s² and angular rate is in rad/s. The local right-handed frame has +Z up. Initial gravity alignment uses the shortest rotation from measured up to local +Z. With a usable magnetometer at calibration, +X points magnetic east and +Y magnetic north. Otherwise heading stays relative for the run. During tracking the compass gradually corrects yaw. The engine ignores low-accuracy readings, implausible field strengths and heading discrepancies above 45 degrees. The heading marker indicates the horizontal projection of body +X, which is undefined when that axis is vertical.

Calibration averages stationary angular rate and specific force over 3–5 seconds. Detected movement restarts the window. Constant linear acceleration or a very slow turn may pass the stationarity check. A single pose cannot determine full accelerometer bias and scale. After initialization the baseline propagates a unit Hamilton quaternion using bias-subtracted body angular velocity. Each accelerometer event uses the latest available attitude, rotates the measurement into local coordinates and subtracts the calibrated gravity magnitude. Sampling skew, attitude drift and vibration can all leak gravity into the horizontal estimate.

For each accepted accelerometer interval the engine holds the current acceleration constant, updates position using previous velocity and half acceleration times squared duration, then updates velocity. Time comes from SensorManager monotonic nanoseconds. The app requests 100 Hz and shows the measured rates. It skips duplicate or reversed timestamps, breaks translation integration across gaps above 200 ms or inter-sensor skew above 100 ms, and ends a run if either stream stalls. Gaps permanently reduce trajectory quality. Pause freezes translation and retains velocity while attitude continues to update. Resuming assumes the retained velocity still applies. Backgrounding ends the run.

## Experiments

For stationary and rotation-only trials, keep the device at the origin or return it there. For closure error, finish at the marked start. Select the corresponding experiment after stopping. For a straight walk, enter the measured endpoint separation to compare displacement magnitudes. The integrated path length includes vertical motion. Hand motion relative to a rider or walker contributes to the trace.

For a mounted trial, point body +X toward travel and use Diagnostics to capture its horizontal direction. The projected acceleration uses that fixed initial forward axis and loses its forward interpretation after a turn. The magnetic bearing refers to the right edge of the phone. Raw navigation remains unaided.

Run `flutter test` for the estimator regression. Synthetic samples are confined to tests.

## Rest-aided walking experiment

Navigate now shows the rest-aided trace. A second estimator processes the identical live events with the original integration algorithm. After calibration, a quiet interval of at least 0.8 s with near-gravity acceleration, stable body measurements, small compensated acceleration and low rotation triggers a zero-velocity update. While quiet, the estimator gradually adjusts tilt and gyro bias. It preserves the current position. Sensor gaps interrupt rest detection. Motion sensors alone cannot distinguish smooth constant-speed travel from rest. Use the raw reading for comparison, particularly for vehicle runs.

To compare a real walk, measure a straight baseline, start at rest, walk to the far mark, rest and tap Mark turnaround. Return to the starting mark, rest and stop. Compare both turnaround distances with the measured baseline and both final distances with zero. The comparison is in memory for this run.
