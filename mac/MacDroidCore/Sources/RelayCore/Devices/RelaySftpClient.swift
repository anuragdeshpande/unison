import Darwin
import Foundation

/// Single entry returned by listing a directory on the phone's `ScopedSftpServer`.
public struct SftpRemoteEntry: Codable, Equatable, Identifiable, Sendable {
    public var id: String { path }
    public let name: String
    public let path: String
    public let isDirectory: Bool
    public let size: Int64

    public init(name: String, path: String, isDirectory: Bool, size: Int64) {
        self.name = name
        self.path = path
        self.isDirectory = isDirectory
        self.size = size
    }
}

public enum RelaySftpError: Error, Equatable, LocalizedError, Sendable {
    case connectionFailed(String)
    case protocolError(String)
    case remoteStatus(Int, String)

    public var errorDescription: String? {
        switch self {
        case .connectionFailed(let msg): return "SFTP connection failed: \(msg)"
        case .protocolError(let msg): return "SFTP protocol error: \(msg)"
        case .remoteStatus(_, let msg): return msg
        }
    }
}

/// Pure binary SFTP v3 frame encoder/decoder talking to Android's `ScopedSftpServer`.
public enum RelaySftpClient {
    private static let sshFxpInit: UInt8 = 1
    private static let sshFxpOpen: UInt8 = 3
    private static let sshFxpClose: UInt8 = 4
    private static let sshFxpRead: UInt8 = 5
    private static let sshFxpWrite: UInt8 = 6
    private static let sshFxpOpendir: UInt8 = 11
    private static let sshFxpReaddir: UInt8 = 12
    private static let sshFxpRemove: UInt8 = 13
    private static let sshFxpStatus: UInt8 = 101
    private static let sshFxpHandle: UInt8 = 102
    private static let sshFxpData: UInt8 = 103
    private static let sshFxpName: UInt8 = 104
    private static let sshFxeOk: Int = 0
    private static let sshFxeEof: Int = 1
    private static let sshFxfRead: UInt32 = 0x0000_0001
    private static let sshFxfWrite: UInt32 = 0x0000_0002
    private static let sshFxfCreat: UInt32 = 0x0000_0008
    private static let sshFxfTrunc: UInt32 = 0x0000_0010

    public static func listDirectory(host: String, port: Int, path: String) async throws -> [SftpRemoteEntry] {
        try await runSession(host: host, port: port) { fd in
            try sendInit(fd: fd)
            let normalized = normalizeRemotePath(path)
            let handle = try openDir(fd: fd, path: normalized, reqId: 2)
            defer { try? closeHandle(fd: fd, handle: handle, reqId: 99) }

            var allEntries: [SftpRemoteEntry] = []
            var reqId: UInt32 = 3
            while true {
                let batch = try readDirBatch(fd: fd, handle: handle, dirPath: normalized, reqId: reqId)
                reqId += 1
                guard !batch.isEmpty else { break }
                allEntries.append(contentsOf: batch)
            }
            return allEntries.sorted { lhs, rhs in
                if lhs.isDirectory != rhs.isDirectory { return lhs.isDirectory }
                return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
            }
        }
    }

    public static func downloadFile(host: String, port: Int, remotePath: String, to destinationDirectory: URL) async throws -> URL {
        try await runSession(host: host, port: port) { fd in
            try sendInit(fd: fd)
            let normalized = normalizeRemotePath(remotePath)
            let handle = try openFileForRead(fd: fd, path: normalized, reqId: 2)
            defer { try? closeHandle(fd: fd, handle: handle, reqId: 9999) }

            let fm = FileManager.default
            try fm.createDirectory(at: destinationDirectory, withIntermediateDirectories: true)
            let fileName = URL(fileURLWithPath: normalized).lastPathComponent.isEmpty ? "downloaded" : URL(fileURLWithPath: normalized).lastPathComponent
            let destURL = uniqueDestinationURL(in: destinationDirectory, fileName: fileName)
            fm.createFile(atPath: destURL.path(percentEncoded: false), contents: nil)
            let fileHandle = try FileHandle(forWritingTo: destURL)
            defer { try? fileHandle.close() }

            var offset: UInt64 = 0
            var reqId: UInt32 = 3
            let chunkSize: UInt32 = 128 * 1024
            while true {
                let data = try readChunk(fd: fd, handle: handle, offset: offset, length: chunkSize, reqId: reqId)
                reqId += 1
                guard let data, !data.isEmpty else { break }
                fileHandle.write(data)
                offset += UInt64(data.count)
            }
            return destURL
        }
    }

