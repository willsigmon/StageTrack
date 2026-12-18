import StageTrackCore
import SwiftUI

enum OperatorLabel {
    static let stopPTZ = "Stop PTZ"
}

struct ConsoleView: View {
    @Bindable var console: OperatorConsole

    var body: some View {
        GeometryReader { geometry in
            let compact = geometry.size.width < Desk.sidebarThreshold
            VStack(spacing: 0) {
                header(compact: compact)
                SectionLine()
                if compact {
                    narrow(size: geometry.size)
                } else {
                    desktop
                }
            }
        }
        .frame(minWidth: Desk.minWidth, minHeight: Desk.minHeight)
        .background(Desk.surface)
        .foregroundStyle(Desk.text)
        .tint(Desk.secondary)
        .preferredColorScheme(.dark)
        .environment(\.colorScheme, .dark)
    }

    private var desktop: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                PreviewCanvas(console: console)
                    .padding(.horizontal, Desk.inset)
                    .padding(.top, Desk.inset)
                MonitorStrip(console: console)
                    .padding(.horizontal, Desk.inset)
                    .frame(height: 48)
                SectionLine()
                ControlDeck(console: console)
            }
            .background(Desk.canvas)
            if console.inspectorVisible {
                Rectangle().fill(Desk.rule).frame(width: 1)
                Inspector(console: console)
                    .frame(width: Desk.sidebarWidth)
                    .background(Desk.panel)
            }
        }
    }

    /// A narrow window can live beside ProPresenter. Keep the monitor and
    /// stop controls pinned while a single lower pane changes jobs.
    private func narrow(size: CGSize) -> some View {
        VStack(spacing: 0) {
            let imageHeight = min((size.width - 24) * 9 / 16, size.height * 0.35)
            let slim = imageHeight < 320
            PreviewCanvas(console: console, compact: slim)
                .frame(height: imageHeight)
                .padding([.horizontal, .top], 12)
            if slim && console.settings.overlays.telemetry && !console.editingZone && console.frame != nil {
                CompactTelemetry(console: console)
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
            }
            MonitorStrip(console: console, compact: size.width < 660)
                .padding(.horizontal, 12)
                .frame(height: 44)
            transport(compact: true)
                .padding(.horizontal, 12)
                .padding(.bottom, 12)
            SectionLine()
            Inspector(console: console, compactWidth: size.width)
                .background(console.compactControls ? Desk.surface : Desk.panel)
        }
        .background(Desk.canvas)
    }

    private func header(compact: Bool) -> some View {
        HStack(spacing: 12) {
            ViewfinderMark()
            Text("StageTrack").font(Desk.title)
            if compact { Spacer(minLength: 4) }
            else { Divider().frame(height: 20).padding(.horizontal, 4) }
            Button { console.showPage(.camera) } label: {
                HStack(spacing: 8) {
                    if !compact {
                        Image(systemName: console.simulator ? "play.rectangle" : "video")
                    }
                    Text(compact ? (console.simulator ? "Simulator" : "Camera") :
                         (console.simulator ? "Stage simulator" : console.settings.camera.host))
                        .lineLimit(1).truncationMode(.middle)
                    Image(systemName: "chevron.down").font(.caption)
                }
                .foregroundStyle(Desk.secondary)
                .padding(.horizontal, 8)
                .frame(height: 32)
            }
            .buttonStyle(KeyStyle(quiet: true))
            .help("Open camera and video source settings")
            if !compact {
                Spacer(minLength: 12)
                transport(compact: false)
                Button {
                    console.inspectorVisible.toggle()
                    if !console.inspectorVisible { console.editZone(false) }
                } label: {
                    Image(systemName: "sidebar.right").font(Desk.icon).frame(width: 36, height: 36)
                }
                .buttonStyle(KeyStyle(quiet: true))
                .accessibilityLabel(console.inspectorVisible ? "Hide inspector" : "Show inspector")
                .help("Show or hide inspector (⌘I)")
                .keyboardShortcut("i", modifiers: .command)
            }
        }
        .padding(.leading, 84) // Standard macOS window controls.
        .padding(.trailing, Desk.inset)
        .frame(height: compact ? 52 : 62)
    }

    private func transport(compact: Bool) -> some View {
        HStack(spacing: 12) {
            Button { console.toggleTracking() } label: {
                HStack(spacing: 8) {
                    Image(systemName: console.tracking ? "pause.fill" : "play.fill")
                    Text(console.tracking ? "Pause tracking" : "Start tracking").font(Desk.heading)
                    Text("Space")
                        .font(.caption.weight(.medium))
                        .padding(.horizontal, 4)
                        .padding(.vertical, 2)
                        .overlay { RoundedRectangle(cornerRadius: 4).strokeBorder(.primary.opacity(0.38)) }
                        .accessibilityHidden(true)
                }
                .padding(.horizontal, 16)
                .frame(maxWidth: compact ? .infinity : nil, minHeight: 44)
            }
            .buttonStyle(KeyStyle(selected: console.tracking, prominent: !console.tracking))
            .disabled(!console.tracking && !console.canStart)
            .help(console.editingZone ? "Finish editing the stage zone first" : "Start or pause tracking (Space)")
            .accessibilityLabel(console.tracking ? "Pause tracking" : "Start tracking")
            Button { console.emergencyStop() } label: {
                Label(OperatorLabel.stopPTZ, systemImage: "stop.fill")
                    .font(Desk.heading).foregroundStyle(Desk.warning)
                    .padding(.horizontal, 16).frame(height: 44)
            }
            .buttonStyle(KeyStyle())
            .help("Pause tracking and stop pan, tilt and zoom (Escape)")
            .accessibilityLabel(OperatorLabel.stopPTZ)
        }
    }
}

