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
                    .foregroundStyle(console.controlReady ? Desk.lock : Desk.warning)
                HStack {
                    Text(console.position).font(Desk.meter).foregroundStyle(Desk.secondary)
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
            field("Model") {
                Menu {
                    Picker("Model", selection: Binding(get: { console.draft.generation }, set: { console.draft.select($0) })) {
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
                    .help("Disable for cameras expecting raw VISCA on UDP")
            }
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
            if FFmpeg.locate() == nil {
                Text(VideoError.missingFFmpeg.localizedDescription)
                    .foregroundStyle(Desk.warning).fixedSize(horizontal: false, vertical: true)
            }
            Button { Task { await console.connect() } } label: {
                Text(console.simulator ? "Connect camera" : "Apply and reconnect")
                    .font(Desk.heading).frame(maxWidth: .infinity).frame(height: 36)
            }
            .buttonStyle(KeyStyle(prominent: true))
            .disabled(console.switching || console.draft.host.isEmpty ||
                      (console.draft.stream == .custom && console.draft.customURL.isEmpty))
            Text("Connects with tracking paused. Changes take effect on connection.")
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
                Button(console.probing ? "Checking…" : "Probe info") { Task { await console.probeInfo() } }
                    .disabled(console.probing || console.draft.host.isEmpty)
                    .help("Query the entered camera host, even in simulator mode")
            }
            if !console.info.isEmpty {
                Text(console.info).font(Desk.detail).foregroundStyle(Desk.secondary)
                    .textSelection(.enabled)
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
            TextField("Port", text: Binding(
                get: { value.wrappedValue == 0 ? "" : String(value.wrappedValue) },
                set: { value.wrappedValue = Int($0.filter(\.isNumber).prefix(5)) ?? 0 }))
                .frame(width: 54)
                .accessibilityLabel(label)
        }
    }
}
