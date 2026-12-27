import StageTrackCore
import SwiftUI

/// Transforms are relative to the video, never to the letterbox or window.
struct PreviewGeometry {
    let size: CGSize

    init(available: CGSize) {
        let width = max(1, min(available.width, available.height * 16 / 9))
        size = CGSize(width: width, height: width * 9 / 16)
    }

    func rect(_ box: CGRect) -> CGRect {
        CGRect(x: box.minX * size.width, y: box.minY * size.height,
               width: box.width * size.width, height: box.height * size.height)
    }

    func point(_ location: CGPoint) -> CGPoint {
        CGPoint(x: min(1, max(0, location.x / size.width)), y: min(1, max(0, location.y / size.height)))
    }

    func adjusted(_ start: StageZone, from origin: CGPoint, to location: CGPoint) -> StageZone {
        let handles = rect(start.rect)
        let point = point(location)
        // Hit areas overlap at minimum zone size in a narrow window. Choose
        // the nearest corner instead of always favoring the upper-left one.
        let left = abs(origin.x - handles.minX)
        let right = abs(origin.x - handles.maxX)
        let top = abs(origin.y - handles.minY)
        let bottom = abs(origin.y - handles.maxY)
        if min(left, right) < 18 && min(top, bottom) < 18 {
            var zone = start
            if left <= right { zone.left = min(point.x, start.right - 0.05) }
            else { zone.right = max(point.x, start.left + 0.05) }
            if top <= bottom { zone.top = min(point.y, start.bottom - 0.05) }
            else { zone.bottom = max(point.y, start.top + 0.05) }
            return zone
        }
        guard handles.contains(origin) else { return start }
        return start.translated(dx: (location.x - origin.x) / size.width,
                                dy: (location.y - origin.y) / size.height)
    }
}

struct PreviewCanvas: View {
    @Bindable var console: OperatorConsole
    var compact = false
    @State private var originalZone: StageZone?

