import CoreGraphics
import Foundation
import Observation
import StageTrackCore

enum SourceState: Equatable {
    case simulator, connecting, live, interrupted(String), failed(String)

    var label: String {
        switch self {
        case .simulator: return "Simulator"
        case .connecting: return "Connecting"
        case .live: return "RTSP connected"
        case .interrupted: return "Reconnecting"
        case .failed: return "No video"
        }
    }

    var hasVideo: Bool { self == .simulator || self == .live }
}

enum InspectorPage: String, CaseIterable {
    case controls = "Controls", tracking = "Tracking", zone = "Zone", camera = "Camera"
    static let sidebar: [Self] = [.tracking, .zone, .camera]
}

enum Jog: Equatable {
    case move(x: Int, y: Int)
    case zoom(ZoomDirection)
}

@MainActor @Observable
final class OperatorConsole {
    var settings: AppSettings {
        didSet {
            if settings.tracking.upperBodyOnly != oldValue.tracking.upperBodyOnly ||
                settings.zone != oldValue.zone {
                if tracking || locked || manual != nil { pause() }
            }
            scheduleSave()
        }
    }
    var draft: CameraConfiguration {
        didSet {
            if oldValue.host != draft.host || oldValue.httpPort != draft.httpPort ||
                oldValue.generation != draft.generation || oldValue.transport != draft.transport ||
                oldValue.port != draft.port {
                info = ""
            }
            // Never carry a hidden login to a newly entered camera.
            if oldValue.streamHost != draft.streamHost { login = StreamLogin() }
        }
    }
    var login = StreamLogin()
    var inspector: InspectorPage = .tracking
    var inspectorVisible = true
    var compactControls = true
    var editingZone = false
    var savingPreset = false

