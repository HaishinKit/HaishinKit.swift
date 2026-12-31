# Moving from 2.3.x to 2.4.0

## Animation overlays

Starting with 2.4.0, the `LottieHaishinKit` product moves to the separate [LottieHaishinKit Swift package](https://github.com/HaishinKit/LottieHaishinKit). Apps using Lottie must add that package in SwiftPM and select its `LottieHaishinKit` product. The module name and screen object API are unchanged, so existing Swift imports and animation code continue to work.

PAG animation overlays are available from [PAGHaishinKit](https://github.com/HaishinKit/PAGHaishinKit). Both packages are opt-in and the core SDK can resolve without either animation library.
