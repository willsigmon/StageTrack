import Darwin
import Foundation

public enum VideoEvent: Sendable {
    case connecting
    case frame(VideoFrame)
    case reconnecting(seconds: Int, reason: String)
    case failed(String)
}

public enum FFmpegLookup: Equatable, Sendable {
    case found(URL)
    case missing
    case unlaunchable

    /// Shown before connect. Nil when a binary actually starts.
    public var notice: String? {
        switch self {
        case .found:
            return nil
        case .missing:
            return VideoError.missingFFmpeg.localizedDescription
        case .unlaunchable:
            return VideoError.decoderLaunch.localizedDescription
        }
    }
}

public enum FFmpeg {
    /// Same environment the decoder uses, so a probe and a real launch agree.
    static let launchEnvironment = ["PATH": "/usr/bin:/bin", "LANG": "C"]

    public static func locate(path: String = ProcessInfo.processInfo.environment["PATH"] ?? "") -> URL? {
        if case .found(let url) = lookup(path: path) { return url }
        return nil
    }

    public static func lookup(path: String = ProcessInfo.processInfo.environment["PATH"] ?? "") -> FFmpegLookup {
        let now = ProcessInfo.processInfo.systemUptime
        if let cached = probeCache.hit(path: path, now: now) { return cached }
        let value = lookup(in: roots(for: path))
        probeCache.store(path: path, value: value, now: now)
        return value
    }

    /// Search these directories only. Used by tests so a machine's own FFmpeg
    /// does not hide a broken candidate.
    static func lookup(in directories: [String]) -> FFmpegLookup {
        var broken = false
        var seen = Set<String>()
        for directory in directories where directory.hasPrefix("/") {
            let url = URL(fileURLWithPath: directory, isDirectory: true).appendingPathComponent("ffmpeg")
            guard seen.insert(url.path).inserted else { continue }
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory),
                  !isDirectory.boolValue,
                  FileManager.default.isExecutableFile(atPath: url.path) else { continue }
            // An executable file can still die on launch (missing dynamic library).
            if launches(url) { return .found(url) }
            broken = true
        }
        return broken ? .unlaunchable : .missing
    }

    static func locate(in directories: [String]) -> URL? {
        if case .found(let url) = lookup(in: directories) { return url }
        return nil
    }

    private static let probeCache = ProbeCache()

    private static func roots(for path: String) -> [String] {
        ["/opt/homebrew/bin", "/usr/local/bin"] + path.split(separator: ":").map(String.init)
    }

    /// `ffmpeg -version` with no stream URL. A non-zero or hung start is unusable.
    private static func launches(_ url: URL) -> Bool {
        let process = Process()
        process.executableURL = url
        process.arguments = ["-hide_banner", "-loglevel", "quiet", "-version"]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.environment = launchEnvironment
        do {
            try process.run()
        } catch {
            return false
        }
        let deadline = ProcessInfo.processInfo.systemUptime + 2
        while process.isRunning && ProcessInfo.processInfo.systemUptime < deadline {
            Thread.sleep(forTimeInterval: 0.02)
        }
        if process.isRunning {
            process.terminate()
            let killAfter = ProcessInfo.processInfo.systemUptime + 0.6
            while process.isRunning && ProcessInfo.processInfo.systemUptime < killAfter {
                Thread.sleep(forTimeInterval: 0.02)
            }
            if process.isRunning, process.processIdentifier > 0 {
                Darwin.kill(process.processIdentifier, SIGKILL)
            }
            return false
        }
        return process.terminationReason == .exit && process.terminationStatus == 0
    }

    static let arguments = [
        "-hide_banner", "-nostdin", "-loglevel", "error", "-f", "concat", "-safe", "0",
        "-protocol_whitelist", "pipe,rtsp,tcp,rtp", "-analyzeduration", "250000", "-probesize", "65536",
        "-flags", "low_delay", "-threads", "2", "-i", "pipe:0", "-map", "0:v:0", "-an", "-sn", "-dn",
        "-filter_threads", "2", "-vf",
        // Downsample camera frames, never synthesize duplicates to fill a
        // timestamp gap after a network stall. Keep lower-rate substreams intact.
        "select='isnan(prev_selected_t)+isnan(t)+lt(t,prev_selected_t)+gte(t-prev_selected_t,0.049)'," +
        "scale=\(VideoFrame.width):\(VideoFrame.height):force_original_aspect_ratio=decrease:flags=fast_bilinear," +
        "pad=\(VideoFrame.width):\(VideoFrame.height):(ow-iw)/2:(oh-ih)/2,setsar=1",
        "-fps_mode", "passthrough", "-pix_fmt", "bgra", "-threads", "1", "-f", "rawvideo", "pipe:1",
    ]

    /// Use a one-entry ffconcat description over stdin, not a URL in argv,
    /// a shell command, a file, or the environment. Only RTSP input is allowed.
    static func input(_ url: URL) throws -> Data {
        let address = url.absoluteString.replacingOccurrences(of: "'", with: "%27")
        guard url.scheme?.lowercased() == "rtsp", let host = url.host, !host.isEmpty,
              address.rangeOfCharacter(from: .newlines) == nil,
              address.utf8.count <= CameraConfiguration.streamByteLimit else {
            throw CameraError.invalidStream
        }
        let input = """
        ffconcat version 1.0
        file '\(address)'
        option rtsp_transport tcp
        option allowed_media_types video
        option timeout 4000000
        option analyzeduration 250000
        option probesize 65536

        """
        return Data(input.utf8)
    }
}

