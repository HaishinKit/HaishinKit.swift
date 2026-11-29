# Register video codec strategies

Register optional implementations once for the application, then let the library create independent codec instances.

## Register at startup

```swift
import HaishinKit
import AOMHaishinKit
import VPXHaishinKit

try await VideoCodecRegistry.shared.register(AOMVideoCodecFactory())
try await VideoCodecRegistry.shared.register(VPXVideoCodecFactory())

let capabilities = await VideoCodecRegistry.shared.capabilities
// encoding and decoding contain AV1, VP8 and VP9, plus built-in VideoToolbox formats.
```

Registration is application-wide, not attached to a StreamSession builder. Perform it before
creating/configuring streams. Importing a product does not register it automatically. Reusing a
factory identifier, including the reserved `videotoolbox` fallback identifier, throws `VideoCodecError.duplicateFactory`; keep registration in application
startup rather than a view's repeating task. For overlapping implementations the first registered
factory wins. An explicit `codecFactoryIdentifier` can choose another registered implementation.

`VideoCodecRegistry.factories` lists explicit registrations. Its `capabilities` also includes the
built-in VideoToolbox fallback: H.264/HEVC encoding and decoding, plus hardware AV1 decoding when
available. This is a codec-layer capability, not a promise that a transport supports that codec.
No AOM/libvpx dependency is added to the core HaishinKit target. The optional AOMHaishinKit and
VPXHaishinKit products depend on the common interfaces and retain their standalone APIs.

## Selection and the transport boundary

`VideoCodecSettings.codec` is the explicit bitstream selector. `nil` retains the existing
profileLevel-based VideoToolbox encoding path. The library's outgoing processor resolves a
registered factory when an explicit codec is configured, creates a fresh strategy and calls it
on the stream's serial executor. Normal incoming processing preserves built-in decoders for their supported formats, including hardware AV1.
Registered decoders are selected automatically only when the built-in factory lacks the format.
Explicit low-level registry selection still permits a registered decoder.
Factories never share a mutable native codec instance between streams.

A setting can express the selection without constructing an encoder manually:

```swift
var settings = VideoCodecSettings()
settings.codec = .av1
settings.codecFactoryIdentifier = "aom" // Optional when only one factory matches.
```

**Transport support is separate from codec registration.** RTMP supports registered AV1/VP8/VP9 encoding
through Enhanced RTMP, in addition to H.264/HEVC. Register before constructing the connection so
its default advertisement includes optional encoding and decoding support. RTCHaishinKit supports registered VP8/VP9
publishing and receiving; VP9 uses 8-bit profile 0. SRT rejects AV1/VP8/VP9, and RTC continues to reject AV1.
Capability menus should apply transport support as an additional filter. Existing H.264/HEVC
behavior and standalone AOM/VPX use remain available. See
[AV1 publishing](https://docs.haishinkit.com/swift/latest/documentation/rtmphaishinkit/av1-publishing),
[VP8/VP9 RTMP streaming](https://docs.haishinkit.com/swift/latest/documentation/rtmphaishinkit/vpx-streaming)
and the RTC reference for WHIP/WHEP setup and limitations.

## The common interface

`VideoCodecConvertible` is the processing strategy interface. The internal `VideoCodec` selects and owns the strategy. The previous internal VideoToolbox implementation
is named `VideoToolboxCodec`. `VideoToolboxCodecFactory`, `AOMVideoCodecFactory` and
`VPXVideoCodecFactory` all create that same interface. A custom Sendable factory supplies a stable
identifier and encoding/decoding capabilities, and creates a fresh non-Sendable native strategy.
The library confines that strategy to one serial executor; implementations must release native
resources on destruction and make explicit invalidation safe to repeat.

Strategies accept samples with `convert`, update common encoder controls with `update`, drain
pending output with `finish`, and release resources with `invalidate`. Conversion may produce
zero or more outputs, synchronously or asynchronously. `finish` must emit pending output before
returning. Native failures remain errors; codecs and HDR support are not silently substituted.

`VideoCodecSession` is an actor-owned low-level handle for testing or callers that need a codec
without a network stream. Its output is a single-consumer AsyncStream. Each `make` returns a new
instance; invalidating one does not affect another or remove its factory registration.

```swift
let encoder = try await VideoCodecRegistry.shared.make(
    .av1, operation: .encode,
    configuration: .init(videoSize: .init(width: 640, height: 480), bitRate: 1_000_000)
)
let output = await encoder.outputStream
let reader = Task {
    for await sample in output {
        // Consume owned compressed samples at the appropriate media boundary.
    }
}
// try await encoder.append(sampleBuffer)
try await encoder.finish() // Drain output before closing the sequence.
await reader.value
```

`invalidate` cancels without draining. Codec handles are independent of a network session's close;
finish or invalidate handles that the application owns. Coordinate a bounded input cadence with
output consumption: this low-level sequence buffers output and does not implement network backpressure.

## Software input and settings

Registered AOM/VPX adapters accept 8-bit SDR BGRA, NV12 or video-range I420 samples. They convert and
scale to the configured even I420 dimensions with VideoToolbox pixel transfer on iOS/tvOS 16 and later and macOS 12 and later. On iOS/tvOS 15, input must already be video-range I420 at the configured dimensions. Already matching
I420 input avoids conversion. The standalone encoders keep their original caller-prepared-I420
contract. HDR and other input pixel formats are rejected; this adapter does not tone map or add
high-bit-depth software encoding. The common VideoToolbox factory's default encoding profiles
are 8-bit SDR as well. The existing profileLevel-based VideoToolbox path retains its HDR settings.

`VideoCodecConfiguration` covers size, target bitrate, expected frame rate, maximum keyframe interval,
rate-control mode and scaling. Software implementations allow in-place bitrate/frame-rate updates;
other native settings require a new instance. Input conversion retains sample timing; native encoders apply their documented timestamp precision.
Encoded keyframe flags come from native output classification rather than copied input attachments.
Encoded color metadata is limited to the existing native codec implementation; no new HDR or
end-to-end colorimetry guarantee is introduced. Size, bit depth and actual server compatibility
still need validation for the intended application.

## Common output measurements

The internal `VideoCodec` controller owns `totalBytes` and `totalOutputBuffers`; concrete
`VideoCodecConvertible` implementations only deliver samples to a thread-safe output receiver.
The common controller counts nonempty compressed video buffers once, before muxing and network
submission. Decoded image buffers and unsuccessful input submissions are not counted as encoder output.
These are internal measurements for library statistics integration, not a new transport statistics API.

An active output context exposes an atomic snapshot of both cumulative values. No measurement is
reported before the first input, during decoding, or after stopping. Bitrate/frame-rate updates retain
the context; strategy replacement or structural settings changes start a new context. Native session
recreation inside the same strategy need not reset cumulative counters. An internal identity prevents
subtracting snapshots across a reset. Callbacks capture their original counter storage, so late output
from an invalidated context cannot increase current totals or enter the replacement output sequence.
There is no measurement timer in this processing layer.
