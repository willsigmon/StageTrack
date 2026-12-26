import StageTrackCore
import SwiftUI

struct Inspector: View {
    @Bindable var console: OperatorConsole
    var compactWidth: CGFloat?
    private var page: InspectorPage { compactWidth != nil && console.compactControls ? .controls : console.inspector }

    var body: some View {
        VStack(spacing: 0) {
            Picker("Inspector", selection: Binding(get: { page }, set: console.showPage)) {
                ForEach(compactWidth == nil ? InspectorPage.sidebar : InspectorPage.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(Desk.inset)
            SectionLine()
            ScrollView {
                if page == .controls {
                    ControlDeck(console: console, stacked: (compactWidth ?? 0) < 660)
                } else {
                    VStack(alignment: .leading, spacing: 16) {
                        switch page {
                        case .tracking: TrackingInspector(console: console)
                        case .zone: ZoneInspector(console: console)
                        case .camera: CameraInspector(console: console)
                        case .controls: EmptyView()
                        }
                    }
                    .padding(Desk.inset)
                    .frame(maxWidth: 520, alignment: .leading)
                }
            }
            .id(page)
        }
        .toggleStyle(InspectorSwitch())
        .controlSize(.regular)
    }
}

private struct InspectorSwitch: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        // The inactive window is often the one beside ProPresenter. Keep
        // state readable there, even when AppKit desaturates native switches.
        Button { configuration.isOn.toggle() } label: {
            HStack(spacing: 8) {
                configuration.label
                Spacer(minLength: 4)
                Capsule()
                    .fill(configuration.isOn ? Desk.lock : Desk.hover)
                    .frame(width: 46, height: 24)
                    .overlay(alignment: configuration.isOn ? .trailing : .leading) {
                        Circle().fill(configuration.isOn ? Desk.canvas : Desk.text)
                            .frame(width: 20, height: 20).padding(2)
                    }
                    .overlay(alignment: .leading) {
                        if configuration.isOn {
                            Image(systemName: "checkmark")
                                .font(.caption.bold()).foregroundStyle(Desk.canvas)
                                .frame(width: 24)
                        }
                    }
            }
            .frame(minHeight: 28)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityRepresentation { Toggle(configuration).toggleStyle(.switch) }
    }
}

private struct TrackingInspector: View {
    @Bindable var console: OperatorConsole

    var body: some View {
        let tuning = $console.settings.tracking
        let offset = console.settings.tracking.headroomLimit
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Framing").font(Desk.heading)
                Spacer()
                Picker("Detection", selection: tuning.framing) {
                    ForEach(FramingMode.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .labelsHidden()
                .fixedSize()
                .help("Head follows the face, and the top of the body when the face turns away. Changing this pauses tracking.")
            }
            Adjustment("Horizontal deadzone", value: tuning.deadzoneX, range: 0.01...0.60)
            Adjustment("Vertical deadzone", value: Binding(get: { tuning.deadzoneY.wrappedValue }, set: {
                var updated = tuning.wrappedValue
                updated.deadzoneY = $0
                tuning.wrappedValue = updated.validated
            }), range: 0.01...0.60)
            Adjustment("Headroom", value: tuning.headroom, range: -offset...offset)
                .help("Lifts the head in the frame. The top of the head stays on screen.")
        }
        SectionLine()
        VStack(alignment: .leading, spacing: 12) {
            Text("Motion").font(Desk.heading)
            Adjustment("Sensitivity", value: tuning.sensitivity, range: 0.1...2.5, step: 0.05, format: .multiplier)
            Adjustment("Smoothing", value: tuning.smoothing, range: 0...0.97)
            Adjustment("Max pan speed", value: integer(tuning.maxPan), range: 1...24, step: 1, format: .step)
            Adjustment("Max tilt speed", value: integer(tuning.maxTilt), range: 1...20, step: 1, format: .step)
        }
        SectionLine()
        VStack(alignment: .leading, spacing: 12) {
            Text("Target loss").font(Desk.heading)
            Adjustment("Hold shot", value: tuning.lostHold, range: 0.5...10, step: 0.1, format: .seconds)
            Toggle("Recall wide preset", isOn: tuning.fallbackEnabled)
                .help("Return to a known wide shot only after the hold expires")
            if console.settings.tracking.fallbackEnabled {
                Stepper(value: Binding(
                    get: { console.settings.tracking.fallbackPreset },
                    set: { newValue in
                        let current = console.settings.tracking.fallbackPreset
                        let generation = console.settings.camera.generation
                        let limit = generation.defaults.maxPreset
                        console.settings.tracking.fallbackPreset = VISCA.nearestUsablePreset(
                            newValue, limit: limit, generation: generation, towardHigher: newValue > current)
                    }
                ), in: 0...console.settings.camera.presetLimit) {
                    let index = console.settings.tracking.fallbackPreset
                    LabeledContent("Fallback", value: "\(index)  \(fallbackName(index))")
                }
            }
        }
        SectionLine()
        Button("Reset tracking settings") {
            console.pause()
            console.settings.tracking = console.settings.camera.generation.defaults.recommendedTracking
        }
        .buttonStyle(.link)
        .help("Restore this camera profile's stage-tracking starting point")
    }

