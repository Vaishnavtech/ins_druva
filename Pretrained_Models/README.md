# RoNIN models for Druva Walk

Druva uses the ResNet checkpoint for horizontal velocity and a separate recurrent checkpoint for facing direction. Android loads their ExecuTorch programs from the app assets. Inference and saved walks stay on the device.

Keep the original `ronin_resnet.zip` and `ronin_body_heading.zip` in this directory to reproduce the export. The authors provide them in the [RoNIN archive](https://doi.org/10.20383/102.0543). The accompanying [SFU license](LICENSE.txt) limits use of the pretrained models to non-commercial scientific research, education, or artistic projects. Commercial use requires separate permission.

## Rebuild or verify

Use Python 3.12, CPU PyTorch 2.14.1, ExecuTorch 1.5.1, and the [upstream implementation](https://github.com/Sachini/ronin/tree/805b7f0f28bb164ce89ada9ac05a9470dbe3d715). From the Flutter project root run:

```sh
python tool/export_ronin.py PATH_TO_RONIN_CHECKOUT
```

The exporter loads both original weight dictionaries, checks PyTorch against the exported runtime, and writes full-precision programs into the Android assets. For a recorded replay, pass `--recording path/to/recording.npy` containing 200 Hz rows of world-frame gyro XYZ (rad/s) then accelerometer XYZ (m/s², including gravity). Without a recording the exporter uses deterministic synthetic inputs.

To check the Android streaming path, run the same command with `--recording` and `--fixture-only`, then run `:app:connectedDebugAndroidTest` with the Gradle wrapper in the Android project. The fixture lives in the build directory and is included only in the test APK. The Android replay checks inference cadence and compares the outputs at shared 10 Hz timestamps against the original PyTorch results, including mixed rates and heading disabled.

## Live inputs

Android synchronizes calibrated gyroscope, accelerometer and orientation readings onto a 200 Hz grid. It uses the rotation vector when available and otherwise the game rotation vector. The route uses a level coordinate system with a local origin. Velocity uses the latest 200 frames. Path updates can run at 10, 20 or 40 Hz. Handheld mode projects the top edge of the phone onto the horizontal plane and skips LSTM inference. Optional body heading carries its recurrent state forward in 20-, 10- or 5-frame chunks at 10, 20 or 40 Hz respectively. Each chunk size has a separately verified model asset. A sensor interruption resets the model window and breaks the trace segment. Distance while manually paused is excluded.

## Checking a reversal

Hold the phone pointing down a corridor, walk forward, then step backward toward the start while keeping the same orientation. In Overhead view the marker should retrace the route while its arrow keeps pointing down the corridor. Walked should continue increasing as From start decreases. The route integrates ResNet's signed horizontal velocity. The LSTM estimates which way the walker faces. Neither a phone turn nor an LSTM heading change is required for a reversal.

The default ResNet rate is 10 Hz. All three settings use 200 samples per prediction. A higher rate produces more overlapping predictions each second. On a 120-second excerpt of RoNIN recording `a054_1`, the 10 and 40 Hz paths differed by less than 0.04 m in RMS position error under each of the two tested rotation sources. This single recording did not establish an accuracy advantage. The comparison can be run with `tool/compare_walk_rates.py` using the synchronized data layout in its module docstring.

Reference: Sachini Herath, Hang Yan, and Yasutaka Furukawa. *RoNIN: Robust Neural Inertial Navigation in the Wild*. ICRA 2020.
