import Darwin
import Foundation
import zlib

nonisolated enum GzipDecompressor {
    enum DecompressionError: Error {
        case invalidArchive
        case outputTooLarge
        case cleanupFailed(underlying: Error, code: Int32)
    }

    static let maximumOutputSize = 256 * 1024 * 1024

    static func decompress(at url: URL, maximumSize: Int = maximumOutputSize) throws -> Data {
        var output = Data()
        try readArchive(at: url, maximumSize: maximumSize) { output.append($0) }
        return output
    }

    static func decompress(at url: URL, to destination: URL, maximumSize: Int = maximumOutputSize) throws {
        let fd = open(destination.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard fd >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        let output = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        do {
            try readArchive(at: url, maximumSize: maximumSize) { try output.write(contentsOf: $0) }
            try output.close()
        } catch {
            try? output.close()
            if unlink(destination.path) != 0 && errno != ENOENT {
                throw DecompressionError.cleanupFailed(underlying: error, code: errno)
            }
            throw error
        }
    }

    private static func readArchive(at url: URL, maximumSize: Int, emit: (Data) throws -> Void) throws {
        guard let archive = gzopen(url.path, "rb") else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        defer { gzclose(archive) }

        // gzread also accepts plain files; only gzip archives are valid here.
        guard gzdirect(archive) == 0 else { throw DecompressionError.invalidArchive }

        var remaining = min(maximumSize, maximumOutputSize)
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            try Task.checkCancellation()
            let count = buffer.withUnsafeMutableBytes { bytes in
                gzread(archive, bytes.baseAddress, UInt32(bytes.count))
            }
            guard count >= 0 else { throw DecompressionError.invalidArchive }
            if count == 0 { break }
            guard count <= remaining else { throw DecompressionError.outputTooLarge }
            remaining -= Int(count)
            try emit(Data(buffer.prefix(Int(count))))
        }

        // A truncated stream may return bytes and EOF rather than -1.
        // zlib checks each gzip member's CRC32 and uncompressed length.
        var status = Z_OK
        _ = gzerror(archive, &status)
        guard status == Z_OK else { throw DecompressionError.invalidArchive }
    }
}
