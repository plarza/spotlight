import Accelerate
import AudioToolbox
import AVFoundation
import CoreAudio
import Synchronization

/// The microphone. It is made ready ahead of time and hears nothing until it's started, so the first word isn't lost while macOS
/// sets it up. What it hears is only ever in memory: 16,000 samples a second.
nonisolated final class Microphone: @unchecked Sendable {
    /// Peaks a second, for the waveform.
    static let peakRate = 64.0

    private struct Heard {
        /// As the device gives them, not looked at yet.
        var raw: [Float] = []
        var samples: [Float] = [], peaks: [Float] = [], peak: Float = 0, inPeak = 0
        var energy: [Float] = [], started = 0.0, first = 0.0
    }
    private let heard = Mutex(Heard())
    private let queue = DispatchQueue(label: "microphone", qos: .userInteractive)

    // On `queue`.
    private var unit: AudioUnit?, device: AudioDeviceID = 0
    private var converter: AVAudioConverter?
    // Written before the unit starts, read on its thread.
    private var channels = 1, rate = 0.0
    private var buffers: UnsafeMutableAudioBufferListPointer?
    private static let most = 8192

    deinit { tearDown() }

    /// Ready for `start`. Costs nothing while it waits, and the orange dot stays off.
    func prepare(_ uid: String) { queue.async { _ = self.ready(uid) } }

    func start(_ uid: String) async -> Bool {
        await withCheckedContinuation { done in
            queue.async {
                self.heard.withLock { $0 = Heard(started: CACurrentMediaTime()) }
                self.heard.withLock { $0.raw.reserveCapacity(1 << 20); $0.samples.reserveCapacity(1 << 20) }
                guard self.ready(uid), let unit = self.unit else { return done.resume(returning: false) }
                self.converter?.reset()
                if AudioOutputUnitStart(unit) == noErr { return done.resume(returning: true) }
                // Unplugged or changed since it was made ready.
                self.tearDown()
                done.resume(returning: self.ready(uid) && self.unit.map { AudioOutputUnitStart($0) == noErr } ?? false)
            }
        }
    }

    func stop() async { await withCheckedContinuation { done in queue.async { if let unit = self.unit { AudioOutputUnitStop(unit) }; done.resume() } } }

    private func ready(_ uid: String) -> Bool {
        let wanted = Self.all.first { $0.uid == uid }?.id ?? Self.standard
        if unit != nil, device == wanted, Self.rate(of: wanted) == rate { return true }
        tearDown()
        var kind = AudioComponentDescription(componentType: kAudioUnitType_Output, componentSubType: kAudioUnitSubType_HALOutput, componentManufacturer: kAudioUnitManufacturer_Apple, componentFlags: 0, componentFlagsMask: 0)
        var made: AudioUnit?
        guard wanted != 0, let component = AudioComponentFindNext(nil, &kind), AudioComponentInstanceNew(component, &made) == noErr, let new = made else { return false }
        unit = new; device = wanted
        func set<T>(_ property: AudioUnitPropertyID, _ scope: AudioUnitScope, _ bus: UInt32, _ value: T) -> Bool { var value = value; return AudioUnitSetProperty(new, property, scope, bus, &value, UInt32(MemoryLayout<T>.size)) == noErr }
        var format = AudioStreamBasicDescription(), size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        guard set(kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Input, 1, UInt32(1)), set(kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Output, 0, UInt32(0)),
              set(kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, wanted),
              AudioUnitGetProperty(new, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 1, &format, &size) == noErr, format.mSampleRate > 0, format.mChannelsPerFrame > 0 else { tearDown(); return false }
        channels = Int(format.mChannelsPerFrame); rate = format.mSampleRate
        let own = AudioStreamBasicDescription(mSampleRate: rate, mFormatID: kAudioFormatLinearPCM, mFormatFlags: kAudioFormatFlagsNativeFloatPacked | kAudioFormatFlagIsNonInterleaved, mBytesPerPacket: 4, mFramesPerPacket: 1,
                                              mBytesPerFrame: 4, mChannelsPerFrame: UInt32(channels), mBitsPerChannel: 32, mReserved: 0)
        let list = AudioBufferList.allocate(maximumBuffers: channels)
        for n in 0..<channels { list[n] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(Self.most * 4), mData: UnsafeMutableRawPointer.allocate(byteCount: Self.most * 4, alignment: 16)) }
        buffers = list
        let told = AURenderCallbackStruct(inputProc: { me, flags, time, bus, count, _ in Unmanaged<Microphone>.fromOpaque(me).takeUnretainedValue().take(flags, time, bus, count) }, inputProcRefCon: Unmanaged.passUnretained(self).toOpaque())
        guard set(kAudioUnitProperty_StreamFormat, kAudioUnitScope_Output, 1, own), set(kAudioUnitProperty_MaximumFramesPerSlice, kAudioUnitScope_Global, 0, UInt32(Self.most)),
              set(kAudioOutputUnitProperty_SetInputCallback, kAudioUnitScope_Global, 0, told), AudioUnitInitialize(new) == noErr,
              let from = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false), let to = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Speech.rate, channels: 1, interleaved: false) else { tearDown(); return false }
        converter = AVAudioConverter(from: from, to: to)
        return converter != nil
    }

    private func tearDown() {
        if let unit { AudioOutputUnitStop(unit); AudioUnitUninitialize(unit); AudioComponentInstanceDispose(unit) }
        if let buffers { for one in buffers { one.mData?.deallocate() }; free(buffers.unsafeMutablePointer) }
        (unit, buffers, converter, device) = (nil, nil, nil, 0)
    }

    /// On the device's own thread, a hundred times a second.
    private func take(_ flags: UnsafeMutablePointer<AudioUnitRenderActionFlags>, _ time: UnsafePointer<AudioTimeStamp>, _ bus: UInt32, _ count: UInt32) -> OSStatus {
        guard let unit, let buffers, Int(count) <= Self.most else { return noErr }
        for n in 0..<channels { buffers[n].mDataByteSize = count * 4 }
        let status = AudioUnitRender(unit, flags, time, bus, count, buffers.unsafeMutablePointer)
        guard status == noErr else { return status }
        withUnsafeTemporaryAllocation(of: UnsafePointer<Float>.self, capacity: channels) { inputs in
            for n in 0..<channels { inputs[n] = UnsafePointer(buffers[n].mData!.assumingMemoryBound(to: Float.self)) }
            hear(inputs, Int(count))
        }
        return noErr
    }

    private func hear(_ inputs: UnsafeMutableBufferPointer<UnsafePointer<Float>>, _ count: Int) {
        heard.withLock { heard in
            if heard.first == 0 { heard.first = CACurrentMediaTime(); heard.energy = [Float](repeating: 0, count: channels) }
            // An interface has an input for each socket: the one he speaks into is the loudest.
            var best = 0
            for n in 0..<channels {
                heard.energy[n] += vDSP.sumOfSquares(UnsafeBufferPointer(start: inputs[n], count: count))
                if heard.energy[n] > heard.energy[best] { best = n }
            }
            let data = inputs[best], each = Int(rate / Self.peakRate)
            heard.raw.append(contentsOf: UnsafeBufferPointer(start: data, count: count))
            for n in 0..<count {
                heard.peak = max(heard.peak, abs(data[n])); heard.inPeak += 1
                if heard.inPeak >= each { heard.peaks.append(heard.peak); (heard.peak, heard.inPeak) = (0, 0) }
            }
        }
    }

    /// For a check: a recording heard as if it were said, at the engine's rate.
    func pretend(_ part: ArraySlice<Float>) {
        if converter == nil, let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Speech.rate, channels: 1, interleaved: false) { rate = Speech.rate; converter = AVAudioConverter(from: format, to: format) }
        part.withUnsafeBufferPointer { part in
            guard var from = part.baseAddress else { return }
            withUnsafeMutablePointer(to: &from) { hear(UnsafeMutableBufferPointer(start: $0, count: 1), part.count) }
        }
    }

    /// All of it so far, at the engine's rate.
    var samples: [Float] {
        get async {
            await withCheckedContinuation { done in
                queue.async {
                    let raw = self.heard.withLock { heard in defer { heard.raw.removeAll(keepingCapacity: true) }; return heard.raw }
                    let new = self.convert(raw)
                    done.resume(returning: self.heard.withLock { $0.samples.append(contentsOf: new); return $0.samples })
                }
            }
        }
    }

    private func convert(_ raw: [Float]) -> [Float] {
        guard !raw.isEmpty, let converter, let into = AVAudioPCMBuffer(pcmFormat: converter.inputFormat, frameCapacity: AVAudioFrameCount(raw.count)),
              let out = AVAudioPCMBuffer(pcmFormat: converter.outputFormat, frameCapacity: AVAudioFrameCount(Double(raw.count) * Speech.rate / rate) + 64) else { return [] }
        into.frameLength = AVAudioFrameCount(raw.count)
        raw.withUnsafeBufferPointer { into.floatChannelData![0].update(from: $0.baseAddress!, count: raw.count) }
        nonisolated(unsafe) var given = false
        nonisolated(unsafe) let whole = into
        converter.convert(to: out, error: nil) { _, status in
            if given { status.pointee = .noDataNow; return nil }
            given = true; status.pointee = .haveData; return whole
        }
        return Array(UnsafeBufferPointer(start: out.floatChannelData![0], count: Int(out.frameLength)))
    }

    /// How loud it was lately, newest last, and where the voice is now, counted in peaks from the start.
    func peaks(_ count: Int) -> (last: [Float], total: Int, now: Double) {
        heard.withLock { (Array($0.peaks.suffix(count)), $0.peaks.count, Double($0.peaks.count) + (rate > 0 ? Double($0.inPeak) / (rate / Self.peakRate) : 0)) }
    }
    /// From being asked to the first sound, in milliseconds.
    var delay: Double { heard.withLock { $0.first > 0 ? ($0.first - $0.started) * 1000 : 0 } }

    // MARK: Which

    struct Device: Sendable { let id: AudioDeviceID, uid: String, name: String }

    private static func asked<T>(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector, _ start: T) -> T? {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain), size = UInt32(MemoryLayout<T>.size), out = start
        return AudioObjectGetPropertyData(id, &address, 0, nil, &size, &out) == noErr ? out : nil
    }
    static var standard: AudioDeviceID { asked(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultInputDevice, AudioDeviceID(0)) ?? 0 }
    private static func rate(of id: AudioDeviceID) -> Double { asked(id, kAudioDevicePropertyNominalSampleRate, 0.0) ?? 0 }

    static var all: [Device] {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain), size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size) == noErr else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &ids) == noErr else { return [] }
        return ids.compactMap { id in
            var streams = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams, mScope: kAudioObjectPropertyScopeInput, mElement: kAudioObjectPropertyElementMain), size: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(id, &streams, 0, nil, &size) == noErr, size > 0,
                  let uid = (asked(id, kAudioDevicePropertyDeviceUID, nil as Unmanaged<CFString>?) ?? nil)?.takeRetainedValue() as String?,
                  let name = (asked(id, kAudioObjectPropertyName, nil as Unmanaged<CFString>?) ?? nil)?.takeRetainedValue() as String? else { return nil }
            // One made by an app for itself isn't one to speak into.
            return uid.hasPrefix("CADefaultDeviceAggregate") ? nil : Device(id: id, uid: uid, name: name)
        }
    }
}
