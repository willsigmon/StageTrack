# StageTrack

A native macOS console for **one IP PTZOptics camera**. Version **0.3.0 (build 3)** is set up for a PTZOptics **PT12X-SDI-WH-G2** (12X-SDI Gen 2, white). The Mac analyzes a separate RTSP video stream locally and sends camera commands over the LAN. **ProPresenter remains the encoder and publisher.** StageTrack does not access a ProPresenter project, change camera encoding settings, relay audio/video, or connect to YouTube. Moving the camera still changes the live shot, and the camera and network must support the additional viewer.

## Build and run

For one camera-free verification pass, run this from the repository root:

```sh
./scripts/verify.sh
```

- **Mac:** builds the native application and core, runs XCTest (including the simulator and loopback peers) and launches the offscreen smoke test. Use a logged-in macOS graphical session. FFmpeg-dependent tests report a skip if the decoder isn't installed. Set `STAGETRACK_SNAPSHOTS=1` to retain native captures in `.build/qa/`.
- **Linux:** builds and runs the portable Swift core tests, then syntax-checks the Apple-only Swift sources and tests. This does **not** type-check SwiftUI, run Vision or test the real socket/decoder integrations. If the host lacks Swift, the script can use a cached `docker.io/library/swift:6.2` Podman image offline, without pulling it or mounting the checkout.

To run the app, use an Apple Silicon Mac, macOS 14+, and the Xcode command-line tools with a macOS 14+ SDK and Swift 5.9 or newer. The Swift package has no third-party package dependencies. Packaging is separate from verification:

```sh
./scripts/build-app.sh
dist/StageTrack.app/Contents/MacOS/StageTrack --smoke-test
open dist/StageTrack.app
```

The script builds the release executable for `arm64`, renders its icon locally, assembles the bundle, and verifies a **local ad-hoc signature**. It does not install, notarize, or publish the app. The smoke test renders SwiftUI offscreen, starts the simulator, locks and follows a moving speaker, takes manual control and shuts down. It neither reads your settings nor contacts a camera.

**No camera or FFmpeg is needed for the simulator.** For RTSP, open Terminal and run `brew install ffmpeg`. That installs a current FFmpeg with RTSP, the concat demuxer, the camera's decoder and rawvideo output. StageTrack then looks in `/opt/homebrew/bin`, `/usr/local/bin`, and absolute directories on the app's `PATH`. A candidate that exists but cannot launch is skipped. A Finder-launched app may have a different PATH from Terminal.

## First rehearsal

Every launch opens the **simulator, paused**, even if you've previously connected a camera. Try the following before connecting:

1. Click **Edit zone**. Drag a corner to resize or the interior to move. Keep the front row and aisles outside. **Done editing** returns to the paused monitor. The Zone sliders offer the same adjustments.
2. Click the speaker's white box, use **Lock person** (a chooser if several people are in the zone), or leave selection automatic. **Start tracking** or **Space** starts tracking. Mint brackets mark the tracked subject. The dashed box is the no-motion area. **Overlays** changes the guides, not the underlying tracking rules.
3. Hold a direction or zoom key and release it. Manual input pauses tracking immediately. **Stop PTZ** or **Escape** requests a pan/tilt and zoom stop. Tracking never automatically resumes after manual input or a video/control interruption.
4. Try a numbered preset. **Save**, then a slot, stores the current pose once. Control-click a slot to rename it, designate the wide fallback, or clear its camera position. The nine buttons address slots **1–9**. On the PT12X-SDI-WH-G2 the fallback selector supports presets **0–254**, skipping G2 reserved numbers (**90** Home, **91–94**, **95** menu, **96–99**, **255** stop). Generic, G2 and G3 profiles stay on **0–89**. Labels are local, not a readback of camera memory. Saving or clearing on a real camera changes its memory. **Preset transition** (default **7** of 24) is sent before each recall, including the Motion Sync cap, so a fast sync setting cannot ignore it. **AF** turns autofocus on. **Keep autofocus on after preset** is on for a fresh PT12X install, because a preset saved in manual focus turns autofocus off when it is recalled. **Lock focus** in the focus menu holds focus so stage lights do not hunt; it does not resume tracking.

