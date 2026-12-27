# StageTrack control room

**North star:** An operator should be able to see the speaker, tell what movement StageTrack is requesting, and stop it without leaving the picture. Commanded speed is not motor feedback.

## Layout decisions

A full-screen video overlay would hide controls over the subject. A multi-camera switcher would spend space on sources this app will never switch. Keep tracking state beside the transport, measurements below the image, motion and presets on the deck, and infrequently changed parameters in one inspector.

- Apple’s [Designing for macOS](https://developer.apple.com/design/human-interface-guidelines/designing-for-macos) and [Accessibility](https://developer.apple.com/design/human-interface-guidelines/accessibility) guide the resizable window, local shortcuts, keyboard focus, labels and non-color state cues. [Final Cut Pro](https://www.apple.com/final-cut-pro/) is the visual comparison for a dominant viewer surrounded by quieter controls.
- Apple’s [Feedback](https://developer.apple.com/design/human-interface-guidelines/feedback) informs the separation of ongoing state from brief acknowledgements. A held target isn't a current observation. A working video feed isn't proof of control. An acknowledgement isn't a position. Keep a fault and a recovery action together, also consistent with [Carbon’s inline notification pattern](https://carbondesignsystem.com/components/notification/usage/). There is no web dashboard or second component system.
- [ATEM Software Control](https://www.blackmagicdesign.com/products/atemmini/software) and the [PTZOptics camera dashboard](https://docs.ptzoptics.com/docs/cameras/using-the-web-ui/dashboard/) are the operational comparisons: fixed control locations and a direct relationship between the monitor and camera.
- [Renato Menino, Master Control Room products UI](https://www.behance.net/gallery/61565787/Master-Control-Room-products-UI) and [Rotem Shamli, Lighting Console UI + UX](https://www.behance.net/gallery/42631949/Lighting-Console-UI-UX) are the studio references for grouping dense controls and limiting light spill in a dark venue. No reference artwork ships in the app.

The native [console](Sources/StageTrackApp/ConsoleView.swift) opens at 1300 × 848 pt. From 980 pt wide, the inspector takes 312 pt and can collapse. Below 980 pt, the monitor, a 24 pt readout row, state and transport stay pinned above a tabbed scrolling pane. Keep the row height through zone edits, loss and hidden telemetry so **Stop PTZ** stays put. Below 660 pt, manual controls stack above the preset bank. Minimum content size is 390 × 640 pt, plus system title-bar insets. This is a narrow Mac window, not an iOS target. The preview aspect-fits 16:9; hit testing and guide positions exclude the letterbox.

## Tokens

[Theme.swift](Sources/StageTrackApp/Theme.swift) owns the sRGB values. The following is their rounded OKLCH representation, not a second runtime palette.

```json
{
  "color": {
    "canvas": "oklch(18.1% 0.005 248.1)",
    "surface": "oklch(22.2% 0.008 264.4)",
    "panel": "oklch(25.5% 0.010 260.7)",
    "key": "oklch(32.4% 0.014 261.7)",
    "hover": "oklch(39.6% 0.017 258.4)",
    "rule": "oklch(36.2% 0.014 256.8)",
    "text": "oklch(96.6% 0.005 258.3)",
    "secondary": "oklch(80.1% 0.017 250.9)",
    "muted": "oklch(77.2% 0.017 250.9)",
    "action": "oklch(81.1% 0.133 60.9)",
    "lock": "oklch(84.2% 0.121 177.2)",
    "warning": "oklch(79.5% 0.118 28.8)",
    "hud": "oklch(0% 0 0 / 78%)"
  },
  "typography": {
    "family": "macOS system",
    "title": "19pt semibold",
    "heading": "headline",
    "label": "body",
    "detail": "callout",
    "telemetry": "monospaced callout medium"
  },
  "spacingPt": [4, 8, 12, 16, 20, 32],
  "radiusPt": { "key": 7, "preview": 7, "reticleLabel": 4 },
  "motion": { "chrome": "immediate", "tracking": "frame driven, no UI interpolation" },
  "texture": "Flat opaque controls; light and atmosphere belong to the video."
}
```

## What makes this a camera tool

- The eight arrows surround Home like a physical PTZ controller. Hold means move; releasing, dragging away or losing the window ends that move. There are no ornamental direction keys. **AF** sits beside the focus menu, which still holds manual, one-push, lock and unlock. Head tracking draws the head, not the chest.
- The camera page leads with the PT12X-SDI-WH-G2. **Test camera** checks HTTP device info and a VISCA position without moving the camera or opening RTSP. **Invert pan and tilt** reverses commands for a ceiling mount whose picture is already flipped in the camera menu. It does not flip the image ProPresenter is streaming.
- White corners mean a candidate. Mint brackets mark the tracked subject. A hold distinguishes the last known position from a fresh match. A dashed warm rectangle marks the no-motion region. Editing the stage suppresses competing guides and makes **Done editing** primary.
- The [readout](Sources/StageTrackApp/OperatorStatus.swift) pairs a verb or state with one detail. It identifies a live face, body-derived head estimate or simulation. A local delay uses a labeled time, not a signal-strength score. VoiceOver announcements are for faults and lost locks, not individual frames. When a warning and lost video coincide, the preview scrolls if needed rather than covering recovery controls.
- The simulator draws a lecturer, stage lights, lectern and front row. The same camera transform projects both the image and the speaker's hit box. The nine preset labels and commanded speeds are controls and measurements, not dashboard decoration.

## Review and boundaries

- [RenderTests](Tests/StageTrackAppTests/RenderTests.swift) covers paused, locked, zone, camera, hidden-inspector and narrow states, plus new slow, holding, expired and stalled fixtures. The inspector scrolls rather than shrinking text. Sliders duplicate boundary dragging; a single Lock button or multi-person menu duplicates pointer selection. State uses text and shapes as well as color.
- Calculated sRGB contrast: text/panel 14.30:1, secondary/panel 8.47:1, canvas/action 10.13:1, warning/key 6.28:1, warning/hover 4.70:1. Video contrast varies: guides have dark keylines and telemetry has a backing. These checks do not substitute for a hands-on VoiceOver or venue test.
- Historical 0.3.0 screenshot reviews scored **8.4/10** and **8.6/10**. In this pass a separate blind review of **main**, not the revised UI, scored **8.4/10**. It flagged the narrow Stop button shifting during zone edits, an undersized AF key, and the distance between tracking state and transport. The changes above address those findings in code. A fresh native render and independent review of the revision are still required; the 9/10 gate is not claimed.
- The revised Swift source scan with `ai-design-check` reports zero errors and one touch-target warning. Save/Cancel is a secondary 28 pt Mac button; transport and stacked motion/preset rows are 44 pt tall, desktop deck keys 38 pt. Hallmark's web linter doesn't parse SwiftUI. See the [QA log](docs/QA-2026-12-26.md) for evidence and limits.
