//! Thin wrapper around the `adb` executable: locating it, running shell
//! commands, and the handful of non-timestats queries the UI needs.
//! Port of `src-tauri/src/adb.rs`.

import Foundation

public enum ADB {

    // MARK: - Locating adb

    /// Resolve the adb executable. Checks explicit overrides, the Android SDK
    /// locations, then the usual package-manager prefixes.
    ///
    /// Unlike the Rust build we cannot lean on the shell to search `PATH`: an
    /// .app launched from Finder inherits a bare `/usr/bin:/bin:…`, so the
    /// candidate list is walked explicitly and `PATH` is scanned by hand.
    public static func path() -> String {
        let env = ProcessInfo.processInfo.environment
        for key in ["FRAMESCOPE_ADB", "ADB_PATH"] {
            if let p = env[key], !p.isEmpty { return p }
        }

        var candidates: [String] = []
        for key in ["ANDROID_HOME", "ANDROID_SDK_ROOT"] {
            if let sdk = env[key], !sdk.isEmpty {
                candidates.append(sdk + "/platform-tools/adb")
            }
        }
        let home = NSHomeDirectory()
        candidates.append(home + "/Library/Android/sdk/platform-tools/adb")
        candidates.append(home + "/Android/Sdk/platform-tools/adb")
        for dir in (env["PATH"] ?? "").split(separator: ":") where !dir.isEmpty {
            candidates.append(String(dir) + "/adb")
        }
        candidates.append("/opt/homebrew/bin/adb")
        candidates.append("/usr/local/bin/adb")

        let fm = FileManager.default
        for c in candidates where fm.isExecutableFile(atPath: c) { return c }
        return "adb"
    }

    /// Whether an adb binary was actually found (as opposed to the bare fallback).
    public static var isAvailable: Bool {
        FileManager.default.isExecutableFile(atPath: path())
    }

    // MARK: - Process plumbing

    private struct Output {
        var stdout: String
        var stderr: String
        var ok: Bool
    }

    private static func exec(_ args: [String]) throws -> Output {
        let bin = path()
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: bin)
        proc.arguments = args
        let out = Pipe(), err = Pipe()
        proc.standardOutput = out
        proc.standardError = err

        do {
            try proc.run()
        } catch {
            throw FrameScopeError(
                "could not launch adb at \(bin): \(error.localizedDescription) — "
                + "install Android platform-tools or set FRAMESCOPE_ADB")
        }