    private(set) var source: SourceState = .simulator
    private(set) var simulator = true
    private(set) var switching = false
    private(set) var controlReady = false
    private(set) var controlStatus = "Simulated controls"
    private(set) var info = ""
    private(set) var probing = false
    private var pendingCGI: CGICommand?
    var sendingCGI: Bool { pendingCGI != nil }
    private(set) var frame: PreviewFrame?
    private(set) var fps = 0
    private(set) var latency = 0
    private(set) var tracking = false {
        didSet {
            guard tracking != oldValue else { return }
            // Keep inference responsive while ProPresenter is frontmost.
            // Do not change system sleep policy or leave this held on pause.
            if tracking && !simulator {
                activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep,
                    reason: "Following the speaker on the live PTZ camera")
            } else if let activity {
                ProcessInfo.processInfo.endActivity(activity)
                self.activity = nil
            }
        }
    }
    private(set) var phase: TrackingPhase = .searching
    private(set) var locked = false
    private(set) var target: CGRect?
    private(set) var velocity = Velocity.stopped
    private(set) var manual: Jog?
    // A new owner invalidates held keys, pad gestures and pending nudge releases.
    private(set) var motionGeneration: UInt = 0
    private(set) var notice: String?
    private(set) var warning: String?
    private(set) var selectedPreset: Int?
    private(set) var position = ""
    private(set) var neuralEngine = false

    @ObservationIgnored private var activity: (any NSObjectProtocol)?
    @ObservationIgnored private var store: SettingsStore?
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var frameTask: Task<Void, Never>?
    @ObservationIgnored private var retirement: Task<Void, Never>?
    @ObservationIgnored private var watchdog: Task<Void, Never>?
    @ObservationIgnored private var confirmation: Task<Void, Never>?
    @ObservationIgnored private var cgiTask: Task<Void, Never>?
    @ObservationIgnored private var noticeTask: Task<Void, Never>?
    @ObservationIgnored private var sourceID = 0
    @ObservationIgnored private var closed = false
    @ObservationIgnored private var controller: any CameraController
    @ObservationIgnored private var video: FFmpegVideoSource?
    @ObservationIgnored private var tracker = TrackingController()
    @ObservationIgnored private var frameCount = 0
    @ObservationIgnored private var fpsStart = 0.0
    @ObservationIgnored private var panTiltPosition = ""
    @ObservationIgnored private var zoomPosition = ""
    @ObservationIgnored private var lastFrameTime: Double?
    @ObservationIgnored private var lastReplyTime: Double?
    @ObservationIgnored private var probeTime: Double?

    init(store: SettingsStore? = .standard) {
        var initial = AppSettings()
        var loadError: String?
        do {
            if let store { initial = try store.load() }
            self.store = store
        } catch {
            // Do not replace a corrupt or newer settings file on shutdown.
            loadError = "Settings could not be read. Using temporary defaults; the original file is unchanged."
        }
        settings = initial
        draft = initial.camera
        controller = MockCameraController()
        warning = loadError
    }

    var people: [Person] { (frame?.people ?? []).filter(settings.zone.includes) }
    var canControl: Bool { !switching && !closed && pendingCGI != .stop && (simulator || controlReady) }
    var canJog: Bool { canControl && source.hasVideo }
    var canRecall: Bool { !switching && !closed && !sendingCGI && (canControl || settings.camera.useCGIForPresets) }
    var canStart: Bool { canJog && frame != nil && !sendingCGI && !editingZone }
    var trackingStatus: String {
        if manual != nil { return "Manual override" }
        if phase == .lockLost { return "Lock lost" }
        if !tracking { return locked ? "Paused · Locked" : "Tracking paused" }
        switch phase {
        case .following: return locked ? "Following lock" : "Auto tracking"
        case .searching: return "Looking for a person"
        case .holding: return "Holding shot"
        case .fallback: return "Wide fallback"
        case .lockLost: return "Lock lost"
        }
    }

    private static let staleAfter: TimeInterval = 0.55
    private var now: Double { ProcessInfo.processInfo.systemUptime }

    func start() {
        guard !closed, frameTask == nil else { return }
        startSimulator()
    }

    func showPage(_ page: InspectorPage) {
        compactControls = page == .controls
        if page != .controls { inspector = page }
        inspectorVisible = true
        if page != .zone { editingZone = false }
    }

    func editZone(_ editing: Bool) {
        if editing {
            pause()
            settings.overlays.zone = true
            showPage(.zone)
        }
        editingZone = editing
    }

    func connect() async {
        guard !switching, !closed else { return }
        let config = draft
        do {
            try config.validateControl()
            let streamURL = try config.streamURL(login: login)
            let executable: URL
            switch FFmpeg.lookup() {
            case .found(let url):
                executable = url
            case .missing:
                throw VideoError.missingFFmpeg
            case .unlaunchable:
                throw VideoError.decoderLaunch
            }
            let stream = try FFmpegVideoSource(url: streamURL, executable: executable)
            let client = try VISCAClient(configuration: config)
            await retireSource()
            guard !closed else { return }
            settings.camera = config
            simulator = false
            source = .connecting
            controlStatus = "Connecting VISCA…"
            controller = client
            video = stream
            let id = sourceID
            client.onEvent = { [weak self] event in
                guard let self, self.sourceID == id else { return }
                self.controlEvent(event)
            }
            switching = false
            client.start()
            startVideo(stream)
        } catch {
            showWarning(error.localizedDescription)
        }
    }

    func useSimulator() async {
        guard !switching, !closed, !simulator else { return }
        await retireSource()
        guard !closed else { return }
        startSimulator()
    }

    private func startSimulator() {
        let mock = MockCameraController()
        controller = mock
        simulator = true
        switching = false
        source = .simulator
        controlStatus = "Simulated controls"
        let renderer = SimulatorVideoSource()
        let id = sourceID
        frameTask = Task { [weak self] in
            let start = ProcessInfo.processInfo.systemUptime
            var previous = start
            while !Task.isCancelled {
                guard let self, self.sourceID == id else { break }
                let time = self.now
                mock.advance(seconds: min(0.1, time - previous))
                previous = time
                do {
                    let result = try await renderer.preview(at: time - start, pose: mock.pose,
                                                            upperBodyOnly: self.settings.tracking.upperBodyOnly)
                    guard !Task.isCancelled, self.sourceID == id else { break }
                    self.accept(result)
                } catch {
                    self.videoLost(.failed(error.localizedDescription))
                    break
                }
                try? await Task.sleep(for: .milliseconds(40))
            }
        }
    }

    private func startVideo(_ stream: FFmpegVideoSource) {
        let id = sourceID
        let detector = HumanDetector()
        frameTask = Task { [weak self] in
            for await event in stream.events() {
                guard let self, self.sourceID == id, !Task.isCancelled else { break }
                switch event {
                case .connecting:
                    self.videoLost(.connecting)
                case let .reconnecting(seconds, reason):
                    self.videoLost(.interrupted("\(reason) Retrying in \(seconds)s."))
                case let .failed(reason):
                    self.videoLost(.failed(reason))
                case .frame(let raw):
                    do {
                        let upper = self.settings.tracking.upperBodyOnly
                        let result = try await detector.analyze(raw, upperBodyOnly: upper)
                        let ane = await detector.selectedNeuralEngine
                        guard self.sourceID == id, !Task.isCancelled, upper == self.settings.tracking.upperBodyOnly else {
                            continue
                        }
                        self.neuralEngine = ane
                        self.accept(result)
                    } catch {
                        guard self.sourceID == id, !Task.isCancelled else { return }
                        self.videoLost(.failed(VideoError.vision.localizedDescription))
                    }
                }
            }
        }
        watchdog = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(100))
                guard let self, self.sourceID == id, !Task.isCancelled else { break }
                self.checkFreshness(at: self.now)
                self.checkControlFreshness(at: self.now)
            }
        }
    }

    func checkFreshness(at time: Double) {
        guard let received = lastFrameTime, time - received > Self.staleAfter else { return }
        videoLost(.interrupted("Preview stalled. Tracking paused. Waiting for fresh video."))
    }

    private func videoLost(_ state: SourceState) {
        savingPreset = false
        if tracking || manual != nil || locked { pause() }
        else { motionGeneration &+= 1 } // Opposing keys may be held at zero velocity.
        frame = nil
        source = state
        lastFrameTime = nil
        fps = 0
        frameCount = 0
        latency = 0
    }

    func accept(_ next: PreviewFrame) {
        let time = now
        guard !closed, !switching else { return }
        guard time - next.receivedAt <= Self.staleAfter else {
            videoLost(.interrupted("Video processing is behind. Waiting for a fresh frame."))
            return
        }
        // A fresh frame can win a race with the watchdog after a stall.
        // Pause even in that case instead of silently reusing old motion.
        if let prior = lastFrameTime, next.receivedAt - prior > Self.staleAfter {
            videoLost(.interrupted("Video interrupted. Tracking paused."))
        }
        let current: SourceState = simulator ? .simulator : .live
        if source != current { source = current }
        lastFrameTime = next.receivedAt
        frame = next
        if frameCount == 0 { fpsStart = time }
        frameCount += 1
        if time - fpsStart >= 1 {
            fps = Int((Double(frameCount - 1) / (time - fpsStart)).rounded())
            frameCount = 0
        }
        latency = Int(max(0, time - next.receivedAt) * 1_000)
        guard tracking || locked else { return }
        let output = tracker.update(people: next.people, at: time, settings: settings.tracking,
                                    zone: settings.zone, profile: settings.camera.generation,
                                    driving: tracking && !sendingCGI)
        target = output.target
        phase = output.phase
        if tracking, let command = output.command {
            if case .preset(.recall, let id) = command {
                recallOrStore(id, save: false, automatic: true)
            } else {
                issue(command)
            }
        }
    }

    func shutdown() async {
        guard !closed else { await retirement?.value; return }
        closed = true
        saveTask?.cancel()
        flushSettings()
        await retireSource()
    }

    private func retireSource() async {
        // Source changes and application termination can overlap across an
        // await. Share one drain so AppKit cannot quit ahead of a pending stop.
        if let retirement { await retirement.value; return }
        switching = true
        sourceID += 1
        pause()
        frameTask?.cancel()
        watchdog?.cancel()
        confirmation?.cancel()
        // A requested emergency stop must finish even if the user quits
        // immediately afterward. pause() cancelled any other pending CGI.
        let retiringCGI = cgiTask
        cgiTask = nil
        noticeTask?.cancel()
        pendingCGI = nil
        savingPreset = false
        editingZone = false
        controlReady = false
        lastReplyTime = nil
        probeTime = nil
        neuralEngine = false
        selectedPreset = nil
        warning = nil
        notice = nil
        panTiltPosition = ""
        zoomPosition = ""
        position = ""
        videoLost(.connecting)
        video?.cancel()
        let drain = Task { @MainActor [controller, video, frameTask] in
            await controller.shutdown()
            await retiringCGI?.value
            await video?.stop()
            await frameTask?.value
        }
        retirement = drain
        await drain.value
        retirement = nil
        frameTask = nil
        video = nil
    }

    private func scheduleSave() {
        guard store != nil, !closed else { return }
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            self?.flushSettings()
        }
    }

    private func flushSettings() {
        do { try store?.save(settings) }
        catch { showWarning("Settings couldn’t be saved. Check Application Support permissions and disk space.") }
    }

    func showWarning(_ message: String?) { warning = message }

    func notify(_ text: String) {
        noticeTask?.cancel()
        notice = text
        noticeTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { self?.notice = nil }
        }
    }
}

