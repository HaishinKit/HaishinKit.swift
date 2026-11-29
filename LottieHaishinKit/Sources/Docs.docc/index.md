# ``LottieHaishinKit``

Composite Lottie animations over video using HaishinKit's screen API.

@Metadata {
    @PageImage(purpose: icon, source: "lottiehaishinkit-icon.svg", alt: "Lottie animation composition")
    @PageImage(purpose: card, source: "lottiehaishinkit-card.svg", alt: "Lottie animation composition")
}

## About Lottie

[Lottie](https://github.com/airbnb/lottie-ios) renders vector animations exported
from Adobe After Effects as JSON using Bodymovin. Designers can combine shapes,
paths, transforms, and opacity changes into one animation asset.

It is useful for layered motion graphics such as animated logos, stickers, and
stream decorations, where many elements need coordinated movement and timing.
HaishinKit composites that animation over the video as a single screen object.

Supported features vary by rendering engine. Check the official
[feature matrix](https://github.com/airbnb/lottie/blob/master/supported-features.md)
for the iOS Main Thread engine used by this module. More layers, paths, and masks
can increase rendering cost; check the actual animation on your target devices.

## Installation

Add the `LottieHaishinKit` product from the HaishinKit Swift package to your app.
It depends on `HaishinKit` and Airbnb's `Lottie` product. The core `HaishinKit`
target does not depend on Lottie. SwiftPM still resolves package dependencies
when resolving the HaishinKit package.

## Add an animation

```swift
import Foundation
import HaishinKit
import Lottie
import LottieHaishinKit

@ScreenActor
func addAnimation(to mixer: MediaMixer, json: Data) async throws -> LottieScreenObject {
    var settings = await mixer.videoMixerSettings
    settings.mode = .offscreen
    await mixer.setVideoMixerSettings(settings)
    let animation = try LottieAnimation.from(data: json)
    let overlay = try await LottieScreenObject(animation: animation)
    overlay.size = .init(width: 240, height: 240)
    overlay.horizontalAlignment = .right
    overlay.verticalAlignment = .bottom
    overlay.isLooping = true
    try mixer.screen.addChild(overlay)
    overlay.play()
    return overlay
}
```

Use `pause()` to keep the current position, `play()` to resume, `stop()` to return
to the first frame, and `seek(to:)` to select a position in seconds. These controls
are isolated to `ScreenActor`. Remove the object with `mixer.screen.removeChild(overlay)`
when it is no longer needed. `setAnimation(nil)` clears its image without removing it.
The mixer must use `.offscreen` mode to composite screen objects. The example
changes only that setting and preserves the existing main track and mute state.

## Images, layout, and timing

Animations retain transparency and fit within the object's bounds while preserving
their aspect ratio. The intrinsic size is the Lottie composition's size. Standard
screen alignment, margins, visibility, and rounded corners apply.

Embedded images and images in the app's main bundle work with the default provider.
For other image locations, create a provider on the main actor:

```swift
let overlay = try await LottieScreenObject(animation: animation) {
    FilepathImageProvider(filepath: imageDirectory.path)
}
```

The object uses Lottie's Main Thread rendering engine and rasterizes offscreen on
the main actor. Playback advances using screen presentation timestamps, rather
than a separate display link. Rasterization is asynchronous: composition reuses
the most recently completed image while a new one is being rendered. A busy main
thread can delay or skip animation frames; this is not frame-exact rendering.
Bitmap dimensions are capped at 4096 pixels per side and scaled by the compositor
when larger output is requested. Rendering cost grows with animation complexity
and overlay size.

Create or load animations using Lottie's APIs; the screen object does not fetch
remote URLs. Custom Lottie objects are not restored by the core scene snapshot
factory. Add them programmatically after restoring a scene.
If restoring a snapshot retained an invisible placeholder with the same ID, remove
that placeholder before adding its replacement.

## Example applications

All four example applications bundle the same pumpkin animation as the Kotlin
example (`a1707149669115.json`). Adding the core library alone does not include
this asset.

- iOS: the pumpkin loops over the publishing preview. Move, resize, or delete it
  with the object controls. Tap an empty area and choose “Pumpkin animation” to add one.
- macOS: the initial scene includes a pumpkin. Add it to other scenes from the Objects
  menu; its position, size, visibility, and built-in sample identity are saved with
  the scene. Other Lottie animations are not restored by this sample factory.
- tvOS: the sending preview composites a pumpkin over the test signal or Continuity Camera.
- visionOS: publishing composites a pumpkin over the test signal.

### Sample asset credit

The pumpkin animation (JSON composition name `pumpkin pair`) came from the
[LottieFiles pumpkin collection](https://lottiefiles.com/free-animations/pumpkin)
and was reused from the Kotlin sample. The original import did not record the
creator, individual item URL, or asset license; these details remain unverified.

## Topics

### Animation overlay

- ``LottieScreenObject``
