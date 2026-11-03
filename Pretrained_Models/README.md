# RoNIN models for ML Walk

Place the following two pretrained archives in this folder. Keep the original filenames and leave them zipped.

| File | Planned use in Druva |
| --- | --- |
| `ronin_resnet.zip` | Estimate horizontal walking velocity. Use it to calculate speed, distance traveled along the estimated path, and straight-line displacement from the start. |
| `ronin_body_heading.zip` | Estimate which way the walker faces and display a facing-direction arrow on the map. A person can face one way while walking another. |

The first ML Walk prototype will use ResNet for motion and the separate body-heading model for facing direction. Adding the archives here stages them for integration. The app does not yet load them.

The authors provide the archives under `Pretrained_Models` in the [official download](https://doi.org/10.20383/102.0543). See the [RoNIN usage guide](https://github.com/Sachini/ronin#usage) for the reference implementation.
