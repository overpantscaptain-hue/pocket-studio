import AudioToolbox
import AVFoundation
import StudioCore

/// The step between the microphone and your headphones that puts what you play through the selected track's effects.
/// It works on the sound as it passes, so it adds no delay.
final class LiveEffectsUnit: AUAudioUnit, @unchecked Sendable {
    static let effects = LiveEffects()

    private static let kind = AudioComponentDescription(
        componentType: kAudioUnitType_Effect, componentSubType: 0x7073_6678, componentManufacturer: 0x506B_5374, componentFlags: 0, componentFlagsMask: 0)
    private static let registration: Void = AUAudioUnit.registerSubclass(LiveEffectsUnit.self, as: kind, name: "Pocket Studio: Live effects", version: 1)

    static func makeNode() -> AVAudioUnitEffect {
        _ = registration
        return AVAudioUnitEffect(audioComponentDescription: kind)
    }

    /// Somewhere for the sound coming in to land, for when whoever asks has no room of their own.
    private final class Room: @unchecked Sendable {
        static let frames = 8192
        let list = AudioBufferList.allocate(maximumBuffers: 2)
        let samples = UnsafeMutablePointer<Float>.allocate(capacity: frames * 2)
        init() { samples.initialize(repeating: 0, count: Self.frames * 2) }
        deinit { free(list.unsafeMutablePointer); samples.deallocate() }
    }

    private let room = Room()
    private let input: AUAudioUnitBus
    private let output: AUAudioUnitBus
    private lazy var inputs = AUAudioUnitBusArray(audioUnit: self, busType: .input, busses: [input])
    private lazy var outputs = AUAudioUnitBusArray(audioUnit: self, busType: .output, busses: [output])

    override init(componentDescription: AudioComponentDescription, options: AudioComponentInstantiationOptions = []) throws {
        let format = AVAudioFormat(standardFormatWithSampleRate: studioSampleRate, channels: 2)!
        input = try AUAudioUnitBus(format: format)
        output = try AUAudioUnitBus(format: format)
        try super.init(componentDescription: componentDescription, options: options)
        maximumFramesToRender = 4096
    }

    override var inputBusses: AUAudioUnitBusArray { inputs }
    override var outputBusses: AUAudioUnitBusArray { outputs }

    override var internalRenderBlock: AUInternalRenderBlock {
        let room = room, effects = Self.effects
        return { _, time, count, _, out, _, pull in
            let n = Int(count), bytes = count * UInt32(MemoryLayout<Float>.stride)
            guard let pull else { return kAudioUnitErr_NoConnection }
            guard n <= Room.frames else { return kAudioUnitErr_TooManyFramesToProcess }
            for i in 0..<2 { room.list[i] = AudioBuffer(mNumberChannels: 1, mDataByteSize: bytes, mData: room.samples + i * Room.frames) }
            var flags = AudioUnitRenderActionFlags()
            let status = pull(&flags, time, count, 0, room.list.unsafeMutablePointer)
            guard status == noErr else { return status }
            let buffers = UnsafeMutableAudioBufferListPointer(out)
            guard buffers.count == 2 else { return kAudioUnitErr_FormatNotSupported }
            for i in 0..<2 {
                if let to = buffers[i].mData, let from = room.list[i].mData, to != from { memcpy(to, from, Int(bytes)) } else { buffers[i].mData = room.list[i].mData }
                buffers[i].mDataByteSize = bytes
            }
            guard let left = buffers[0].mData?.assumingMemoryBound(to: Float.self), let right = buffers[1].mData?.assumingMemoryBound(to: Float.self) else { return noErr }
            effects.process(left, right, frames: n)
            return noErr
        }
    }
}
