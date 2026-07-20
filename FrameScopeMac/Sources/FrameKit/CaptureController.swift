//! The start/stop entry points the UI drives, with the same preflight checks
//! the Tauri commands did (`src-tauri/src/commands.rs`).

import Foundation

public final class CaptureController: @unchecked Sendable {
    private let store: SessionStore
    private let lock = NSLock()
    private var sampler: Sampler?

    public init(store: SessionStore) {
        self.store = store
    }

    public var isCapturing: Bool {
        lock.lock(); defer { lock.unlock() }
        return sampler != nil
    }

    /// Validate, create the session row, and spawn the capture thread.
    /// Returns the new session id.
    @discardableResult
    public func start(config: StartConfig,
                      emit: @escaping @Sendable (SamplerEvent) -> Void) throws -> Int64 {
        if config.serial.isEmpty { throw FrameScopeError("no device selected") }
        if config.package.isEmpty && config.layerMode != .global {
            throw FrameScopeError("no target package selected")
        }

        lock.lock()
        defer { lock.unlock() }
        if sampler != nil { throw FrameScopeError("a capture is already running") }

        // Verify the device is reachable before committing a session row.
        let devices = try ADB.listDevices()
        guard devices.contains(where: { $0.serial == config.serial }) else {
            throw FrameScopeError("device \(config.serial) is not connected")
        }

        let name = "\(config.package) · \(config.layerMode.rawValue)"
        let sessionID = try store.createSession(config: config, name: name)

        let s = Sampler(config: config, sessionID: sessionID, store: store) { [weak self] event in
            if case .ended = event { self?.clear() }
            emit(event)
        }
        sampler = s
        s.start()
        return sessionID
    }

    /// Signal the capture thread to wind down. `.ended` arrives once the
    /// session row has been finalized.
    public func stop() {
        lock.lock()
        let s = sampler
        lock.unlock()
        s?.stop()
    }

    private func clear() {
        lock.lock()
        sampler = nil
        lock.unlock()
    }
}
