# 📡 [HaishinKit](https://haishinkit.com/) for iOS, macOS, tvOS, visionOS and [Android](https://github.com/HaishinKit/HaishinKit.kt).
[![GitHub Stars](https://img.shields.io/github/stars/HaishinKit/HaishinKit.swift?style=social)](https://github.com/HaishinKit/HaishinKit.swift/stargazers)
[![Release](https://img.shields.io/github/v/release/HaishinKit/HaishinKit.swift)](https://github.com/HaishinKit/HaishinKit.swift/releases/latest)
[![Platform Compatibility](https://img.shields.io/endpoint?url=https%3A%2F%2Fswiftpackageindex.com%2Fapi%2Fpackages%2FHaishinKit%2FHaishinKit.swift%2Fbadge%3Ftype%3Dplatforms)](https://swiftpackageindex.com/HaishinKit/HaishinKit.swift)
[![Swift Compatibility](https://img.shields.io/endpoint?url=https%3A%2F%2Fswiftpackageindex.com%2Fapi%2Fpackages%2FHaishinKit%2FHaishinKit.swift%2Fbadge%3Ftype%3Dswift-versions)](https://swiftpackageindex.com/HaishinKit/HaishinKit.swift)
[![GitHub license](https://img.shields.io/badge/License-BSD%203--Clause-blue.svg)](https://raw.githubusercontent.com/HaishinKit/HaishinKit.swift/master/LICENSE.md)
[![GitHub Sponsor](https://img.shields.io/static/v1?label=Sponsor&message=%E2%9D%A4&logo=GitHub&color=ff69b4)](https://github.com/sponsors/shogo4405)

A Swift SDK for capturing, composing, publishing, and playing live audio and video
on iOS, macOS, tvOS, and visionOS. In development since 2015.

## 💖 Sponsors

See the [support guide](https://github.com/HaishinKit/.github/blob/main/SUPPORT.md) for bug reports, questions, and paid development.
[GitHub Sponsors](https://github.com/sponsors/shogo4405) lists current sponsorship benefits and helps fund
maintenance and streaming compatibility testing.

## Start here: stream from an iPhone over RTMPS

1. **Check your setup.** HaishinKit 2.3.x requires iOS 15 or later and Xcode 26 or later. See the [requirements](#-requirements) for other platforms and versions.
2. **Try the iOS example.** Check out [release 2.3.2](https://github.com/HaishinKit/HaishinKit.swift/releases/tag/2.3.2), open `Examples/Examples.xcworkspace`, and run the `Example iOS` scheme on an iPhone running iOS 16 or later. If Xcode reports a signing error, choose your own team and a unique bundle identifier in **Signing & Capabilities**. In the example, enter your provider's `rtmps://` ingest URL in **URL** and the stream key in **Name**. If the URL already includes the key, leave **Name** empty.
3. **Add it to your app.** Use [Swift Package Manager](#-installation) and add the `HaishinKit` and `RTMPHaishinKit` products to your app target. See the [RTMP publish example for 2.3.2](https://github.com/HaishinKit/HaishinKit.swift/blob/2.3.2/RTMPHaishinKit/Sources/Docs.docc/index.md#publish) and the [camera and microphone prerequisites](#-prerequisites).

**What has been tested?** The [streaming compatibility report](https://docs.haishinkit.com/swift/latest/documentation/haishinkit/streaming-compatibility/) records the SDK revision, test setup, and whether the receiver decoded video and audio. The Cloudflare Stream RTMPS-to-HLS result comes from a short macOS test, not an iPhone test or a reconnect test.

## 🎨 Features

- **Optional AV1 codec (development)**: [AOMHaishinKit](AOMHaishinKit/Sources/Docs.docc/index.md) offers standalone software encoding/decoding and encoder statistics. Register its factory for [Enhanced RTMP publishing and software playback fallback](https://docs.haishinkit.com/swift/latest/documentation/rtmphaishinkit/av1-publishing) (8-bit SDR).
- **Protocols** ✨Publish and playback feature are available [RTMP](RTMPHaishinKit/Sources/Docs.docc/index.md), [SRT](SRTHaishinKit/Sources/Docs.docc/index.md) and [WHEP/WHIP(alpha)](RTCHaishinKit/Sources/Docs.docc/index.md).
- **Multi Camera access** ✨[Support multitasking camera access.](https://developer.apple.com/documentation/avkit/accessing-the-camera-while-multitasking-on-ipad)
- **Multi Streaming** ✨Allowing live streaming to separate services. Views also support this, enabling the verification of raw video data.
- **Strict Concurrency** ✨Supports Swift's Strict Concurrency compliance.
- **Optional codecs (development)** [VPXHaishinKit](VPXHaishinKit/Sources/Docs.docc/index.md) provides software VP8/VP9 conversion and [registered Enhanced RTMP publishing/playback](https://docs.haishinkit.com/swift/latest/documentation/rtmphaishinkit/vpx-streaming) (8-bit SDR).
- **Screen Capture** ✨Supports ReplayKit(iOS) and ScreenCaptureKit(macOS) api.
- **Video mixing** ✨Possible to display any text or bitmap on a video during broadcasting or viewing. This allows for various applications such as watermarking and time display.

Optional animation overlays are available as separate Swift packages through [LottieScreenObjects](https://github.com/HaishinKit/LottieScreenObjects) and [PAGScreenObjects](https://github.com/HaishinKit/PAGScreenObjects).

## 🌏 Requirements

### Development

|Version|Xcode|Swift|
|:----:|:----:|:----:|
|2.3.0+|26.0+|6.0+|
|2.2.x|26.0+|6.0+|
|2.1.x|16.4+|6.0+|

The package declares Swift tools version 6.0. The review and release workflows on `main` use the repository’s [pinned Xcode version](https://github.com/HaishinKit/HaishinKit.swift/blob/main/.xcode-version).

### OS

|Version|iOS|tvOS|Mac Catalyst|macOS|visionOS|watchOS|
|:-:|:-:|:-:|:-:|:-:|:-:|:-:|
|2.3.0+|15.0+|15.0+|15.0+|12.0+|1.3+|-|
|2.2.x|15.0+|15.0+|15.0+|12.0+|1.0+|-|

- The libsrt 1.5.7 dependency includes arm64 Mac Catalyst support. HaishinKit currently has a separate Mac Catalyst build issue in `TextScreenObject.swift` (`NSColor` is unavailable).

## 📖 Getting Started

> [!IMPORTANT]
> There are several issues that occur when connected to Xcode. Please also refer to [this document](https://github.com/HaishinKit/HaishinKit.swift/blob/main/HaishinKit/Sources/Docs.docc/known-issue.md).

### 🔧 Examples
- Reference implementation app for live streaming `publish` and `playback`.
- If an issue occurs, please check whether it also happens in the examples app.
- [System codec inspector](HaishinKit/Sources/Docs.docc/codec-support.md): VideoToolbox and AudioConverter reports in the iOS, macOS, tvOS and visionOS samples.
- **macOS simultaneous publishing:** Add any number of destinations in **Publish**, each with its own encoder settings and start/stop controls. RTMP/RTMPS uses a URL and key; SRT caller and WHIP use complete URLs. SRT uses AAC with H.264/HEVC; WHIP uses Opus with H.264. SRT listener and WHIP authentication are unsupported in the sample. Outputs encode separately; resource use grows with their number.
- [Optional PAG animations](https://github.com/HaishinKit/PAGScreenObjects) are available through the opt-in iOS and macOS example workspace.
- [Apple TV studio](Examples/tvOS/README.md): Bonjour SRT send/receive, test signals, and Continuity Camera (tvOS 17+).

The macOS example below publishes a test-signal ScreenObject and receives it over SRT, without a camera.

| Publish (macOS) | Playback (macOS) |
|:---:|:---:|
| <img width="640" alt="macOS Publish showing a test-signal ScreenObject, scene controls, and MediaMixer settings during SRT streaming" src=".github/images/macos-publish.png"> | <img width="640" alt="macOS Playback receiving the test signal over SRT with receive statistics" src=".github/images/macos-playback.png"> |

#### 🧭 Run

Open the workspace and select an Example target. Use its connection settings where available; shared development defaults are in [Examples/Preference.swift](Examples/Preference.swift).

#### 📥 Download
```sh
git clone https://github.com/HaishinKit/HaishinKit.swift.git
cd HaishinKit.swift
open Examples/Examples.xcworkspace
```

### 🔧 Installation
#### Using Swift Package Manager
```sh
https://github.com/HaishinKit/HaishinKit.swift
```

### 🔧 Prerequisites

#### AVAudioSession
Make sure you setup and activate your AVAudioSession iOS.

```swift
import AVFoundation

let session = AVAudioSession.sharedInstance()
do {
    try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetooth])
    try session.setActive(true)
} catch {
    print(error)
}
```

### 🔧 Cocoa Keys
Please make sure to contains `Info.plist` the following values when accessing the camera or microphone.
```xml
<key>NSCameraUsageDescription</key>
<string>your usage description here</string>
<key>NSMicrophoneUsageDescription</key>
<string>your usage description here</string>
```

## 📃 Documentation
- [API Documentation](https://docs.haishinkit.com/swift/latest/documentation/)
- [Migration Guide](HaishinKit/Sources/Docs.docc/migration-guide.md)
- [Streaming compatibility report](https://docs.haishinkit.com/swift/latest/documentation/haishinkit/streaming-compatibility/)

## 🌏 Related projects
Project name    |Notes       |License
----------------|------------|--------------
[HaishinKit for Android.](https://github.com/HaishinKit/HaishinKit.kt)|Camera and Microphone streaming library via RTMP for Android.|[BSD 3-Clause "New" or "Revised" License](https://github.com/HaishinKit/HaishinKit.kt/blob/master/LICENSE.md)
[HaishinKit for Flutter.](https://github.com/HaishinKit/HaishinKit.dart)|Camera and Microphone streaming library via RTMP for Flutter.|[BSD 3-Clause "New" or "Revised" License](https://github.com/HaishinKit/HaishinKit.dart/blob/master/LICENSE.md)

## 📜 License
BSD-3-Clause
