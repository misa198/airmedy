import AVFoundation
import AudioToolbox
import Synchronization

/// Width shared between the control side and the widener's render block.
nonisolated final class StereoWidthControl: Sendable {
    private let bits = Atomic<UInt32>(Float(1).bitPattern)
    /// 1.0 = neutral, 0.0 = mono, up to 2.0 = wider.
    var width: Float {
        get { Float(bitPattern: bits.load(ordering: .relaxed)) }
        set { bits.store(newValue.bitPattern, ordering: .relaxed) }
    }
}

/// In-process mid/side stereo-width effect (M=(L+R)/2, S=(L-R)/2*width, L'=M+S,
/// R'=M-S). Width 1.0 is the identity transform, so the node stays permanently
/// in the master chain at the default.
nonisolated final class StereoWidenerUnit: AUAudioUnit {
    static let componentDescription = AudioComponentDescription(
        componentType: kAudioUnitType_Effect, componentSubType: fourCharCode("awdn"),
        componentManufacturer: fourCharCode("Amdy"), componentFlags: 0, componentFlagsMask: 0)

    let control = StereoWidthControl()
    private var inputs: AUAudioUnitBusArray?
    private var outputs: AUAudioUnitBusArray?

    override init(componentDescription: AudioComponentDescription,
                  options: AudioComponentInstantiationOptions = []) throws {
        try super.init(componentDescription: componentDescription, options: options)
        guard let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2) else {
            throw PlaybackError.audioUnavailable
        }
        inputs = AUAudioUnitBusArray(audioUnit: self, busType: .input, busses: [try AUAudioUnitBus(format: format)])
        outputs = AUAudioUnitBusArray(audioUnit: self, busType: .output, busses: [try AUAudioUnitBus(format: format)])
    }

    override var inputBusses: AUAudioUnitBusArray { inputs ?? super.inputBusses }
    override var outputBusses: AUAudioUnitBusArray { outputs ?? super.outputBusses }

    override var internalRenderBlock: AUInternalRenderBlock {
        // The unit owns the control and outlives its render block; capturing it
        // unowned(unsafe) keeps reference counting off the render thread.
        unowned(unsafe) let widthControl = self.control
        return { _, timestamp, frameCount, _, outputData, _, pullInputBlock in
            guard let pullInputBlock else { return kAudioUnitErr_NoConnection }
            var flags = AudioUnitRenderActionFlags()
            let status = pullInputBlock(&flags, timestamp, frameCount, 0, outputData)
            guard status == noErr else { return status }
            let buffers = UnsafeMutableAudioBufferListPointer(outputData)
            guard buffers.count >= 2,
                  let left = buffers[0].mData?.assumingMemoryBound(to: Float.self),
                  let right = buffers[1].mData?.assumingMemoryBound(to: Float.self) else { return noErr }
            let width = widthControl.width
            guard width != 1 else { return noErr }
            for index in 0..<Int(frameCount) {
                let mid = 0.5 * (left[index] + right[index])
                let side = 0.5 * (left[index] - right[index]) * width
                left[index] = mid + side
                right[index] = mid - side
            }
            return noErr
        }
    }

    private static let registration: Void = {
        var description = componentDescription
        description.componentFlags = AudioComponentFlags.sandboxSafe.rawValue
        AUAudioUnit.registerSubclass(StereoWidenerUnit.self, as: description,
                                     name: "Airmedy: Stereo Widener", version: 1)
    }()

    /// Instantiates the widener in process; nil when the system rejects it, in
    /// which case the master chain runs without width control.
    static func makeNode() async -> (node: AVAudioUnitEffect, control: StereoWidthControl)? {
        _ = registration
        guard let unit = try? await AVAudioUnit.instantiate(with: componentDescription, options: .loadInProcess),
              let effect = unit as? AVAudioUnitEffect else { return nil }
        let widener: StereoWidenerUnit?
        if #available(macOS 27.0, *) {
            widener = effect.withAUAudioUnit { $0 as? StereoWidenerUnit }
        } else {
            widener = effect.auAudioUnit as? StereoWidenerUnit
        }
        guard let widener else { return nil }
        return (effect, widener.control)
    }
}

nonisolated private func fourCharCode(_ text: String) -> FourCharCode {
    text.utf8.prefix(4).reduce(0) { $0 << 8 | FourCharCode($1) }
}