    public static func uploadFile(host: String, port: Int, localURL: URL, remoteDirectory: String) async throws -> String {
        let data = try Data(contentsOf: localURL)
        return try await runSession(host: host, port: port) { fd in
            try sendInit(fd: fd)
            let normDir = normalizeRemotePath(remoteDirectory)
            let remotePath = normDir == "/" ? "/\(localURL.lastPathComponent)" : "\(normDir)/\(localURL.lastPathComponent)"
            let handle = try openFileForWrite(fd: fd, path: remotePath, reqId: 2)
            defer { try? closeHandle(fd: fd, handle: handle, reqId: 9999) }

            var offset: UInt64 = 0
            var reqId: UInt32 = 3
            let chunkSize = 128 * 1024
            while Int(offset) < data.count {
                let start = Int(offset)
                let end = min(start + chunkSize, data.count)
                try writeChunk(fd: fd, handle: handle, offset: offset, data: data[start..<end], reqId: reqId)
                reqId += 1
                offset = UInt64(end)
            }
            return remotePath
        }
    }

    public static func removeFile(host: String, port: Int, remotePath: String) async throws {
        try await runSession(host: host, port: port) { fd in
            try sendInit(fd: fd)
            let normalized = normalizeRemotePath(remotePath)
            var payload = Data([sshFxpRemove])
            appendUInt32(&payload, 2)
            appendString(&payload, normalized)
            try writeFrame(fd: fd, payload: payload)
            try expectStatusOK(fd: fd)
        }
    }

    public static func normalizeRemotePath(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed == "/" { return "/" }
        let parts = trimmed.split(separator: "/").filter { $0 != "." && $0 != ".." }
        return parts.isEmpty ? "/" : "/" + parts.joined(separator: "/")
    }

    public static func parentRemotePath(_ path: String) -> String {
        let norm = normalizeRemotePath(path)
        if norm == "/" { return "/" }
        var comps = norm.split(separator: "/").map(String.init)
        if comps.count <= 1 { return "/" }
        comps.removeLast()
        return "/" + comps.joined(separator: "/")
    }

    // MARK: - Socket Session & Framing

    private static func runSession<T: Sendable>(
        host: String,
        port: Int,
        _ work: @escaping @Sendable (Int32) throws -> T
    ) async throws -> T {
        try await Task.detached(priority: .userInitiated) {
            let fd = try connectTCP(host: host, port: port)
            defer { Darwin.close(fd) }
            return try work(fd)
        }.value
    }

    private static func connectTCP(host: String, port: Int) throws -> Int32 {
        var hints = addrinfo(
            ai_flags: 0,
            ai_family: AF_UNSPEC,
            ai_socktype: SOCK_STREAM,
            ai_protocol: IPPROTO_TCP,
            ai_addrlen: 0,
            ai_canonname: nil,
            ai_addr: nil,
            ai_next: nil
        )
        var res: UnsafeMutablePointer<addrinfo>?
        let status = getaddrinfo(host, String(port), &hints, &res)
        guard status == 0, let first = res else {
            throw RelaySftpError.connectionFailed(String(cString: gai_strerror(status)))
        }
        defer { freeaddrinfo(res) }

        let fd = Darwin.socket(first.pointee.ai_family, first.pointee.ai_socktype, first.pointee.ai_protocol)
        guard fd >= 0 else {
            throw RelaySftpError.connectionFailed("Unable to allocate socket")
        }
        var timeout = timeval(tv_sec: 5, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))

