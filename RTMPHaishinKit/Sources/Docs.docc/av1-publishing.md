# AV1 publishing with AOMHaishinKit

Publish AV1 through Enhanced RTMP using an application-wide registered encoder.

Add `HaishinKit`, `AOMHaishinKit` and `RTMPHaishinKit` products to the application target.
RTMPHaishinKit has no production dependency on libaom; the software encoder remains optional.
Register once at startup, before constructing connections, then select AV1 through normal settings:

```swift
import AOMHaishinKit
import HaishinKit
import RTMPHaishinKit

try await VideoCodecRegistry.shared.register(AOMVideoCodecFactory())
let connection = RTMPConnection()
let stream = RTMPStream(connection: connection)
try await stream.setVideoSettings(.init(
    videoSize: .init(width: 640, height: 480),
    bitRate: 1_000_000, expectedFrameRate: 30,
    codec: .av1
))
try await connection.connect("rtmp://localhost/live")
try await stream.publish("av1")
// Route your MediaMixer's output to stream, or append paced captured video samples.
// await stream.append(sampleBuffer)
```

The library creates the registered encoder. Callers do not construct `AOMVideoEncoder` or forward
encoded packets manually. The usual audio path remains available for AAC or Opus. Use
`codecFactoryIdentifier: "aom"` when selecting that factory explicitly among multiple AV1 factories.
Without a matching registered encoder, applying AV1 settings throws rather than substituting H.264.
For registered VP8/VP9 publishing and playback, see <doc:vpx-streaming>.

## Connection and media boundaries

Default connections snapshot AV1 encoding capability at construction, after factory registration.
Existing connections and explicitly overridden capability maps are not modified by later registration.
AV1 decoding is advertised independently; the registered AOM factory also enables 8-bit SDR software
playback when AV1 hardware decoding is unavailable. Native decoding retains priority. The receiving server must support Enhanced RTMP AV1 ingestion.

The encoder provides an `av1C` configuration in its sample descriptions. RTMP sends SequenceStart
followed by CodedFrames, preserving OBUs and keyframe flags. AV1 timestamps use PTS without a HEVC
composition-time field; an initial PTS of zero is accepted. Generated metadata uses the numeric `av01` FourCC value for AV1. External encoders may provide a four-byte `av1C` record without configuration OBUs when their first sync sample supplies the sequence header.

## Input requirements

The registered AOM adapter encodes 8-bit SDR. On iOS/tvOS 16+ and macOS 12+, it converts and scales
BGRA, NV12 or I420 to the configured even dimensions. iOS/tvOS 15 require caller-prepared video-range
I420 at the configured size. HDR/high-bit-depth software encoding and tone mapping are unsupported.
Software encoding is synchronous on the stream's processing executor; choose resolution, frame rate
and bitrate appropriate for the device. Pace input to its timestamps for live publishing.

The standalone `AOMVideoEncoder` API remains available for applications that manage encoding themselves.
Its compressed samples can still be passed to `RTMPStream.append`. Such applications must advertise
AV1 encoding explicitly if they do not register a factory, and provide matching metadata through
`publish(_:type:metadata:)` when no captured input establishes it. Keep compressed-video input separate
from a second raw-video source to avoid encoding the same video twice.
