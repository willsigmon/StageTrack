import StageTrackCore
import SwiftUI

struct CameraInspector: View {
    @Bindable var console: OperatorConsole
    @State private var showLogin = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Video source").font(Desk.heading)
            HStack {
                Label(console.source.label, systemImage: console.simulator ? "play.rectangle" : "video")
                    .foregroundStyle(Desk.secondary)
                Spacer()
                if !console.simulator {
                    Button("Use simulator") { Task { await console.useSimulator() } }
                        .disabled(console.switching)
                }
            }
            if !console.simulator {
                Text(console.controlStatus)
                    .foregroundStyle(console.controlReady ? Desk.lock :
                        (console.control.needsAttention ? Desk.warning : Desk.secondary))
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Text(console.position.isEmpty ? "No position" : console.position)
                        .font(Desk.meter).foregroundStyle(Desk.secondary)
                        .accessibilityLabel("Last reported camera position")
                        .accessibilityValue(console.position.isEmpty ? "Unavailable" : console.position)
                    Spacer()
                    Button("Read position") { console.inquirePosition() }
                        .disabled(console.switching)
                }
                if console.source == .live {
                    Text(console.neuralEngine ? "Vision: Neural Engine selected" : "Vision: automatic compute")
                        .font(Desk.detail).foregroundStyle(Desk.secondary)
                }
            }
        }
        SectionLine()
        VStack(alignment: .leading, spacing: 12) {
            Text("Camera control").font(Desk.heading)
            if !console.simulator {
                Text("Model, connection and direction changes apply on reconnect.")
                    .font(Desk.detail).foregroundStyle(Desk.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            field("Model") {
                Menu {
                    Picker("Model", selection: Binding(get: { console.draft.generation }, set: { console.selectGeneration($0) })) {
                        ForEach(CameraGeneration.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                } label: {
                    HStack {
                        Text(console.draft.generation.title).lineLimit(1)
                        Spacer()
                    }
                }
                .menuStyle(.borderlessButton)
                .padding(.horizontal, 8)
                .frame(maxWidth: .infinity, minHeight: 28)
                .background(Desk.key, in: RoundedRectangle(cornerRadius: Desk.radius))
                .accessibilityLabel("Model")
                .accessibilityValue(console.draft.generation.title)
                .help(console.draft.generation.defaults.opticsNote)
            }
            field("IP or host") {
                TextField("e.g. 192.168.1.100", text: $console.draft.host)
                    .accessibilityLabel("Camera IP or hostname")
            }
            field("VISCA") {
                Picker("VISCA", selection: Binding(get: { console.draft.transport }, set: { console.draft.select($0) })) {
                    Text("UDP").tag(VISCATransport.udp)
                    Text("TCP").tag(VISCATransport.tcp)
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                Spacer(minLength: 0)
                port("Port", value: $console.draft.port, label: "VISCA port")
            }
            if console.draft.transport == .udp {
                Toggle("8-byte VISCA header", isOn: $console.draft.udpHeader)
                    .help("Off for the PT12X-SDI-WH-G2. Its UDP 1259 port expects raw VISCA.")
            }
            field("Addr") {
                Stepper(value: $console.draft.viscaAddress, in: 1...7) {
                    Text("\(console.draft.viscaAddress)")
                        .font(Desk.meter)
                        .frame(width: 24, alignment: .leading)
                }
                .accessibilityLabel("VISCA camera address")
                .help("Address 1–7. A single PT12X is address 1. Takes effect on the next connection.")
            }
            Toggle("Invert pan and tilt", isOn: Binding(
                get: { console.draft.invertPanTilt },
                set: { console.setInvertPanTilt($0) }
            ))
            .help("For a ceiling-mounted camera whose picture is already flipped in the camera menu. Reverses pan and tilt commands only. Does not flip the picture ProPresenter is streaming.")
            if console.settings.camera.generation.usesG2PresetMotion {
                Adjustment("Preset transition", value: Binding(
                    get: { Double(console.settings.camera.presetSpeed) },
                    set: { console.setPresetSpeed(Int($0.rounded())) }
                ), range: 1...24, step: 1, format: .step)
                .help("1 is slowest, 24 is fastest. 6–8 is a calm church move. Sent before each recall. On a G2, Motion Sync uses this same speed so a fast sync cap cannot ignore it.")
                Toggle("Smooth motion sync", isOn: Binding(
                    get: { console.settings.camera.motionSync },
                    set: { console.setMotionSync($0) }
                ))
                .help("Keeps pan, tilt and zoom arriving together. The transition speed above is the sync cap. Turn this off only if a recall should use the camera's unsynced preset speed.")
            }
            Toggle("Keep autofocus on after preset", isOn: Binding(
                get: { console.settings.camera.keepAutofocus },
                set: { console.setKeepAutofocus($0) }
            ))
            .help("A PT12X preset saved in manual focus turns autofocus off when recalled. StageTrack sends autofocus again after the recall.")
        }
        SectionLine()
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("RTSP video").font(Desk.heading)
                Spacer()
                if console.draft.stream != .custom {
                    port("Port", value: $console.draft.rtspPort, label: "RTSP port")
                }
            }
            Picker("RTSP stream", selection: $console.draft.stream) {
                Text("Sub \(console.draft.generation.defaults.subPath)").tag(StreamChoice.sub)
                Text("Main \(console.draft.generation.defaults.mainPath)").tag(StreamChoice.main)
                Text("Custom").tag(StreamChoice.custom)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(maxWidth: .infinity, alignment: .leading)
            if console.draft.stream == .custom {
                TextField("rtsp://host:554/path", text: $console.draft.customURL)
                    .accessibilityLabel("Custom RTSP URL, without login")
            } else {
                Text(streamDescription).font(Desk.meter).foregroundStyle(Desk.secondary)
                    .textSelection(.enabled)
            }
            DisclosureGroup(console.login.username.isEmpty ? "RTSP login" : "RTSP login (session)", isExpanded: $showLogin) {
                VStack(alignment: .leading, spacing: 8) {
                    TextField("Username", text: $console.login.username)
                    SecureField("Password", text: $console.login.password)
                    Text("Session only. Credentials and query URLs are not saved.")
                        .font(Desk.detail).foregroundStyle(Desk.secondary)
                }
                .padding(.top, 8)
            }
            let decoderProblem = FFmpeg.lookup().notice
            let problem = console.connectionProblem
            if let notice = decoderProblem {
                Text(notice)
                    .foregroundStyle(Desk.warning).fixedSize(horizontal: false, vertical: true)
            }
            if let problem, !console.draft.host.isEmpty {
                Label(problem, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(Desk.warning).fixedSize(horizontal: false, vertical: true)
            }
            Button { Task { await console.connect() } } label: {
                Text(console.simulator ? "Connect camera" : "Apply and reconnect")
                    .font(Desk.heading).frame(maxWidth: .infinity).frame(height: 44)
            }
            .buttonStyle(KeyStyle(prominent: true))
            .disabled(console.switching || console.probing || problem != nil || decoderProblem != nil)
            .accessibilityHint(problem ?? decoderProblem ?? "Connects with tracking paused.")
            Text(console.draft.host.isEmpty ?
                "Enter the camera IP or hostname to connect." : "Connects with tracking paused.")
                .font(Desk.detail).foregroundStyle(Desk.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        SectionLine()
        VStack(alignment: .leading, spacing: 12) {
            Text("HTTP companion").font(Desk.heading)
            Toggle("Use CGI for home and presets", isOn: $console.draft.useCGIForPresets)
            HStack {
                port("HTTP port", value: $console.draft.httpPort, label: "Camera HTTP port")
                Spacer()
                Button(console.probing ? "Checking…" : "Test camera") {
                    Task { await console.testConnection() }
                }
                .disabled(console.switching || console.probing || console.draft.controlProblem != nil)
                .help("Read-only check of HTTP device info and VISCA position. Does not move the camera or open RTSP.")
            }
            if !console.info.isEmpty {
                Text(console.info).font(Desk.detail).foregroundStyle(Desk.secondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func field<Content: View>(_ label: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 8) {
            Text(label).frame(width: 60, alignment: .leading)
            HStack(spacing: 4, content: content)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var streamDescription: String {
        let profile = console.draft.generation.defaults
        let path = console.draft.stream == .main ? profile.mainPath : profile.subPath
        return (try? console.draft.streamURL())?.absoluteString ?? "rtsp://<ip>:\(console.draft.rtspPort)\(path)"
    }

    private func port(_ title: String, value: Binding<Int>, label: String) -> some View {
        HStack(spacing: 8) {
            Text(title).fixedSize()
            PortField(value: value)
                .accessibilityLabel(label)
        }
    }
}

/// Keep invalid input visible for correction instead of silently extracting
/// some of its digits. A profile or transport change may reset the bound port.
private struct PortField: View {
    @Binding var value: Int
    @State private var entry = ""

    var body: some View {
        TextField("Port", text: Binding(
            get: { value == 0 ? entry : String(value) },
            set: {
                entry = $0
                value = CameraConfiguration.parsePort($0)
            }))
            .frame(width: 54)
            .accessibilityHint("Enter a port from 1 to 65535.")
    }
}
