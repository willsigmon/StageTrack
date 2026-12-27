import AppKit
import StageTrackCore
import SwiftUI

struct ControlDeck: View {
    let console: OperatorConsole
    var stacked = false
    private var keyHeight: CGFloat { stacked ? 44 : 38 }

    var body: some View {
        let layout = stacked ? AnyLayout(VStackLayout(spacing: 12)) :
            AnyLayout(HStackLayout(alignment: .top, spacing: 20))
        layout {
            manualControls
            if stacked { SectionLine() } else { Divider() }
            PresetBank(console: console, keyHeight: keyHeight)
        }
        .frame(maxWidth: stacked ? 490 : .infinity)
        .padding(.horizontal, stacked ? 16 : 20)
        .padding(.vertical, 16)
        .frame(height: stacked ? nil : 190)
        .background(Desk.surface)
    }

    private var manualControls: some View {
        HStack(alignment: .top, spacing: stacked ? 32 : 20) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Pan & tilt").font(Desk.heading)
                    Spacer()
                    Image(systemName: "keyboard").foregroundStyle(Desk.muted)
                        .help("Hold W A S D or the arrow keys to move. Release to stop.")
                        .accessibilityLabel("Use W A S D or the arrow keys to move")
                }
                .frame(height: 28)
                Grid(horizontalSpacing: 4, verticalSpacing: 4) {
                    ForEach([1, 0, -1], id: \.self) { y in
                        GridRow {
                            ForEach([-1, 0, 1], id: \.self) { x in
                                if x == 0 && y == 0 {
                                    Button { console.home() } label: {
                                        Image(systemName: "house").font(Desk.icon)
                                            .frame(maxWidth: .infinity).frame(height: keyHeight)
                                    }
                                    .buttonStyle(KeyStyle())
                                    .accessibilityLabel("Home position")
                                    .help("Return camera to home position")
                                    .disabled(!console.canRecall)
                                } else {
                                    let direction = directionName(x: x, y: y)
                                    JogKey(console: console, jog: .move(x: x, y: y),
                                           symbol: "arrow.\(direction)", name: "Move \(direction.replacingOccurrences(of: ".", with: " "))")
                                        .frame(maxWidth: .infinity).frame(height: keyHeight)
                                }
                            }
                        }
                    }
                }
            }
            .frame(width: stacked ? nil : 146)
            VStack(alignment: .leading, spacing: 8) {
                Text("Zoom").font(Desk.heading).frame(height: 28)
                VStack(spacing: 4) {
                    JogKey(console: console, jog: .zoom(.tele), symbol: "plus", name: "Zoom in")
                    JogKey(console: console, jog: .zoom(.wide), symbol: "minus", name: "Zoom out")
                    HStack(spacing: 4) {
                        Button { console.focus(.automatic) } label: {
                            Text("AF").frame(maxWidth: .infinity).frame(height: keyHeight)
                        }
                        .buttonStyle(KeyStyle())
                        .disabled(!console.canControl)
                        .accessibilityLabel("Autofocus")
                        .help("Turn autofocus on. Tracking pauses.")
                        Menu {
                            Button("Auto focus") { console.focus(.automatic) }
                            Button("Manual focus") { console.focus(.manual) }
                            Button("One-push AF") { console.focus(.onePush) }
                            Divider()
                            Button("Lock focus") { console.focus(.lock) }
                            Button("Unlock focus") { console.focus(.unlock) }
                        } label: {
                            Image(systemName: "ellipsis").font(Desk.icon)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                        .menuStyle(.borderlessButton)
                        .menuIndicator(.hidden)
                        .frame(width: keyHeight, height: keyHeight)
                        .background(Desk.key, in: RoundedRectangle(cornerRadius: Desk.radius))
                        .disabled(!console.canControl)
                        .accessibilityLabel("More focus commands")
                        .help("Manual focus, one-push, lock and unlock. These pause tracking.")
                    }
                }
                .frame(width: stacked ? 108 : 82, height: keyHeight * 3 + 8)
            }
        }
        .frame(maxWidth: stacked ? .infinity : nil)
    }

    private func directionName(x: Int, y: Int) -> String {
        let vertical = y == 1 ? "up" : (y == -1 ? "down" : "")
        let horizontal = x == 1 ? "right" : (x == -1 ? "left" : "")
        return [vertical, horizontal].filter { !$0.isEmpty }.joined(separator: ".")
    }
}

private struct JogKey: View {
    let console: OperatorConsole
    let jog: Jog
    let symbol: String
    let name: String

