# 🎞️ PAGHaishinKit

[![Platform](https://img.shields.io/badge/platform-iOS%2016%2B%20%7C%20macOS%2013%2B-blue)](Sources/PAGHaishinKit.docc/PAGHaishinKit.md)
[![License](https://img.shields.io/badge/HaishinKit-BSD--3--Clause-blue)](LICENSE.md)

Optional `.pag` animation layers for MediaMixer, backed by the source-built
[libpag-xcframework](https://github.com/HaishinKit/libpag-xcframework). The root SDK and
standard sample builds have no libpag dependency.

## ✨ Features

- Silent, looping animation with transparent Core Image offscreen composition.
- Asynchronous first-frame loading, explicit pause and decoder release.
- Bounded CPU decoding on iOS and macOS; no PAGView required.

## 📦 Installation

PAGHaishinKit is a local development package, not a published SDK release. It uses
[libpag-xcframework v4.5.106](https://github.com/HaishinKit/libpag-xcframework/releases/tag/v4.5.106)
through SwiftPM by default. Add the
`PAGHaishinKit` directory as a local Swift package and select its `PAGHaishinKit` product.

```swift
dependencies: [.package(path: "../HaishinKit.swift/PAGHaishinKit")]
```

See the [DocC guide](Sources/PAGHaishinKit.docc/PAGHaishinKit.md) for API ownership,
limits and license notices. The binary is currently arm64-only; iOS application extensions are unsupported.

## 🧪 Examples

From the repository root:

```sh
ruby Examples/scripts/prepare-pag-example.rb
open Examples/Examples-PAG.xcworkspace
```

The generator resolves the release and bundles its exact license notices. For an
optional self-built binary, set `PAG_XCFRAMEWORK_PACKAGE_DIR` before generating;
its local path is recorded in an ignored file for Xcode. Run the generator without
that variable to return to the published binary.
The variable is only a generator input; subsequent builds use the last successful
configuration, including when generation fails.

Choose **Example macOS** or **Example iOS**. On macOS, choose **Objects → Add → PAG…**;
choosing again replaces the current PAG while retaining its position and size. Drag or
resize in the preview and use its existing delete button. On iOS, tap an empty preview
area, choose **Add object → PAG…**, and long-press a selected PAG to replace it.
PAGs are temporary and are removed when leaving the screen or changing scenes.
macOS scene export is blocked while a PAG is present. Audio and PAG persistence are
unsupported. No animation files are bundled.

A non-camera output probe accepts two local files and writes actual MediaMixer frames:

```sh
ruby scripts/with_xcode.rb swift run --package-path PAGHaishinKit PAGProbe \
  /path/to/alpha.pag /path/to/RootLayerBitmap.pag /tmp/pag-output
```

See [local validation](BUILDING.md) for build commands and verification boundaries.

Use `Examples/Examples.xcworkspace` for the standard build; it does not resolve libpag.
