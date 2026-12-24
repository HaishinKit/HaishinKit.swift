# ``PAGHaishinKit``

Compose silent PAG animation frames with MediaMixer using an optional, source-built libpag binary.

## Installation

This development package is separate from the root HaishinKit package. Add the local
`PAGHaishinKit` directory. SwiftPM resolves
[libpag-xcframework v4.5.106](https://github.com/HaishinKit/libpag-xcframework/releases/tag/v4.5.106)
by default. For a self-built development binary, run the sample generator with
`PAG_XCFRAMEWORK_PACKAGE_DIR` set to that local package. This variable is an input
to generation only; builds use the last successfully generated configuration.
No published PAGHaishinKit version is implied. iOS 16+ and macOS 13+ are supported;
the current binary contains arm64 device, simulator and macOS slices only.

## Playback and ownership

```swift
import PAGHaishinKit

// On ScreenActor. Read a bounded, security-scoped document off the UI actor first.
let overlay = try await PAGScreenObject(data: data)
try mixer.screen.addChild(overlay)
overlay.play()
// Move and resize with ScreenObjectEditor, just like other screen objects.
mixer.screen.removeChild(overlay)
await overlay.close()
```

Decode work runs on a separate serial actor. A new layer is ready only after its first
frame has decoded. To replace a file, construct the new layer first, then install it,
remove the old layer, and close the old decoder. Failure leaves the current layer intact.
Cancel a loading task when its owner goes away. Native decoding already in progress may
finish before cancellation is observed. `pause()` keeps the document; `play()` restarts
its elapsed clock. `close()` is terminal and must be called when removing a layer.
The `onError` callback runs on ScreenActor; dispatch UI changes to MainActor.

iOS application extensions are unsupported. On iOS, start loading while active. An inactive transition during loading throws
`CancellationError`; retry from the foreground. Application notifications gate native
frame reads, and a temporary background failure retains the decoder for retry rather
than permanently closing it. The sample cancels pending imports and pauses surviving
layers when its scene becomes inactive, then resumes those layers on return. Call
`pause()` / `play()` for your own view visibility as well; an already-running native
operation relies on libpag/tgfx background handling and cannot be interrupted instantly.

The CPU bitmap bridge uses premultiplied BGRA and Core Image composition. There is no
PAGView, audio playback, internal PAG text/image editing, scene restoration, zero-copy
path or performance guarantee. SDR has been tested. HDR and additional Apple platforms
are unverified. Output is capped at 320 pixels on its longest side and 12 updates/sec;
source dimensions are limited to 4096 pixels and input bytes to 16 MiB.

## Distribution notices

HaishinKit's BSD-3-Clause terms and libpag/dependency notices must accompany distribution.
The opt-in sample generator copies the exact XCFramework's notice collection into the
app and exposes it offline. Use the binary package's documented GPL/LGPL avoidance
configuration; this module does not audit or certify a user-supplied replacement binary.

## Topics

- ``PAGScreenObject``
