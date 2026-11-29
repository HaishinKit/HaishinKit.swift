# Share an iOS screen

Publish screen content and audio from the iOS example using ScreenCaptureKit.

## Requirements

Build **Example iOS** with Xcode 27 or later and run it on an iPhone or iPad
with iOS/iPadOS 27 or later. Screen capture requires a physical device; the
Simulator can build the sample but cannot capture a screen.

Select your development team and let Xcode sign the app with a development
provisioning profile. The example includes the screen-capture usage description
and the `screen-capture` and `audio` background modes. Keep these settings in an
app that captures the display while backgrounded. Authorize capture through the
system picker on the device.

## Try the example

1. Save a publishing endpoint and codec settings in **Preference**.
2. Open **Screen sharing** and choose **Share display…** or **Share this app…**.
3. Confirm the content in the system picker and choose whether to enable the microphone.
4. Tap **Start publishing** and check video and audio on the receiving device.
5. **Stop publishing** leaves capture active. **Stop sharing and publishing**, leaving
   the tab, or stopping sharing through the system ends capture and the connection.

Full-display capture can continue when you switch to another app. The sample has
no live capture preview, so capturing its own interface does not create a recursive
preview. Audio availability depends on the selected app and protected content.

## Buffer flow

`SCContentSharingPicker` supplies the authorized filter. `SCStream` sends screen,
app-audio, and optional microphone buffers to separate bounded queues. A manual
`MediaMixer` receives video on track 0, app audio on audio track 0, and microphone
audio on track 1. When enabled, the microphone drives audio mixing; otherwise app
audio does. The audio session mixes with other apps and uses a recording category
only when the microphone is enabled. Monitoring is disabled to avoid local audio
feedback.

The mixer uses passthrough video, so it does not depend on the foreground preview
render loop. The sample requests 720 × 1280 capture and encodes a fixed portrait
720 × 1280 stream, letterboxing rotated content. Rotation metadata is applied with
a bounded software-rendered buffer pool so rotation does not require background GPU
work. Under load, queued video frames can be dropped. This example does not add
camera overlays, local recording, automatic reconnection, or HDR capture.

This example supports outbound SRT caller mode only; listener and rendezvous
connections are rejected. A canceled handshake can finish later; its output is
detached immediately and its own session is closed when it settles. Each new
publishing attempt gets a fresh session, and each sharing run gets a fresh mixer.

The existing camera and ReplayKit examples remain available on older supported OS
versions and can still build with an older SDK. The new tab appears only on iOS/iPadOS 27 and later.

See Apple's [Capturing screen content on iOS](https://developer.apple.com/documentation/screencapturekit/capturing-screen-content-on-ios)
for the system picker and provisioning setup.