    var body: some View {
        GeometryReader { proxy in
            let geometry = PreviewGeometry(available: proxy.size)
            ZStack {
                if let frame = console.frame {
                    Image(decorative: frame.image, scale: 1)
                        .resizable()
                        .interpolation(.high)
                        .accessibilityHidden(true)
                    guides(geometry)
                } else {
                    offline
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            .background(Color.black)
            .clipShape(RoundedRectangle(cornerRadius: Desk.radius))
            .contentShape(Rectangle())
            .gesture(gesture(geometry), including: console.frame == nil ? .subviews : .all)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Preview: \(console.source.label), \(console.trackingStatus)")
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .overlay(alignment: .bottom) {
            if console.frame != nil { feedback.padding(12) }
        }
    }

    @ViewBuilder private var feedback: some View {
        if let message = console.warning {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle").foregroundStyle(Desk.warning)
                    .accessibilityHidden(true)
                Text(message).fixedSize(horizontal: false, vertical: true)
                Button { console.showWarning(nil) } label: {
                    Image(systemName: "xmark").frame(width: 44, height: 44)
                }
                .accessibilityLabel("Dismiss warning")
                .buttonStyle(KeyStyle(quiet: true))
            }
            .padding(.leading, 8)
            .padding(4)
            .background(Desk.surface, in: RoundedRectangle(cornerRadius: Desk.radius))
        } else if let notice = console.notice {
            Text(notice).hudBacking()
        }
    }

    private func gesture(_ geometry: PreviewGeometry) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { event in
                guard console.editingZone else { return }
                let start = originalZone ?? console.settings.zone
                originalZone = start
                console.settings.zone = geometry.adjusted(start, from: event.startLocation, to: event.location)
            }
            .onEnded { event in
                defer { originalZone = nil }
                if !console.editingZone && originalZone == nil &&
                    hypot(event.translation.width, event.translation.height) < 6 {
                    console.lock(at: geometry.point(event.location))
                }
            }
    }

    private func guides(_ geometry: PreviewGeometry) -> some View {
        let settings = console.settings
        let editing = console.editingZone
        let target = console.target
        let people = console.people
        let holding = console.phase == .holding
        let locked = console.locked
        return Canvas { context, size in
            let zone = geometry.rect(settings.zone.rect)
            if settings.overlays.zone || editing {
                var mask = Path(CGRect(origin: .zero, size: size))
                mask.addRect(zone)
                context.fill(mask, with: .color(.black.opacity(editing ? 0.64 : 0.28)), style: FillStyle(eoFill: true))
                context.stroke(Path(zone), with: .color(.black.opacity(0.62)), lineWidth: 3)
                context.stroke(Path(zone), with: .color(editing ? Desk.action : .white.opacity(0.62)),
                               lineWidth: editing ? 1.5 : 1)
                if editing {
                    for x in [zone.minX, zone.maxX] {
                        for y in [zone.minY, zone.maxY] {
                            let handle = Path(ellipseIn: CGRect(x: x - 6, y: y - 6, width: 12, height: 12))
                            context.fill(handle, with: .color(Desk.action))
                            context.stroke(handle, with: .color(.black), lineWidth: 1.5)
                        }
                    }
                }
            }
            // Only the stage rectangle is interactive while editing it.
            guard !editing else { return }
            if settings.overlays.deadzone {
                let band = geometry.rect(settings.tracking.deadzone)
                let style = StrokeStyle(lineWidth: 1.4, dash: [6, 5])
                context.stroke(Path(band), with: .color(.black.opacity(0.45)),
                               style: StrokeStyle(lineWidth: 3, dash: style.dash))
                context.stroke(Path(band), with: .color(Desk.action), style: style)
                crosshair(&context, at: CGPoint(x: band.midX, y: band.midY), color: Desk.action, radius: 5)
            }
            if settings.overlays.people {
                for person in people {
                    let box = geometry.rect(person.box)
                    context.stroke(Path(box), with: .color(.black.opacity(0.64)), lineWidth: 3)
                    context.stroke(Path(box), with: .color(.white.opacity(0.82)), lineWidth: 1)
                    if target == nil || !settings.overlays.target {
                        let candidate = cornerPath(box, length: 10)
                        context.stroke(candidate, with: .color(.black.opacity(0.7)), lineWidth: 4)
                        context.stroke(candidate, with: .color(.white), lineWidth: 2)
                    }
                }
            }
            if let target, settings.overlays.target {
                let box = geometry.rect(target)
                let color = holding ? Desk.action : Desk.lock
                let corners = cornerPath(box, length: 18)
                context.stroke(corners, with: .color(.black.opacity(0.5)), lineWidth: 5)
                context.stroke(corners, with: .color(color), lineWidth: 3)
                crosshair(&context, at: CGPoint(x: box.midX, y: box.midY), color: color, radius: 8)
                let text = holding ? "Hold" : (locked ? "Locked" : "Auto")
                let label = Text(text).font(.caption.weight(.semibold)).foregroundColor(Desk.canvas)
                let resolved = context.resolve(label)
                let width = resolved.measure(in: size).width + 14
                let plate = CGRect(x: min(size.width - width, max(0, box.minX - 1)),
                                   y: max(0, box.minY - 24), width: width, height: 20)
                context.fill(Path(roundedRect: plate, cornerRadius: 4), with: .color(color))
                context.draw(resolved, at: CGPoint(x: plate.midX, y: plate.midY))
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func cornerPath(_ box: CGRect, length: CGFloat) -> Path {
        let reach = min(length, min(box.width, box.height) / 3)
        var path = Path()
        for dx in [-1.0, 1.0] {
            for dy in [-1.0, 1.0] {
                let x = dx < 0 ? box.minX : box.maxX
                let y = dy < 0 ? box.minY : box.maxY
                path.move(to: CGPoint(x: x - dx * reach, y: y))
                path.addLine(to: CGPoint(x: x, y: y))
                path.addLine(to: CGPoint(x: x, y: y - dy * reach))
            }
        }
        return path
    }

    private func crosshair(_ context: inout GraphicsContext, at center: CGPoint, color: Color, radius: CGFloat) {
        var cross = Path()
        cross.move(to: CGPoint(x: center.x - radius, y: center.y))
        cross.addLine(to: CGPoint(x: center.x + radius, y: center.y))
        cross.move(to: CGPoint(x: center.x, y: center.y - radius))
        cross.addLine(to: CGPoint(x: center.x, y: center.y + radius))
        context.stroke(cross, with: .color(.black.opacity(0.6)), lineWidth: 3)
        context.stroke(cross, with: .color(color), lineWidth: 1.5)
    }

    private var offline: some View {
        // In a short window the stop warning and recovery action must not
        // cover each other. Only scroll when the full message won't fit.
        ViewThatFits(in: .vertical) {
            offlineDetails.fixedSize(horizontal: false, vertical: true)
            ScrollView { offlineDetails.frame(maxWidth: .infinity) }
        }
    }

    private var offlineDetails: some View {
        VStack(spacing: compact ? 8 : 12) {
            feedback
            switch console.source {
            case .interrupted(let message), .failed(let message):
                Label(console.source.label, systemImage: "video.slash")
                    .font(.headline).foregroundStyle(Desk.warning)
                Text(message).foregroundStyle(Desk.secondary).multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Camera settings") { console.showPage(.camera) }
                    .controlSize(.large)
            default:
                ProgressView().controlSize(.small)
                Text(console.simulator ? "Preparing stage…" : "Connecting to RTSP…")
                    .foregroundStyle(Desk.secondary)
            }
        }
        .frame(maxWidth: 380)
        .padding(compact ? 8 : 16)
    }
}

/// Keep numbers off the image and the zone boundary. Reserve this row in
/// the narrow layout even when telemetry is disabled or the video is down.
struct PreviewReadout: View {
    let console: OperatorConsole

    var body: some View {
        HStack(spacing: 4) {
            if console.editingZone {
                Text("Drag the zone or a corner to adjust it.").font(Desk.detail)
            } else if console.settings.overlays.telemetry && console.frame != nil {
                FrameMeter(console: console)
                Spacer(minLength: 0)
                if console.controlReady {
                    Text("VISCA")
                        .font(Desk.detail).foregroundStyle(Desk.lock)
                        .help(console.controlStatus)
                        .accessibilityLabel(console.controlStatus)
                    Spacer(minLength: 0)
                }
                MotionMeter(velocity: console.velocity)
            }
        }
        .foregroundStyle(Desk.secondary)
        .lineLimit(1)
    }
}

private struct FrameMeter: View {
    let console: OperatorConsole
    private let help = "Analyzed frames per second and local processing time. Excludes camera and network latency."

    private var localTime: String {
        guard let timing = console.timing else { return "—" }
        return timing.milliseconds == 0 ? "<1 ms" : "\(timing.milliseconds) ms"
    }

    private var spokenTiming: String {
        guard let timing = console.timing else { return "Measuring local processing time" }
        let frames = console.fps == 0 ? "Measuring frame rate" : "\(console.fps) frames per second"
        let value = timing.milliseconds == 0 ? "less than one millisecond" : "\(timing.milliseconds) milliseconds"
        return "\(frames). \(timing.delayed ? "Slow local processing" : "Local processing"): \(value)."
    }

    var body: some View {
        HStack(spacing: 8) {
            Text(console.fps == 0 ? "— fps" : "\(console.fps) fps")
            if console.timing?.delayed == true {
                Text("Slow local \(localTime)")
                    .foregroundStyle(Desk.action)
            } else {
                Text("Local \(localTime)")
            }
        }
        .font(Desk.meter)
        .help(help)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Preview analysis")
        .accessibilityValue(spokenTiming)
        .accessibilityHint("Excludes camera and network latency.")
        .accessibilityAddTraits(.updatesFrequently)
    }
}

private struct MotionMeter: View {
    let velocity: Velocity

    var body: some View {
        HStack(spacing: 12) {
            Text("Pan \(velocity.pan)")
            Text("Tilt \(velocity.tilt)")
        }
        .font(Desk.meter)
        .help("Commanded VISCA speed. Positive means right or up.")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Commanded speed")
        .accessibilityValue("Pan \(velocity.pan), tilt \(velocity.tilt)")
        .accessibilityAddTraits(.updatesFrequently)
    }
}

private extension View {
    func hudBacking() -> some View {
        self.font(Desk.detail)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Desk.hud, in: RoundedRectangle(cornerRadius: Desk.radius))
    }
}
