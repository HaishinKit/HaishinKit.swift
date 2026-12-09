# ``VPXHaishinKit``

Standalone software VP8 and VP9 encoding and decoding.
@Metadata {
    @PageImage(purpose: icon, source: "vpxhaishinkit-icon.png", alt: "Stacked video frames for VP8 and VP9")
    @PageImage(purpose: card, source: "vpxhaishinkit-card.png", alt: "Stacked video frames for VP8 and VP9")
}

This optional product retains its standalone encoder/decoder API and adds
``VPXVideoCodecFactory`` for application-wide registration with the common `VideoCodecConvertible` interface.
The optional product depends on HaishinKit; the core target does not depend on the native codec.
Register the factory for [Enhanced RTMP publishing and playback](https://docs.haishinkit.com/swift/latest/documentation/rtmphaishinkit/vpx-streaming).
RTCHaishinKit also supports VP8/VP9 over RTP for WHIP/WHEP after factory registration. SRT support is unchanged.
See [video codec registration](https://docs.haishinkit.com/swift/latest/documentation/haishinkit/video-codec-registration)
for lifecycle, internal selection and input conversion.

## Installation

This product is available on main, but is not included in the released 2.3.0 package:

```swift
.package(url: "https://github.com/HaishinKit/HaishinKit.swift.git",
         branch: "main")
```

Add `.product(name: "VPXHaishinKit", package: "HaishinKit.swift")` to your target.
After publication, replace the main branch with a release containing this product.

## Standalone conversion

The following function needs no `import HaishinKit` or shared codec registration:

```swift
import CoreMedia
import VPXHaishinKit

func roundTrip(_ references: [CMSampleBuffer]) throws -> [CMSampleBuffer] {
    let settings = VPXVideoCodecSettings(bitRate: 1_000_000, format: .vp9)
    let encoder = try VPXVideoEncoder(settings: settings)
    let decoder = try VPXVideoDecoder(format: .vp9)
    defer { encoder.invalidate(); decoder.invalidate() }
    var restored: [CMSampleBuffer] = []
    for reference in references {
        for packet in try encoder.encode(reference) {
            restored += try decoder.decode(packet)
        }
    }
    for packet in try encoder.finish() {
        restored += try decoder.decode(packet)
    }
    return restored
}
```

`encode` and `decode` synchronously return owned Core Media samples. Copying encoded
bytes and decoded pixels before libvpx reuses its buffers makes retained outputs safe.
The classes are deliberately non-Sendable: create and use each instance on one actor
or serial executor. Software compression runs on that caller; use a worker executor
for UI applications. The APIs throw errors directly rather than dropping outputs
through an asynchronous continuation.

## Settings and lifecycle

VP8 and VP9 use 8-bit SDR 4:2:0. The encoder accepts only video-range planar
I420 (`kCVPixelFormatType_420YpCbCr8Planar`), with dimensions exactly matching
`videoSize`. It passes the three planes and their row strides directly to libvpx
while the input pixel buffer is locked. The caller is responsible for color-space
conversion, range normalization, and resizing before encoding. NV12, RGB, full-range,
10-bit, and mismatched dimensions are rejected rather than converted implicitly.
Encoded width/height must be positive even integers, within the codec limit, and
their product must not exceed 16,777,216 pixels. VP9 high-bit-depth and 4:4:4 are not supported.

PTS values must be numeric, epoch zero, and strictly increasing after conversion
to a microsecond timebase. Numeric positive input durations are preserved to that
precision; otherwise the frame-rate hint provides a duration. The hint must be finite
and between 0.001 and 1,000,000 fps. Keyframe intervals are timestamp-based, between
one microsecond and one hour, so skipped inputs do not extend the keyframe interval.

Compression uses realtime, zero-lookahead operation with no intentional frame drops
or frame reordering. Average and constant bitrate modes are available. Call `update`
to change bitrate and frame-rate hints. Changing codec, dimensions,
bitrate mode, or keyframe interval requires a new encoder and is rejected by `update`.
`finish` drains the encoder and rejects further input; repeated calls return no
packets. `invalidate` releases resources and is safe to call repeatedly. Construct
new encoder/decoder instances to restart.

The decoder consumes raw compressed VP8/VP9 samples with a matching format description,
and returns NV12 frames with the packet PTS/duration and decoded full/video range.
The caller must demultiplex a container and supply packet timing; this module does not
read/write MP4, IVF, or WebM files, nor add RTP/TS framing. RTMPHaishinKit supplies Enhanced RTMP framing when these codecs are selected.
Recognized SDR colorimetry is retained as described below; other container metadata remains the caller’s responsibility.

Encoding and decoding follow the package's platform minimums. Standalone encoders accept
matching I420. Registered adapters use VideoToolbox for conversion and scaling where
available, and automatically use vImage on iOS/tvOS 15 for even-sized 8-bit SDR input.
To explicitly select vImage, register `VPXVideoCodecFactory(pixelTransferStrategy: .accelerate)`.

The libvpx artifact supports arm64, including Apple silicon
simulators; it does not include Intel slices. Preserve the libvpx LICENSE and PATENTS
notices from libvpx-xcframework when distributing an app.

## SDR color metadata

Decoded images and their output format descriptions retain recognized SDR color primaries,
transfer function and YCbCr matrix from the compressed sample's format description.
Recognized Core Media extensions take precedence per field; version-1 `vpcC` values provide the next source.
Missing fields may then use unambiguous VP9 bitstream signals. BT.601 alone supplies only its matrix;
Bare VP9 BT.2020 supplies only primaries: it identifies neither a transfer curve nor constant/nonconstant luminance. Values remain unset when no recognized source
supplies them, rather than guessing from resolution or codec. Each output is updated independently, clearing
prior color/gamma tags when no current recognized source supplies them. A valid GammaLevel accompanies
UseGamma; an invalid or missing explicit gamma exponent does not invent a transfer curve. H.273 gamma 2.2/2.8 code points retain their exponent, and equivalent PAL/SMPTE primaries and matrix codes use the corresponding Core Video constants.

This copies metadata without converting pixel values. The decoder's native full/video pixel range
is unchanged. It does not enable HDR, high-bit-depth output, tone mapping or full-range VP8 RTMP
playback. Other container metadata remains the caller's responsibility.

## Encoder statistics

Read ``VPXVideoEncoder/statistics`` on the encoder's actor or serial executor,
then send the value snapshot to VQMetrix's UI, history store, or report:

```swift
let snapshot = encoder.statistics
print(snapshot.submittedFrameCount, snapshot.outputPacketCount, snapshot.encodedByteCount)
print(snapshot.lastEncodingDuration, snapshot.averageEncodingDuration,
      snapshot.maximumEncodingDuration, snapshot.totalEncodingDuration)
```

Durations are monotonic wall-clock seconds inside successful native frame-encode calls,
including scheduling delays. They exclude caller conversion, input validation, output
copying, failed encode calls, and `finish()` flushing. They are not CPU utilization,
thermal state, energy use, or end-to-end latency. Packet/byte counters include drained
output. Counters live for the encoder's lifetime, survive invalidation, and are not
reset by settings updates. Snapshots are Codable and Sendable.

## Verification

Run `swift test --filter VPXVideoCodecTests` for both codec round trips, owned outputs,
keyframe timing, settings updates, unsupported input/dimension rejection, malformed packets, and lifecycle checks.
`swift run --package-path VPXHaishinKit/Tests/Consumer Consumer` exercises a separate
SwiftPM consumer importing only the public VPX API, through the public standalone API. The optional module depends on HaishinKit; the core does not depend on libvpx.

The published libvpx 1.17.0 artifact includes embedded DWARF debug information in its static libraries. Retain the final app archive and matching app dSYM for symbolication.

## Topics

### Encoding and decoding

- ``VPXVideoEncoder``
- ``VPXVideoDecoder``

### Configuration and failures

- ``VPXVideoCodecSettings``
- ``VPXVideoCodecSettings/Format``
- ``VPXVideoCodecSettings/BitRateMode``
- ``VPXVideoCodecError``

### Measurement

- ``VPXVideoEncoderStatistics``
