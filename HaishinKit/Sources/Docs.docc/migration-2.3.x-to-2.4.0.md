# Moving from 2.3.x to 2.4.0

## Animation overlays

Starting with 2.4.0, the `LottieHaishinKit` product moves to the separate [LottieScreenObjects Swift package](https://github.com/HaishinKit/LottieScreenObjects). Apps using Lottie must add that package in SwiftPM, select its `LottieScreenObjects` product and replace `import LottieHaishinKit` with `import LottieScreenObjects`. The `LottieScreenObject` class and its animation API remain unchanged.

PAG animation overlays are available from [PAGScreenObjects](https://github.com/HaishinKit/PAGScreenObjects). Both packages are opt-in and the core SDK can resolve without either animation library.
