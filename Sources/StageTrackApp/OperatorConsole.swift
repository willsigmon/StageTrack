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
        case .interrupted: return "Video interrupted"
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
            if settings.tracking.framing != oldValue.tracking.framing ||
                settings.zone != oldValue.zone {
                if tracking || locked || manual != nil { pause() }
            }
            scheduleSave()
        }
    }
    var draft: CameraConfiguration {
        didSet {
            if oldValue != draft {
                info = ""
                probeRevision &+= 1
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
    private(set) var control: ControlState = .simulator
    var controlReady: Bool { control == .ready }
    var controlStatus: String { control.message }
    private(set) var info = ""
    private(set) var probing = false
    private var pendingCGI: CGICommand?
    var sendingCGI: Bool { pendingCGI != nil }
    private(set) var frame: PreviewFrame?
    private var analyzedFraming: FramingMode?
    private(set) var fps = 0
    private(set) var timing: PreviewTiming?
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
    private(set) var targetAnchor: HeadAnchor?
    private(set) var velocity = Velocity.stopped
    private(set) var manual: Jog?
    // A new owner invalidates held keys, pad gestures and pending nudge releases.
    private(set) var motionGeneration: UInt = 0
    private(set) var notice: String?
    private(set) var warning: String?
    private(set) var preparingPreset: Int?
    private(set) var selectedPreset: Int?
    private(set) var position = ""
    private(set) var neuralEngine = false
    /// Commands accepted by the camera controller, including preset setup. Tests read this.
    private(set) var issued: [CameraCommand] = []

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
    @ObservationIgnored private var probeRevision = 0
    @ObservationIgnored private var closed = false
    @ObservationIgnored private var controller: any CameraController
    @ObservationIgnored private var video: FFmpegVideoSource?
    @ObservationIgnored private var tracker = TrackingController()
    @ObservationIgnored private var frameCount = 0
    @ObservationIgnored private var fpsStart = 0.0
    @ObservationIgnored private var panTiltPosition = ""
    @ObservationIgnored private var zoomPosition = ""
    @ObservationIgnored private var lastReplyTime: Double?
    @ObservationIgnored private var probeTime: Double?
    @ObservationIgnored private var presetTask: Task<Void, Never>?
    @ObservationIgnored private var autofocusTask: Task<Void, Never>?
    @ObservationIgnored private var recallArmed = false
    @ObservationIgnored private var recallSentAt: Double?
    @ObservationIgnored private var pendingCompletions = 0
    @ObservationIgnored private let uptime: () -> TimeInterval

    /// A G2 often stays quiet while a slow preset runs, and UDP drops replies.
    /// Reconnect handles a closed socket; this probe is only the backstop.
    static let controlQuietInterval: TimeInterval = 8
    static let controlProbeGrace: TimeInterval = 5

    init(store: SettingsStore? = .standard,
         uptime: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.uptime = uptime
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

    // Keep video visible during a mode change, but don't let an old head
    // box become the lock for a full-body shot (or vice versa).
    var changingFraming: Bool { frame != nil && analyzedFraming != settings.tracking.framing }
    var people: [Person] {
        guard let frame, !changingFraming else { return [] }
        return frame.people.filter(settings.zone.includes)
    }
    var canControl: Bool { !switching && !closed && pendingCGI != .stop && (simulator || controlReady) }
    var canJog: Bool { canControl && source.hasVideo && (simulator || hasFreshFrame) }
    var canRecall: Bool { !switching && !closed && !sendingCGI && (canControl || settings.camera.useCGIForPresets) }
    var canStart: Bool { startBlocker == nil }
    var hasFreshFrame: Bool {
        guard let frame else { return false }
        return PreviewTiming(receivedAt: frame.receivedAt, now: now) != nil
    }
    private var now: Double { uptime() }
}

// MARK: - Preview and session ownership

extension OperatorConsole {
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
        guard !switching, !closed, !probing else { return }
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
            applyCamera(config)
            simulator = false
            source = .connecting
            control = .connecting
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
        control = .simulator
        let renderer = SimulatorVideoSource()
        let id = sourceID
        frameTask = Task { [weak self] in
            guard let start = self?.now else { return }
            var previous = start
            while !Task.isCancelled {
                guard let self, self.sourceID == id else { break }
                let time = self.now
                mock.advance(seconds: min(0.1, time - previous))
                previous = time
                do {
                    let framing = self.settings.tracking.framing
                    let result = try await renderer.preview(at: time - start, pose: mock.pose, framing: framing)
                    guard !Task.isCancelled, self.sourceID == id else { break }
                    guard framing == self.settings.tracking.framing else { continue }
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
                        let framing = self.settings.tracking.framing
                        let result = try await detector.analyze(raw, framing: framing)
                        let ane = await detector.selectedNeuralEngine
                        guard self.sourceID == id, !Task.isCancelled, framing == self.settings.tracking.framing else {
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
        guard let frame, time - frame.receivedAt > PreviewTiming.staleAfter else { return }
        videoLost(.interrupted("Preview stalled. Tracking paused. Waiting for fresh video."))
    }

    private func videoLost(_ state: SourceState) {
        // Cancel queued preset setup, focus and held keys even at zero speed.
        // pause() deliberately preserves an in-flight emergency stop.
        pause()
        selectedPreset = nil
        frame = nil
        source = state
        fps = 0
        frameCount = 0
        timing = nil
    }

    func accept(_ next: PreviewFrame) {
        let time = now
        guard !closed, !switching else { return }
        guard next.receivedAt >= (frame?.receivedAt ?? 0),
              let measurement = PreviewTiming(receivedAt: next.receivedAt, now: time,
                                              wasDelayed: timing?.delayed == true) else {
            videoLost(.interrupted("Video processing is behind. Waiting for a fresh frame."))
            return
        }
        // A fresh frame can win a race with the watchdog after a stall.
        // Pause even in that case instead of silently reusing old motion.
        if let prior = frame?.receivedAt, next.receivedAt - prior > PreviewTiming.staleAfter {
            videoLost(.interrupted("Video interrupted. Tracking paused."))
        }
        let current: SourceState = simulator ? .simulator : .live
        if source != current { source = current }
        analyzedFraming = settings.tracking.framing
        frame = next
        if frameCount == 0 { fpsStart = time }
        frameCount += 1
        if time - fpsStart >= 1 {
            fps = Int((Double(frameCount - 1) / (time - fpsStart)).rounded())
            frameCount = 0
        }
        timing = measurement
        guard tracking || locked else { return }
        let output = tracker.update(people: next.people, at: time, settings: settings.tracking,
                                    zone: settings.zone, profile: settings.camera.generation,
                                    driving: tracking && !sendingCGI)
        target = output.target
        targetAnchor = tracker.observation?.anchor
        phase = output.phase
        // Keep the expired selection until the operator releases or replaces
        // it, but neither action may resume motion without a fresh Start.
        if tracking, let command = output.command {
            if case .preset(.recall, let id) = command {
                recallOrStore(id, save: false, automatic: true)
            } else {
                issue(command)
            }
        }
        if phase == .lockLost || (locked && phase == .fallback) { tracking = false }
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
        control = .connecting
        info = ""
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
        if let startBlocker {
            notify(startBlocker)
            return
        }
        cancelPresetSetup()
        motionGeneration &+= 1
        endManual()
        savingPreset = false
        warning = nil
        notice = nil
        tracking = true
    }

    func pause() {
        savingPreset = false
        cancelPresetSetup()
        autofocusTask?.cancel()
        recallArmed = false
        recallSentAt = nil
        pendingCompletions = 0
        motionGeneration &+= 1
        if sendingCGI && pendingCGI != .stop {
            cgiTask?.cancel()
            pendingCGI = nil
            selectedPreset = nil
            showWarning("CGI request cancelled. Check the camera: it may have already received the command.")
        }
        tracking = false
        endManual()
        if velocity != .stopped {
            if controlReady || simulator { issue(.stop) } else { velocity = .stopped }
        }
        tracker.reset()
        target = nil
        targetAnchor = nil
        locked = false
        phase = .searching
    }

    func emergencyStop() {
        guard pendingCGI != .stop else { return }
        selectedPreset = nil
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
            showWarning("Stop requested without a VISCA reply. Verify motion at the camera.")
        } else {
            showWarning("No control connection. Verify motion at the camera.")
        }
    }

    func lock(at point: CGPoint) {
        guard !editingZone, !changingFraming, hasFreshFrame else { return }
        if locked, phase == .fallback {
            guard people.contains(where: { $0.box.contains(point) }), settings.zone.rect.contains(point) else { return }
            pause()
        }
        guard tracker.lock(at: point, people: people, zone: settings.zone) else {
            notify("Choose a detected person inside the zone")
            return
        }
        locked = true
        target = tracker.observation?.box
        targetAnchor = tracker.observation?.anchor
        phase = .following
    }

    func unlock() {
        if phase == .holding || phase == .fallback { pause(); return }
        tracker.releaseLock()
        target = nil
        targetAnchor = nil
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
        // Reject the entire operation before issuing setup packets, writing
        // via CGI or selecting a slot. Validation at final send is too late.
        do {
            _ = try CameraCommand.preset(save ? .set : .recall, id).prepared(for: settings.camera)
        } catch {
            savingPreset = false
            selectedPreset = nil
            showWarning(error.localizedDescription)
            return
        }
        if !automatic { pause() }
        selectedPreset = nil
        let message = save ? "Save requested for preset \(id)" : "Recall requested for preset \(id)"
        if !simulator && settings.camera.useCGIForPresets {
            sendCGI(save ? .store(id) : .recall(id), message: message)
            if !save {
                recallArmed = settings.camera.keepAutofocus
                recallSentAt = now
                armAutofocus(owner: motionGeneration)
            }
        } else if save {
            guard issue(.preset(.set, id)) else { return }
            selectedPreset = id
            notify(message)
        } else {
            beginRecall(id, owner: motionGeneration, message: message)
        }
    }

    private func cancelPresetSetup() {
        presetTask?.cancel()
        presetTask = nil
        preparingPreset = nil
    }

    /// Speed and Motion Sync go out before the recall, with a short gap so a
    /// G2 command buffer does not drop the speed and then snap the move.
    private func beginRecall(_ id: Int, owner: UInt, message: String) {
        let plan = PresetTransition(speed: settings.camera.presetSpeed,
                                    motionSync: settings.camera.motionSync,
                                    recall: id).commands(for: settings.camera.generation)
        cancelPresetSetup()
        preparingPreset = id
        presetTask = Task { [weak self] in
            for (index, command) in plan.enumerated() {
                guard let self, self.motionGeneration == owner, self.canControl, !Task.isCancelled else { return }
                guard self.issue(command) else { return }
                self.pendingCompletions += 1
                let isRecall = index == plan.count - 1
                if isRecall {
                    self.preparingPreset = nil
                    self.selectedPreset = id
                    self.recallSentAt = self.now
                    self.recallArmed = self.settings.camera.keepAutofocus
                    self.notify(message)
                    self.armAutofocus(owner: owner)
                } else {
                    try? await Task.sleep(for: .milliseconds(50))
                }
            }
        }
    }

    private func armAutofocus(owner: UInt) {
        guard settings.camera.keepAutofocus else { return }
        autofocusTask?.cancel()
        let delay = simulator ? PresetTransition.simulatorFallback : PresetTransition.fallbackDelay
        autofocusTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            self?.restoreAutofocus(owner: owner)
        }
    }

    /// Unlock, then autofocus, then one confirming autofocus after the camera
    /// has had time to apply the focus mode stored in the preset.
    private func restoreAutofocus(owner: UInt) {
        guard recallArmed, motionGeneration == owner, canControl, settings.camera.keepAutofocus else { return }
        recallArmed = false
        autofocusTask?.cancel()
        guard issue(.focus(.unlock)) else { return }
        autofocusTask = Task { [weak self] in
            try? await Task.sleep(for: PresetTransition.focusGap)
            guard let self, self.motionGeneration == owner else { return }
            guard self.issue(.focus(.automatic)) else { return }
            try? await Task.sleep(for: PresetTransition.confirmDelay)
            guard self.motionGeneration == owner else { return }
            _ = self.issue(.focus(.automatic))
        }
    }

    /// Menu action for "Use as wide fallback". Assigns the slot only.
    func useAsWideFallback(_ id: Int) {
        do {
            _ = try CameraCommand.preset(.recall, id).prepared(for: settings.camera)
            settings.tracking.useAsWideFallback(id, limit: settings.camera.presetLimit)
        } catch {
            showWarning(error.localizedDescription)
        }
    }

    func setPresetSpeed(_ speed: Int) {
        let value = min(24, max(1, speed))
        draft.presetSpeed = value
        settings.camera.presetSpeed = value
    }

    func setMotionSync(_ enabled: Bool) {
        draft.motionSync = enabled
        settings.camera.motionSync = enabled
    }

    func setKeepAutofocus(_ enabled: Bool) {
        draft.keepAutofocus = enabled
        settings.camera.keepAutofocus = enabled
    }

    func clearPreset(_ id: Int) {
        guard canControl else { return }
        pause()
        selectedPreset = nil
        if issue(.preset(.clear, id)) { notify("Clear requested for preset \(id)") }
    }

    func renamePreset(_ id: Int, name: String) {
        guard id > 0, settings.presetLabels.indices.contains(id - 1) else { return }
        settings.presetLabels[id - 1] = AppSettings.presetLabel(name, slot: id)
    }

    @discardableResult
    private func issue(_ command: CameraCommand) -> Bool {
        guard command.isInquiry || command == .stop || command == .stopZoom || canControl else { return false }
        do {
            let wire = try command.prepared(for: settings.camera)
            try controller.send(wire)
            issued.append(command)
            if case .drive(let value) = command {
                velocity = value
                if value != .stopped { selectedPreset = nil }
            }
            return true
        } catch {
            cancelPresetSetup()
            velocity = .stopped
            manual = nil
            motionGeneration &+= 1
            tracking = false
            tracker.reset()
            locked = false
            target = nil
            targetAnchor = nil
            phase = .searching
            selectedPreset = nil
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
        draft.select(generation)
        // The active VISCA session still speaks the old profile. Never
        // change its command set or preset limits while editing a draft.
        guard simulator else { return }
        pause()
        var camera = settings.camera
        camera.generation = draft.generation
        camera.transport = draft.transport
        camera.port = draft.port
        camera.udpHeader = draft.udpHeader
        camera.rtspPort = draft.rtspPort
        applyCamera(camera)
    }

    private func applyCamera(_ camera: CameraConfiguration) {
        let previous = settings.camera.generation.defaults
        let next = camera.generation.defaults
        var updated = settings
        updated.camera = camera
        if updated.tracking == previous.recommendedTracking {
            updated.tracking = next.recommendedTracking
        } else {
            updated.tracking = updated.tracking.validated(for: camera.generation)
        }
        if updated.zone == previous.recommendedZone {
            updated.zone = next.recommendedZone
        }
        settings = updated
    }

    func setInvertPanTilt(_ enabled: Bool) {
        draft.invertPanTilt = enabled
        if simulator { settings.camera.invertPanTilt = enabled }
    }

    private func loseControl(_ state: ControlState) {
        confirmation?.cancel()
        // A move can still be queued between G2 setup packets even though
        // neither tracking nor a jog is active. Never replay it after recovery.
        if controlReady || tracking || manual != nil || locked || savingPreset { pause() }
        control = state
        lastReplyTime = nil
        probeTime = nil
        panTiltPosition = ""
        zoomPosition = ""
        position = ""
        selectedPreset = nil
    }

    private func controlEvent(_ event: ControlEvent) {
        switch event {
        case .ready:
            control = .checking
            inquirePosition()
            confirmation = Task { [weak self] in
                try? await Task.sleep(for: .seconds(3))
                guard !Task.isCancelled, let self, !self.controlReady else { return }
                self.control = .unavailable(Self.viscaTimeoutMessage(for: self.settings.camera))
            }
        case .stopUnconfirmed:
            pause()
            showWarning("Stop not confirmed. Verify motion at the camera before continuing.")
        case .reconnecting:
            let wasReady = controlReady
            loseControl(.reconnecting)
            if wasReady {
                showWarning("VISCA was interrupted. Check that the camera has stopped.")
            }
        case .failed(let reason):
            loseControl(.reconnecting)
            showWarning("VISCA connection failed. \(reason)")
        case .reply(let response):
            receivedReply(response)
        }
    }

    private func receivedReply(_ response: VISCAResponse) {
        lastReplyTime = now
        probeTime = nil
        switch response {
        case .error(_, let code):
            guard controlReady else {
                loseControl(.rejected(code))
                return
            }
            // Buffer full and cancelled are normal when a drive update overlaps
            // on a G2. The camera is alive; do not drop the link or the shot.
            if preparingPreset == nil && selectedPreset == nil && (code == 0x03 || code == 0x04) { return }
            pause()
            selectedPreset = nil
            showWarning(CameraError.rejected(code).localizedDescription)
            return
        case let .panTilt(pan, tilt):
            panTiltPosition = "P \(pan)  T \(tilt)"
        case .zoom(let zoom):
            zoomPosition = "Z \(zoom)"
        case .acknowledgement:
            return
        case .completion:
            if pendingCompletions > 0 { pendingCompletions -= 1 }
            if recallArmed, pendingCompletions == 0, let recallSentAt,
               now - recallSentAt >= 0.4 {
                restoreAutofocus(owner: motionGeneration)
            }
            return
        }
        confirmation?.cancel()
        position = [panTiltPosition, zoomPosition].filter { !$0.isEmpty }.joined(separator: "  ")
        control = .ready
    }

    /// A UDP socket can stay ready after the camera disappears. The quiet
    /// window is long enough for a G2 to finish a slow preset without a
    /// reply. A late reply can restore control, never resume motion.
    func checkControlFreshness(at time: Double) {
        guard !simulator, !closed, !switching, controlReady, let lastReplyTime else { return }
        if let probeTime {
            guard time - probeTime >= Self.controlProbeGrace else { return }
            loseControl(.unavailable("VISCA timed out. Read position or reconnect."))
            showWarning("VISCA stopped responding. Verify motion at the camera.")
        } else if time - lastReplyTime >= Self.controlQuietInterval {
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
        guard !probing, !closed, !switching else { return }
        probing = true
        info = ""
        defer { probing = false }
        let camera = draft
        let revision = probeRevision
        let session = sourceID
        func stillCurrent() -> Bool {
            !closed && !Task.isCancelled && sourceID == session && probeRevision == revision
        }
        if let problem = camera.controlProblem {
            info = problem
            return
        }
        if !simulator && camera.host.lowercased() == settings.camera.host.lowercased() {
            guard camera.matchesControl(settings.camera) else {
                info = "VISCA settings differ from the live connection. Apply and reconnect to check them."
                return
            }
            let http = await httpLine(camera)
            guard stillCurrent() else { return }
            info = "Use Read position to check the current VISCA connection. \(http)"
            return
        }
        async let control = CameraProbe.inquire(camera)
        async let http = httpLine(camera)
        let (controlResult, httpResult) = await (control, http)
        guard stillCurrent() else { return }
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
                switch command {
                case .store(let slot), .recall(let slot): self.selectedPreset = slot
                default: break
                }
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
