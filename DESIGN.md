# StageTrack control room

**North star:** An operator should be able to see the speaker, tell whether the camera is moving, and stop it without leaving the picture.

## Layout decisions

A full-screen video overlay would hide controls over the subject. A multi-camera switcher would spend space on sources this app will never switch. The chosen one-monitor desk puts transport in the title strip, state under the image, motion and presets on the deck, and infrequently changed parameters in one inspector.

- [ATEM Software Control](https://www.blackmagicdesign.com/products/atemmini/software) and the [PTZOptics camera dashboard](https://docs.ptzoptics.com/docs/cameras/using-the-web-ui/dashboard/) are the operational comparisons: fixed control locations and a direct relationship between the monitor and camera.
- [Renato Menino, Master Control Room products UI](https://www.behance.net/gallery/61565787/Master-Control-Room-products-UI) and [Rotem Shamli, Lighting Console UI + UX](https://www.behance.net/gallery/42631949/Lighting-Console-UI-UX) are the studio references for grouping dense controls and limiting light spill in a dark venue. No reference artwork ships in the app.

The native [console](Sources/StageTrackApp/ConsoleView.swift) opens at 1300 × 848 pt. From 980 pt wide, the inspector takes 312 pt and can collapse. Below 980 pt, transport and the monitor stay pinned above a tabbed scrolling pane. Below 660 pt, manual controls stack above the preset bank. When the narrow preview is under 320 pt high, its numeric HUD moves below the image. Minimum content size is 390 × 640 pt, plus any system title-bar insets. This is a narrow Mac window, not an iOS target. The preview aspect-fits 16:9; hit testing and guide positions exclude the letterbox.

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
- White corners mean a candidate. Mint brackets, crosshair and **Locked** or **Auto** mark the tracked subject. A dashed warm rectangle marks the no-motion region. Editing the stage suppresses competing guides and makes **Done editing** primary.
- The simulator draws a lecturer, stage lights, lectern and front row. The same camera transform projects both the image and the speaker's hit box. The nine preset labels and commanded speeds are controls and measurements, not dashboard decoration.

## Review and boundaries

- Paused, locked, zone, camera, hidden-inspector and narrow states are rendered with AppKit and SwiftUI in [RenderTests](Tests/StageTrackAppTests/RenderTests.swift). The inspector scrolls rather than shrinking text. Sliders duplicate drag-only boundary editing; the Lock menu duplicates pointer selection. State uses text and shapes as well as color.
- Calculated sRGB contrast: text/panel 14.30:1, secondary/panel 8.47:1, canvas/action 10.13:1, warning/key 6.28:1, warning/hover 4.70:1. Video contrast varies: guides have dark keylines and telemetry has a backing. These checks do not substitute for a hands-on VoiceOver or venue test.
- Independent screenshot reviews: **8.4/10**, then **8.6/10**. The first pass led to quieter menus, a stronger edit state, aligned inputs, distinct switches and a smaller narrow HUD. After the second pass the status became brighter, Stop became **Stop PTZ**, candidate keylines and compact labels were added, and narrow keys were aligned. The two-review cap was reached below the 9/10 visual bar. Final adjustments were re-rendered and inspected, not independently rescored.
- `ai-design-check`: zero errors, four touch-target warnings on 28–36 pt secondary controls, retained for the native mouse/keyboard interface. Primary transport targets are 44 pt tall. Hallmark's web linter has no SwiftUI parser, so the layout, labels, spacing and decoration were checked manually rather than recorded as a lint pass.
