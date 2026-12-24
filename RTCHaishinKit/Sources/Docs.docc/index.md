# ``RTCHaishinKit``
This module supports WHIP/WHEP protocols.

@Metadata {
    @PageImage(purpose: icon, source: "rtchaishinkit-icon.svg", alt: "Real-time two-way communication")
    @PageImage(purpose: card, source: "rtchaishinkit-card.svg", alt: "Real-time two-way communication")
}

## 🔍 Overview
RTCHaishinKit implements the WHIP and WHEP protocols. It internally uses a library that is built from [libdatachannel](https://github.com/paullouisageneau/libdatachannel) and converted into an xcframework.

## 🎨 Features
- Publish(WHIP)
  - H.264, VP8, VP9, and Opus.
- Playback(WHEP)
  - H.264, VP8, VP9, and Opus.

VP8/VP9 require a registered codec implementation, such as the optional
VPXHaishinKit product. VP9 uses 8-bit profile 0. RTP carries one spatial layer;
simulcast and sending scalable video layers are not supported.

## 📓 Usage
### Logging
- You can define a wrapper for `rtcInitLogger`.
```swift
await RTCLogger.shared.setLevel(.debug)
```

### Session
Currently designed to work with the Session API.
```swift
import HaishinKit
import RTCHaishinKit

await StreamSessionBuilderFactory.shared.register(HTTPSessionFactory())
```

### VP8 and VP9

See <doc:vpx> for setup, supported profiles, and verification.

## Topics

### Video codecs
- <doc:vpx>