// MARK: - Movement ownership

extension OperatorConsole {
    func toggleTracking() {
        if tracking { pause(); return }
        guard !editingZone else {
            notify("Finish editing the stage zone first")
            return
        }
        guard canStart, let received = lastFrameTime, now - received <= Self.staleAfter else {
            showWarning("Tracking needs fresh video and a responding VISCA camera.")
            return
        }
        guard phase != .lockLost else {
            showWarning("Lock lost. Select the speaker again or release the lock before tracking.")
            return
        }
        motionGeneration &+= 1
        endManual()
        savingPreset = false
        warning = nil
        tracking = true
    }

    func pause() {
        savingPreset = false
        motionGeneration &+= 1
        if sendingCGI && pendingCGI != .stop {
            cgiTask?.cancel()
            pendingCGI = nil
            selectedPreset = nil
            showWarning("CGI request cancelled. Check the camera: it may have already received the command.")
        }
        tracking = false
        endManual()
        if velocity != .stopped { issue(.stop) }
        tracker.reset()
        target = nil
        locked = false
        phase = .searching
    }

    func emergencyStop() {
        guard pendingCGI != .stop else { return }
        let wasMoving = velocity != .stopped
        let wasZooming: Bool
        if case .zoom = manual { wasZooming = true } else { wasZooming = false }
        pause()
        editingZone = false
        if canControl {
            if !wasMoving { issue(.stop) }
            if !wasZooming { issue(.stopZoom) }
            notify("Stop requested")
        } else if canRecall && !simulator && settings.camera.useCGIForPresets {
            sendCGI(.stop, message: "CGI stop requested")
        } else if !switching, !closed, (controller as? VISCAClient)?.isReady == true {
            // An operator stop is safe to attempt on an unconfirmed socket;
            // unlike a move, never assume that it worked.
            issue(.stop)
            issue(.stopZoom)
            showWarning("Stop sent without a VISCA reply. Verify motion at the camera.")
        } else {
            showWarning("No control connection. Verify motion at the camera.")
        }
    }