| Local shortcut | Action |
| --- | --- |
| Space | Start or pause tracking outside text entry and focused native controls |
| W A S D or arrows | Hold to move; combine for diagonals. Focused native controls keep their arrows. |
| + / − | Hold to zoom tele / wide |
| Escape | Stop PTZ and cancel pending movement |
| ⌘, / ⌘I | Open Camera / show or hide the desktop inspector |
| ⇧⌘E / ⇧⌘H | Edit zone / Home |

These are StageTrack-local shortcuts, not global hotkeys. Switching to ProPresenter releases manual motion but leaves intentional auto-tracking running. In a narrow window, the monitor and stop controls stay above the scrolling Controls, Tracking, Zone and Camera panes.

## Connect a camera

Use **Camera** or the source selector in the top bar. Enter the IP or hostname, select a profile and check the ports. **Test camera** checks HTTP device info and a VISCA position without moving the camera or opening RTSP, including while the simulator is on screen. **Connect camera** applies the draft and opens video and control separately, with tracking paused. Approve macOS Local Network access if prompted. **Use simulator** disconnects the camera.

| Setting | PT12X-SDI-WH-G2 starting point | What to verify |
| --- | --- | --- |
| RTSP | `rtsp://<ip>:554/2` over TCP | Sub stream `/2` (720×576, 720×480 or 320×240) is the tracking feed. Main `/1` is up to 1920×1080. Use **RTSP login** only when RTSP Authorization is on in the camera web UI. |
| VISCA | TCP `5678`, raw `81 … FF`, address 1 | This is the primary control port. **Test camera** asks for a position and does not move the camera or open RTSP. StageTrack waits for a position response before enabling motion. |
| VISCA UDP | `1259`, **8-byte header off** | Fallback. The Gen 2 sends raw VISCA on this port. Turn the header on only if you point at a Sony-style endpoint instead. |
| HTTP companion | Port `80`, off for motion by default | Optional `ptzctrl.cgi` for Home, preset set/recall and a stop path if VISCA is unavailable. Steering, zoom and focus stay on VISCA. |
| Ceiling | Invert pan and tilt, off | Use it only when the camera menu has already flipped the picture and tracking still drives the wrong way. StageTrack does not send a picture flip, so ProPresenter's shot stays as the camera has it. |

Use **Read position** to verify control separately from video. A ready socket, acknowledgement or command completion isn't a position. **Inquiry rejected** means the camera replied with an error; **No VISCA reply** means no position arrived in time. Open **Check control** (or **Details** in a narrow window) to inspect the connection. A lost control channel clears old coordinates, the pending preset and Save mode. A new position can restore control but never resumes tracking.

The Camera pane names the active control destination. Editing the model, endpoint or direction does not redirect a live session; **Apply and reconnect** applies those changes. Tests describe only the draft they checked. Invalid ports are not silently rewritten. **Preparing preset** means setup is still pending. A highlighted slot indicates a request, not proof that a motor arrived. StageTrack doesn't retry a timed-out move on another protocol. If a stop cannot be confirmed, check the physical camera before continuing.

See PTZOptics' [transport and port guide](https://docs.ptzoptics.com/resources/guides/visca-api-getting-started/), [native versus Sony headers](https://docs.ptzoptics.com/articles/guides/programming-custom-button-triggers-on-superjoy/), [VISCA movement](https://docs.ptzoptics.com/resources/visca-api/movement/), [position inquiries](https://docs.ptzoptics.com/resources/visca-api/inquiries/), [focus modes](https://docs.ptzoptics.com/resources/visca-api/focus/), [CGI movement/presets](https://docs.ptzoptics.com/resources/http-api/movement/) and [device info](https://docs.ptzoptics.com/resources/http-api/query/get-device-config/).