struct ReconnectBackoff {
    private var delay = 1
    mutating func next(stable: Bool) -> Int {
        if stable { delay = 1 }
        defer { delay = min(30, delay * 2) }
        return delay
    }
}

/// One decoder and one blocking reader on a dedicated serial queue. The lock
/// covers cancellation, process ownership and the watchdog; no blocking I/O
/// runs inside a Swift concurrency executor or while holding the lock.
public final class FFmpegVideoSource: @unchecked Sendable {
    private let executable: URL
    private let input: Data
    private let reader = DispatchQueue(label: "StageTrack.RTSP.reader", qos: .userInitiated)
    private let lock = NSLock()
    private let wake = DispatchSemaphore(value: 0)
    private var started = false
    private var cancelled = false
    private var child: Process?
    private var deadline = 0.0
    private var terminating = false
    /// Reader-queue only. The raw decoder text is never stored here.
    private var diagnosed = VideoError.endOfStream
    private var reachedStream = false
    private var diagnosedStatus: Int32 = 0
    private var diagnosedRuntime = 0.0

    public init(url: URL, executable: URL? = FFmpeg.locate()) throws {
        guard let executable else { throw VideoError.missingFFmpeg }
        self.executable = executable
        input = try FFmpeg.input(url)
    }

    public func events() -> AsyncStream<VideoEvent> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let canStart = lock.withLock {
                guard !started && !cancelled else { return false }
                started = true
                return true
            }
            guard canStart else { continuation.finish(); return }
            // A second subscriber must not tear down the active decoder.
            continuation.onTermination = { [weak self] _ in self?.cancel() }
            reader.async { [self] in
                run(continuation)
                continuation.finish()
            }
        }
    }

    public func cancel() {
        lock.withLock { cancelled = true }
        wake.signal()
        terminateChild()
    }

    public func stop() async {
        cancel()
        await withCheckedContinuation { finished in
            reader.async { finished.resume() }
        }
    }

    private var isCancelled: Bool { lock.withLock { cancelled } }

    private func run(_ stream: AsyncStream<VideoEvent>.Continuation) {
        var backoff = ReconnectBackoff()
        while !isCancelled {
            stream.yield(.connecting)
            var received = 0
            var failure = VideoError.endOfStream
            do {
                try autoreleasepool {
                    try decode { frame in
                        received += 1
                        stream.yield(.frame(frame))
                    }
                }
                if !isCancelled { failure = outcome(frames: received) }
            } catch VideoError.endOfStream {
                failure = outcome(frames: received)
            } catch {
                failure = .decoderLaunch
            }
            guard !isCancelled else { break }
            if stopsRetrying(failure, frames: received) {
                stream.yield(.failed(failure.localizedDescription))
                break
            }
            let seconds = backoff.next(stable: received >= 60)
            stream.yield(.reconnecting(seconds: seconds, reason: failure.localizedDescription))
            _ = wake.wait(timeout: .now() + .seconds(seconds))
        }
    }

    /// A setup error before the first frame is not a dropped live shot.
    /// Unreachable cameras and mid-stream gaps still reconnect.
    private func stopsRetrying(_ failure: VideoError, frames: Int) -> Bool {
        switch failure {
        case .decoderLaunch, .missingFFmpeg, .pixelBuffer, .preview, .vision:
            return true
        case .authentication, .streamNotFound, .unsupportedCodec:
            return frames == 0
        case .unreachable, .endOfStream:
            return false
        }
    }

    private func outcome(frames: Int) -> VideoError {
        if diagnosed != .endOfStream { return diagnosed }
        // Exited before any picture and before the RTSP timeout. Unless the
        // decoder reports that it tried the stream, this is a binary that
        // never started decoding.
        if frames == 0 && !reachedStream && diagnosedRuntime < 3 && diagnosedStatus != 0 {
            return .decoderLaunch
        }
        return .endOfStream
    }

    private func decode(emit: (VideoFrame) -> Void) throws {
        let process = Process()
        let stdin = Pipe()
        let stdout = Pipe()
        let stderr = Pipe()
        let capture = DiagnosticCapture(pipe: stderr)
        capture.start()
        var launched = false
        var watchdog: DispatchSourceTimer?
        let startedAt = ProcessInfo.processInfo.systemUptime
        diagnosed = .endOfStream
        reachedStream = false
        diagnosedStatus = 0
        diagnosedRuntime = 0
        defer {
            watchdog?.cancel()
            if launched {
                // Stdout EOF can arrive while the child is still inside exit(),
                // flushing block-buffered stderr. SIGTERM in that window drops
                // the diagnostic. Wait briefly for a natural exit first.
                if !isCancelled {
                    let grace = ProcessInfo.processInfo.systemUptime + 0.25
                    while process.isRunning && ProcessInfo.processInfo.systemUptime < grace {
                        Thread.sleep(forTimeInterval: 0.005)
                    }
                }
                if process.isRunning { terminateChild() }
                process.waitUntilExit()
                diagnosedStatus = process.terminationStatus
                diagnosedRuntime = ProcessInfo.processInfo.systemUptime - startedAt
            }
            // Close our stdout read end only after the child is gone so a
            // writer still flushing cannot be killed by SIGPIPE.
            try? stdout.fileHandleForReading.close()
            // Classify, then drop the text. It can echo the stdin URL.
            let diagnostics = capture.finish()
            diagnosed = StreamDiagnostics.classify(diagnostics)
            reachedStream = StreamDiagnostics.reachedStream(diagnostics)
            lock.withLock { child = nil }
        }
        // The manifest is smaller than the pipe capacity. Writing before
        // launch also avoids a SIGPIPE if an incompatible FFmpeg exits early.
        try stdin.fileHandleForWriting.write(contentsOf: input)
        try stdin.fileHandleForWriting.close()
        process.executableURL = executable
        process.arguments = FFmpeg.arguments
        process.standardInput = stdin.fileHandleForReading
        process.standardOutput = stdout
        process.standardError = stderr
        process.environment = FFmpeg.launchEnvironment
        guard !isCancelled else { return }
        try process.run()
        launched = true
        lock.withLock {
            child = process
            deadline = ProcessInfo.processInfo.systemUptime + 10
            terminating = false
        }
        watchdog = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
        watchdog?.schedule(deadline: .now() + 1, repeating: .seconds(1))
        watchdog?.setEventHandler { [weak self] in
            guard let self else { return }
            if self.lock.withLock({ self.deadline < ProcessInfo.processInfo.systemUptime }) {
                self.terminateChild()
            }
        }
        watchdog?.resume()
        while !isCancelled {
            let frame = try autoreleasepool {
                try VideoFrame.read(from: stdout.fileHandleForReading.fileDescriptor)
            }
            lock.withLock { deadline = frame.receivedAt + 4 }
            if !isCancelled { emit(frame) }
        }
    }

    private func terminateChild() {
        let process: Process? = lock.withLock {
            guard let child, !terminating else { return nil }
            terminating = true
            return child
        }
        guard let process, process.isRunning else { return }
        process.terminate()
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + .milliseconds(650)) {
            if process.isRunning && process.processIdentifier > 0 {
                Darwin.kill(process.processIdentifier, SIGKILL)
            }
        }
    }
}

