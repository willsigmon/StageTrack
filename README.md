# StageTrack

A native macOS console for **one IP PTZOptics camera**. The Mac analyzes a separate RTSP video stream locally and sends camera commands over the LAN. **ProPresenter remains the encoder and publisher.** StageTrack does not access a ProPresenter project, change camera encoding settings, relay audio/video, or connect to YouTube. Moving the camera still changes the live shot, and the camera and network must support the additional viewer.

## Build and run

Use an Apple Silicon Mac, macOS 14+, and the Xcode command-line tools with a macOS 14+ SDK and Swift 5.9 or newer. The Swift package has no third-party package dependencies.

```sh
swift build
swift test
./scripts/build-app.sh
dist/StageTrack.app/Contents/MacOS/StageTrack --smoke-test
open dist/StageTrack.app
```

The script builds the release executable for `arm64`, renders its icon locally, assembles the bundle, and verifies a **local ad-hoc signature**. It does not install, notarize, or publish the app. The smoke test renders SwiftUI offscreen, starts the simulator, locks and follows a moving speaker, takes manual control and shuts down. It neither reads your settings nor contacts a camera.

**No camera or FFmpeg is needed for the simulator.** For RTSP, install a current FFmpeg with RTSP, the concat demuxer, your camera's decoder and rawvideo output (for example `brew install ffmpeg`). Lookup order is `/opt/homebrew/bin/ffmpeg`, `/usr/local/bin/ffmpeg`, then absolute directories on the app's `PATH`. A candidate that exists but cannot launch is skipped. A Finder-launched app may have a different PATH from Terminal.

## First rehearsal

Every launch opens the **simulator, paused**, even if you've previously connected a camera. Try the following before connecting:

1. Click **Edit zone**. Drag a corner to resize or the interior to move. Keep the front row and aisles outside. **Done editing** returns to the paused monitor. The Zone sliders offer the same adjustments.
2. Click the speaker's white box to lock, or leave selection automatic. **Start tracking** or **Space** starts motion. Mint brackets mark the tracked subject. The dashed box is the no-motion area. **Overlays** changes the guides, not the underlying tracking rules.
3. Hold a direction or zoom key and release it. Manual input pauses tracking immediately. **Stop PTZ** or **Escape** requests a pan/tilt and zoom stop. Tracking never automatically resumes after manual input or a video/control interruption.
4. Try a numbered preset. **Save**, then a slot, stores the current pose once. Control-click a slot to rename it, designate the wide fallback, or clear its camera position. The nine buttons address slots **1–9**; the controller and fallback selector support **0–89**. Labels are local, not a readback of camera memory. Saving or clearing on a real camera changes its memory.

| Local shortcut | Action |
| --- | --- |
| Space | Start or pause tracking outside text entry |
| W A S D or arrows | Hold to move; combine for diagonals |
| + / − | Hold to zoom tele / wide |
| Escape | Stop PTZ and cancel pending movement |
| ⌘, / ⌘I | Open Camera / show or hide the desktop inspector |
| ⇧⌘E / ⇧⌘H | Edit zone / Home |

These are StageTrack-local shortcuts, not global hotkeys. Switching to ProPresenter releases manual motion but leaves intentional auto-tracking running. In a narrow window, the monitor and stop controls stay above the scrolling Controls, Tracking, Zone and Camera panes.

## Connect a camera

Use **Camera** or the source selector in the top bar. Enter the IP or hostname, select a profile and check the ports. **Connect camera** applies the draft and opens video and control separately, with tracking paused. Approve macOS Local Network access if prompted. **Use simulator** disconnects the camera. **Probe info** explicitly sends a read-only HTTP query to the entered host, even in simulator mode.

| Setting | Starting point | What to verify |
| --- | --- | --- |
| RTSP | `rtsp://<ip>:554/2` over TCP | Prefer the substream. Select Main `/1` or a custom `rtsp://` URL if needed. Use **RTSP login**, not credentials in the URL. |
| VISCA UDP | `1259`, 8-byte header and big-endian sequence | Native PTZOptics UDP may require **8-byte VISCA header off**. Some models expose a separate Sony-compatible endpoint. Match both port and framing to the camera. |
| VISCA TCP | `5678`, raw VISCA | Alternative when the camera accepts the raw stream. StageTrack waits for a position response before enabling VISCA motion. |
| HTTP companion | Port `80`, off for motion by default | Opt in to use `ptzctrl.cgi` for Home, preset set/recall and a stop path if VISCA is unavailable. Clear, continuous steering, zoom and focus use VISCA. `param.cgi` device info is model-dependent. |

Use **Read position** to verify control separately from video. A ready UDP socket alone is not treated as a camera response. A timed-out command is **not** blindly replayed on another protocol. A notification that a command was sent does not prove the motor reached a position. If a stop cannot be confirmed, check the physical camera before continuing.

