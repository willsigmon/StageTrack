import Accessibility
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
                header(compact: compact, shortSource: geometry.size.width < 1_100)
                SectionLine()
                if compact {
                    narrow(size: geometry.size)
                } else {
                    desktop(width: geometry.size.width)
                }
            }
        }
        .frame(minWidth: Desk.minWidth, minHeight: Desk.minHeight)
        .background(Desk.surface)
        .foregroundStyle(Desk.text)
        .tint(Desk.secondary)
        .preferredColorScheme(.dark)
        .environment(\.colorScheme, .dark)
        .onChange(of: console.announcement) { _, message in
            if let message { AccessibilityNotification.Announcement(message).post() }
        }
    }

    private func desktop(width: CGFloat) -> some View {
        let railWidth = width - (console.inspectorVisible ? Desk.sidebarWidth + 1 : 0)
        return HStack(spacing: 0) {
            VStack(spacing: 0) {
                PreviewCanvas(console: console)
                    .padding(.horizontal, Desk.inset)
                    .padding(.top, Desk.inset)
                MonitorStrip(console: console, narrow: false, compact: railWidth < 800)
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
            // Switching panes, editing a boundary or losing a frame must
            // never move Stop PTZ under the pointer.
            PreviewReadout(console: console)
                .padding(.horizontal, 16)
                .frame(height: 24)
            MonitorStrip(console: console, narrow: true, compact: size.width < 660)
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

    private func header(compact: Bool, shortSource: Bool) -> some View {
        HStack(spacing: 12) {
            ViewfinderMark()
            Text("StageTrack").font(Desk.title)
            if compact { Spacer(minLength: 4) }
            else { Divider().frame(height: 20).padding(.horizontal, 4) }
            Button { console.showPage(.camera) } label: {
                HStack(spacing: 8) {
                    if console.control.needsAttention {
                        Image(systemName: "exclamationmark.triangle").foregroundStyle(Desk.warning)
                    } else if console.simulator && !compact {
                        Image(systemName: "play.rectangle").foregroundStyle(Desk.action)
                    } else if !compact {
                        Image(systemName: "video").foregroundStyle(console.source == .live ? Desk.lock : Desk.secondary)
                    }
                    Text(shortSource ? (console.simulator ? "Simulator" : "Camera") :
                         (console.simulator ? "Stage simulator" : console.settings.camera.host))
                        .foregroundStyle(console.simulator && compact ? Desk.action : Desk.secondary)
                        .lineLimit(1).truncationMode(.middle)
                    Image(systemName: "chevron.down").font(.caption)
                }
                .foregroundStyle(Desk.secondary)
                .padding(.horizontal, 8)
                .frame(height: 32)
            }
            .buttonStyle(KeyStyle(quiet: true))
            .accessibilityLabel("Camera settings")
            .accessibilityValue(console.simulator ? "Stage simulator" :
                "\(console.settings.camera.host), \(console.source.label), \(console.controlStatus)")
            .help("\(console.source.label). Open camera and video source settings.")
            if !compact {
                Spacer(minLength: 4)
                TrackingReadout(console: console)
                    .frame(width: 156, alignment: .leading)
                transport(compact: false)
                    .fixedSize()
                Button {
                    console.inspectorVisible.toggle()
                    if !console.inspectorVisible { console.editZone(false) }
                } label: {
                    Image(systemName: "sidebar.right").font(Desk.icon).frame(width: 44, height: 44)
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
            .help(console.startHelp)
            .accessibilityLabel(console.tracking ? "Pause tracking" : "Start tracking")
            .accessibilityHint(console.startHelp)
            Button { console.emergencyStop() } label: {
                Label(OperatorLabel.stopPTZ, systemImage: "stop.fill")
                    .font(Desk.heading).foregroundStyle(Desk.warning)
                    .padding(.horizontal, 16).frame(height: 44)
            }
            .buttonStyle(KeyStyle())
            .overlay {
                RoundedRectangle(cornerRadius: Desk.radius)
                    .strokeBorder(Desk.warning.opacity(0.65))
                    .allowsHitTesting(false)
            }
            .help("Pause tracking and stop pan, tilt and zoom (Escape)")
            .accessibilityLabel(OperatorLabel.stopPTZ)
            .accessibilityHint("Press Escape to pause tracking and request a pan, tilt and zoom stop.")
        }
    }
}

private struct TrackingReadout: View {
    let console: OperatorConsole

    private var stateColor: Color {
        if console.phase == .lockLost || console.control.needsAttention { return Desk.warning }
        if console.phase == .holding || console.phase == .fallback || console.manual != nil { return Desk.action }
        return console.tracking ? Desk.lock : Desk.text
    }

    private var stateIcon: String {
        if console.control.needsAttention { return "exclamationmark.triangle" }
        if console.phase == .lockLost { return "lock.open" }
        if console.manual != nil { return "hand.raised" }
        return console.tracking ? "scope" : "pause.circle"
    }

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: stateIcon).frame(width: 16)
            VStack(alignment: .leading, spacing: 0) {
                Text(console.trackingStatus).font(Desk.heading)
                Text(console.trackingDetail).font(Desk.detail).foregroundStyle(Desk.secondary)
            }
        }
        .foregroundStyle(stateColor)
        .layoutPriority(1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(console.trackingStatus)
        .accessibilityValue(console.trackingDetail)
        .help(console.startHelp)
        .lineLimit(1)
    }
}

private struct MonitorStrip: View {
    @Bindable var console: OperatorConsole
    let narrow: Bool
    let compact: Bool

    var body: some View {
        HStack(spacing: compact ? 8 : 12) {
            if narrow {
                TrackingReadout(console: console)
            } else if console.editingZone || (console.settings.overlays.telemetry && console.frame != nil) {
                PreviewReadout(console: console)
                    .frame(width: 356, alignment: .leading)
                Divider().frame(height: 20)
            }
            if console.locked {
                Button { console.unlock() } label: {
                    Text(compact ? "Release" : "Release lock").padding(.horizontal, 8).frame(minHeight: 32)
                }
                .accessibilityLabel("Release lock")
                .buttonStyle(KeyStyle(quiet: true))
            } else if console.control.needsAttention && !console.editingZone && console.frame != nil {
                Button { console.showPage(.camera) } label: {
                    Text(compact ? "Details" : "Check control").padding(.horizontal, 8).frame(minHeight: 32)
                }
                .buttonStyle(KeyStyle(quiet: true))
                .accessibilityLabel("Check control in Camera settings")
            } else if console.people.count == 1, let person = console.people.first, !console.editingZone {
                Button { console.lock(at: person.center) } label: {
                    Label(compact ? "Lock" : "Lock person", systemImage: "scope")
                        .padding(.horizontal, 8).frame(minHeight: 32)
                }
                .buttonStyle(KeyStyle(quiet: true))
                .accessibilityLabel("Lock person")
                .help("Lock the only person in the stage zone")
            } else if !console.people.isEmpty && !console.editingZone {
                Menu {
                    ForEach(Array(console.people.enumerated()), id: \.offset) { index, person in
                        Button("Person \(index + 1) at \(Int(person.box.midX * 100))% across") {
                            console.lock(at: person.center)
                        }
                    }
                } label: {
                    Label(compact ? "Lock" : "Lock target", systemImage: "scope")
                        .labelStyle(.titleAndIcon)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .accessibilityLabel("Choose a person to lock")
                .help("Lock a target here or click a person in the preview")
            }
            Spacer(minLength: 4)
            Button { console.editZone(!console.editingZone) } label: {
                Label(console.editingZone ? "Done editing" : (compact ? "Zone" : "Edit zone"),
                      systemImage: console.editingZone ? "checkmark" : "rectangle.dashed")
                    .labelStyle(.titleAndIcon)
                    .padding(.horizontal, compact ? 4 : 12).frame(height: 32)
            }
            .buttonStyle(KeyStyle(prominent: console.editingZone, quiet: !console.editingZone))
            .accessibilityLabel(console.editingZone ? "Done editing stage zone" : "Edit stage zone")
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
            .accessibilityLabel("Preview overlays")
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