/// Decoder text is kept only long enough to classify it. Callers see a
/// `VideoError`, never this buffer.
enum StreamDiagnostics {
    static func classify(_ diagnostics: String) -> VideoError {
        let text = normalized(diagnostics)
        if indicatesLaunch(text) { return .decoderLaunch }
        if indicatesAuthentication(text) { return .authentication }
        if indicatesCodec(text) { return .unsupportedCodec }
        if indicatesMissingStream(text) { return .streamNotFound }
        if indicatesUnreachable(text) { return .unreachable }
        return .endOfStream
    }

    /// FFmpeg ran and tried the stream, but the camera dropped the session,
    /// was busy or sent no picture. Only meaningful for `.endOfStream`.
    static func reachedStream(_ diagnostics: String) -> Bool {
        let text = normalized(diagnostics)
        // Complaints about frames received before a keyframe can fill the
        // whole capture, so they count as evidence on their own.
        return contains(text, any: [
            "impossible to open", "server returned",
            "cannot determine format of input", "could not open encoder before eof",
            "received no packets", "nothing was written into output file",
        ]) || matches("method [a-z_]+ failed|\\[(?:h264|hevc|vist#[^\\]]*|dec:[^\\]]*) @ 0x", text)
    }

    private static func normalized(_ diagnostics: String) -> String {
        redact(String(diagnostics.prefix(12_288))).lowercased()
    }

