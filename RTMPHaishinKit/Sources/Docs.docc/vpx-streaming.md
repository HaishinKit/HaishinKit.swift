# VP8 and VP9 streaming with VPXHaishinKit

Register optional software VPX codecs once, then select VP8 or VP9 in normal RTMP video settings.

Add the `HaishinKit`, `VPXHaishinKit` and `RTMPHaishinKit` products to the application target.
RTMPHaishinKit has no production dependency on libvpx. Register before constructing connections:

```swift
import HaishinKit
import VPXHaishinKit
import RTMPHaishinKit

try await VideoCodecRegistry.shared.register(VPXVideoCodecFactory())
let connection = RTMPConnection()
let stream = RTMPStream(connection: connection)
try await stream.setVideoSettings(.init(
    videoSize: .init(width: 640, height: 480), bitRate: 1_000_000,
    expectedFrameRate: 30, codec: .vp9 // Or .vp8.
))
// Attach your MediaMixer output and wait for its first captured frame to reach stream,
// or prime input with await stream.append(firstSample), before publishing.
try await connection.connect("rtmp://localhost/live")
try await stream.publish("vpx")
// Continue forwarding paced captured samples.
```

Initial video metadata, including numeric `videocodecid`, is generated once inside `publish` and
requires at least one captured frame to have reached the stream beforehand. Attaching an input
alone does not guarantee that its first frame has arrived.

For playback, register the factory, construct a connection/stream, attach an output or view, and use
`RTMPStream.play` normally. No receiver-side encoder settings are needed. Default connections
advertise encoding and decoding independently as `vp08`/`vp09`. Existing connections and explicitly
overridden capability maps are not rewritten after registration. Without an appropriate decoder,
supported audio continues while VP8/VP9 video is ignored.

## Media format

This implementation supports VP8 and VP9 profile 0 with 8-bit SDR 4:2:0 output. Software encoding
and decoding use the registered VPX implementation. HDR, high-bit-depth decoding, 4:4:4, multitrack
streaming and automatic tone mapping are not included. Records explicitly signaling PQ or HLG
in either vpcC or the Core Media transfer-function extension are rejected in this SDR transport path; unspecified transfer characteristics remain accepted. SRT and RTC transport support is unchanged.

VP8 playback currently accepts video-range samples only. Full-range VP8 is ignored because the
registered decoder cannot recover its container-only range flag. This does not restrict full-range
VP8 forwarding/publishing or VP9 playback, whose bitstream carries its range.

Registered playback preserves recognized SDR primaries, transfer function and YCbCr matrix
from the sequence configuration in decoded pixel-buffer attachments and output format descriptions.
Explicit Core Media color extensions take precedence when supplied; unambiguous VP9 bitstream
signals can fill fields omitted by the container. Fields with no recognized source remain unset;
this is metadata propagation, without pixel conversion or tone mapping.

The registered input adapter converts and scales BGRA, NV12 and I420 with VideoToolbox where available
and defaults to Accelerate on iOS/tvOS 15. Accelerate requires even input dimensions. Software encoding runs
synchronously on the stream's processing executor; choose settings appropriate for the device.

VPX encoder output includes a version-1 `vpcC` atom (version/flags plus the VP configuration record).
Enhanced RTMP sends this payload in SequenceStart and sends full compressed frames in CodedFrames,
without a composition-time field. PTS starts at zero or another nonnegative time and increases.
Generated `videocodecid` metadata uses the numeric FourCC. The receiver also accepts CodedFramesX
for interoperability with MediaMTX, and waits for a keyframe to recover dimensions. After a new
sequence, interframes are skipped until a usable keyframe arrives. Standalone VPX encoders and
externally compressed samples remain usable, provided their matching format description includes
a valid version-1 `vpcC` atom.

## Server compatibility

The server must support the selected Enhanced RTMP codec in both publish and playback directions.
Support for VP9 does not imply support for VP8. In particular, MediaMTX 1.21.4 accepts VP9 but rejects
the `vp08` FourCC on RTMP input. VP8 library packet/stream tests therefore do not establish a successful
VP8 MediaMTX connection. Check the intended server before selecting VP8 in an application.
