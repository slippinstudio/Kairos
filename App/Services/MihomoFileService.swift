//
//  MihomoFileService.swift
//  Kairos
//
//  Created by SlippinDylan on 2025/12/30.
//
import Darwin
import Foundation
import MachO

/// Mihomo 文件操作服务
///
/// ## 架构说明
/// - 状态检查：使用普通 FileManager（无需特权）
/// - 备份、替换和恢复仅支持用户主目录内、父目录可写的普通文件
/// - 新文件在目标目录完成 staging 和签名后通过原子交换提交
/// - 所有方法均以参数形式接收路径，不自行读取持久化配置，
///   避免与调用方（ViewModel）内存中尚未保存的编辑状态不一致
nonisolated final class MihomoFileService: Sendable {
    private var fileManager: FileManager { .default }

    // MARK: - 状态检查

    /// 检查关联应用的安装状态
    /// - Parameter appBundlePath: 关联应用的 Bundle 路径
    func checkHostAppInstallation(appBundlePath: String) -> HostAppInstallStatus {
        AppLogger.debug("检查关联应用安装状态")

        guard !appBundlePath.isEmpty else {
            AppLogger.debug("尚未关联应用")
            return .notConfigured
        }

        if fileManager.fileExists(atPath: appBundlePath) {
            AppLogger.info("关联应用已安装: \(appBundlePath)")
            return .installed
        } else {
            AppLogger.info("关联应用未找到: \(appBundlePath)")
            return .notInstalled
        }
    }

    /// 获取内核状态
    /// - Parameter kernelPath: 内核文件路径
    func getKernelStatus(kernelPath: String) -> KernelStatus {
        AppLogger.debug("获取内核状态")
        let kernelPath = expandedFilePath(kernelPath)
        let backupPath = kernelPath.isEmpty ? "" : kernelPath + ".bak"

        let kernelExists = !kernelPath.isEmpty && fileManager.fileExists(atPath: kernelPath)
        let backupExists = !backupPath.isEmpty && fileManager.fileExists(atPath: backupPath)

        AppLogger.info("内核状态: 内核存在=\(kernelExists), 备份存在=\(backupExists)")
        return KernelStatus(
            kernelExists: kernelExists,
            backupExists: backupExists,
            kernelPath: kernelPath,
            backupPath: backupPath
        )
    }

    // MARK: - 内核操作

    /// 备份内核文件
    ///
    /// - Parameter kernelPath: 内核文件路径
    /// - Throws: MihomoError
    ///
    @concurrent
    func backupKernel(kernelPath: String, beginCommit: @MainActor @Sendable () throws -> Void = {}) async throws {
        let kernelURL = try validatedExistingKernelURL(kernelPath)
        let backupURL = URL(fileURLWithPath: kernelURL.path + ".bak")
        guard try !regularFileExists(at: backupURL) else { throw MihomoError.backupAlreadyExists }

        let stagingURL = uniqueStagingURL(for: backupURL)
        defer { removeIfPresent(at: stagingURL) }
        try stageBackup(from: kernelURL, to: stagingURL)
        try Task.checkCancellation()
        try await beginCommit()
        try renameExclusively(stagingURL, to: backupURL)
        AppLogger.info("内核文件备份成功")
    }

    private func stageBackup(from kernel: URL, to staging: URL) throws {
        try Task.checkCancellation()
        try fileManager.copyItem(at: kernel, to: staging)
        try preserveFilePermissions(from: kernel, to: staging)
        try verifyMatchingFileSize(source: kernel, copy: staging)
        try validateArm64MachO(at: staging)
    }

    /// 通过同目录 staging 原子替换内核文件
    ///
    /// - Parameters:
    ///   - newKernelPath: 新内核文件路径
    ///   - kernelPath: 当前生效的内核文件路径
    /// - Throws: MihomoError
    ///
    @concurrent
    func replaceKernel(
        with newKernelPath: String, kernelPath: String, beginCommit: @MainActor @Sendable () throws -> Void = {}
    ) async throws {
        AppLogger.debug("开始原子替换内核文件: \(newKernelPath)")
        let sourceURL = try validatedRegularFileURL(newKernelPath)
        let kernelURL = try validatedExistingKernelURL(kernelPath)
        let backupURL = URL(fileURLWithPath: kernelURL.path + ".bak")

        try validateArm64MachO(at: sourceURL)
        let backupExists = try regularFileExists(at: backupURL)
        let stagedBackup = backupExists ? nil : uniqueStagingURL(for: backupURL)
        defer { if let stagedBackup { removeIfPresent(at: stagedBackup) } }
        if let stagedBackup {
            try stageBackup(from: kernelURL, to: stagedBackup)
        }
        try await installKernel(from: sourceURL, at: kernelURL, beginCommit: beginCommit) {
            if let stagedBackup { try self.renameExclusively(stagedBackup, to: backupURL) }
        }
        AppLogger.info("内核文件原子替换成功")
    }

    /// 从备份原子恢复内核文件
    ///
    /// - Parameter kernelPath: 当前生效的内核文件路径
    /// - Throws: MihomoError
    @concurrent
    func restoreKernel(kernelPath: String, beginCommit: @MainActor @Sendable () throws -> Void = {}) async throws {
        AppLogger.debug("开始恢复内核文件")
        let kernelURL = try validatedKernelDestinationURL(kernelPath)
        let backupURL = URL(fileURLWithPath: kernelURL.path + ".bak")
        guard try regularFileExists(at: backupURL) else {
            AppLogger.error("恢复内核失败: 备份文件不存在")
            throw MihomoError.backupNotFound
        }
        let validatedBackupURL = try validatedRegularFileURL(backupURL.path)
        try validateArm64MachO(at: validatedBackupURL)
        try await installKernel(from: validatedBackupURL, at: kernelURL, beginCommit: beginCommit) {}
        AppLogger.info("内核文件恢复成功")
    }

    // MARK: - 私有辅助方法

    @concurrent
    private func installKernel(
        from sourceURL: URL, at kernelURL: URL,
        beginCommit: @MainActor @Sendable () throws -> Void, commitBackup: @Sendable () throws -> Void
    ) async throws {
        let stagingURL = uniqueStagingURL(for: kernelURL)
        var stagingContainsOriginal = false

        defer { if !stagingContainsOriginal { removeIfPresent(at: stagingURL) } }

        do {
            try Task.checkCancellation()
            try fileManager.copyItem(at: sourceURL, to: stagingURL)
            try setExecutablePermissions(at: stagingURL)
            try verifyMatchingFileSize(source: sourceURL, copy: stagingURL)
            try validateArm64MachO(at: stagingURL)
            try removeQuarantine(at: stagingURL)
            try runCodeSign(["--force", "--sign", "-"], at: stagingURL)
            try runCodeSign(["--verify", "--verbose=2"], at: stagingURL)
            try Task.checkCancellation()
            try validateMihomoVersion(at: stagingURL, cancellable: true)

            let targetExists = try regularFileExists(at: kernelURL)
            try Task.checkCancellation()
            try await beginCommit()
            try commitBackup()
            if targetExists {
                // Atomic swap retains the original inode for rollback, including its owner and mode.
                try swapFiles(stagingURL, kernelURL)
                stagingContainsOriginal = true
                do {
                    try removeQuarantine(at: kernelURL)
                    try runCodeSign(["--verify", "--verbose=2"], at: kernelURL)
                    try validateMihomoVersion(at: kernelURL, cancellable: false)
                } catch {
                    let verificationError = error
                    do {
                        try swapFiles(stagingURL, kernelURL)
                        stagingContainsOriginal = false
                    } catch {
                        throw MihomoError.fileOperationFailed(
                            L10n.format("内核验证失败（%@），回滚失败（%@）。原文件保留在 %@。",
                                        verificationError.localizedDescription, error.localizedDescription, stagingURL.path)
                        )
                    }
                    throw verificationError
                }

                do {
                    try fileManager.removeItem(at: stagingURL)
                    stagingContainsOriginal = false
                } catch {
                    AppLogger.warning("替换成功，但清理旧内核失败: \(stagingURL.path): \(error.localizedDescription)")
                }
            } else {
                try renameExclusively(stagingURL, to: kernelURL)
                do {
                    try removeQuarantine(at: kernelURL)
                    try runCodeSign(["--verify", "--verbose=2"], at: kernelURL)
                    try validateMihomoVersion(at: kernelURL, cancellable: false)
                } catch {
                    removeIfPresent(at: kernelURL)
                    throw error
                }
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            AppLogger.error("内核安装失败: \(error.localizedDescription)")
            if let mihomoError = error as? MihomoError {
                throw mihomoError
            }
            throw MihomoError.fileOperationFailed(error.localizedDescription)
        }
    }

    private func removeIfPresent(at url: URL) {
        if unlink(url.path) != 0 && errno != ENOENT {
            let error = NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
            AppLogger.warning("清理文件失败: \(url.path): \(error.localizedDescription)")
        }
    }

    private func renameExclusively(_ source: URL, to destination: URL) throws {
        guard renameatx_np(AT_FDCWD, source.path, AT_FDCWD, destination.path, UInt32(RENAME_EXCL)) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
    }

    private func swapFiles(_ firstURL: URL, _ secondURL: URL) throws {
        guard renameatx_np(AT_FDCWD, firstURL.path, AT_FDCWD, secondURL.path, UInt32(RENAME_SWAP)) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
    }

    private func removeQuarantine(at url: URL) throws {
        guard removexattr(url.path, "com.apple.quarantine", XATTR_NOFOLLOW) == 0 || errno == ENOATTR else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
    }

    private func runCodeSign(_ arguments: [String], at url: URL) throws {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        task.arguments = arguments + [url.path]

        let outputPipe = Pipe()
        task.standardOutput = outputPipe
        task.standardError = outputPipe

        try task.run()
        let outputData = outputPipe.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()

        guard task.terminationStatus == 0 else {
            let output = String(data: outputData, encoding: .utf8) ?? ""
            throw MihomoError.fileOperationFailed("codesign: \(output.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
    }

    private func validateMihomoVersion(at url: URL, cancellable: Bool) throws {
        let task = Process()
        task.executableURL = url
        task.arguments = ["-v"]

        let pipe = Pipe()
        let reader = pipe.fileHandleForReading.fileDescriptor
        guard fcntl(reader, F_SETFL, O_NONBLOCK) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        task.standardOutput = pipe
        task.standardError = pipe
        try task.run()

        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(5)
        let limit = 64 * 1024
        var output = Data()
        var buffer = [UInt8](repeating: 0, count: 16 * 1024)

        func drain() throws -> Int {
            let count = read(reader, &buffer, buffer.count)
            if count > 0 {
                output.append(contentsOf: buffer.prefix(min(count, limit - output.count)))
            } else if count == -1 && errno != EAGAIN && errno != EINTR {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
            }
            return count
        }

        do {
            while task.isRunning {
                if cancellable { try Task.checkCancellation() }
                guard clock.now < deadline else {
                    throw MihomoError.fileOperationFailed(L10n.string("Mihomo 版本验证超时"))
                }
                if try drain() <= 0 { Thread.sleep(forTimeInterval: 0.01) }
            }
            // Descendants may keep writing after the direct child exits.
            while output.count < limit, try drain() > 0 {}
        } catch {
            if task.isRunning {
                task.terminate()
                let grace = clock.now + .seconds(1)
                while task.isRunning && clock.now < grace { Thread.sleep(forTimeInterval: 0.01) }
                if task.isRunning { kill(task.processIdentifier, SIGKILL) }
            }
            task.waitUntilExit()
            throw error
        }
        task.waitUntilExit()

        let message = String(decoding: output, as: UTF8.self)
        guard task.terminationStatus == 0,
              message.range(of: "mihomo|clash[ ._-]*meta", options: [.regularExpression, .caseInsensitive]) != nil else {
            throw MihomoError.fileOperationFailed("Mihomo -v: \(message.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
    }

    private func validatedExistingKernelURL(_ path: String) throws -> URL {
        let url = try validatedKernelDestinationURL(path)
        guard try regularFileExists(at: url) else {
            throw MihomoError.kernelFileNotFound
        }
        try validateArm64MachO(at: url)
        return url
    }

    private func validatedKernelDestinationURL(_ path: String) throws -> URL {
        guard !path.isEmpty else {
            throw MihomoError.kernelPathNotConfigured
        }

        let expandedPath = expandedFilePath(path)
        guard NSString(string: expandedPath).isAbsolutePath else {
            throw MihomoError.invalidFilePath
        }

        let url = URL(fileURLWithPath: expandedPath).standardizedFileURL
        let resolvedURL = url.resolvingSymlinksInPath()
        guard url.path == resolvedURL.path else {
            throw MihomoError.invalidFilePath
        }

        let homeURL = fileManager.homeDirectoryForCurrentUser.standardizedFileURL
        guard resolvedURL.path.hasPrefix(homeURL.path + "/"),
              !resolvedURL.pathComponents.contains(where: {
                  $0.lowercased().hasSuffix(".app")
              }) else {
            throw MihomoError.permissionDenied
        }

        let parentURL = resolvedURL.deletingLastPathComponent()
        guard fileManager.isWritableFile(atPath: parentURL.path) else {
            throw MihomoError.permissionDenied
        }

        if try regularFileExists(at: url) {
            _ = try validatedRegularFileURL(resolvedURL.path)
        }
        return resolvedURL
    }

    private func validatedRegularFileURL(_ path: String) throws -> URL {
        let expandedPath = expandedFilePath(path)
        guard NSString(string: expandedPath).isAbsolutePath else {
            throw MihomoError.invalidFilePath
        }

        let url = URL(fileURLWithPath: expandedPath).standardizedFileURL
        let resolvedURL = url.resolvingSymlinksInPath()
        guard url.path == resolvedURL.path,
              try regularFileExists(at: url) else {
            throw MihomoError.invalidFilePath
        }

        guard fileManager.isReadableFile(atPath: resolvedURL.path) else {
            throw MihomoError.invalidFilePath
        }
        return resolvedURL
    }

    private func regularFileExists(at url: URL) throws -> Bool {
        var info = stat()
        if lstat(url.path, &info) == -1 {
            if errno == ENOENT { return false }
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        guard info.st_mode & S_IFMT == S_IFREG else { throw MihomoError.invalidFilePath }
        return true
    }

    private func expandedFilePath(_ path: String) -> String {
        NSString(string: path).expandingTildeInPath
    }

    private func uniqueStagingURL(for destinationURL: URL) -> URL {
        destinationURL.deletingLastPathComponent().appendingPathComponent(
            ".\(destinationURL.lastPathComponent).kairos-\(UUID().uuidString).staging"
        )
    }

    private func verifyMatchingFileSize(source: URL, copy: URL) throws {
        let sourceSize = try source.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        let copySize = try copy.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard sourceSize > 0, sourceSize == copySize else {
            throw MihomoError.fileOperationFailed(L10n.string("文件完整性验证失败"))
        }
    }

    private func validateArm64MachO(at url: URL) throws {
        let isValid = (try? Self.isArm64MachOExecutable(at: url)) == true
        guard isValid else {
            throw MihomoError.fileOperationFailed(
                L10n.string("所选文件不是 arm64 Mach-O 可执行文件")
            )
        }
    }

    private static func isArm64MachOExecutable(at url: URL) throws -> Bool {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }

        guard let headerData = try handle.read(upToCount: MemoryLayout<fat_header>.size),
              headerData.count >= MemoryLayout<UInt32>.size else {
            return false
        }

        let rawMagic = loadUnaligned(UInt32.self, from: headerData, offset: 0)
        if rawMagic == MH_MAGIC_64 {
            return try hasArm64ExecutableHeader(in: handle, at: 0)
        }

        let swappedMagic = UInt32(bigEndian: rawMagic)
        if swappedMagic == FAT_MAGIC {
            guard headerData.count >= MemoryLayout<fat_header>.size else { return false }
            let nfat = Int(UInt32(bigEndian: loadUnaligned(UInt32.self, from: headerData, offset: 4)))
            guard nfat > 0, nfat <= 32,
                  let table = try handle.read(upToCount: nfat * MemoryLayout<fat_arch>.size),
                  table.count == nfat * MemoryLayout<fat_arch>.size else {
                return false
            }
            for index in 0..<nfat {
                let arch = loadUnaligned(fat_arch.self, from: table, offset: index * MemoryLayout<fat_arch>.size)
                if Int32(bigEndian: arch.cputype) == CPU_TYPE_ARM64 {
                    let offset = UInt64(UInt32(bigEndian: arch.offset))
                    if try hasArm64ExecutableHeader(in: handle, at: offset) {
                        return true
                    }
                }
            }
            return false
        }

        if swappedMagic == FAT_MAGIC_64 {
            guard headerData.count >= MemoryLayout<fat_header>.size else { return false }
            let nfat = Int(UInt32(bigEndian: loadUnaligned(UInt32.self, from: headerData, offset: 4)))
            guard nfat > 0, nfat <= 32,
                  let table = try handle.read(upToCount: nfat * MemoryLayout<fat_arch_64>.size),
                  table.count == nfat * MemoryLayout<fat_arch_64>.size else {
                return false
            }
            for index in 0..<nfat {
                let arch = loadUnaligned(fat_arch_64.self, from: table, offset: index * MemoryLayout<fat_arch_64>.size)
                if Int32(bigEndian: arch.cputype) == CPU_TYPE_ARM64 {
                    let offset = UInt64(bigEndian: arch.offset)
                    if try hasArm64ExecutableHeader(in: handle, at: offset) {
                        return true
                    }
                }
            }
            return false
        }

        return false
    }

    private static func hasArm64ExecutableHeader(in handle: FileHandle, at offset: UInt64) throws -> Bool {
        try handle.seek(toOffset: offset)
        guard let sliceData = try handle.read(upToCount: MemoryLayout<mach_header_64>.size),
              sliceData.count == MemoryLayout<mach_header_64>.size else {
            return false
        }
        let header = loadUnaligned(mach_header_64.self, from: sliceData, offset: 0)
        return header.magic == MH_MAGIC_64
            && header.cputype == CPU_TYPE_ARM64
            && header.filetype == UInt32(MH_EXECUTE)
    }

    private static func loadUnaligned<T>(_ type: T.Type, from data: Data, offset: Int) -> T {
        data.withUnsafeBytes { bytes in
            bytes.loadUnaligned(fromByteOffset: offset, as: T.self)
        }
    }

    /// 保持原文件权限
    ///
    /// - Parameters:
    ///   - source: 源文件 URL
    ///   - destination: 目标文件 URL
    /// - Throws: Error
    private func preserveFilePermissions(from source: URL, to destination: URL) throws {
        let attributes = try fileManager.attributesOfItem(atPath: source.path)
        if let permissions = attributes[.posixPermissions] {
            try fileManager.setAttributes(
                [.posixPermissions: permissions],
                ofItemAtPath: destination.path
            )
        }
    }

    private func setExecutablePermissions(at url: URL) throws {
        let attributes: [FileAttributeKey: Any] = [
            .posixPermissions: NSNumber(value: UInt16(0o755))
        ]

        do {
            try fileManager.setAttributes(attributes, ofItemAtPath: url.path)
        } catch {
            AppLogger.error("设置文件权限失败: \(error.localizedDescription)")
            throw MihomoError.fileOperationFailed(
                L10n.format("设置文件权限失败: %@", error.localizedDescription)
            )
        }
    }
}