    func lock(at point: CGPoint) {
        guard !editingZone, frame != nil else { return }
        guard tracker.lock(at: point, people: people, zone: settings.zone) else {
            notify("Choose a detected person inside the zone")
            return
        }
        locked = true
        phase = .following
    }

    func unlock() {
        tracker.releaseLock()
        target = nil
        locked = false
        phase = .searching
    }

    func beginManual(_ action: Jog) {
        guard canJog, manual != action else { return }
        pause()
        selectedPreset = nil
        manual = action
        let s = settings.tracking.validated
        switch action {
        case let .move(x, y):
            let pan = min(1, max(-1, x)) * min(s.maxPan, 9)
            let tilt = min(1, max(-1, y)) * min(s.maxTilt, 7)
            issue(.drive(Velocity(pan: pan, tilt: tilt)))
        case .zoom(let direction):
            issue(.zoom(direction, speed: 3))
        }
    }

    func endManual(_ expected: Jog? = nil) {
        guard let action = manual, expected == nil || action == expected else { return }
        manual = nil
        motionGeneration &+= 1
        switch action {
        case .move: issue(.stop)
        case .zoom: issue(.stopZoom)
        }
    }

    func nudge(_ action: Jog) {
        guard canJog, manual == nil else { return }
        beginManual(action)
        let owner = motionGeneration
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            guard let self, self.motionGeneration == owner else { return }
            self.endManual(action)
        }
    }

    func home() {
        guard canRecall else { return }
        pause()
        selectedPreset = nil
        if !simulator && settings.camera.useCGIForPresets { sendCGI(.home, message: "Home requested") }
        else if issue(.home) { notify("Home requested") }
    }

    func focus(_ mode: FocusMode) {
        guard canControl else { return }
        pause()
        let focus = mode == .onePush ? settings.camera.generation.defaults.onePush : mode
        let note: String
        switch focus {
        case .lock: note = "Focus lock sent"
        case .unlock: note = "Focus unlock sent"
        case .automatic: note = "Auto focus sent"
        case .manual: note = "Manual focus sent"
        case .onePush, .snap: note = "One-push focus sent"
        }
        if issue(.focus(focus)) { notify(note) }
    }

    func choosePreset(_ id: Int) {
        guard canRecall else { return }
        let save = savingPreset
        recallOrStore(id, save: save, automatic: false)
    }

    private func recallOrStore(_ id: Int, save: Bool, automatic: Bool) {
        if !automatic { pause() }
        let message = save ? "Save requested for preset \(id)" : "Recall requested for preset \(id)"
        if !simulator && settings.camera.useCGIForPresets {
            sendCGI(save ? .store(id) : .recall(id), message: message)
        } else if issue(.preset(save ? .set : .recall, id)) {
            notify(message)
        }
        selectedPreset = id
    }

    /// Menu action for "Use as wide fallback". Assigns the slot only.
    func useAsWideFallback(_ id: Int) {
        settings.tracking.useAsWideFallback(id, limit: settings.camera.presetLimit)
    }

    func clearPreset(_ id: Int) {
        guard canControl else { return }
        pause()
        selectedPreset = nil
        if issue(.preset(.clear, id)) { notify("Clear requested for preset \(id)") }
    }

    func renamePreset(_ id: Int, name: String) {
        guard settings.presetLabels.indices.contains(id - 1) else { return }
        let short = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(24))
        settings.presetLabels[id - 1] = short.isEmpty ? "Preset \(id)" : short
    }

    @discardableResult
    private func issue(_ command: CameraCommand) -> Bool {
        do {
            let wire = try command.prepared(for: settings.camera)
            try controller.send(wire)
            if case .drive(let value) = command {
                velocity = value
                if value != .stopped { selectedPreset = nil }
            }
            return true
        } catch {
            velocity = .stopped
            manual = nil
            motionGeneration &+= 1
            tracking = false
            tracker.reset()
            locked = false
            target = nil
            showWarning(error.localizedDescription)
            return false
        }
    }
}

