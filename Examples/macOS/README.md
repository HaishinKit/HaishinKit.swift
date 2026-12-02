# 🖥️ macOS example

The Publish screen can record the mixed preview independently of a network connection.

## ⏺️ Recording

Choose **Record preview** in the Recording section, then **Stop recording** to finalize the MP4. **Include audio** is available when an audio input or the test signal is enabled. Recording uses H.264 video and optional 48 kHz stereo AAC audio; the mixer must use SDR and even canvas dimensions.

Recordings remain in the app's Application Support recordings folder. Use **Open recordings folder** to find them or **Save recording as…** to export a copy. Leaving Publish or quitting the app finalizes an active recording.

## 🎥 USB capture

Inputs are assigned stable track numbers. The first video and audio inputs use track 0; **Add video input** and **Add audio input** create additional tracks. Select a different device for each track. In the scene editor, add a capture input ScreenObject and select its **Video input track** to display each camera. Audio inputs are mixed into 48 kHz stereo; screen sharing replaces video track 0.

Connect a compatible camera or capture card, then select it under **Capture devices → Camera / capture card**. Select the card's HDMI audio separately under **Audio input**. Video and audio may appear under different names. Grant camera and microphone access when requested.

Enable **Monitor audio on this Mac** to hear the mixed audio through the current Mac output. Use headphones when monitoring a microphone to avoid feedback. Monitoring is off by default and does not control whether audio is published or recorded.

If Audio Engine cannot select an external audio input, try **Settings → Capture → Audio input capture → AVCaptureSession**. Disconnecting an explicitly selected device does not silently select another microphone; reconnect it or choose another input. Use **Refresh inputs** if needed.

USB capture-card routing and hot-plug behavior still require verification with the specific hardware. Automated recording checks use generated video and audio.
