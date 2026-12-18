import Foundation

/// 将 16 kHz Int16 单声道音频样本按固定帧长（默认 1600 样本 = 100 ms = 3200 字节小端）切帧。
public struct PCMFramer {
    public let frameSamples: Int
    private var buffer: [Int16] = []

    public var bufferedSamples: Int { buffer.count }

    public init(frame: Int = 1600) {
        precondition(frame > 0, "frame must be positive")
        self.frameSamples = frame
        self.buffer.reserveCapacity(frame * 2)
    }

    public mutating func push(_ samples: [Int16]) -> [Data] {
        guard !samples.isEmpty else { return [] }
        buffer.append(contentsOf: samples)

        var frames: [Data] = []
        var offset = 0
        while buffer.count - offset >= frameSamples {
            let slice = buffer[offset..<(offset + frameSamples)].map { $0.littleEndian }
            let frameData = slice.withUnsafeBufferPointer { Data(buffer: $0) }
            frames.append(frameData)
            offset += frameSamples
        }
        if offset > 0 {
            buffer.removeFirst(offset)
        }
        return frames
    }

    public mutating func reset() {
        buffer.removeAll(keepingCapacity: true)
    }
}