    /// Remove stream URLs and userinfo before matching. The result is not logged.
    static func redact(_ diagnostics: String) -> String {
        var text = diagnostics.replacingOccurrences(of: "\0", with: "")
        for pattern in patterns {
            let range = NSRange(text.startIndex..., in: text)
            text = pattern.stringByReplacingMatches(in: text, range: range, withTemplate: "[redacted]")
        }
        return text
    }

    private static let patterns: [NSRegularExpression] = [
        expression("(?i)\\b(?:rtsp|rtsps|https?|tcp|udp)://[^\\s'\"<>]+"),
        expression("(?i)\\bfile\\s+'[^']*'"),
        expression("(?i)\\bfile\\s+\"[^\"]*\""),
        expression("[^\\s'\"@]{1,256}:[^\\s'\"@]{1,256}@"),
    ]

    private static func expression(_ pattern: String) -> NSRegularExpression {
        do {
            return try NSRegularExpression(pattern: pattern)
        } catch {
            preconditionFailure("Invalid diagnostic pattern")
        }
    }

    private static func indicatesLaunch(_ text: String) -> Bool {
        contains(text, any: [
            "library not loaded", "error while loading shared libraries",
            "cannot open shared object", "image not found", "dyld",
            "cannot execute binary", "exec format error", "bad cpu type",
            "unrecognized option", "option not found", "no such filter",
            "filter not found", "error splitting the argument list",
            "protocol not found", "segmentation fault", "abort trap",
            "illegal instruction",
        ])
    }

    private static func indicatesAuthentication(_ text: String) -> Bool {
        if contains(text, any: [
            "unauthorized", "authentication", "authorization failed",
            "authorization required", "www-authenticate", "forbidden",
        ]) { return true }
        return hasStatus("401|403", in: text)
    }

    private static func indicatesCodec(_ text: String) -> Bool {
        contains(text, any: [
            "unsupported codec", "unknown codec", "invalid codec",
            "decoder not found", "could not find codec", "missing decoder",
            "no decoder", "video codec",
        ])
    }

