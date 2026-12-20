import Foundation
import MachO

// Keep the regression independent of the running app's logger and services.
enum AppLogger {
    nonisolated static func debug(_ message: String) {}
    nonisolated static func info(_ message: String) {}
    nonisolated static func warning(_ message: String) {}
    nonisolated static func error(_ message: String) {}
}

@main
struct MihomoKernelPathTests {
    static func main() async throws {
        let manager = FileManager.default
        let directory = manager.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Caches/Kairos-KernelPathTests-\(UUID().uuidString)")
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: directory) }

        let kernel = directory.appendingPathComponent("mihomo")
        var header = mach_header_64(
            magic: MH_MAGIC_64,
            cputype: CPU_TYPE_ARM64,
            cpusubtype: CPU_SUBTYPE_ARM64_ALL,
            filetype: UInt32(MH_EXECUTE),
            ncmds: 0,
            sizeofcmds: 0,
            flags: 0,
            reserved: 0
        )
        let contents = Data(bytes: &header, count: MemoryLayout<mach_header_64>.size)
        try contents.write(to: kernel)
        let tildePath = "~" + String(kernel.path.dropFirst(manager.homeDirectoryForCurrentUser.path.count))
        let service = MihomoFileService()

        let initial = service.getKernelStatus(kernelPath: tildePath)
        precondition(initial.kernelExists && !initial.backupExists,
                     "Status must expand the same home-relative path as file operations")
        try await service.backupKernel(kernelPath: tildePath)
        let backedUp = service.getKernelStatus(kernelPath: tildePath)
        precondition(backedUp.kernelExists && backedUp.backupExists,
                     "A backup created from a home-relative path must be visible to the UI")
        precondition(backedUp.kernelPath == kernel.path && backedUp.backupPath == kernel.path + ".bak",
                     "Status paths must identify the actual files")
        let backupContents = try Data(contentsOf: URL(fileURLWithPath: backedUp.backupPath))
        precondition(backupContents == contents,
                     "Backup operations and status must point to the same file")

        let nonKernel = directory.appendingPathComponent("config.yaml")
        try Data("mixed-port: 7890\n".utf8).write(to: nonKernel)
        let nonKernelTilde = "~" + String(nonKernel.path.dropFirst(manager.homeDirectoryForCurrentUser.path.count))
        do {
            try await service.backupKernel(kernelPath: nonKernelTilde)
            fatalError("Non-Mach-O target files must not be accepted as a kernel")
        } catch {}

        let empty = service.getKernelStatus(kernelPath: "")
        precondition(!empty.kernelExists && !empty.backupExists && empty.backupPath.isEmpty,
                     "An empty path remains unconfigured")
        print("Mihomo home-relative kernel path checks passed")
    }
}
