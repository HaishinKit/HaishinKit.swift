# 🖥️ macOS example

The Publish screen keeps its preview and scene list visible while the inspector switches between **Publish**, **Inputs**, **Edit**, and **Record**. Selecting a ScreenObject opens Edit. Capture settings, canvas settings, and advanced validation expand on demand. Add destinations and configure each encoder in **Publish**. Each output has its own start/stop controls. **Stop live outputs** and recording status remain visible across panels. Connection attempts cannot always be canceled; their completion depends on the transport SDK.

Recording the mixed preview does not require a network connection.

## ⏺️ Recording

Choose **Record preview** in the Recording section, then **Stop recording** to finalize the MP4. **Include audio** is available after an audio input starts successfully, or when using the test signal. Unavailable or failed audio inputs leave recording in video-only mode. Recording uses H.264 video and optional 48 kHz stereo AAC audio; the mixer must use SDR and even canvas dimensions.

Recordings remain in the app's Application Support recordings folder. Use **Open recordings folder** to find them or **Save recording as…** to export a copy. Leaving Publish or quitting the app finalizes an active recording.

## 🎥 USB capture

Inputs are assigned stable track numbers. The first video and audio inputs use track 0; **Add video input** and **Add audio input** create additional tracks. Select a different device for each track. In the scene editor, add a capture input ScreenObject and select its **Video input track** to display each camera. Audio inputs are mixed into 48 kHz stereo.

## 🪟 Screen and window sharing

Use **Video source → Add screen or window…** for each display, window, or application you want to share. Each selection gets a separate video track without replacing a camera. Use **Add to scene** on its row to create a capture ScreenObject, then position and resize it in the preview. Each row has its own **Change…** and **Stop** actions; **Stop all sharing** leaves cameras connected.

The scene file preserves ScreenObject track numbers and layout. Sharing targets must be selected again after restarting the app; system capture permissions and window selections are not stored in the scene file. Sharing captures video only; audio continues to use the selected audio inputs. Stops and failures clear that sharing's last image.

An unchanged window can take up to about a second to appear after adding or switching its scene object.

Connect a compatible camera or capture card, then select it under **Capture devices → Camera / capture card**. Select the card's HDMI audio separately under **Audio input**. Video and audio may appear under different names. Grant camera and microphone access when requested.

Enable **Monitor audio on this Mac** to hear the mixed audio through the current Mac output. Use headphones when monitoring a microphone to avoid feedback. Monitoring is off by default and does not control whether audio is published or recorded.

If Audio Engine cannot select an external audio input, try **Settings → Capture → Audio input capture → AVCaptureSession**. Disconnecting an explicitly selected device does not silently select another microphone; reconnect it or choose another input. Use **Refresh inputs** if needed.

USB capture-card routing and hot-plug behavior still require verification with the specific hardware. Automated recording checks use generated video and audio.
