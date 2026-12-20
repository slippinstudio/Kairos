import AppKit
import Foundation

@MainActor
final class ApplicationRelaunchController {
    static let shared = ApplicationRelaunchController()

    private let applicationURL: URL
    private var relaunchRequested = false

    private init(applicationURL: URL = Bundle.main.bundleURL) {
        self.applicationURL = applicationURL
    }

    func requestRelaunch() {
        guard !relaunchRequested else { return }
        relaunchRequested = true
        NSApp.terminate(nil)
    }

    func relaunchIfRequested() {
        guard relaunchRequested else { return }
        relaunchRequested = false

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        // Wait for the current process to exit before launching a clean replacement instance.
        process.arguments = [
            "-c",
            "pid=\"$1\"; bundle=\"$2\"; elapsed=0; while kill -0 \"$pid\" 2>/dev/null && [ \"$elapsed\" -lt 50 ]; do /bin/sleep 0.1; elapsed=$((elapsed + 1)); done; /usr/bin/open -n \"$bundle\"",
            "kairos-relaunch",
            String(ProcessInfo.processInfo.processIdentifier),
            applicationURL.path
        ]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            AppLogger.error("Unable to schedule Kairos relaunch", error: error)
        }
    }
}
