import CoreGraphics
import CoreMedia
import Foundation
import VideoToolbox

/// The pictures, kept as film: HEVC, made by the chip that is there for it. Each window has a strand of its own, and a picture
/// is only what changed in it since the one before, so a page being read costs a few kilobytes a look. Strands lie one after
/// another in files of 16 MB; the oldest file goes when room is needed.
nonisolated final class Film {
    /// Where a picture lies, and the whole one it builds on.
    struct Place: Sendable { let file: Int, offset: Int, length: Int, head: Int, isKey: Bool }

    private final class Strand {
        let session: VTCompressionSession, width: Int, height: Int
        var count = 0, file = -1, used = Date.now
        init(_ session: VTCompressionSession, _ width: Int, _ height: Int) { (self.session, self.width, self.height) = (session, width, height) }
        deinit { VTCompressionSessionInvalidate(session) }
    }

    /// Pictures from one whole one to the next: what has to be read to show one.
    static let run = 16
    private static let fileSize = 16 << 20
    private let folder: URL
    private var strands: [CGWindowID: Strand] = [:]
    private var out: (file: Int, handle: FileHandle, size: Int)?

    init(_ folder: URL) { self.folder = folder }

    static func url(_ file: Int, in folder: URL) -> URL { folder.appendingPathComponent("film-\(file).hevc") }
    var files: [Int] { ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).compactMap { $0.hasPrefix("film-") ? Int($0.dropFirst(5).prefix { $0.isNumber }) : nil }.sorted() }

    // MARK: Keeping

    func add(_ image: CGImage, window: CGWindowID, points: CGSize) -> Place? {
        // A pixel for each point: it is read at half the size, and never needs more.
        let scale = min(1, 2048 / max(points.width, 1)), width = max(Int(points.width * scale) & ~1, 16), height = max(Int(points.height * scale) & ~1, 16)
        guard let strand = strand(window, width, height), let buffer = Self.buffer(image, width, height), let file = room() else { return nil }
        let isKey = strand.count % Self.run == 0 || strand.file != file
        if isKey { strand.count = 0 }
        nonisolated(unsafe) var made: CMSampleBuffer?
        let status = VTCompressionSessionEncodeFrame(strand.session, imageBuffer: buffer, presentationTimeStamp: CMTime(value: CMTimeValue(strand.count), timescale: 1), duration: .invalid,
                                                     frameProperties: isKey ? [kVTEncodeFrameOptionKey_ForceKeyFrame: true] as CFDictionary : nil, infoFlagsOut: nil) { status, _, sample in if status == noErr { made = sample } }
        guard status == noErr, VTCompressionSessionCompleteFrames(strand.session, untilPresentationTimeStamp: .invalid) == noErr, let made, let block = CMSampleBufferGetDataBuffer(made) else { strands[window] = nil; return nil }
        var head = Data()
        if isKey, let format = CMSampleBufferGetFormatDescription(made) { head = Self.sets(format) }
        var body = Data(count: CMBlockBufferGetDataLength(block))
        let length = body.count
        guard body.withUnsafeMutableBytes({ CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: $0.baseAddress!) }) == noErr, let at = write(head + body) else { return nil }
        strand.count += 1; strand.file = file; strand.used = .now
        return Place(file: file, offset: at, length: head.count + body.count, head: head.count, isKey: isKey)
    }

    private func strand(_ window: CGWindowID, _ width: Int, _ height: Int) -> Strand? {
        if let known = strands[window], known.width == width, known.height == height { return known }
        // An encoder holds a few megabytes: the four windows last looked at have one.
        if strands.count >= 4, let oldest = strands.min(by: { $0.value.used < $1.value.used }) { strands[oldest.key] = nil }
        var session: VTCompressionSession?
        guard VTCompressionSessionCreate(allocator: nil, width: Int32(width), height: Int32(height), codecType: kCMVideoCodecType_HEVC, encoderSpecification: nil, imageBufferAttributes: nil,
                                         compressedDataAllocator: nil, outputCallback: nil, refcon: nil, compressionSessionOut: &session) == noErr, let session else { return nil }
        for (key, value) in [(kVTCompressionPropertyKey_RealTime, kCFBooleanFalse), (kVTCompressionPropertyKey_AllowFrameReordering, kCFBooleanFalse), (kVTCompressionPropertyKey_Quality, 0.5 as CFNumber),
                             (kVTCompressionPropertyKey_ProfileLevel, kVTProfileLevel_HEVC_Main_AutoLevel), (kVTCompressionPropertyKey_MaxKeyFrameInterval, 1024 as CFNumber)] as [(CFString, CFTypeRef?)] {
            VTSessionSetProperty(session, key: key, value: value)
        }
        let new = Strand(session, width, height)
        strands[window] = new
        return new
    }

    /// Nothing has been looked at for a while: the encoders go.
    func rest() { strands.removeAll() }

    private static func buffer(_ image: CGImage, _ width: Int, _ height: Int) -> CVPixelBuffer? {
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary, &buffer)
        guard let buffer else { return nil }
        CVPixelBufferLockBaseAddress(buffer, []); defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let context = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: width, height: height, bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        context.interpolationQuality = .high
        context.setFillColor(CGColor(gray: 1, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return buffer
    }

    /// What a decoder has to know before the first picture, each with its length.
    private static func sets(_ format: CMFormatDescription) -> Data {
        var count = 0, out = Data()
        CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(format, parameterSetIndex: 0, parameterSetPointerOut: nil, parameterSetSizeOut: nil, parameterSetCountOut: &count, nalUnitHeaderLengthOut: nil)
        for n in 0..<count {
            var bytes: UnsafePointer<UInt8>?, size = 0
            guard CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(format, parameterSetIndex: n, parameterSetPointerOut: &bytes, parameterSetSizeOut: &size, parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil) == noErr, let bytes else { continue }
            withUnsafeBytes(of: UInt32(size).littleEndian) { out.append(contentsOf: $0) }
            out.append(bytes, count: size)
        }
        return out
    }

    private func room() -> Int? {
        if let out, out.size < Self.fileSize { return out.file }
        try? out?.handle.close()
        let next = (files.last ?? 0) + 1, url = Self.url(next, in: folder)
        guard FileManager.default.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600]), let handle = try? FileHandle(forWritingTo: url) else { return nil }
        out = (next, handle, 0)
        return next
    }

    private func write(_ data: Data) -> Int? {
        guard let (file, handle, size) = out, (try? handle.write(contentsOf: data)) != nil else { return nil }
        out = (file, handle, size + data.count)
        return size
    }

    func remove(_ file: Int) {
        if out?.file == file { try? out?.handle.close(); out = nil }
        try? FileManager.default.removeItem(at: Self.url(file, in: folder))
    }

    /// Written over with nothing where they lay. The next picture of every window is a whole one.
    func erase(_ places: [Place]) {
        strands.removeAll()
        for (file, places) in Dictionary(grouping: places, by: \.file) {
            guard let handle = try? FileHandle(forWritingTo: Self.url(file, in: folder)) else { continue }
            for place in places where (try? handle.seek(toOffset: UInt64(place.offset))) != nil { try? handle.write(contentsOf: Data(count: place.length)) }
            try? handle.synchronize(); try? handle.close()
        }
    }

    // MARK: Showing

    /// The last of a run of pictures that starts with a whole one.
    static func show(_ run: [Place], in folder: URL) -> CGImage? {
        guard let first = run.first, first.isKey, let handle = try? FileHandle(forReadingFrom: url(first.file, in: folder)) else { return nil }
        defer { try? handle.close() }
        func read(_ place: Place) -> Data? { (try? handle.seek(toOffset: UInt64(place.offset))) == nil ? nil : try? handle.read(upToCount: place.length) }
        guard let whole = read(first), whole.count == first.length else { return nil }
        var sets: [Data] = [], at = 0
        while at + 4 <= first.head {
            let size = Int(whole[(whole.startIndex + at)..<(whole.startIndex + at + 4)].reversed().reduce(UInt32(0)) { $0 << 8 | UInt32($1) })
            guard at + 4 + size <= first.head else { return nil }
            sets.append(Data(whole[(whole.startIndex + at + 4)..<(whole.startIndex + at + 4 + size)])); at += 4 + size
        }
        var format: CMFormatDescription?
        let kept = sets.map { set in let p = UnsafeMutablePointer<UInt8>.allocate(capacity: set.count); set.copyBytes(to: p, count: set.count); return p }
        defer { kept.forEach { $0.deallocate() } }
        CMVideoFormatDescriptionCreateFromHEVCParameterSets(allocator: nil, parameterSetCount: sets.count, parameterSetPointers: kept.map { UnsafePointer($0) }, parameterSetSizes: sets.map(\.count), nalUnitHeaderLength: 4, extensions: nil, formatDescriptionOut: &format)
        guard let format else { return nil }
        var session: VTDecompressionSession?
        guard VTDecompressionSessionCreate(allocator: nil, formatDescription: format, decoderSpecification: nil, imageBufferAttributes: [kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA] as CFDictionary, outputCallback: nil, decompressionSessionOut: &session) == noErr, let session else { return nil }
        defer { VTDecompressionSessionInvalidate(session) }
        nonisolated(unsafe) var last: CVPixelBuffer?
        for (n, place) in run.enumerated() {
            guard var body = n == 0 ? whole : read(place), body.count == place.length else { return nil }
            body = Data(body.dropFirst(place.head))
            var block: CMBlockBuffer?, sample: CMSampleBuffer?, size = body.count
            CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: size, blockAllocator: nil, customBlockSource: nil, offsetToData: 0, dataLength: size, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block)
            guard let block, body.withUnsafeBytes({ CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: size) }) == noErr else { return nil }
            CMSampleBufferCreateReady(allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: 1, sampleTimingEntryCount: 0, sampleTimingArray: nil, sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &sample)
            guard let sample else { return nil }
            VTDecompressionSessionDecodeFrame(session, sampleBuffer: sample, flags: [], infoFlagsOut: nil) { status, _, image, _, _ in if status == noErr, let image { last = image } }
        }
        VTDecompressionSessionWaitForAsynchronousFrames(session)
        var picture: CGImage?
        if let last { VTCreateCGImageFromCVPixelBuffer(last, options: nil, imageOut: &picture) }
        return picture
    }
}
