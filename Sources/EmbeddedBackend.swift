import Foundation

struct EmbeddedBackendEndpoint: Equatable, Sendable {
    let origin: String
    let viewerKey: String
}

/// Manages the bundled zero-dependency Python telemetry backend shipped inside
/// `Agent MonitorBar.app/Contents/Resources/backend`.
///
/// The backend binds strictly to 127.0.0.1 and watches our PID so it always exits
/// cleanly if the menu bar app terminates or crashes.
final class EmbeddedBackendManager: @unchecked Sendable {
    private let lock = NSLock()
    private var process: Process?
    private var endpoint: EmbeddedBackendEndpoint?

    static func resolveBackendDirectory(
        bundle: Bundle = .main,
        env: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL? {
        if let explicit = env["AGENT_MONITOR_BACKEND_DIR"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !explicit.isEmpty {
            let url = URL(fileURLWithPath: explicit, isDirectory: true)
            if FileManager.default.fileExists(atPath: url.appendingPathComponent("agent_monitor/__main__.py").path) {
                return url
            }
        }
        if let res = bundle.resourceURL {
            let bundled = res.appendingPathComponent("backend", isDirectory: true)
            if FileManager.default.fileExists(atPath: bundled.appendingPathComponent("agent_monitor/__main__.py").path) {
                return bundled
            }
        }
        let cwdBackend = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
            .appendingPathComponent("backend", isDirectory: true)
        if FileManager.default.fileExists(atPath: cwdBackend.appendingPathComponent("agent_monitor/__main__.py").path) {
            return cwdBackend
        }
        return nil
    }

    static func resolvePythonExecutable(env: [String: String] = ProcessInfo.processInfo.environment) -> URL? {
        if let explicit = env["AGENT_MONITOR_PYTHON"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !explicit.isEmpty,
           FileManager.default.isExecutableFile(atPath: explicit) {
            return URL(fileURLWithPath: explicit)
        }
        let candidates = [
            "/opt/homebrew/bin/python3",
            "/usr/local/bin/python3",
            "/usr/bin/python3",
        ]
        for path in candidates where FileManager.default.isExecutableFile(atPath: path) {
            return URL(fileURLWithPath: path)
        }
        return nil
    }

    func currentEndpoint() -> EmbeddedBackendEndpoint? {
        self.lock.withLock { self.endpoint }
    }

    func startIfNeeded(port: Int = 18865) async -> EmbeddedBackendEndpoint? {
        if let existing = self.currentEndpoint() {
            return existing
        }
        guard let backendDir = Self.resolveBackendDirectory(),
              let pythonURL = Self.resolvePythonExecutable() else {
            return nil
        }

        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let result = self?.launchSync(backendDir: backendDir, pythonURL: pythonURL, port: port)
                continuation.resume(returning: result)
            }
        }
    }

    private func launchSync(backendDir: URL, pythonURL: URL, port: Int) -> EmbeddedBackendEndpoint? {
        let proc = Process()
        proc.executableURL = pythonURL
        proc.arguments = [
            "-BSu",
            "-m",
            "agent_monitor",
            "--host",
            "127.0.0.1",
            "--port",
            String(port),
            "--parent-pid",
            String(ProcessInfo.processInfo.processIdentifier),
        ]
        var procEnv = ProcessInfo.processInfo.environment
        procEnv["PYTHONPATH"] = backendDir.path
        procEnv["PYTHONDONTWRITEBYTECODE"] = "1"
        proc.environment = procEnv

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        proc.standardOutput = stdoutPipe
        proc.standardError = stderrPipe

        do {
            try proc.run()
        } catch {
            return nil
        }

        self.lock.withLock { self.process = proc }

        let handle = stdoutPipe.fileHandleForReading
        var buffer = Data()
        let deadline = Date().addingTimeInterval(5.0)
        while Date() < deadline {
            if !proc.isRunning {
                break
            }
            let chunk = handle.availableData
            if chunk.isEmpty {
                Thread.sleep(forTimeInterval: 0.05)
                continue
            }
            buffer.append(chunk)
            if let nl = buffer.firstIndex(of: 0x0A) {
                let lineData = buffer.subdata(in: 0..<nl)
                if let parsed = Self.parseReadyLine(lineData) {
                    self.lock.withLock { self.endpoint = parsed }
                    DispatchQueue.global(qos: .utility).async {
                        while proc.isRunning {
                            let drained = handle.availableData
                            if drained.isEmpty { break }
                        }
                    }
                    return parsed
                }
                break
            }
        }
        return nil
    }

    func stop() {
        let proc: Process? = self.lock.withLock {
            let p = self.process
            self.process = nil
            self.endpoint = nil
            return p
        }
        guard let proc, proc.isRunning else { return }
        proc.terminate()
        let deadline = Date().addingTimeInterval(1.5)
        while proc.isRunning && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.05)
        }
        if proc.isRunning {
            kill(proc.processIdentifier, SIGKILL)
        }
    }

    static func parseReadyLine(_ data: Data) -> EmbeddedBackendEndpoint? {
        struct ReadyPayload: Decodable {
            let event: String?
            let origin: String?
            let key: String?
        }
        guard let payload = try? JSONDecoder().decode(ReadyPayload.self, from: data),
              payload.event == "ready",
              let origin = payload.origin?.trimmingCharacters(in: .whitespacesAndNewlines),
              !origin.isEmpty,
              let key = payload.key?.trimmingCharacters(in: .whitespacesAndNewlines),
              !key.isEmpty else {
            return nil
        }
        return EmbeddedBackendEndpoint(origin: MonitorLogic.validatedHubOrigin(origin), viewerKey: key)
    }
}
