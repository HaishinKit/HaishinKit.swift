# Enhanced RTMP
The support status of Enhanced RTMP in RTMPHaishinKit.

## Overview
An extended RTMP standard called Enhanced RTMP is being developed by the Veovera Software Organization.
Please check [this repository](https://github.com/veovera/enhanced-rtmp/) for the specifications.

## [Enhanced RTMP v1 support](https://github.com/veovera/enhanced-rtmp/blob/main/docs/enhanced/enhanced-rtmp-v1.md)

| Video codec | Publishing | Playback |
| --- | --- | --- |
| HEVC | ☑️ | ☑️ |
| HEVC Main10 HDR (HLG) | ☑️ | ☑️ |
| VP9 (registered VPX) | ☑️ | ☑️ |
| AV1 (optional AOM encoding / native or registered decoding) | ☑️ | ☑️ |

| Other features | Status |
| --- | --- |
| Enhancing onMetaData (`videocodecid` FourCC) | ☑️ |
| Extending NetConnection connect Command (`fourCcList`) | ☑️ |
| Metadata Frame | — |

☑️ Supported · — Not implemented. Codec availability also depends on the device.

### HDR with HEVC and HLG

To publish the mixer's 10-bit BT.2100 HLG output, configure both the mixer and the encoder before publishing:

```swift
import HaishinKit
import RTMPHaishinKit
import VideoToolbox

try await mixer.setDynamicRangeMode(.hdr)
var settings = await stream.videoSettings
settings.profileLevel = kVTProfileLevel_HEVC_Main10_AutoLevel as String
try await stream.setVideoSettings(settings)
```

The capture device must support the requested HDR format. The server must accept Enhanced RTMP HEVC and preserve the HEVC configuration and video data.

HLG color information is carried in the HEVC bitstream. Publishing preserves the source color primaries, transfer function, and YCbCr matrix. Playback reads this information from the HEVC sequence header and decodes HDR video to 10-bit pixel buffers; no receiver-side encoder settings are needed.

Use `PiPHKView` for system-managed video display. When using `MTHKView`, explicitly match its display mode to the mixer or expected incoming stream:

```swift
hkView.setDynamicRangeMode(.hdr)
```

Call `setDynamicRangeMode(.sdr)` when returning to SDR. Incoming frames do not change this selection. HDR mode converts HLG video to floating-point linear BT.2020 values for EDR display on iOS 16 or later and macOS; HDR brightness requires a compatible display. This preserves SDR video brightness when composing SDR assets into an HDR mixer. On tvOS, use `PiPHKView` for HDR display. Verify appearance on a physical HDR-capable device.

This supports HLG carried in HEVC. It does not implement `VideoPacketType.Metadata` (`colorInfo`), HDR10 mastering metadata, or Dolby Vision signaling.

### AV1 playback

AV1 playback prefers the system VideoToolbox hardware decoder. When hardware support is absent, a registered AV1 decoder such as AOM is selected. Default connection capabilities reflect both hardware and registered decoders. For optional software encoding through registered AOM, see <doc:av1-publishing>.

Without hardware decoding or a registered decoder, incoming AV1 video is ignored while supported audio continues to play. The stream stays connected; an unsupported video codec does not stop audio playback.

Use the normal `RTMPStream.play` flow; no receiver-side encoder settings are needed. The server must support Enhanced RTMP AV1 and preserve its `av1C` sequence configuration and low-overhead OBU frame data. Configuration records without a Sequence Header OBU are completed from an in-band sequence header in the first sync sample. AV1 `CodedFrames` packets have no composition-time field; their RTMP timestamp is the presentation timestamp. Playback also accepts AV1 `CodedFramesX`, as emitted by MediaMTX, with the same payload and timestamp handling.

The receive tests include 8-bit and 10-bit Main-profile samples. Verify playback on a physical AV1-capable device; simulators and older hardware may not expose an AV1 hardware decoder. AV1 HDR metadata and display validation are outside this implementation.

See [AV1 playback and device support](https://docs.haishinkit.com/swift/latest/documentation/haishinkit/av1-playback) for model generations, official specifications, and the runtime capability check.

## [Enhanced RTMP v2 support](https://github.com/veovera/enhanced-rtmp/blob/main/docs/enhanced/enhanced-rtmp-v2.md)

| Codec | Publishing | Playback |
| --- | --- | --- |
| VP8 (Enhanced Video, registered VPX) | ☑️ | ☑️ |
| AV1 HDR (Enhanced Video) | — | — |
| Opus (Enhanced Audio) | ☑️ | — |

| Other features | Status |
| --- | --- |
| Enhancements to RTMP and FLV | — |
| Enhancing onMetaData (`audiocodecid` FourCC) | ☑️ |
| Reconnect Request | — |
| Multitrack Streaming via Enhanced RTMP | — |
| Enhancing NetConnection connect Command (`fourCcList`, `audioFourCcInfoMap`, `videoFourCcInfoMap`) | ☑️ |

☑️ Supported · — Not implemented. Codec availability also depends on the device.

### Connection capabilities

The default connect command sends `fourCcList`, `audioFourCcInfoMap` and
`videoFourCcInfoMap`. It advertises HEVC encoding/decoding and Opus encoding.
AV1 decoding is advertised when hardware support or a registered decoder is available. AV1 encoding is advertised when an AV1 encoder factory is registered before connection creation.
The connection initializer can override these properties. This does not claim
support for reconnection or multitrack streaming.

See <doc:vpx-streaming> for optional VPX registration, input requirements and server compatibility.

## Notice
Enhanced RTMP also requires support on the server side. Please check the support status of the server you are using.