    private func fallbackName(_ index: Int) -> String {
        let labels = console.settings.presetLabels
        if (1...9).contains(index), labels.indices.contains(index - 1) {
            return labels[index - 1]
        }
        return "Preset \(index)"
    }

    private func integer(_ input: Binding<Int>) -> Binding<Double> {
        Binding(get: { Double(input.wrappedValue) }, set: { input.wrappedValue = Int($0.rounded()) })
    }
}

private struct ZoneInspector: View {
    @Bindable var console: OperatorConsole

    var body: some View {
        let zone = console.settings.zone
        VStack(alignment: .leading, spacing: 12) {
            Text("Stage zone").font(Desk.heading)
            Text("People outside this boundary are ignored. Keep the front row and aisles outside the frame.")
                .foregroundStyle(Desk.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Toggle("Edit on preview", isOn: Binding(get: { console.editingZone }, set: console.editZone))
            if console.editingZone {
                Text("Drag a corner to resize, or drag inside the boundary to move it.")
                    .font(Desk.detail).foregroundStyle(Desk.action)
            }
        }
        SectionLine()
        VStack(alignment: .leading, spacing: 12) {
            Adjustment("Left", value: edge(\.left, 0...max(0, zone.right - 0.05)), range: 0...1)
            Adjustment("Right", value: edge(\.right, min(1, zone.left + 0.05)...1), range: 0...1)
            Adjustment("Top", value: edge(\.top, 0...max(0, zone.bottom - 0.05)), range: 0...1)
            Adjustment("Bottom", value: edge(\.bottom, min(1, zone.top + 0.05)...1), range: 0...1)
            Button("Reset stage zone") {
                console.settings.zone = console.settings.camera.generation.defaults.recommendedZone
                console.settings.overlays.zone = true
            }
            .buttonStyle(.link)
        }
        SectionLine()
        Text("Changing the zone pauses tracking. Hiding its overlay does not change the boundary.")
            .font(Desk.detail).foregroundStyle(Desk.secondary)
    }

    private func edge(_ key: WritableKeyPath<StageZone, Double>, _ range: ClosedRange<Double>) -> Binding<Double> {
        Binding(get: { console.settings.zone[keyPath: key] }, set: { value in
            console.settings.overlays.zone = true
            console.settings.zone[keyPath: key] = min(range.upperBound, max(range.lowerBound, value))
        })
    }
}

struct Adjustment: View {
    enum Format { case percent, seconds, multiplier, step }
    let name: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double
    let format: Format

    init(_ name: String, value: Binding<Double>, range: ClosedRange<Double>, step: Double = 0.01,
         format: Format = .percent) {
        self.name = name
        _value = value
        self.range = range
        self.step = step
        self.format = format
    }

    private var display: String {
        switch format {
        case .percent: return value.formatted(.percent.precision(.fractionLength(0)))
        case .seconds: return value.formatted(.number.precision(.fractionLength(1))) + " s"
        case .multiplier: return value.formatted(.number.precision(.fractionLength(1...2))) + "×"
        case .step: return Int(value.rounded()).formatted()
        }
    }

    var body: some View {
        VStack(spacing: 4) {
            HStack {
                Text(name)
                Spacer()
                Text(display).font(.system(.body, design: .monospaced).weight(.medium)).foregroundStyle(Desk.text)
            }
            .accessibilityHidden(true)
            Slider(value: Binding(get: { value }, set: {
                value = min(range.upperBound, max(range.lowerBound, ($0 / step).rounded() * step))
            }), in: range) { Text(name) }
                .labelsHidden()
                .controlSize(.regular)
                .tint(Desk.secondary)
                .accessibilityValue(display)
        }
    }
}
