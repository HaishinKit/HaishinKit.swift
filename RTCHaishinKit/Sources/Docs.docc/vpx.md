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

When applying a VP8/VP9 answer, the peer validates the current stream settings
against the remote `max-fs` (16×16 macroblocks, including per-dimension bounds)
and `max-fr` (frames per second). An excessive setting throws before applying
the answer. Later settings updates use the same limits and leave the previous
settings intact on rejection. This applies to WHIP and manually added outgoing
video tracks. Closing the peer removes its limits. No automatic resizing or
frame-rate adjustment takes place. Set `expectedFrameRate` to the actual input
cadence; nil is checked as 30 fps. This is configuration validation, not a
measurement or throttle of externally supplied compressed samples.

For WHEP, register the factory and select `.playback`. The receive offer includes
VP8/VP9 only when a decoder for that format is registered; the peer selects a
compatible codec. Sending and receiving use the common codec pipeline. Software
encoding performance depends on frame size, frame rate, and the device.
The receive offer declares `max-fr=30` and `max-fs=65536` (16×16 macroblocks),
consistent with the keyframe pixel budget below.

VP8 uses [RFC 7741](https://www.rfc-editor.org/rfc/rfc7741.html); VP9 uses
[RFC 9628](https://www.rfc-editor.org/rfc/rfc9628.html). The receiver checks optional
payload descriptors, reassembles complete frames, and waits for a new keyframe
after a fragmented frame is lost. Loss recovery still depends on the sender
providing periodic keyframes. Transport support remains separate; see the RTMP reference for Enhanced RTMP VP8/VP9 support. SRT does not support these codecs.

Padding-only bandwidth probes advance the RTP sequence without invalidating a
frame. Sequential SSRC replacement on the same track is accepted at a new frame
boundary after the active source has sent no media for at least one second. The
receiver clears the old reassembly state, waits for a valid keyframe, and maps the
new timestamp origin onto its existing timeline using the elapsed inactivity.
This does not combine concurrently active sources or enable simulcast.
VP9 frame headers must indicate profile 0. Each compressed input sample must contain one raw VP9 frame; multi-frame superframes are discarded rather than sent as one RTP picture. Configure other registered encoders for single-frame, low-latency output, as VPXHaishinKit does. Keyframe admission is limited to
16,777,216 pixels; this check applies to keyframes, not every possible decoder resize.

## Development verification

This is a development check, not release verification. Tested on 2026-11-30 with
code revision `756a8e6929dbc88d47d659f3fa2c7a3a7b28b196`, macOS 27.2.1 (26B131),
arm64, Xcode 27.2, and localhost MediaMTX 1.21.4. A live Swift test signal used
1280×720, 30 fps, a 3 Mbps target, two-second keyframes, and stereo Opus at 48 kHz.

Swift WHIP publishing and Swift WHEP receiving were tested together, using optimized
Release SDK and probe builds. Both codecs were republished after earlier Debug trials.
The table records a nominal 20-second receive window, including queued output
delivered while closing the session. Changing codec after connection was rejected
without interrupting publishing.

| Codec | Decoded video | Decoded audio frames per channel | First decoded video | Callback latency p50 / p95 |
| --- | --- | --- | --- | --- |
| VP8 | 603 frames, 1280×720 | 1,053,696 | 575 ms | 10 / 27 ms |
| VP9 profile 0 | 598 frames, 1280×720 | 1,078,272 | 1,206 ms | 8 / 13 ms |

Both audio captures passed the left 440 Hz / right 880 Hz tone check on a central
one-second window, with channel RMS near 0.056. No decoded-frame callback gap
exceeded 500 ms in either final window. These are short-run observations, not
long-term throughput or display-freeze guarantees.

Debug trials showed long callback gaps and filled the existing playback queue.
A simultaneous same-source comparison reproduced this in both the original and
reviewed implementations. Sampling identified substantial time in the existing
unoptimized pixel-conversion loop. These Debug results are a performance limitation,
not successful real-time measurements; the table above reports Release results.
The probe reads marker cells directly from decoded luminance, avoiding synchronous
GPU rendering in the stream callback.

Latency measures the publisher's runtime timestamp overlay to the decoded-frame
callback, on the same Mac wall clock. The overlay has 1 ms resolution; wall-clock
adjustment uncertainty was not separately measured. Display latency, audible
speaker output, and A/V synchronization were not measured. Joining a stream can
wait for its next periodic keyframe. Initial VP8 testing exposed selection of the
first offered codec instead of the received RTP payload; the routing fix was
covered by a regression test before both codecs were retested successfully.