        // Drain both pipes concurrently: a dump big enough to fill one buffer
        // would deadlock if they were read in sequence.
        let sink = DataSink()
        let group = DispatchGroup()
        for (pipe, isOut) in [(out, true), (err, false)] {
            group.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                let d = pipe.fileHandleForReading.readDataToEndOfFile()
                sink.store(d, isStdout: isOut)
                group.leave()
            }
        }
        group.wait()
        proc.waitUntilExit()

        return Output(stdout: String(decoding: sink.out, as: UTF8.self),
                      stderr: String(decoding: sink.err, as: UTF8.self),
                      ok: proc.terminationStatus == 0)
    }

    /// Lock-protected landing spot for the two pipe-reader threads.
    private final class DataSink: @unchecked Sendable {
        private let lock = NSLock()
        private var _out = Data()
        private var _err = Data()

        func store(_ d: Data, isStdout: Bool) {
            lock.lock()
            if isStdout { _out = d } else { _err = d }
            lock.unlock()
        }
        var out: Data { lock.lock(); defer { lock.unlock() }; return _out }
        var err: Data { lock.lock(); defer { lock.unlock() }; return _err }
    }

    /// Run adb, failing on a non-zero exit.
    @discardableResult
    static func run(_ args: [String]) throws -> String {
        let o = try exec(args)
        guard o.ok else {
            throw FrameScopeError(
                "adb \(args) failed: \(o.stderr.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
        return o.stdout
    }

    /// Like `run`, but returns the combined stdout+stderr even when adb exits
    /// non-zero (e.g. `adb connect` prints "failed to connect …" and exits 1)
    /// so the message can be surfaced to the user.
    static func runOutput(_ args: [String]) throws -> String {
        let o = try exec(args)
        var s = o.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        let err = o.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        if !err.isEmpty {
            if !s.isEmpty { s += "\n" }
            s += err
        }
        if s.isEmpty { s = o.ok ? "done" : "adb command failed" }
        return s
    }

    // MARK: - Commands

    /// Run a shell command line on a specific device.
    public static func shell(_ serial: String, _ command: String) throws -> String {
        try run(["-s", serial, "shell", command])
    }

    /// `adb pair <host:port> <code>` — Android 11+ wireless-debug pairing.
    public static func pair(_ hostPort: String, _ code: String) throws -> String {
        try runOutput(["pair", hostPort.trimmed, code.trimmed])
    }

    /// `adb connect <host:port>` — attach a wireless device.
    public static func connect(_ hostPort: String) throws -> String {
        try runOutput(["connect", hostPort.trimmed])
    }

    /// Parse `adb mdns services` into (instance, host:port) pairs for the given
    /// service type (e.g. `_adb-tls-pairing._tcp`).
    private static func mdnsList(_ kind: String) -> [(String, String)] {
        let out = (try? runOutput(["mdns", "services"])) ?? ""
        return out.split(separator: "\n").compactMap { line in
            let t = line.split(whereSeparator: \.isWhitespace).map(String.init)
            guard t.count >= 3, t[1].contains(kind) else { return nil }
            return (t[0], t[t.count - 1])
        }
    }

    /// One polling step of QR pairing: look for the phone's pairing service,
    /// and when it appears, run `adb pair` with the QR password, then
    /// best-effort `adb connect`.
    public static func qrPairPoll(service: String, password: String) -> QrPairStatus {
        let pairing = mdnsList("_adb-tls-pairing._tcp")
        // Prefer the instance whose name matches the service we advertised.
        let addr = pairing.first { $0.0.contains(service) }?.1 ?? pairing.first?.1

        guard let addr else {
            return QrPairStatus(state: .waiting,
                                message: "Waiting for the phone to scan the code…")
        }

        let out: String
        do {
            out = try pair(addr, password)
        } catch {
            return QrPairStatus(state: .error, message: error.localizedDescription)
        }
        let low = out.lowercased()
        guard low.contains("successfully paired") || low.contains("paired to") else {
            return QrPairStatus(state: .error, message: out)
        }

        // Paired — give the phone a moment to advertise the connect service,
        // then attach to the one that shares the pairing IP.
        Thread.sleep(forTimeInterval: 0.7)
        let pairIP = addr.split(separator: ":").first.map(String.init) ?? ""
        let connects = mdnsList("_adb-tls-connect._tcp")
        let caddr = connects.first {
            $0.1.split(separator: ":").first.map(String.init) == pairIP
        }?.1 ?? connects.first?.1

        if let caddr, let c = try? connect(caddr), c.lowercased().contains("connected") {
            return QrPairStatus(state: .connected,
                                message: "Paired and connected — \(caddr)",
                                serial: caddr)
        }
        return QrPairStatus(state: .paired,
                            message: "Paired. The device should appear in the list shortly.")
    }

    /// `adb devices -l`
    public static func listDevices() throws -> [DeviceInfo] {
        let out = try run(["devices", "-l"])
        var devices: [DeviceInfo] = []
        for raw in out.split(separator: "\n", omittingEmptySubsequences: false).dropFirst() {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("*") { continue }
            var parts = line.split(whereSeparator: \.isWhitespace).map(String.init)
            guard !parts.isEmpty else { continue }
            let serial = parts.removeFirst()
            let state = parts.isEmpty ? "unknown" : parts.removeFirst()
            var model: String?
            for p in parts where p.hasPrefix("model:") {
                model = String(p.dropFirst("model:".count)).replacingOccurrences(of: "_", with: " ")
            }
            devices.append(DeviceInfo(serial: serial, state: state, model: model))
        }
        return devices
    }

    /// Extract the package from an Android component token like
    /// `com.pkg/com.pkg.MainActivity` (possibly wrapped in `{...}`).
    public static func parseComponentPackage(_ s: String) -> String? {
        for rawTok in s.split(whereSeparator: \.isWhitespace) {
            let tok = rawTok.trimmingCharacters(in: CharacterSet(charactersIn: "{}"))
            guard let idx = tok.firstIndex(of: "/") else { continue }
            let pkg = String(tok[tok.startIndex..<idx])
            if pkg.contains("."), let f = pkg.first, f.isASCII, f.isLetter {
                return pkg
            }
        }
        return nil
    }

    /// Best-effort detection of the app currently in the foreground.
    public static func foregroundPackage(_ serial: String) -> String? {
        let probes = [
            "dumpsys activity activities | grep -E 'mResumedActivity|topResumedActivity' | head -1",
            "dumpsys window | grep -E 'mCurrentFocus|mFocusedApp' | head -2",
        ]
        for p in probes {
            if let out = try? shell(serial, p), let pkg = parseComponentPackage(out) {
                return pkg
            }
        }
        return nil
    }

    /// Third-party packages, with the foreground app flagged and sorted first.
    public static func listPackages(_ serial: String) throws -> [PackageInfo] {
        let out = try shell(serial, "pm list packages -3")
        let fg = foregroundPackage(serial)
        var pkgs: [PackageInfo] = out.split(separator: "\n").compactMap { line in
            let t = line.trimmingCharacters(in: .whitespaces)
            guard t.hasPrefix("package:") else { return nil }
            let p = String(t.dropFirst("package:".count)).trimmingCharacters(in: .whitespaces)
            guard !p.isEmpty else { return nil }
            return PackageInfo(package: p, foreground: p == fg)
        }
        pkgs.sort { a, b in
            a.foreground == b.foreground ? a.package < b.package : a.foreground
        }
        if let f = fg, !pkgs.contains(where: { $0.package == f }) {
            pkgs.insert(PackageInfo(package: f, foreground: true), at: 0)
        }
        return pkgs
    }

    /// Resolve a package to its (first) running pid via `pidof`.
    public static func pidOf(_ serial: String, _ package: String) -> UInt32? {
        guard let out = try? shell(serial, "pidof \(package)") else { return nil }
        guard let first = out.split(whereSeparator: \.isWhitespace).first else { return nil }
        return UInt32(first)
    }
}

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