    private static func indicatesMissingStream(_ text: String) -> Bool {
        // An expired RTSP session (454) is not a wrong stream path.
        let path = text.replacingOccurrences(of: "session not found", with: "")
        if contains(path, any: ["not found", "no such stream"]) { return true }
        return hasStatus("404", in: text)
    }

    private static func indicatesUnreachable(_ text: String) -> Bool {
        contains(text, any: [
            "connection refused", "connection timed out", "operation timed out",
            "timed out", "network is unreachable", "network unreachable",
            "no route to host", "host is unreachable", "host is down",
            "name or service not known", "nodename nor servname",
            "temporary failure in name resolution", "could not resolve",
            "connection reset", "connection aborted",
            "cannot assign requested address", "failed to connect",
            "cannot connect", "could not connect", "unable to connect",
        ])
    }

    private static func contains(_ text: String, any phrases: [String]) -> Bool {
        phrases.contains { text.contains($0) }
    }

    /// Only a number introduced as a reply status counts. FFmpeg also logs
    /// pointers such as `0x7f8a401c00` and decoder values like `QP 401`.
    private static func hasStatus(_ codes: String, in text: String) -> Bool {
        matches("(?:failed|returned|status|code|error|rtsp/\\d\\.\\d)[: ]+(?:\(codes))(?!\\d)", text)
    }

    private static func matches(_ pattern: String, _ text: String) -> Bool {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return false }
        let range = NSRange(text.startIndex..., in: text)
        return regex.firstMatch(in: text, range: range) != nil
    }
}

/// Bounded stderr drain. The process must not block because the pipe filled,
/// and the captured bytes are released when classification finishes.
private final class DiagnosticCapture: @unchecked Sendable {
    private let lock = NSLock()
    private let queue = DispatchQueue(label: "StageTrack.RTSP.diagnostics", qos: .utility)
    private let writeEnd: FileHandle
    private let readEnd: FileHandle
    /// Signaled only after the read side has observed EOF.
    private let drained = DispatchSemaphore(value: 0)
    private var bytes = Data()
    private let limit = 12_288
    private var started = false

    init(pipe: Pipe) {
        writeEnd = pipe.fileHandleForWriting
        readEnd = pipe.fileHandleForReading
    }

    func start() {
        let fd = readEnd.fileDescriptor
        started = true
        // Strong capture: a weak self that vanishes before EOF would leave
        // finish() waiting on a semaphore that is never signaled.
        queue.async { [self] in
            self.drain(fd)
            self.drained.signal()
        }
    }

    /// Call after the child has exited. Closing the last write end unblocks
    /// the drain, and the result is whatever was read through EOF.
    func finish() -> String {
        try? writeEnd.close()
        if started {
            _ = drained.wait(timeout: .now() + 2)
        }
        return lock.withLock {
            let text = String(decoding: bytes, as: UTF8.self)
            bytes.removeAll(keepingCapacity: false)
            return text
        }
    }

    private func drain(_ fd: Int32) {
        var buffer = [UInt8](repeating: 0, count: 1024)
        while true {
            let count = Darwin.read(fd, &buffer, buffer.count)
            if count == 0 { break }
            if count < 0 {
                if errno == EINTR { continue }
                break
            }
            let chunk = Data(buffer.prefix(count))
            lock.withLock {
                guard bytes.count < limit else { return }
                bytes.append(chunk.prefix(limit - bytes.count))
            }
        }
    }
}

private final class ProbeCache: @unchecked Sendable {
    private let lock = NSLock()
    private var path = ""
    private var value = FFmpegLookup.missing
    private var at = 0.0
    private var valid = false

    func hit(path: String, now: TimeInterval) -> FFmpegLookup? {
        lock.withLock {
            guard valid, self.path == path else { return nil }
            let ttl: TimeInterval = if case .found = value { 600 } else { 5 }
            guard now - at < ttl else { return nil }
            return value
        }
    }

    func store(path: String, value: FFmpegLookup, now: TimeInterval) {
        lock.withLock {
            self.path = path
            self.value = value
            self.at = now
            valid = true
        }
    }
}
