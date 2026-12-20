import Foundation

@main
struct LogFileWriterTests {
    static func main() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("Kairos-LogRotation-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let url = directory.appendingPathComponent("rotation.log")
        let limit = 128
        let writer = LogFileWriter(
            fileURL: url,
            queue: DispatchQueue(label: "Kairos.LogRotationTests"),
            maxFileSize: limit
        )
        let lines = (0..<40).map { "entry-\($0)-abcdefghij\n" }
        for line in lines {
            writer.write(line, synchronize: true)
        }
        writer.close()

        let data = try Data(contentsOf: url)
        let output = String(decoding: data, as: UTF8.self)
        let retainedLines = output.split(separator: "\n").map(String.init)
        let expectedLines = lines.map { String($0.dropLast()) }
        precondition(data.count <= limit, "Repeated rotations must respect the size limit")
        precondition(!retainedLines.isEmpty, "Rotation must retain recent entries")
        precondition(retainedLines == Array(expectedLines.suffix(retainedLines.count)),
                     "Entries after rotation must be a complete suffix without duplicates or omissions")

        let headroomURL = directory.appendingPathComponent("headroom.log")
        let queue = DispatchQueue(label: "Kairos.LogHeadroomTests")
        let headroomWriter = LogFileWriter(fileURL: headroomURL, queue: queue, maxFileSize: limit)
        let line = "1234567\n"
        for _ in 0...limit / line.utf8.count {
            headroomWriter.write(line, synchronize: false)
        }
        queue.sync {}
        let rotated = try Data(contentsOf: headroomURL)
        precondition(rotated.count == limit / 2, "An aligned rotation must retain half the limit")
        let rotatedInode = try FileManager.default.attributesOfItem(atPath: headroomURL.path)[.systemFileNumber] as? NSNumber
        headroomWriter.write(line, synchronize: false)
        headroomWriter.close()
        let appended = try Data(contentsOf: headroomURL)
        let appendedInode = try FileManager.default.attributesOfItem(atPath: headroomURL.path)[.systemFileNumber] as? NSNumber
        precondition(rotatedInode != nil && rotatedInode == appendedInode && appended == rotated + Data(line.utf8),
                     "The next entry must append to the same file without another rotation")

        headroomWriter.write(line, synchronize: false)
        headroomWriter.close()
        let reopened = try Data(contentsOf: headroomURL)
        precondition(reopened == appended + Data(line.utf8), "A missing handle must reopen for append")

        let oversizedURL = directory.appendingPathComponent("oversized.log")
        let oversizedWriter = LogFileWriter(
            fileURL: oversizedURL,
            queue: DispatchQueue(label: "Kairos.LogOversizedTests"),
            maxFileSize: limit
        )
        oversizedWriter.write(String(repeating: "x", count: limit * 2) + "\n", synchronize: true)
        oversizedWriter.write("after-rotation\n", synchronize: true)
        oversizedWriter.close()
        let oversizedOutput = try Data(contentsOf: oversizedURL)
        precondition(oversizedOutput.count <= limit, "Oversized entries must remain bounded")
        precondition(String(decoding: oversizedOutput, as: UTF8.self).hasSuffix("after-rotation\n"),
                     "The replacement handle must accept later entries")
        let logAttrs = try FileManager.default.attributesOfItem(atPath: oversizedURL.path)
        precondition((logAttrs[.posixPermissions] as? NSNumber)?.intValue == 0o600,
                     "Log files must keep 0600 permissions after creation and rotation")

        // Symlinked log paths must fail closed without touching the target.
        let targetURL = directory.appendingPathComponent("protected-target.txt")
        try Data("untouched".utf8).write(to: targetURL)
        let symlinkURL = directory.appendingPathComponent("symlink.log")
        try FileManager.default.createSymbolicLink(at: symlinkURL, withDestinationURL: targetURL)
        let symlinkWriter = LogFileWriter(fileURL: symlinkURL, queue: queue, maxFileSize: limit)
        symlinkWriter.write("must-not-write\n", synchronize: true)
        symlinkWriter.close(permanently: true)
        symlinkWriter.write("after-permanent-close\n", synchronize: true)
        queue.sync {}
        let targetContents = try Data(contentsOf: targetURL)
        precondition(targetContents == Data("untouched".utf8),
                     "Symlinked log files must never be written to or chmodded")
        print("Log file rotation checks passed")
    }
}