    var body: some View {
        Button { console.nudge(jog) } label: {
            Image(systemName: symbol).font(Desk.icon)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .buttonStyle(KeyStyle(selected: console.manual == jog))
        // Never follow a pointer release with the button's discrete nudge.
        .allowsHitTesting(false)
        .overlay { JogPressArea(console: console, jog: jog).accessibilityHidden(true) }
        .disabled(!console.canJog)
        .accessibilityLabel(name)
        .accessibilityHint("Nudge the camera. Use the direction keys for continuous movement.")
        .help("\(name). Hold to move, release to stop.")
    }
}

/// Mouse-down starts a continuous VISCA move. Use the actual AppKit up
/// event, independent of SwiftUI's drag recognizer and the ScrollView in
/// narrow mode. Keyboard and VoiceOver activation use the button's nudge.
private struct JogPressArea: NSViewRepresentable {
    let console: OperatorConsole
    let jog: Jog

    func makeNSView(context: Context) -> PressView { PressView() }

    func updateNSView(_ view: PressView, context: Context) {
        view.console = console
        view.jog = jog
    }

    static func dismantleNSView(_ view: PressView, coordinator: ()) { view.releaseMove() }

    final class PressView: NSView {
        weak var console: OperatorConsole?
        var jog: Jog?
        private var held: (action: Jog, owner: UInt)?

        override func mouseDown(with event: NSEvent) {
            releaseMove()
            guard let console, let jog, console.canJog else { return }
            console.beginManual(jog)
            held = (jog, console.motionGeneration)
        }

        override func mouseDragged(with event: NSEvent) {
            if !bounds.insetBy(dx: -4, dy: -4).contains(convert(event.locationInWindow, from: nil)) {
                releaseMove()
            }
        }

        override func mouseUp(with event: NSEvent) { releaseMove() }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if newWindow == nil { releaseMove() }
            super.viewWillMove(toWindow: newWindow)
        }

        func releaseMove() {
            defer { held = nil }
            if let held, let console, held.owner == console.motionGeneration {
                console.endManual(held.action)
            }
        }
    }
}

private struct PresetBank: View {
    @Bindable var console: OperatorConsole
    let keyHeight: CGFloat
    @State private var renaming: Int?
    @State private var name = ""
    @State private var clearing: Int?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(console.savingPreset ? "Choose a slot" : "Presets").font(Desk.heading)
                Spacer()
                Button {
                    if !console.savingPreset { console.pause() }
                    console.savingPreset.toggle()
                } label: {
                    Label(console.savingPreset ? "Cancel" : "Save",
                          systemImage: console.savingPreset ? "xmark" : "square.and.arrow.down")
                        .padding(.horizontal, 8)
                        .frame(height: 28)
                }
                .buttonStyle(KeyStyle(selected: console.savingPreset, quiet: !console.savingPreset))
                .help("Save the current camera position to the next preset you click")
                .disabled(!console.canRecall)
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(minimum: 0), spacing: 8), count: 3), spacing: 4) {
                ForEach(1...9, id: \.self) { preset($0) }
            }
        }
        .frame(maxWidth: .infinity)
        .alert("Rename preset \(renaming ?? 0)", isPresented: presented($renaming)) {
            TextField("Preset name", text: $name)
            Button("Cancel", role: .cancel) { renaming = nil }
            Button("Rename") {
                if let id = renaming { console.renamePreset(id, name: name) }
                renaming = nil
            }
        }
        .alert("Clear preset \(clearing ?? 0)?", isPresented: presented($clearing)) {
            Button("Cancel", role: .cancel) { clearing = nil }
            Button("Clear preset", role: .destructive) {
                if let id = clearing { console.clearPreset(id) }
                clearing = nil
            }
        } message: {
            Text("This removes the stored camera position, not its label.")
        }
    }

    private func presented(_ binding: Binding<Int?>) -> Binding<Bool> {
        Binding(get: { binding.wrappedValue != nil }, set: { if !$0 { binding.wrappedValue = nil } })
    }

    private func preset(_ id: Int) -> some View {
        let label = console.settings.presetLabels[id - 1]
        let fallback = console.settings.tracking.fallbackEnabled && id == console.settings.tracking.fallbackPreset
        let action = console.savingPreset ? "Store position in" : "Recall"
        return Button { console.choosePreset(id) } label: {
            HStack(spacing: 8) {
                Text("\(id)").font(Desk.meter).foregroundStyle(Desk.secondary)
                Text(label).lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 0)
                if fallback {
                    Image(systemName: "arrow.uturn.backward").font(.caption).foregroundStyle(Desk.action)
                }
            }
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, minHeight: keyHeight)
        }
        .buttonStyle(KeyStyle(selected: console.savingPreset || console.selectedPreset == id))
        .disabled(!console.canRecall)
        .accessibilityLabel("\(action) preset \(id), \(label)\(fallback ? ", wide fallback" : "")")
        .help("\(action) preset \(id): \(label). Control-click to rename or set fallback.")
        .contextMenu {
            Button("Rename…") { name = label; renaming = id }
            Button("Use as wide fallback") {
                console.useAsWideFallback(id)
            }
            Divider()
            Button("Clear camera preset…", role: .destructive) { clearing = id }
                .disabled(!console.canControl)
        }
    }
}