See PTZOptics' [transport and port guide](https://docs.ptzoptics.com/resources/guides/visca-api-getting-started/), [native versus Sony headers](https://docs.ptzoptics.com/articles/guides/programming-custom-button-triggers-on-superjoy/), [VISCA movement](https://docs.ptzoptics.com/resources/visca-api/movement/), [position inquiries](https://docs.ptzoptics.com/resources/visca-api/inquiries/), [focus modes](https://docs.ptzoptics.com/resources/visca-api/focus/), [CGI movement/presets](https://docs.ptzoptics.com/resources/http-api/movement/) and [device info](https://docs.ptzoptics.com/resources/http-api/query/get-device-config/).

## Tracking and failure behavior

- **Framing:** Upper-body detection is the default. Positive headroom moves the desired box center up. Deadzone percentages specify the **total** width and height, initially 14% × 12%, not each side. Start with a generous deadzone and low speed limits.
- **Selection:** Vision rectangles use normalized top-left image coordinates after conversion. The center and at least 60% of the box must be in the zone. The zone is fixed to the image, not to physical stage coordinates or mechanical limits. A short motion estimate helps associate crossing rectangles; ambiguous matches hold instead of choosing by array order. This is not biometric identification. A lost explicit lock needs reselection or release after expiry.
- **Motion:** Time-based smoothing filters center and size. Independent damped PD axes use hysteresis and acceleration/braking limits. Tracking emits changed drive velocities at up to 18 Hz by default. Manual actions, rare liveness probes and bounded stop retries are separate from this limit. Positive pan is right; positive tilt is up.
- **Loss:** Holding means stopping the camera, not carrying on at the previous velocity. After the configured hold (2.5 s initially), an optional wide recall fires once. It is **off by default**. Confirm that the selected real slot is safe before enabling it. A video stall over 550 ms or a control timeout pauses instead of searching blind.
- **Transport:** FFmpeg supplies 960 × 540 BGRA frames without synthesizing copies across timestamp gaps. The latest frame wins. A dropped or unreachable RTSP stream retries at 1, 2, 4, 8, 16, then 30 seconds. A broken FFmpeg, a rejected login, a missing stream path, or an unsupported codec stops instead and explains the failure without showing credentials or the stream URL. Reconnect does not re-arm tracking. A failed VISCA connection requires an explicit reconnect. Stops have at most one retry unless superseded. Raw VISCA has no packet sequence, so completion is only liveness evidence, not proof of physical rest.
- **Telemetry:** FPS is analyzed preview throughput; milliseconds cover local work after a decoded buffer arrives, **not** sensor-to-screen latency. Pan/tilt readings are commanded speeds. Vision prefers the [Neural Engine when reported for the request](https://developer.apple.com/documentation/vision/vnrequest/supportedcomputestagedevices) and otherwise uses automatic compute. The simulator uses projected ground truth so rehearsal does not depend on Vision recognizing artwork.

Applied camera settings, tuning, zone, overlay preferences and preset names are stored atomically in `~/Library/Application Support/StageTrack/settings.json`. The login is session-only. Custom URLs with credentials, fragments or query parameters are not persisted. FFmpeg receives its RTSP input over stdin rather than process arguments. Use a trusted camera LAN; the implemented RTSP and HTTP paths are not encrypted.

## Commissioning checklist once the model is known

Rehearse off-air. Record model, firmware and camera orientation. Disable competing camera-side tracking or other PTZ controllers. Confirm stream paths, available concurrent sessions, protocol/port, framing and position replies. Test all four directions, release-to-stop, Escape, zoom and one-push focus at low speeds. Check the real wide preset before turning on fallback. Walk the stage, cross a second person, occlude the speaker, test the audience boundary and simulate a feed drop. Measure end-to-end lag and check ProPresenter's stream health while both run. Tune speed limits, sensitivity, smoothing, headroom and hold from that evidence.

The generic, G2 and G3/Move profiles in [CameraConfiguration.swift](Sources/StageTrackCore/Control/CameraConfiguration.swift) are commissioning starting points, not measurements. Their port, stream path, focus and speed-curve defaults are defined together.

## Source and verification

- [Control](Sources/StageTrackCore/Control/) — VISCA codec, Network.framework sockets, CGI and mock camera.
- [Video](Sources/StageTrackCore/Video/) — FFmpeg supervision, pixel buffers, original simulated stage.
- [Tracking](Sources/StageTrackCore/Tracking/) — Vision, association, framing and velocity control.
- [StageTrackApp](Sources/StageTrackApp/) — SwiftUI console, native input and session lifecycle. See [DESIGN.md](DESIGN.md) for layout and visual review.
- [Tests](Tests/) — XCTest packet fixtures, real loopback UDP/TCP/HTTP and authenticated H.264 RTSP, injected packet loss, controller convergence with delay and jitter, Vision on synthetic pixels, input and app-state tests. FFmpeg-dependent cases explicitly skip if FFmpeg is absent. No live LAN camera or streaming account is needed.

For offscreen PNGs of the native console, run `STAGETRACK_SNAPSHOTS=1 swift test --filter RenderTests` and inspect `.build/qa/`. These are content captures without the macOS title-bar buttons. Neither these tests nor the smoke test certify a particular camera or a production broadcast.