## Tracking and failure behavior

- **Framing:** Head tracking is the default. Vision looks for a face and steers to the head. When the face turns away, the target becomes the top of the detected body, blended so the aim does not jump back to the chest. Positive headroom lifts that head. The top of the head is kept on screen. Deadzone percentages specify the **total** width and height. A fresh install uses the PT12X stage-walk tuning (22% × 16%, headroom 8%). Generic, G2 and G3 recommendations stay at 14% × 12%. Start with a generous deadzone and low speed limits. Upper-body and full-body detection remain available.
- **Selection:** Vision rectangles use normalized top-left image coordinates after conversion. The center and at least 60% of the box must be in the zone. The zone is fixed to the image, not to physical stage coordinates or mechanical limits. A short motion estimate helps associate crossing rectangles; ambiguous matches hold instead of choosing by array order. This is not biometric identification. **Face detected** and **Head estimated** describe the selected subject. A framing change keeps the picture, but waits for new detections before offering a lock.
- **Motion:** Time-based smoothing filters center and size. Independent damped PD axes use hysteresis and acceleration/braking limits. A fresh PT12X install sends changed drive velocities at up to 12 Hz and brakes once the subject is back inside most of the deadzone. The generic recommendation stays at 18 Hz. Manual actions, rare liveness probes and bounded stop retries are separate from this limit. Positive pan is right; positive tilt is up. **Invert pan and tilt** flips only those command signs.
- **Loss:** **Holding shot** means stopping, not carrying on at the previous velocity. The reticle marks the last known position. After the configured hold (3.5 s on a fresh PT12X install, 2.5 s for the generic recommendation), an optional wide recall fires once. It is **off by default**. Invalid or reserved slots in imported settings disable fallback rather than authorizing a different shot. Confirm the slot before enabling it. After an explicit lock expires, release it or choose a person, then press **Start tracking**. Video stalls over 550 ms and control timeouts pause tracking.
- **Transport:** FFmpeg supplies 960 × 540 BGRA frames without synthesizing copies across timestamp gaps. The latest frame wins. A dropped, busy or unreachable RTSP stream retries at 1, 2, 4, 8, 16, then 30 seconds. A broken FFmpeg, a rejected login, a missing stream path, or an unsupported codec stops instead and explains the failure without showing credentials or the stream URL. If FFmpeg is missing, the message says to run `brew install ffmpeg`. Reconnect does not re-arm tracking. VISCA TCP uses keepalive. A peer reset, idle close, or send failure opens a new socket instead of staying on "disconnected". A missed inquiry is a slow backstop (8 s quiet, then 5 s), not proof the camera rejected a drive update. Combined ACK and completion bytes in one datagram still count. Stops have at most one retry unless superseded. Raw VISCA has no packet sequence, so completion is only liveness evidence, not proof of physical rest.
- **Telemetry:** FPS is analyzed preview throughput. **Local** measures work after a decoded buffer arrives, **not** camera or network latency. **Slow local** appears at 275 ms and clears below 220 ms. Stale, out-of-order or invalid frame times pause tracking. Pan/tilt readings are commanded speeds. Vision prefers the [Neural Engine when reported for the request](https://developer.apple.com/documentation/vision/vnrequest/supportedcomputestagedevices) and otherwise uses automatic compute. The simulator uses projected ground truth so rehearsal does not depend on Vision recognizing artwork.

Applied camera settings, tuning, zone, overlay preferences and preset names are stored atomically in `~/Library/Application Support/StageTrack/settings.json`. The login is session-only. Custom URLs with credentials, fragments or query parameters are not persisted. FFmpeg receives its RTSP input over stdin rather than process arguments. Use a trusted camera LAN; the implemented RTSP and HTTP paths are not encrypted.

## Commissioning the PT12X-SDI-WH-G2

Rehearse off-air. The confirmed camera is a PTZOptics PT12X-SDI-WH-G2: 12× optical zoom (f/3.5–42.3 mm, F1.8–F2.8), horizontal field 72.5°–6.9°, vertical field 44.8°–3.9°, pan ±170° at 1.7–100°/s, tilt −30° to +90° at 1.7–69.9°/s. VISCA pan/tilt speeds are `0x01`–`0x18` and zoom speeds are `0x0`–`0x7`. It has no usable built-in auto-tracking; leave the PTZOptics tracking app off. ProPresenter keeps the YouTube encode.

1. Put the Mac Studio on the camera LAN. In the camera web UI, note the IP, confirm RTSP Authorization, and set ceiling flip there if the camera hangs from the ceiling.
2. In StageTrack, choose **PT12X-SDI-WH-G2**, enter the IP, and press **Test camera**. A position reply means VISCA TCP 5678 is alive. No RTSP session is opened by that test.
3. **Connect camera** with tracking paused. Prefer sub stream `/2`. If login fails, either enter the RTSP username and password or turn RTSP Authorization off and leave the login empty. If the preview says FFmpeg is missing, open Terminal and run `brew install ffmpeg`, then reconnect.
4. **Read position**, then jog all four directions at the stage-walk speed cap, release to stop, and press Escape. Try zoom and one-push focus, then **Lock focus** once the shot is sharp.
5. If a move goes the wrong way on a ceiling-mounted camera, turn on **Invert pan and tilt**, choose **Apply and reconnect**, and verify the direction again off-air. The broadcast picture does not flip.
6. Save the wide shot on slot 1. Leave **Recall wide preset** off until you have watched that slot recall off-air. The hold before any fallback is 3.5 seconds on a fresh install.
7. **Edit zone** so the front row and aisles are outside. The fresh zone is already inset (12–88% across, 6–76% down). Walk the stage, cross a second person, step behind the pulpit, and pull the network cable. Tracking must stay paused after a manual move or a video loss until someone presses **Start tracking**.
8. Watch ProPresenter's stream health with both apps running. Then tune speed, sensitivity, smoothing, headroom and hold from that rehearsal.

The generic, G2 and G3/Move profiles in [CameraConfiguration.swift](Sources/StageTrackCore/Control/CameraConfiguration.swift) remain commissioning starting points. Saved `settings.json` files that name those profiles keep them. A missing settings file opens on the PT12X-SDI-WH-G2. The stage-walk speeds are a safe first rehearsal, not a measured motor curve.

## Source and verification

- [Control](Sources/StageTrackCore/Control/) — VISCA codec, Network.framework sockets, CGI and mock camera.
- [Video](Sources/StageTrackCore/Video/) — FFmpeg supervision, pixel buffers, original simulated stage.
- [Tracking](Sources/StageTrackCore/Tracking/) — Vision, association, framing and velocity control.
- [StageTrackApp](Sources/StageTrackApp/) — SwiftUI console, native input and session lifecycle. See [DESIGN.md](DESIGN.md) for layout and visual review.
- [Tests](Tests/) — XCTest packet fixtures, real loopback UDP/TCP/HTTP and authenticated H.264 RTSP, injected packet loss, controller convergence with delay and jitter, Vision on synthetic pixels, input and app-state tests. FFmpeg-dependent cases explicitly skip if FFmpeg is absent. No live LAN camera or streaming account is needed.
- [December 26 QA log](docs/QA-2026-12-26.md) — five operator scenarios, fixes, reruns and remaining Mac checks.

For offscreen PNGs of the native console, run `STAGETRACK_SNAPSHOTS=1 swift test --filter RenderTests` and inspect `.build/qa/`. These are content captures without the macOS title-bar buttons. Neither these tests nor the smoke test certify a particular camera or a production broadcast.
