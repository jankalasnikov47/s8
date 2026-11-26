import Foundation
import Darwin

public enum AtomicFile {
    /// Writes `data` to `url` atomically via a sibling temporary file, fsync, and POSIX `rename(2)`.
    public static func write(_ data: Data, to url: URL, permissions: mode_t = 0o644) throws {
        let directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let tempName = ".\(url.lastPathComponent).tmp.\(UUID().uuidString)"
        let tempURL = directory.appendingPathComponent(tempName)

        let fd = open(tempURL.path, O_WRONLY | O_CREAT | O_EXCL, permissions)
        if fd < 0 {
            throw CSubError.ioError("Failed to create temp file at \(tempURL.path): \(String(cString: strerror(errno)))")
        }

        var fdOpen = true
        var cleanupTemp = true
        defer {
            if fdOpen {
                close(fd)
            }
            if cleanupTemp {
                unlink(tempURL.path)
            }
        }

        try data.withUnsafeBytes { rawBuffer in
            guard let baseAddress = rawBuffer.baseAddress else { return }
            var totalWritten = 0
            while totalWritten < rawBuffer.count {
                let written = Darwin.write(fd, baseAddress.advanced(by: totalWritten), rawBuffer.count - totalWritten)
                if written < 0 {
                    if errno == EINTR { continue }
                    throw CSubError.ioError("Write failed for \(tempURL.path): \(String(cString: strerror(errno)))")
                }
                totalWritten += written
            }
        }

        if fsync(fd) != 0 {
            throw CSubError.ioError("fsync failed for \(tempURL.path): \(String(cString: strerror(errno)))")
        }

        fdOpen = false
        if close(fd) != 0 {
            throw CSubError.ioError("close failed for \(tempURL.path): \(String(cString: strerror(errno)))")
        }

        if chmod(tempURL.path, permissions) != 0 {
            throw CSubError.ioError("chmod failed for \(tempURL.path): \(String(cString: strerror(errno)))")
        }

        if rename(tempURL.path, url.path) != 0 {
            throw CSubError.ioError("Atomic rename failed (\(tempURL.path) -> \(url.path)): \(String(cString: strerror(errno)))")
        }
        cleanupTemp = false
    }

    public static func writeString(_ string: String, to url: URL, permissions: mode_t = 0o644) throws {
        guard let data = string.data(using: .utf8) else {
            throw CSubError.ioError("Failed to encode UTF-8 string for \(url.path)")
        }
        try write(data, to: url, permissions: permissions)
    }

    /// Executes `body` while holding an exclusive `flock` on `lockURL`.
    public static func withFileLock<T>(at lockURL: URL, body: () throws -> T) throws -> T {
        let directory = lockURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let fd = open(lockURL.path, O_CREAT | O_RDWR, 0o600)
        if fd < 0 {
            throw CSubError.ioError("Failed to open lock file \(lockURL.path): \(String(cString: strerror(errno)))")
        }
        defer {
            _ = flock(fd, LOCK_UN)
            close(fd)
        }

        while flock(fd, LOCK_EX) != 0 {
            if errno == EINTR { continue }
            throw CSubError.ioError("Failed to acquire lock on \(lockURL.path): \(String(cString: strerror(errno)))")
        }

        return try body()
    }
}
