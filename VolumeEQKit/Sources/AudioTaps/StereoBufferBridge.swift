import AudioDSP
import CoreAudio

/// Moves audio between Core Audio buffer lists (any number of buffers, interleaved or not) and the
/// processor's non-interleaved stereo scratch buffers. Real-time safe: all memory is pre-allocated.
final class StereoBufferBridge: @unchecked Sendable {
    static let capacity = 4096

    /// Index of the first input buffer to read: the aggregate's input lists the output device's own input streams
    /// (if any) before the tap's.
    let firstInputBuffer: Int
    private let left: UnsafeMutablePointer<Float>
    private let right: UnsafeMutablePointer<Float>

    init(firstInputBuffer: Int) {
        self.firstInputBuffer = firstInputBuffer
        left = .allocate(capacity: Self.capacity)
        left.initialize(repeating: 0, count: Self.capacity)
        right = .allocate(capacity: Self.capacity)
        right.initialize(repeating: 0, count: Self.capacity)
    }

    deinit {
        left.deallocate()
        right.deallocate()
    }

    func render(
        input: UnsafePointer<AudioBufferList>,
        output: UnsafeMutablePointer<AudioBufferList>,
        processor: AudioProcessor,
        writesOutput: Bool = true
    ) {
        let inputs = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
        let outputs = UnsafeMutableAudioBufferListPointer(output)
        // The tap's input decides how much audio there is (writing clamps to each output buffer); without output
        // buffers the meters and the silence watchdog would otherwise see nothing.
        let inputFrames = Self.frameCount(inputs, from: firstInputBuffer)
        let frames = inputFrames > 0 ? inputFrames : Self.frameCount(outputs)
        if !writesOutput {
            // Listen-only: contribute silence to the device, keep metering the input.
            for buffer in outputs where buffer.mData != nil {
                memset(buffer.mData, 0, Int(buffer.mDataByteSize))
            }
        }
        var offset = 0
        while offset < frames {
            let count = min(Self.capacity, frames - offset)
            read(inputs, from: offset, count: count)
            processor.process(left: left, right: right, frameCount: count)
            if writesOutput { write(outputs, at: offset, count: count) }
            offset += count
        }
    }

    private static func frameCount(_ buffers: UnsafeMutableAudioBufferListPointer, from first: Int = 0) -> Int {
        for (index, buffer) in buffers.enumerated() where index >= first && buffer.mNumberChannels > 0 && buffer.mData != nil {
            return Int(buffer.mDataByteSize) / (MemoryLayout<Float>.size * Int(buffer.mNumberChannels))
        }
        return 0
    }

    private func read(_ buffers: UnsafeMutableAudioBufferListPointer, from start: Int, count: Int) {
        left.update(repeating: 0, count: count)
        right.update(repeating: 0, count: count)
        var foundLeft = false, foundRight = false
        var channelBase = 0
        for (index, buffer) in buffers.enumerated() where index >= firstInputBuffer {
            let channels = Int(buffer.mNumberChannels)
            defer { channelBase += channels }
            guard channels > 0, let data = buffer.mData?.assumingMemoryBound(to: Float.self) else { continue }
            let available = Int(buffer.mDataByteSize) / (MemoryLayout<Float>.size * channels) - start
            let frames = min(count, max(0, available))
            for channel in 0..<channels {
                let logical = channelBase + channel
                guard logical == 0 || logical == 1 else { continue }
                let destination = logical == 0 ? left : right
                for frame in 0..<frames {
                    destination[frame] = data[(start + frame) * channels + channel]
                }
                if logical == 0 { foundLeft = true } else { foundRight = true }
            }
        }
        if foundLeft && !foundRight {
            right.update(from: left, count: count) // mono source
        }
    }

    private func write(_ buffers: UnsafeMutableAudioBufferListPointer, at start: Int, count: Int) {
        let totalChannels = buffers.reduce(0) { $0 + Int($1.mNumberChannels) }
        var channelBase = 0
        for buffer in buffers {
            let channels = Int(buffer.mNumberChannels)
            defer { channelBase += channels }
            guard channels > 0, let data = buffer.mData?.assumingMemoryBound(to: Float.self) else { continue }
            let available = Int(buffer.mDataByteSize) / (MemoryLayout<Float>.size * channels) - start
            let frames = min(count, max(0, available))
            for channel in 0..<channels {
                let logical = channelBase + channel
                for frame in 0..<frames {
                    let sample: Float
                    if totalChannels == 1 {
                        sample = 0.5 * (left[frame] + right[frame]) // mono device
                    } else if logical == 0 {
                        sample = left[frame]
                    } else if logical == 1 {
                        sample = right[frame]
                    } else {
                        sample = 0 // surround channels stay silent for a stereo mixdown
                    }
                    data[(start + frame) * channels + channel] = sample
                }
            }
        }
    }
}
