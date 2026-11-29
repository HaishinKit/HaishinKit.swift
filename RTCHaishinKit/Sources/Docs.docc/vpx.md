# VP8 and VP9 over RTP

Use registered video codecs with WHIP and WHEP.

## Setup

Add the `VPXHaishinKit` product to the application and register its factory before
creating streams or negotiating a connection:

```swift
import Foundation
import HaishinKit
import RTCHaishinKit
import VPXHaishinKit

try await VideoCodecRegistry.shared.register(VPXVideoCodecFactory())
await StreamSessionBuilderFactory.shared.register(HTTPSessionFactory())

let builder = try await StreamSessionBuilderFactory.shared.make(
    URL(string: "http://localhost:8889/live/whip")!)
await builder.setMode(.publish)
if let session = await builder.build() {
    let stream = await session.stream
    try await stream.setVideoSettings(VideoCodecSettings(
        videoSize: CGSize(width: 1280, height: 720), bitRate: 2_000_000,
        codec: .vp9)) // Select .vp8 for VP8.
    // Attach the stream to your mixer, then connect the session.
}
```

Choose the codec before connecting, or before adding manual peer tracks. WHIP
negotiation and sending lock that codec until `RTCStream.close()`; attempting to
change it throws without replacing the current settings. Bitrate and other
same-codec controls can still be updated. To change codec, close the session and
create a new offer with matching tracks.

For WHEP, register the factory and select `.playback`. The receive offer includes
VP8/VP9 only when a decoder for that format is registered; the peer selects a
compatible codec. Sending and receiving use the common codec pipeline. Software
encoding performance depends on frame size, frame rate, and the device.

VP8 uses [RFC 7741](https://www.rfc-editor.org/rfc/rfc7741.html); VP9 uses
[RFC 9628](https://www.rfc-editor.org/rfc/rfc9628.html). The receiver checks optional
payload descriptors, reassembles complete frames, and waits for a new keyframe
after a fragmented frame is lost. Loss recovery still depends on the sender
providing periodic keyframes. Codec registration does not add VP8/VP9 support to
other transports.

Padding-only bandwidth probes advance the RTP sequence without invalidating a
frame. Sequential SSRC replacement on the same track is accepted at a new frame
boundary after the active source has sent no media for at least one second. The
receiver clears the old reassembly state, waits for a valid keyframe, and maps the
new timestamp origin onto its existing timeline using the elapsed inactivity.
This does not combine concurrently active sources or enable simulcast.

## Development verification

This is a development check, not release verification. Tested on 2026-11-29 with
code revision `0fe28fb811345084504ba2b9616a3e7c5d4746ee`, macOS 27.2.1 (26B131),
arm64, Xcode 27.2, and localhost MediaMTX 1.21.4. A live Swift test signal used
1280×720, 30 fps, a 3 Mbps target, two-second keyframes, and stereo Opus at 48 kHz.

Swift WHIP publishing and Swift WHEP receiving were tested together. Each codec
was stopped and republished; the table records the final 20-second receive window.

| Codec | Decoded video | Decoded audio frames per channel | First decoded video | Callback latency p50 / p95 |
| --- | --- | --- | --- | --- |
| VP8 | 604 frames, 1280×720 | 1,041,408 | 257 ms | 42 / 450 ms |
| VP9 profile 0 | 544 frames, 1280×720 | 1,031,168 | 2,115 ms | 41 / 68 ms |

Both audio captures passed the left 440 Hz / right 880 Hz tone check on a central
one-second window, with channel RMS near 0.056. No decoded-frame callback gap
exceeded 500 ms in either final window. These are short-run observations, not
long-term throughput or display-freeze guarantees.

Latency measures the publisher's runtime timestamp overlay to the decoded-frame
callback, on the same Mac wall clock. The overlay has 1 ms resolution; wall-clock
adjustment uncertainty was not separately measured. Display latency, audible
speaker output, and A/V synchronization were not measured. Joining a stream can
wait for its next periodic keyframe. Initial VP8 testing exposed selection of the
first offered codec instead of the received RTP payload; the routing fix was
covered by a regression test before both codecs were retested successfully.

