import FrameKit
import SwiftUI

@main
struct FrameScopeApp: App {
    @State private var model = AppModel()

    init() {
        // Headless UI snapshots for visual verification (see Snapshot.swift):
        //   FrameScope.app/Contents/MacOS/FrameScopeApp --snapshot /tmp/shots
        if CommandLine.arguments.contains("--snapshot") {
            let dir = CommandLine.arguments.drop(while: { $0 != "--snapshot" })
                .dropFirst().first ?? "/tmp"
            let done = DispatchSemaphore(value: 0)
            Task { @MainActor in
                Snapshotter.run(outputDir: dir)
                done.signal()
            }
            while done.wait(timeout: .now() + 0.1) == .timedOut {
                RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: 0.05))
            }
            exit(0)
        }
    }

    var body: some Scene {
        Window("FrameScope", id: "main") {
            MainWindow(model: model)
                .frame(minWidth: 960, minHeight: 620)
                .onAppear { model.start() }
        }
        .defaultSize(width: 1240, height: 820)
        .commands {
            CommandGroup(after: .newItem) {
                Button("Refresh Devices") {
                    Task { await model.refreshDevices() }
                }
                .keyboardShortcut("r", modifiers: .command)

                Button(model.capturing ? "Stop Capture" : "Start Capture") {
                    model.toggleCapture()
                }
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(!model.canToggleCapture)

                Divider()

                Button("Connect a Device…") { model.showConnect = true }
                    .keyboardShortcut("k", modifiers: .command)
            }
        }
    }
}
