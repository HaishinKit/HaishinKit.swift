# ``RTMPHaishinKit``
This module supports the RTMP protocol.

@Metadata {
    @PageImage(purpose: icon, source: "rtmphaishinkit-icon.svg", alt: "Live broadcasting")
    @PageImage(purpose: card, source: "rtmphaishinkit-card.svg", alt: "Live broadcasting")
}

## 🔍 Overview
RTMPHaishinKit implements the RTMP protocol.

## 🎨 Features
- [x] FMLE-compatible Authentication
- [x] Publish
  - H264, HEVC, AV1/VP8/VP9 (registered encoders or external compressed samples), AAC and OPUS support.
- [x] Playback
  - H264, HEVC, AV1 (VideoToolbox hardware decoding or registered software fallback), VP8/VP9 (registered VPX), and AAC support. AOM and VPX support 8-bit SDR.
- [ ] Action Message Format
  - [x] AMF0
  - [ ] AMF3
- [x] SharedObject
- [x] RTMPS
  - [x] Native (RTMP over SSL/TLS)
- [x] [Enhanced RTMP](E-RTMP.md)

## 📓 Usage
See <doc:av1-publishing> for registered AV1 and <doc:vpx-streaming> for registered VP8/VP9 publishing and playback.

### Publish
```swift
let mixer = MediaMixer()
let connection = RTMPConnection()
let stream = RTMPStream(connection: connection)
let hkView = MTHKView(frame: view.bounds)

Task {
  do {
    try await mixer.attachAudio(AVCaptureDevice.default(for: .audio))
  } catch {
    print(error)
  }

  do {
    try await mixer.attachVideo(AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back))
  } catch {
    print(error)
  }

  await mixer.addOutput(stream)
}

Task { MainActor in
  await stream.addOutput(hkView)
  // add ViewController#view
  view.addSubview(hkView)
}

Task {
  do {
    try await connection.connect("rtmp://localhost/appName/instanceName")
    try await stream.publish(streamName)
  } catch RTMPConnection.Error.requestFailed(let response) {
    print(response)
  } catch RTMPStream.Error.requestFailed(let response) {
    print(response)
  } catch {
    print(error)
  }
}
```

### Playback
```swift
let connection = RTMPConnection()
let stream = RTMPStream(connection: connection)
let audioPlayer = AudioPlayer(audioEngine: AVAudioEngine())

let hkView = MTHKView(frame: view.bounds)

Task { MainActor in
  await stream.addOutput(hkView)
}

Task {
  // Use seconds: 0.3 adds a 300 ms local playback buffer.
  try await stream.setBufferTime(0.3)
  // requires attachAudioPlayer
  await stream.attachAudioPlayer(audioPlayer)

  do {
    try await connection.connect("rtmp://localhost/appName/instanceName")
    try await stream.play(streamName)
  } catch RTMPConnection.Error.requestFailed(let response) {
    print(response)
  } catch RTMPStream.Error.requestFailed(let response) {
    print(response)
  } catch {
    print(error)
  }
}
```

### Authentication
It supports FME-compatible authentication. Some other services may use their own unique authentication methods, so connection may not be possible in those cases.
```swift
var connection = RTMPConnection()
connection.connect("rtmp://username:password@localhost/appName/instanceName")
```


### Playback buffering

Set ``RTMPStream/setBufferTime(_:)`` before requesting playback. The default is zero for
compatibility. Accepted values are 0 through 1 second, inclusive. Video frames remain in the existing PTS-sorted queue for at least the
configured duration, and an attached audio player waits until the configured duration of
decoded audio is queued before starting playback. The audio clock still controls video delivery. This adds latency; it does
not change codec decoding order, publishing, or the server buffer. The video queue
is bounded (90 frames), so long delays or high frame rates can exceed its capacity.
A 300 ms window reduced queue-output PTS backsteps from 422/862 frames to 0/858 frames
in a short OBS VideoToolbox H.264 Main+B comparison. A subsequent 30-second run
using `setBufferTime(0.3)` delivered 872 frames with zero PTS backsteps. Neither
observation guarantees ordering for all sources.
Per-frame waiting can deliver several frames in one display tick. A view such as
`MTHKView` may draw only the latest frame in that tick; ordered output does not by
itself establish smooth display pacing. A subsequent OBS trial on `5f5f0d51`
produced one PTS backstep across 890 frames, with its cause still unconfirmed.
Stop playback before changing the duration. Without an attached audio player, video
uses its own playback clock. Display scanout and perceptual A/V synchronization were
not measured by the queue-output comparison.
