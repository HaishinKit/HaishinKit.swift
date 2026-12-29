# ``SRTHaishinKit``
This module supports the SRT protocol.

@Metadata {
    @PageImage(purpose: icon, source: "srthaishinkit-icon.svg", alt: "Secure reliable transport")
    @PageImage(purpose: card, source: "srthaishinkit-card.svg", alt: "Secure reliable transport")
}

## 🔍 Overview
SRTHaishinKit implements the SRT protocol. It internally uses a library that is built from [libsrt](https://github.com/Haivision/srt) and converted into an xcframework.

## 🎨 Features
- Publish
  - H264, HEVC and AAC support.
- Playback
  - H264, HEVC and AAC support.
- SRT Mode
  - [x] caller
  - [x] listener
  - [x] rendezvous

## 📓 Usage
### Logging
- You can define a wrapper for `srt_setloglevel`.
```swift
await SRTLogger.shared.setLevel(.debug)
```

### Publish

Keep the ``SRTConnection`` in a property of the publisher for the entire broadcast.
The stream holds the connection weakly.

```swift
let mixer = MediaMixer()
let connection = SRTConnection()
let stream = SRTStream(connection: connection)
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
  stream.attachAudioPlayer(audioPlayer)
  do {
    try await connection.connect(URL(string: "srt://example.com:9000"))
    await stream.publish()
  } catch {
    print(error)
  }
}
```

### Playback

Keep a strong reference to the ``SRTConnection`` in the player until playback ends.
Releasing the connection stops playback even if the player still holds the stream.

```swift
let connection = SRTConnection()
let stream = SRTStream(connection: connection)
let hkView = MTHKView(frame: view.bounds)
let audioPlayer = AudioPlayer(audioEngine: AVAudioEngine())

Task { MainActor in
  await stream.addOutput(hkView)
  // add ViewController#view
  view.addSubview(hkView)
}

Task {
  // requires attachAudioPlayer
  await stream.attachAudioPlayer(audioPlayer)

  do {
    try await stream.setBufferTime(0.3) // 300 ms local playback buffering
    try await connection.connect(URL(string: "srt://example.com:9000"))
    await stream.play()
  } catch {
    print(error)
  }
}
```

### Playback buffering

Set ``SRTStream/setBufferTime(_:)`` before playback. Values are seconds in `0...1`;
the default is zero. Each video frame stays in the existing PTS-sorted queue for
at least this duration. An attached audio player waits for that duration of decoded
audio before starting playback. This is local media buffering, separate from the
SRT socket latency option. Stop playback before changing it. Publishing is unaffected.

The video queue is bounded to 90 frames. Late arrivals can still exceed the window,
and per-frame waiting may batch several frames into one display tick. A view may
show only its latest frame; ordered callbacks do not establish smooth display or
perceptual A/V synchronization.

A short macOS/MediaMTX 1.21.4 HEVC B-frame comparison on development source
`0a52a2c9` produced 319 PTS backsteps across 855 frames without buffering, and
zero backsteps across 845 and 837 frames with `0.3` seconds, including stop/republication.
Decoded stereo PCM passed in all three trials. These are playback queue-output
measurements, not physical display or perceptual A/V synchronization measurements.
Recovery from mid-stream frame/packet loss and receiver bandwidth shortage is
reserved for future changes and was not part of these trials.

### Observe connection status

Read ``SRTConnection/status`` before connecting to observe the full sequence.
Each subscription starts with the current state. A listener reports
``SRTSocketStatus/listening`` once its port is ready, while ``SRTConnection/connect(_:)``
continues waiting for a peer.

```swift
let connection = SRTConnection()
let statuses = await connection.status
let observer = Task {
    for await status in statuses {
        if status == .listening {
            print("Waiting for a peer on port 9000")
        }
    }
}
defer { observer.cancel() }
try await connection.connect(URL(string: "srt://:9000?mode=listener"))
```

Call ``SRTConnection/close()`` to stop waiting for a peer. Cancelling the
observer ends only that subscription. Keep the observer running across calls
to `close()` to follow subsequent connections.

### Socket options and event-driven I/O

Pass supported socket options as query parameters to ``SRTConnection/connect(_:)``.

```swift
try await connection.connect(URL(string: "srt://example.com:9000?latency=120&sndtimeo=5000"))
```

After connection setup, a shared libsrt epoll worker waits for readable and writable
sockets. Both `sndsyn` and `rcvsyn` are always off, even if the URL requests synchronous
I/O. Enabling either option through ``SRTConnection/setSocketOption(_:)`` throws an error.

Use `sndtimeo` and `rcvtimeo` to limit the wait for a send or receive in milliseconds.
The default of `-1` permits an indefinite wait. Changes apply to subsequent waits.
A timeout closes the connection. Stopping playback cancels its pending read and
leaves the connection open.

Network monitoring includes unsent payload bytes in the Swift socket send queue
and in libsrt. A write that would exceed the Swift socket queue's 64 MiB limit
closes the connection. Both the limit and the measurement exclude data still
buffered by the MPEG-TS writer.

### Session
```swift
import SRTHaishinKit

await StreamSessionBuilderFactory.shared.register(SRTSessionFactory())
```

An SRT session observes ``SRTConnection/status`` after connecting. If the
connection drops, the session changes its `readyState` to `.closed` and calls
the disconnect handler once. Calling `session.close()` stops the session
without calling that handler, including while a listener is waiting for a
peer or the session is waiting to retry.

## 🔧 Test
### ffplay as a SRT service for publish HaishinKit.
```sh
$ ffplay -i 'srt://${YOUR_IP_ADDRESS}?mode=listener'
```
### ffmpeg as a SRT service for playback HaishinKit.
```sh
$ ffmpeg -stream_loop -1 -re -i input.mp4 -c copy -f mpegts 'srt://0.0.0.0:9998?mode=listener'
```

## 📜 License
### SRTHaishinKit
- SRTHaishinKit is licensed under the BSD-3-Clause.

### libsrt.xcframework
- libsrt.xcframework is licensed under MPLv2.0.
- This is a build of https://github.com/Haivision/srt as an xcframework.