// MARK: - A ready socket does not prove the camera is listening.

extension OperatorConsole {
    nonisolated static func viscaTimeoutMessage(for configuration: CameraConfiguration) -> String {
        CameraProbe.timeoutMessage(configuration)
    }

    /// Adopt a profile's transport defaults, and its stage tuning when the
    /// operator has not edited the previous profile's recommendation.
    func selectGeneration(_ generation: CameraGeneration) {
        guard generation != draft.generation else { return }
        if tracking || locked || manual != nil { pause() }
        let previous = draft.generation.defaults
        draft.select(generation)
        let next = generation.defaults
        var updated = settings
        updated.camera.generation = draft.generation
        updated.camera.transport = draft.transport
        updated.camera.port = draft.port
        updated.camera.udpHeader = draft.udpHeader
        updated.camera.rtspPort = draft.rtspPort
        if updated.tracking == previous.recommendedTracking {
            updated.tracking = next.recommendedTracking
        } else if updated.tracking.fallbackPreset > next.maxPreset {
            updated.tracking.fallbackPreset = next.maxPreset
        }
        if updated.zone == previous.recommendedZone {
            updated.zone = next.recommendedZone
        }
        settings = updated
    }

    func setInvertPanTilt(_ enabled: Bool) {
        draft.invertPanTilt = enabled
        settings.camera.invertPanTilt = enabled
    }