private struct MonitorStrip: View {
    @Bindable var console: OperatorConsole
    var compact = false

    private var stateColor: Color {
        if console.phase == .lockLost { return Desk.warning }
        if console.phase == .holding || console.phase == .fallback || console.manual != nil { return Desk.action }
        return console.tracking ? Desk.lock : Desk.text
    }

    var body: some View {
        HStack(spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: console.tracking ? "scope" : (console.manual == nil ? "pause.circle" : "hand.raised"))
                Text(console.trackingStatus).font(Desk.heading)
            }
            .foregroundStyle(stateColor)
            .fixedSize()
            if console.locked {
                Button { console.unlock() } label: {
                    Text(compact ? "Release" : "Release lock").frame(minHeight: 28)
                }
                .accessibilityLabel("Release lock")
                .buttonStyle(.link)
            } else if !console.people.isEmpty && !console.editingZone {
                Menu {
                    ForEach(Array(console.people.enumerated()), id: \.offset) { index, person in
                        Button("Person \(index + 1) at \(Int(person.box.midX * 100))% across") {
                            console.lock(at: person.center)
                        }
                    }
                } label: {
                    Label(compact ? "Lock" : (console.people.count == 1 ? "Lock person" : "Lock target"),
                          systemImage: "scope")
                        .labelStyle(.titleAndIcon)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help("Lock a target here or click a person in the preview")
            }
            Spacer(minLength: 4)
            Button { console.editZone(!console.editingZone) } label: {
                Label(console.editingZone ? "Done editing" : (compact ? "Zone" : "Edit zone"),
                      systemImage: console.editingZone ? "checkmark" : "rectangle.dashed")
                    .labelStyle(.titleAndIcon)
                    .padding(.horizontal, compact ? 8 : 12).frame(height: 30)
            }
            .buttonStyle(KeyStyle(prominent: console.editingZone, quiet: !console.editingZone))
            .help(console.editingZone ? "Finish editing the stage zone" : "Pause tracking and drag the boundary or its corners")
            Menu {
                Toggle("People", isOn: $console.settings.overlays.people)
                Toggle("Target reticle", isOn: $console.settings.overlays.target)
                Toggle("Deadzone", isOn: $console.settings.overlays.deadzone)
                Toggle("Stage zone", isOn: $console.settings.overlays.zone)
                    .disabled(console.editingZone)
                Toggle("Telemetry", isOn: $console.settings.overlays.telemetry)
            } label: {
                Label("Overlays", systemImage: "square.2.layers.3d")
                    .labelStyle(StripLabel(compact: compact))
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("Choose preview overlays")
        }
        .font(Desk.label)
        .lineLimit(1)
    }
}

private struct StripLabel: LabelStyle {
    let compact: Bool
    func makeBody(configuration: Configuration) -> some View {
        if compact { Label(configuration).labelStyle(.iconOnly) }
        else { Label(configuration).labelStyle(.titleAndIcon) }
    }
}
