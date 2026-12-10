import AudioDevices
import AudioDSP
import CoreAudio
import Testing
@testable import AudioTaps

/// Taps on devices with more than two channels (audio interfaces, HDMI surround).
@Suite struct MultichannelTests {
    /// Interleaved buffers, one per entry: `frames` samples of each channel's constant value.
    final class Buffers {
        let list: UnsafeMutableAudioBufferListPointer
        private let frames = 64
        private var storage: [UnsafeMutablePointer<Float>] = []

        init(_ buffers: [[Float]]) {
            list = AudioBufferList.allocate(maximumBuffers: buffers.count)
            for (index, channels) in buffers.enumerated() {
                let data = UnsafeMutablePointer<Float>.allocate(capacity: frames * channels.count)
                for frame in 0..<frames {
                    for (channel, value) in channels.enumerated() { data[frame * channels.count + channel] = value }
                }
                storage.append(data)
                list[index] = AudioBuffer(
                    mNumberChannels: UInt32(channels.count),
                    mDataByteSize: UInt32(frames * channels.count * MemoryLayout<Float>.size), mData: data
                )
            }
        }

        deinit {
            storage.forEach { $0.deallocate() }
            free(list.unsafeMutablePointer)
        }

        /// The last frame, all buffers' channels in a row.
        var lastFrame: [Float] {
            list.flatMap { buffer -> [Float] in
                let channels = Int(buffer.mNumberChannels)
                let data = buffer.mData!.assumingMemoryBound(to: Float.self)
                return (0..<channels).map { data[(frames - 1) * channels + $0] }
            }
        }
    }

    func render(_ input: [[Float]], outputs: Int, bridge: StereoBufferBridge) -> [Float] {
        let source = Buffers(input)
        let destination = Buffers([[Float](repeating: 9, count: outputs)])
        bridge.render(input: source.list.unsafePointer, output: destination.list.unsafeMutablePointer, processor: AudioProcessor())
        return destination.lastFrame
    }

    func isClose(_ a: [Float], _ b: [Float]) -> Bool {
        a.count == b.count && zip(a, b).allSatisfy { abs($0 - $1) < 0.0005 }
    }

    /// The bug: stereo on an 8-channel interface came out at a quarter of its level.
    @Test func stereoOnAnEightChannelDeviceKeepsItsLevel() {
        let output = render([[0.2, 0.1, 0, 0, 0, 0, 0, 0]], outputs: 8, bridge: StereoBufferBridge(firstInputBuffer: 0))
        #expect(isClose(output, [0.2, 0.1, 0, 0, 0, 0, 0, 0]))
    }

    @Test func theDevicesOwnInputsAreNotHeard() {
        let microphones: [Float] = [0.5, 0.5, 0.5, 0.5]
        let output = render([microphones, [0.2, 0.1, 0, 0]], outputs: 4, bridge: StereoBufferBridge(firstInputBuffer: 1))
        #expect(isClose(output, [0.2, 0.1, 0, 0]))
    }

    /// For example the center channel of a film: it must not disappear.
    @Test func otherChannelsAreMixedIntoBothSides() {
        let output = render([[0.2, 0.1, 0.1, 0, 0, 0]], outputs: 2, bridge: StereoBufferBridge(firstInputBuffer: 0))
        #expect(isClose(output, [0.2707, 0.1707]))
    }

    @Test func stereoStaysOnTheChannelsTheDeviceUsesForIt() {
        let pair = StereoChannels(left: 2, right: 3)
        let bridge = StereoBufferBridge(firstInputBuffer: 0, inputChannels: pair, outputChannels: pair)
        #expect(isClose(render([[0, 0, 0.2, 0.1]], outputs: 4, bridge: bridge), [0, 0, 0.2, 0.1]))
    }

    /// A stereo mixdown has only two channels, wherever the device plays them.
    @Test func aStereoTapIsReadFromItsFirstTwoChannels() {
        let pair = StereoChannels(left: 2, right: 3)
        let bridge = StereoBufferBridge(firstInputBuffer: 0, inputChannels: pair, outputChannels: pair)
        #expect(isClose(render([[0.2, 0.1]], outputs: 4, bridge: bridge), [0, 0, 0.2, 0.1]))
        #expect(isClose(render([[0.2, 0.1]], outputs: 2, bridge: bridge), [0.2, 0.1]))
    }

    @Test func aMonoTapPlaysOnBothSides() {
        #expect(isClose(render([[0.2]], outputs: 2, bridge: StereoBufferBridge(firstInputBuffer: 0)), [0.2, 0.2]))
    }

    // MARK: Which tap an app gets

    func source(playingTo devices: [AudioObjectID], channels: Int) -> String? {
        let process = AudioProcess(id: 10, pid: 1, bundleID: "a", isRunningOutput: !devices.isEmpty, outputDeviceIDs: devices)
        let app = AudioApp(bundleID: "a", name: "A", pid: 1, processes: [process])
        return app.multichannelSource(defaultOutput: 7, uid: "interface", channelCount: channels)
    }

    @Test func onlyMultichannelOutputsNeedTheirOwnFormat() {
        #expect(source(playingTo: [7], channels: 8) == "interface")
        #expect(source(playingTo: [7], channels: 2) == nil)
    }

    @Test func aPausedAppIsExpectedOnTheDefaultOutput() {
        #expect(source(playingTo: [], channels: 8) == "interface")
    }

    /// Also while it is still on its way to a new default output.
    @Test func anAppOnAnotherDeviceIsFollowedWhereverItPlays() {
        #expect(source(playingTo: [8], channels: 8) == nil)
        #expect(source(playingTo: [7, 8], channels: 8) == nil)
    }
}
