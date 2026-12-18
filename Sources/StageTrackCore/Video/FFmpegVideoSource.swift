import Darwin
import Foundation

public enum VideoEvent: Sendable {
    case connecting
    case frame(VideoFrame)
    case reconnecting(seconds: Int, reason: String)
    case failed(String)
}

public enum FFmpeg {
    public static func locate(path: String = ProcessInfo.processInfo.environment["PATH"] ?? "") -> URL? {
        let candidates = ["/opt/homebrew/bin", "/usr/local/bin"] + path.split(separator: ":").map(String.init)
        for directory in candidates where directory.hasPrefix("/") {
            let url = URL(fileURLWithPath: directory, isDirectory: true).appendingPathComponent("ffmpeg")
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory),
               !isDirectory.boolValue, FileManager.default.isExecutableFile(atPath: url.path) { return url }
        }
        return nil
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
              address.rangeOfCharacter(from: .newlines) == nil, address.utf8.count <= 3072 else {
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
            do {
                try autoreleasepool {
                    try decode { frame in
                        received += 1
                        stream.yield(.frame(frame))
                    }
                }
            } catch VideoError.endOfStream {
                // An incomplete frame and a clean remote EOF both reconnect.
            } catch {
                if !isCancelled { stream.yield(.failed(VideoError.decoderLaunch.localizedDescription)) }
                break
            }
            guard !isCancelled else { break }
            let seconds = backoff.next(stable: received >= 60)
            stream.yield(.reconnecting(seconds: seconds, reason: VideoError.endOfStream.localizedDescription))
            _ = wake.wait(timeout: .now() + .seconds(seconds))
        }
    }

    private func decode(emit: (VideoFrame) -> Void) throws {
        let process = Process()
        let stdin = Pipe()
        let stdout = Pipe()
        // The manifest is smaller than the pipe capacity. Writing before
        // launch also avoids a SIGPIPE if an incompatible FFmpeg exits early.
        try stdin.fileHandleForWriting.write(contentsOf: input)
        try stdin.fileHandleForWriting.close()
        process.executableURL = executable
        process.arguments = FFmpeg.arguments
        process.standardInput = stdin.fileHandleForReading
        process.standardOutput = stdout
        // FFmpeg diagnostics can contain credentials; never forward or retain them.
        process.standardError = FileHandle.nullDevice
        process.environment = ["PATH": "/usr/bin:/bin", "LANG": "C"]
        guard !isCancelled else { return }
        try process.run()
        lock.withLock {
            child = process
            deadline = ProcessInfo.processInfo.systemUptime + 10
            terminating = false
        }
        let watchdog = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
        watchdog.schedule(deadline: .now() + 1, repeating: .seconds(1))
        watchdog.setEventHandler { [weak self] in
            guard let self else { return }
            if self.lock.withLock({ self.deadline < ProcessInfo.processInfo.systemUptime }) {
                self.terminateChild()
            }
        }
        watchdog.resume()
        defer {
            watchdog.cancel()
            try? stdout.fileHandleForReading.close()
            terminateChild()
            process.waitUntilExit()
            lock.withLock { child = nil }
        }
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
