import Foundation

public struct ReceiverFrame {
    public let kind: UInt8
    public let format: UInt8
    public let session: UInt16
    public let timestamp: UInt64
    public let data: Data
}

public enum FrameError: Error { case incompleteFrame, invalidLength }

public final class FrameReader {
    private let handle: FileHandle
    public init(_ handle: FileHandle) { self.handle = handle }

    private func read(_ count: Int, allowEOF: Bool = false) throws -> Data? {
        var result = Data()
        while result.count < count {
            guard let chunk = try handle.read(upToCount: count - result.count), !chunk.isEmpty else {
                if allowEOF && result.isEmpty { return nil }
                throw FrameError.incompleteFrame
            }
            result.append(chunk)
        }
        return result
    }

    public func next() throws -> ReceiverFrame? {
        guard let header = try read(16, allowEOF: true) else { return nil }
        let size = header[4..<8].reduce(0) { ($0 << 8) | Int($1) }
        guard size <= 16 * 1024 * 1024 else { throw FrameError.invalidLength }
        let time = header[8..<16].reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
        let session = UInt16(header[2]) << 8 | UInt16(header[3])
        return ReceiverFrame(kind: header[0], format: header[1], session: session, timestamp: time, data: try read(size)!)
    }
}
