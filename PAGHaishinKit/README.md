# 🎞️ PAGHaishinKit

[![Platform](https://img.shields.io/badge/platform-iOS%2016%2B%20%7C%20macOS%2013%2B-blue)](Sources/PAGHaishinKit.docc/PAGHaishinKit.md)
[![License](https://img.shields.io/badge/HaishinKit-BSD--3--Clause-blue)](LICENSE.md)

Optional `.pag` animation layers for MediaMixer, backed by the self-built
[libpag-xcframework](https://github.com/HaishinKit/libpag-xcframework). The root SDK and
standard sample builds have no libpag dependency.

## ✨ Features

- Silent, looping animation with transparent Core Image offscreen composition.
- Asynchronous first-frame loading, explicit pause and decoder release.
- Bounded CPU decoding on iOS and macOS; no PAGView required.

## 📦 Installation

This is a local development package, not a published release. Set
`PAG_XCFRAMEWORK_PACKAGE_DIR=/absolute/path/to/libpag-xcframework`, then add the
`PAGHaishinKit` directory as a local Swift package and select its `PAGHaishinKit` product.

```swift
dependencies: [.package(path: "../HaishinKit.swift/PAGHaishinKit")]
```

See the [DocC guide](Sources/PAGHaishinKit.docc/PAGHaishinKit.md) for API ownership,
limits and license notices. The binary is currently arm64-only; iOS application extensions are unsupported.

## 🧪 Examples

From the repository root, using a self-built XCFramework package:

```sh
export PAG_XCFRAMEWORK_PACKAGE_DIR=/absolute/path/to/libpag-xcframework
ruby Examples/scripts/prepare-pag-example.rb
open Examples/Examples-PAG.xcworkspace
```

The generator records the local binary checkout path in an ignored file so Xcode can
resolve it without inheriting shell environment variables.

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