        if Darwin.connect(fd, first.pointee.ai_addr, first.pointee.ai_addrlen) != 0 {
            let err = String(cString: strerror(errno))
            Darwin.close(fd)
            throw RelaySftpError.connectionFailed(err)
        }
        return fd
    }

    private static func sendInit(fd: Int32) throws {
        var payload = Data([sshFxpInit])
        appendUInt32(&payload, 3)
        try writeFrame(fd: fd, payload: payload)
        let response = try readFrame(fd: fd)
        guard response.first == 2 else {
            throw RelaySftpError.protocolError("Unexpected INIT response")
        }
    }

    private static func openDir(fd: Int32, path: String, reqId: UInt32) throws -> String {
        var payload = Data([sshFxpOpendir])
        appendUInt32(&payload, reqId)
        appendString(&payload, path)
        try writeFrame(fd: fd, payload: payload)
        return try expectHandle(fd: fd)
    }

    private static func openFileForRead(fd: Int32, path: String, reqId: UInt32) throws -> String {
        var payload = Data([sshFxpOpen])
        appendUInt32(&payload, reqId)
        appendString(&payload, path)
        appendUInt32(&payload, sshFxfRead)
        appendUInt32(&payload, 0) // attrs flags = 0
        try writeFrame(fd: fd, payload: payload)
        return try expectHandle(fd: fd)
    }

    private static func openFileForWrite(fd: Int32, path: String, reqId: UInt32) throws -> String {
        var payload = Data([sshFxpOpen])
        appendUInt32(&payload, reqId)
        appendString(&payload, path)
        appendUInt32(&payload, sshFxfWrite | sshFxfCreat | sshFxfTrunc)
        appendUInt32(&payload, 0)
        try writeFrame(fd: fd, payload: payload)
        return try expectHandle(fd: fd)
    }

    private static func writeChunk(fd: Int32, handle: String, offset: UInt64, data: Data.SubSequence, reqId: UInt32) throws {
        var payload = Data([sshFxpWrite])
        appendUInt32(&payload, reqId)
        appendString(&payload, handle)
        appendUInt64(&payload, offset)
        appendUInt32(&payload, UInt32(data.count))
        payload.append(contentsOf: data)
        try writeFrame(fd: fd, payload: payload)
        try expectStatusOK(fd: fd)
    }

    private static func expectStatusOK(fd: Int32) throws {
        let resp = try readFrame(fd: fd)
        guard !resp.isEmpty, resp[0] == sshFxpStatus else {
            throw RelaySftpError.protocolError("Expected STATUS response")
        }
        var idx = 1
        _ = try readUInt32(resp, at: &idx)
        let (code, msg) = try readStatusTail(resp, at: &idx)
        guard code == sshFxeOk else {
            throw RelaySftpError.remoteStatus(code, msg)
        }
    }

    private static func readDirBatch(fd: Int32, handle: String, dirPath: String, reqId: UInt32) throws -> [SftpRemoteEntry] {
        var payload = Data([sshFxpReaddir])
        appendUInt32(&payload, reqId)
        appendString(&payload, handle)
        try writeFrame(fd: fd, payload: payload)

        let resp = try readFrame(fd: fd)
        guard !resp.isEmpty else { throw RelaySftpError.protocolError("Empty READDIR response") }
        var idx = 1
        _ = try readUInt32(resp, at: &idx) // reqId

        if resp[0] == sshFxpStatus {
            let (code, msg) = try readStatusTail(resp, at: &idx)
            if code == sshFxeEof { return [] }
            throw RelaySftpError.remoteStatus(code, msg)
        }
        guard resp[0] == sshFxpName else {
            throw RelaySftpError.protocolError("Expected NAME/STATUS response")
        }

        let count = Int(try readUInt32(resp, at: &idx))
        var result: [SftpRemoteEntry] = []
        result.reserveCapacity(count)
        let prefix = (dirPath == "/") ? "" : dirPath
        for _ in 0..<count {
            let shortName = try readString(resp, at: &idx)
            _ = try readString(resp, at: &idx) // longName
            let flags = try readUInt32(resp, at: &idx)
            var size: Int64 = 0
            var permissions: UInt32 = 0
            if (flags & 0x01) != 0 { size = Int64(bitPattern: try readUInt64(resp, at: &idx)) }
            if (flags & 0x02) != 0 { _ = try readUInt32(resp, at: &idx); _ = try readUInt32(resp, at: &idx) }
            if (flags & 0x04) != 0 { permissions = try readUInt32(resp, at: &idx) }
            if (flags & 0x08) != 0 { _ = try readUInt32(resp, at: &idx); _ = try readUInt32(resp, at: &idx) }
            guard shortName != ".", shortName != ".." else { continue }
            let isDir = (permissions & 0x4000) != 0
            result.append(SftpRemoteEntry(
                name: shortName,
                path: "\(prefix)/\(shortName)",
                isDirectory: isDir,
                size: size
            ))
        }
        return result
    }

    private static func readChunk(fd: Int32, handle: String, offset: UInt64, length: UInt32, reqId: UInt32) throws -> Data? {
        var payload = Data([sshFxpRead])
        appendUInt32(&payload, reqId)
        appendString(&payload, handle)
        appendUInt64(&payload, offset)
        appendUInt32(&payload, length)
        try writeFrame(fd: fd, payload: payload)

        let resp = try readFrame(fd: fd)
        guard !resp.isEmpty else { throw RelaySftpError.protocolError("Empty READ response") }
        var idx = 1
        _ = try readUInt32(resp, at: &idx)
        if resp[0] == sshFxpStatus {
            let (code, msg) = try readStatusTail(resp, at: &idx)
            if code == sshFxeEof { return nil }
            throw RelaySftpError.remoteStatus(code, msg)
        }
        guard resp[0] == sshFxpData else {
            throw RelaySftpError.protocolError("Expected DATA/STATUS response")
        }
        return try readBytes(resp, at: &idx)
    }

    private static func closeHandle(fd: Int32, handle: String, reqId: UInt32) throws {
        var payload = Data([sshFxpClose])
        appendUInt32(&payload, reqId)
        appendString(&payload, handle)
        try writeFrame(fd: fd, payload: payload)
        _ = try? readFrame(fd: fd)
    }

    private static func expectHandle(fd: Int32) throws -> String {
        let resp = try readFrame(fd: fd)
        guard !resp.isEmpty else { throw RelaySftpError.protocolError("Empty handle response") }
        var idx = 1
        _ = try readUInt32(resp, at: &idx)
        if resp[0] == sshFxpStatus {
            let (code, msg) = try readStatusTail(resp, at: &idx)
            throw RelaySftpError.remoteStatus(code, msg)
        }
        guard resp[0] == sshFxpHandle else {
            throw RelaySftpError.protocolError("Expected HANDLE packet")
        }
        return try readString(resp, at: &idx)
    }

    private static func readStatusTail(_ data: Data, at idx: inout Int) throws -> (Int, String) {
        let code = Int(try readUInt32(data, at: &idx))
        let msg = (try? readString(data, at: &idx)) ?? "Status \(code)"
        return (code, msg)
    }

    private static func writeFrame(fd: Int32, payload: Data) throws {
        var packet = Data()
        appendUInt32(&packet, UInt32(payload.count))
        packet.append(payload)
        try packet.withUnsafeBytes { buf in
            guard let base = buf.baseAddress else { return }
            var sent = 0
            while sent < packet.count {
                let n = Darwin.send(fd, base.advanced(by: sent), packet.count - sent, 0)
                if n <= 0 { throw RelaySftpError.connectionFailed("Write failed") }
                sent += n
            }
        }
    }

    private static func readFrame(fd: Int32) throws -> Data {
        let header = try readExact(fd: fd, count: 4)
        var idx = 0
        let length = Int(try readUInt32(header, at: &idx))
        guard length > 0, length <= 16 * 1024 * 1024 else {
            throw RelaySftpError.protocolError("Invalid packet length \(length)")
        }
        return try readExact(fd: fd, count: length)
    }

    private static func readExact(fd: Int32, count: Int) throws -> Data {
        var buffer = Data(count: count)
        var received = 0
        try buffer.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress else { return }
            while received < count {
                let n = Darwin.recv(fd, base.advanced(by: received), count - received, 0)
                if n <= 0 { throw RelaySftpError.connectionFailed("Socket closed or timed out") }
                received += n
            }
        }
        return buffer
    }

    private static func appendUInt32(_ data: inout Data, _ v: UInt32) {
        var be = v.bigEndian
        withUnsafeBytes(of: &be) { data.append(contentsOf: $0) }
    }

    private static func appendUInt64(_ data: inout Data, _ v: UInt64) {
        var be = v.bigEndian
        withUnsafeBytes(of: &be) { data.append(contentsOf: $0) }
    }

    private static func appendString(_ data: inout Data, _ s: String) {
        let utf8 = Data(s.utf8)
        appendUInt32(&data, UInt32(utf8.count))
        data.append(utf8)
    }

    private static func readUInt32(_ data: Data, at idx: inout Int) throws -> UInt32 {
        guard idx + 4 <= data.count else { throw RelaySftpError.protocolError("Truncated UInt32") }
        let val = data[idx..<(idx + 4)].reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        idx += 4
        return val
    }

    private static func readUInt64(_ data: Data, at idx: inout Int) throws -> UInt64 {
        guard idx + 8 <= data.count else { throw RelaySftpError.protocolError("Truncated UInt64") }
        let val = data[idx..<(idx + 8)].reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
        idx += 8
        return val
    }

    private static func readBytes(_ data: Data, at idx: inout Int) throws -> Data {
        let len = Int(try readUInt32(data, at: &idx))
        guard len >= 0, idx + len <= data.count else { throw RelaySftpError.protocolError("Truncated byte field") }
        let slice = Data(data[idx..<(idx + len)])
        idx += len
        return slice
    }

    private static func readString(_ data: Data, at idx: inout Int) throws -> String {
        let bytes = try readBytes(data, at: &idx)
        return String(decoding: bytes, as: UTF8.self)
    }

    private static func uniqueDestinationURL(in dir: URL, fileName: String) -> URL {
        let fm = FileManager.default
        let candidate = dir.appending(path: fileName)
        if !fm.fileExists(atPath: candidate.path(percentEncoded: false)) {
            return candidate
        }
        let stem = candidate.deletingPathExtension().lastPathComponent
        let ext = candidate.pathExtension
        for n in 2...999 {
            let altName = ext.isEmpty ? "\(stem) (\(n))" : "\(stem) (\(n)).\(ext)"
            let alt = dir.appending(path: altName)
            if !fm.fileExists(atPath: alt.path(percentEncoded: false)) {
                return alt
            }
        }
        return dir.appending(path: "\(UUID().uuidString)-\(fileName)")
    }
}