    private func controlEvent(_ event: ControlEvent) {
        switch event {
        case .ready:
            controlStatus = "Waiting for VISCA reply…"
            inquirePosition()
            confirmation = Task { [weak self] in
                try? await Task.sleep(for: .seconds(3))
                guard !Task.isCancelled, let self, !self.controlReady else { return }
                self.controlStatus = Self.viscaTimeoutMessage(for: self.settings.camera)
            }
        case .stopUnconfirmed:
            pause()
            showWarning("Stop not confirmed. Verify motion at the camera before continuing.")
        case .failed(let reason):
            confirmation?.cancel()
            controlReady = false
            controlStatus = "VISCA disconnected"
            pause()
            showWarning("Control lost. Tracking stays paused. Verify that motion stopped at the camera. \(reason)")
        case .reply(let response):
            lastReplyTime = now
            probeTime = nil
            switch response {
            case .error(_, let code):
                if tracking || manual != nil { pause() }
                showWarning(CameraError.rejected(code).localizedDescription)
                return
            case let .panTilt(pan, tilt):
                panTiltPosition = "P \(pan)  T \(tilt)"
            case .zoom(let zoom):
                zoomPosition = "Z \(zoom)"
            case .acknowledgement, .completion:
                return
            }
            confirmation?.cancel()
            position = [panTiltPosition, zoomPosition].filter { !$0.isEmpty }.joined(separator: "  ")
            controlReady = true
            controlStatus = "VISCA responding"
        }
    }

    /// A UDP socket can stay ready after the camera disappears. A position
    /// query after two quiet seconds costs at most 0.5 Hz; ordinary replies
    /// suppress it. A late reply can restore control, never resume motion.
    func checkControlFreshness(at time: Double) {
        guard !simulator, !closed, !switching, controlReady, let lastReplyTime else { return }
        if let probeTime {
            guard time - probeTime >= 2 else { return }
            pause()
            controlReady = false
            self.probeTime = nil
            controlStatus = "VISCA timed out. Read position or reconnect."
            showWarning("VISCA stopped responding. Verify motion at the camera.")
        } else if time - lastReplyTime >= 2 {
            probeTime = time
            issue(.inquiry(panTiltPosition.isEmpty ? .zoom : .panTilt))
        }
    }

    func inquirePosition() {
        guard !simulator, !switching, !closed else { return }
        issue(.inquiry(.panTilt))
        issue(.inquiry(.zoom))
    }

    func testConnection() async {
        guard !probing else { return }
        probing = true
        info = ""
        defer { probing = false }
        let camera = draft
        guard CameraConfiguration.validHost(camera.host) else {
            info = CameraError.invalidAddress.localizedDescription
            return
        }
        if !simulator && controlReady {
            let http = await httpLine(camera)
            guard camera == draft else { return }
            info = "VISCA is already connected. Use Read position to confirm it without opening a second session. \(http)"
            return
        }
        async let control = CameraProbe.inquire(camera)
        async let http = httpLine(camera)
        let (controlResult, httpResult) = await (control, http)
        guard camera == draft else { return }
        info = CameraProbe.describe(controlResult, configuration: camera) + " " + httpResult
    }

    private func httpLine(_ camera: CameraConfiguration) async -> String {
        do {
            let result = try await CameraCGI(
                host: camera.host, port: camera.httpPort, maxPreset: camera.presetLimit
            ).deviceInfo()
            return "HTTP: \(result)."
        } catch {
            return "No HTTP device info on port \(camera.httpPort). VISCA can still work."
        }
    }

    private func sendCGI(_ command: CGICommand, message: String) {
        guard !sendingCGI else { return }
        let config = settings.camera
        let client = CameraCGI(host: config.host, port: config.httpPort, maxPreset: config.presetLimit)
        let id = sourceID
        // Even after a heartbeat timeout the socket can still have a stop
        // queued for retry. CGI must not overtake that stop.
        let visca = controller as? VISCAClient
        pendingCGI = command
        cgiTask = Task { [weak self] in
            do {
                try Task.checkCancellation()
                if command == .stop {
                    try await client.stopMotion()
                } else {
                    try await visca?.waitForStops()
                    try Task.checkCancellation()
                    try await client.perform(command)
                }
                guard let self, self.sourceID == id, !Task.isCancelled else { return }
                self.pendingCGI = nil
                self.notify(message)
            } catch {
                guard let self, self.sourceID == id, !Task.isCancelled else { return }
                self.pendingCGI = nil
                self.pause()
                self.selectedPreset = nil
                self.showWarning(command == .stop
                    ? "CGI stop failed. Verify motion at the camera immediately."
                    : "CGI command failed. Check camera access before retrying.")
            }
        }
    }
}
