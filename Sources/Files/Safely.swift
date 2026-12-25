import CFiles
import Foundation

/// Writing a file so that at every moment there is a whole one: the old until the new is complete and on the disk.
public enum Safely {
    public final class Out {
        private let fd: Int32
        fileprivate init(fd: Int32) { self.fd = fd }

        public func write(_ bytes: UnsafeRawBufferPointer) throws {
            var at = 0
            while at < bytes.count {
                let n = Darwin.write(fd, bytes.baseAddress! + at, min(bytes.count - at, 1 << 26))
                if n < 0 { if errno == EINTR { continue }; throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
                at += n
            }
        }

        public func write(_ data: Data) throws { try data.withUnsafeBytes { try write($0) } }
        func seek(_ place: Int) throws { if lseek(fd, off_t(place), SEEK_SET) < 0 { throw POSIXError(.EIO) } }
    }

    public static func write(_ file: URL, _ fill: (Out) throws -> Void) throws {
        let part = file.path + ".part"
        let fd = open(part, O_WRONLY | O_CREAT | O_TRUNC, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        do {
            defer { close(fd) }
            try fill(Out(fd: fd))
            // What is written stays before the rename, also if the power goes.
            if fcntl(fd, F_BARRIERFSYNC) != 0, fsync(fd) != 0 { throw POSIXError(.EIO) }
        } catch {
            unlink(part)
            throw error
        }
        if rename(part, file.path) != 0 {
            let error = POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            unlink(part)
            throw error
        }
    }
}

/// CRC-32C, by the processor's own instruction.
public enum Checksum {
    public static func of(_ data: Data) -> UInt32 { data.withUnsafeBytes { files_sum(0, $0.baseAddress, $0.count) } }
}
