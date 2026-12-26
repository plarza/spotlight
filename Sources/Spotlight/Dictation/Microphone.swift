import Accelerate
import AVFoundation
import CoreAudio
import Synchronization

/// Hears while it is asked to: 16,000 samples a second from the microphone chosen, kept only in memory.
nonisolated final class Microphone: Sendable {
    private struct Heard { var samples: [Float] = [], levels: [Float] = [] }
    private let heard = Mutex(Heard())
    private nonisolated(unsafe) var engine: AVAudioEngine?
    private let queue = DispatchQueue(label: "microphone", qos: .userInteractive)

    /// The last of it, however long it was held: sixteen minutes.
    private static let most = Int(Speech.rate) * 1024

    func start(_ device: String) async -> Bool {
        await withCheckedContinuation { done in queue.async { done.resume(returning: self.begin(device)) } }
    }

    private func begin(_ device: String) -> Bool {
        heard.withLock { $0 = Heard() }
        let engine = AVAudioEngine(), input = engine.inputNode
        if var id = Self.all.first(where: { $0.uid == device })?.id, let unit = input.audioUnit {
            AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &id, UInt32(MemoryLayout<AudioDeviceID>.size))
        }
        let from = input.outputFormat(forBus: 0)
        guard from.sampleRate > 0, from.channelCount > 0, let to = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Speech.rate, channels: 1, interleaved: false),
              let converter = AVAudioConverter(from: from, to: to) else { return false }
        input.installTap(onBus: 0, bufferSize: 1024, format: from) { [weak self] buffer, _ in
            guard let self, let out = AVAudioPCMBuffer(pcmFormat: to, frameCapacity: AVAudioFrameCount(Double(buffer.frameLength) * Speech.rate / from.sampleRate) + 32) else { return }
            nonisolated(unsafe) var given = false
            nonisolated(unsafe) let buffer = buffer
            converter.convert(to: out, error: nil) { _, status in
                if given { status.pointee = .noDataNow; return nil }
                given = true; status.pointee = .haveData; return buffer
            }
            guard out.frameLength > 0, let data = out.floatChannelData?[0] else { return }
            let new = UnsafeBufferPointer(start: data, count: Int(out.frameLength)), level = vDSP.rootMeanSquare(new)
            heard.withLock { heard in
                heard.samples.append(contentsOf: new)
                if heard.samples.count > Self.most { heard.samples.removeFirst(heard.samples.count - Self.most) }
                heard.levels.append(level)
            }
        }
        do { try engine.start() } catch { return false }
        self.engine = engine
        return true
    }

    func stop() async {
        await withCheckedContinuation { done in
            queue.async {
                self.engine?.inputNode.removeTap(onBus: 0)
                self.engine?.stop(); self.engine = nil
                done.resume()
            }
        }
    }

    var samples: [Float] { heard.withLock { $0.samples } }
    /// How loud it was lately, 0 to 1, oldest first.
    func levels(_ count: Int) -> [Float] {
        let last = heard.withLock { Array($0.levels.suffix(count)) }
        // From a whisper to a raised voice, in decibels.
        return Array(repeating: 0, count: count - last.count) + last.map { min(max((20 * log10(max($0, 1e-6)) + 54) / 42, 0), 1) }
    }

    // MARK: Which

    struct Device: Sendable { let id: AudioDeviceID, uid: String, name: String }

    static var all: [Device] {
        func value<T>(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal, _ start: T) -> T? {
            var address = AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain), size = UInt32(MemoryLayout<T>.size), out = start
            return AudioObjectGetPropertyData(id, &address, 0, nil, &size, &out) == noErr ? out : nil
        }
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain), size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size) == noErr else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &ids) == noErr else { return [] }
        return ids.compactMap { id in
            var streams = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams, mScope: kAudioObjectPropertyScopeInput, mElement: kAudioObjectPropertyElementMain), size: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(id, &streams, 0, nil, &size) == noErr, size > 0,
                  let uid = value(id, kAudioDevicePropertyDeviceUID, start: "" as CFString), let name = value(id, kAudioObjectPropertyName, start: "" as CFString) else { return nil }
            func value(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector, start: CFString) -> CFString? {
                var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain), size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size), out: Unmanaged<CFString>?
                return AudioObjectGetPropertyData(id, &address, 0, nil, &size, &out) == noErr ? out?.takeRetainedValue() : nil
            }
            // One made by an app for itself isn't one to speak into.
            return (uid as String).hasPrefix("CADefaultDeviceAggregate") ? nil : Device(id: id, uid: uid as String, name: name as String)
        }
    }
}
