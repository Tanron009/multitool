import AVFoundation
import CoreMedia
import SwiftUI
import UIKit

// The player itself. Our own code reads the file (MP4Demuxer / MKVDemuxer), picks out the video and audio packets, and
// feeds them to the iPhone's built-in decoder. Subtitles are read and drawn by us (SubtitleParsing.swift and the
// player screen). There is no AVPlayer and no VLC here.

struct PlayerTrack: Identifiable, Hashable {
    let id: Int
    let name: String
}

/// How subtitles look. Kept for every video.
struct SubtitleStyle: Codable, Equatable {
    var sizePercent: Double = 100
    var colorHex: Int = 0xFFFFFF
    var bold: Bool = false

    private static let key = "videos.subtitleStyle"

    static func load() -> SubtitleStyle {
        guard let data = UserDefaults.standard.data(forKey: key), let style = try? JSONDecoder().decode(SubtitleStyle.self, from: data) else { return SubtitleStyle() }
        return style
    }

    func save() {
        if let data = try? JSONEncoder().encode(self) { UserDefaults.standard.set(data, forKey: Self.key) }
    }

    static let colors: [(name: String, hex: Int)] = [
        ("White", 0xFFFFFF), ("Yellow", 0xFFE14D), ("Cyan", 0x6CE6FF), ("Green", 0x8CF08C), ("Pink", 0xFF8FB8),
    ]
}

// MARK: - Codec set-up

enum Codecs {
    /// Audio the iPhone decodes itself.
    static let supportedAudio: Set<String> = ["aac", "ac3", "eac3", "mp3"]
    /// Audio decoded in software (FFmpeg): our codec name -> FFmpeg decoder name.
    static let softwareAudio: [String: String] = ["flac": "flac", "opus": "opus", "vorbis": "vorbis", "dts": "dca"]
    static let softwareVideo: [String: String] = ["avc": "h264", "hevc": "hevc", "vp9": "vp9", "vp8": "vp8", "mpeg4": "mpeg4", "av1": "libdav1d"]

    /// What FFmpeg wants as "extra data" for an audio track.
    static func softwareAudioExtradata(_ track: MediaTrack) -> Data {
        // MKV stores FLAC as "fLaC" + a block header + the 34-byte STREAMINFO; FFmpeg only wants the STREAMINFO.
        if track.codec == "flac", track.codecPrivate.count >= 8, [UInt8](track.codecPrivate.prefix(4)) == [0x66, 0x4C, 0x61, 0x43] {
            return track.codecPrivate.dropFirst(8)
        }
        return track.codecPrivate
    }

    static func pcmFormat(rate: Double, channels: Int) -> CMAudioFormatDescription? {
        var asbd = AudioStreamBasicDescription(
            mSampleRate: rate, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: UInt32(4 * channels), mFramesPerPacket: 1, mBytesPerFrame: UInt32(4 * channels),
            mChannelsPerFrame: UInt32(channels), mBitsPerChannel: 32, mReserved: 0)
        var layout = AudioChannelLayout()
        layout.mChannelLayoutTag = channels == 1 ? kAudioChannelLayoutTag_Mono : kAudioChannelLayoutTag_Stereo
        var description: CMAudioFormatDescription?
        let status = CMAudioFormatDescriptionCreate(
            allocator: kCFAllocatorDefault, asbd: &asbd, layoutSize: MemoryLayout<AudioChannelLayout>.size, layout: &layout,
            magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &description)
        return status == noErr ? description : nil
    }

    static func videoFormat(for track: MediaTrack) -> CMVideoFormatDescription? {
        let b = [UInt8](track.codecPrivate)
        var sets: [[UInt8]] = []
        if track.codec == "avc" {
            guard b.count > 7, b[0] == 1 else { return nil }
            let nalLength = Int(b[4] & 3) + 1
            var p = 5
            let spsCount = Int(b[p] & 0x1F)
            p += 1
            for _ in 0..<spsCount {
                guard p + 2 <= b.count else { return nil }
                let l = (Int(b[p]) << 8) | Int(b[p + 1])
                p += 2
                guard p + l <= b.count else { return nil }
                sets.append(Array(b[p..<(p + l)]))
                p += l
            }
            guard p < b.count else { return nil }
            let ppsCount = Int(b[p])
            p += 1
            for _ in 0..<ppsCount {
                guard p + 2 <= b.count else { return nil }
                let l = (Int(b[p]) << 8) | Int(b[p + 1])
                p += 2
                guard p + l <= b.count else { return nil }
                sets.append(Array(b[p..<(p + l)]))
                p += l
            }
            return create(sets, nalLength: nalLength, hevc: false)
        }
        if track.codec == "hevc" {
            guard b.count > 23 else { return nil }
            let nalLength = Int(b[21] & 3) + 1
            let arrays = Int(b[22])
            var p = 23
            for _ in 0..<arrays {
                guard p + 3 <= b.count else { return nil }
                let type = Int(b[p] & 0x3F)
                let count = (Int(b[p + 1]) << 8) | Int(b[p + 2])
                p += 3
                for _ in 0..<count {
                    guard p + 2 <= b.count else { return nil }
                    let l = (Int(b[p]) << 8) | Int(b[p + 1])
                    p += 2
                    guard p + l <= b.count else { return nil }
                    if type == 32 || type == 33 || type == 34 { sets.append(Array(b[p..<(p + l)])) }
                    p += l
                }
            }
            return create(sets, nalLength: nalLength, hevc: true)
        }
        return nil
    }

    private static func create(_ sets: [[UInt8]], nalLength: Int, hevc: Bool) -> CMVideoFormatDescription? {
        guard !sets.isEmpty else { return nil }
        var allocations: [UnsafeMutablePointer<UInt8>] = []
        var pointers: [UnsafePointer<UInt8>] = []
        for set in sets {
            let memory = UnsafeMutablePointer<UInt8>.allocate(capacity: max(set.count, 1))
            memory.initialize(from: set, count: set.count)
            allocations.append(memory)
            pointers.append(UnsafePointer(memory))
        }
        defer { allocations.forEach { $0.deallocate() } }
        let sizes = sets.map { $0.count }
        var description: CMVideoFormatDescription?
        let status: OSStatus
        if hevc {
            status = CMVideoFormatDescriptionCreateFromHEVCParameterSets(
                allocator: kCFAllocatorDefault, parameterSetCount: sets.count, parameterSetPointers: pointers,
                parameterSetSizes: sizes, nalUnitHeaderLength: Int32(nalLength), extensions: nil, formatDescriptionOut: &description)
        } else {
            status = CMVideoFormatDescriptionCreateFromH264ParameterSets(
                allocator: kCFAllocatorDefault, parameterSetCount: sets.count, parameterSetPointers: pointers,
                parameterSetSizes: sizes, nalUnitHeaderLength: Int32(nalLength), formatDescriptionOut: &description)
        }
        return status == noErr ? description : nil
    }

    /// The H.264 profile number (100 = High, 110 = High 10, which iPhones cannot decode).
    static func h264Profile(_ track: MediaTrack) -> Int {
        let b = [UInt8](track.codecPrivate)
        return b.count > 1 ? Int(b[1]) : 0
    }

    static func audioFormat(for track: MediaTrack) -> CMAudioFormatDescription? {
        var asbd = AudioStreamBasicDescription()
        asbd.mSampleRate = track.sampleRate > 0 ? track.sampleRate : 48000
        asbd.mChannelsPerFrame = UInt32(max(1, track.channels))
        var cookie = Data()
        switch track.codec {
        case "aac":
            guard !track.codecPrivate.isEmpty else { return nil }
            asbd.mFormatID = kAudioFormatMPEG4AAC
            asbd.mFramesPerPacket = 1024
            cookie = esDescriptor(track.codecPrivate)
        case "ac3":
            asbd.mFormatID = kAudioFormatAC3
            asbd.mFramesPerPacket = 1536
        case "eac3":
            asbd.mFormatID = kAudioFormatEnhancedAC3
            asbd.mFramesPerPacket = 1536
        case "mp3":
            asbd.mFormatID = kAudioFormatMPEGLayer3
            asbd.mFramesPerPacket = 1152
        default:
            return nil
        }

        var layout = AudioChannelLayout()
        var layoutSize = 0
        if track.channels == 1 {
            layout.mChannelLayoutTag = kAudioChannelLayoutTag_Mono
            layoutSize = MemoryLayout<AudioChannelLayout>.size
        } else if track.channels == 2 {
            layout.mChannelLayoutTag = kAudioChannelLayoutTag_Stereo
            layoutSize = MemoryLayout<AudioChannelLayout>.size
        }

        var description: CMAudioFormatDescription?
        let status: OSStatus = cookie.withUnsafeBytes { raw -> OSStatus in
            withUnsafePointer(to: &layout) { layoutPointer -> OSStatus in
                CMAudioFormatDescriptionCreate(
                    allocator: kCFAllocatorDefault, asbd: &asbd,
                    layoutSize: layoutSize, layout: layoutSize > 0 ? layoutPointer : nil,
                    magicCookieSize: cookie.count, magicCookie: cookie.isEmpty ? nil : raw.baseAddress,
                    extensions: nil, formatDescriptionOut: &description)
            }
        }
        return status == noErr ? description : nil
    }

    /// Wraps an AAC "AudioSpecificConfig" in the descriptor that Core Audio expects as its magic cookie.
    private static func esDescriptor(_ asc: Data) -> Data {
        func descriptor(_ tag: UInt8, _ payload: [UInt8]) -> [UInt8] {
            var length = payload.count
            var lengthBytes: [UInt8] = [UInt8(length & 0x7F)]
            length >>= 7
            while length > 0 {
                lengthBytes.insert(UInt8(length & 0x7F) | 0x80, at: 0)
                length >>= 7
            }
            return [tag] + lengthBytes + payload
        }
        let specific = descriptor(0x05, [UInt8](asc))
        let config = descriptor(0x04, [0x40, 0x15] + [UInt8](repeating: 0, count: 11) + specific)
        let es = descriptor(0x03, [0, 0, 0] + config + [0x06, 0x01, 0x02])
        return Data(es)
    }
}

// MARK: - Feeding the decoders

enum VideoPath {
    case hardware(CMVideoFormatDescription)
    case software(String)
}

enum AudioPath {
    case hardware(CMAudioFormatDescription)
    case software(String)
}

struct AudioChoice {
    let track: MediaTrack
    let path: AudioPath
}

/// Everything that touches the decoders. Video and audio each have their own background queue; the clock (the
/// synchronizer) keeps picture and sound together. Formats the iPhone can decode go straight to its decoder;
/// the rest go through the software decoders (SWDecoder.c) and come out as plain pictures / sound.
final class Pipeline {
    let file: MediaFile
    let video: MediaTrack
    let layer: AVSampleBufferDisplayLayer
    let audioRenderer = AVSampleBufferAudioRenderer()
    let synchronizer = AVSampleBufferRenderSynchronizer()

    private let videoQueue = DispatchQueue(label: "multitool.video.decode", qos: .userInitiated)
    private let audioQueue = DispatchQueue(label: "multitool.audio.decode", qos: .userInteractive)
    private let videoPath: VideoPath
    private var videoDecoder: OpaquePointer?
    private var audio: MediaTrack?
    private var audioPath: AudioPath?
    private var audioDecoder: OpaquePointer?
    private let hasAudio: Bool
    private var softAudioFormat: CMAudioFormatDescription?
    private var softAudioKey = ""
    private var videoIndex = 0
    private var audioIndex = 0
    private var videoTarget = 0.0
    private var audioTarget = 0.0
    private var videoDraining = false
    private var audioDraining = false
    /// Where the next audio packet should start so that packets join up exactly (file timestamps are rounded to milliseconds).
    private var audioExpectedPTS: Double?
    private let lock = NSLock()
    private var videoDone = false
    private var audioDone = true
    private var storedProblem: String?
    private var nudgeToken = 0
    /// The speed we want the clock to run at (0 = paused). Only changed from the main thread.
    private(set) var wantedRate: Float = 0
    private(set) var audioUnavailable = false

    init?(file: MediaFile, video: MediaTrack, videoPath: VideoPath, audio: AudioChoice?, layer: AVSampleBufferDisplayLayer) {
        self.file = file
        self.video = video
        self.videoPath = videoPath
        self.layer = layer
        self.hasAudio = audio != nil

        if case .software(let name) = videoPath {
            let threads = Int32(max(2, min(4, ProcessInfo.processInfo.activeProcessorCount)))
            let extra = [UInt8](video.codecPrivate)
            videoDecoder = extra.withUnsafeBufferPointer { buffer in
                sw_open(name, buffer.baseAddress, Int32(extra.count), 0, 0, threads)
            }
            if videoDecoder == nil { return nil }
        }
        if let audio {
            self.audio = audio.track
            self.audioPath = audio.path
            if case .software(let name) = audio.path {
                audioDecoder = Pipeline.openAudioDecoder(name, audio.track)
                if audioDecoder == nil { self.audio = nil; self.audioPath = nil; audioUnavailable = true }
            }
        }
        audioRenderer.audioTimePitchAlgorithm = .timeDomain
        synchronizer.addRenderer(layer)
        if hasAudio && self.audio != nil { synchronizer.addRenderer(audioRenderer) }
    }

    private static func openAudioDecoder(_ name: String, _ track: MediaTrack) -> OpaquePointer? {
        let extra = [UInt8](Codecs.softwareAudioExtradata(track))
        return extra.withUnsafeBufferPointer { buffer in
            sw_open(name, buffer.baseAddress, Int32(extra.count), Int32(track.channels), Int32(track.sampleRate), 1)
        }
    }

    var isHardwareVideo: Bool {
        if case .hardware = videoPath { return true }
        return false
    }

    var currentTime: Double { synchronizer.currentTime().seconds }

    var finishedFeeding: Bool {
        lock.lock(); defer { lock.unlock() }
        return videoDone && audioDone
    }

    var problem: String? {
        lock.lock(); defer { lock.unlock() }
        return storedProblem
    }

    private func setProblem(_ text: String) {
        lock.lock()
        if storedProblem == nil { storedProblem = text }
        lock.unlock()
    }

    var videoError: String? {
        layer.status == .failed ? (layer.error?.localizedDescription ?? "The video decoder stopped.") : nil
    }

    /// iOS takes the video decoder away while the app is in the background and marks the layer as failed
    /// ("Operation Interrupted", -11847). A flush (which a seek does) gives it back.
    var videoInterrupted: Bool {
        guard layer.status == .failed, let error = layer.error as NSError? else { return false }
        return error.domain == AVFoundationErrorDomain && error.code == AVError.operationInterrupted.rawValue
    }

    var audioFailed: Bool { audio != nil && audioRenderer.status == .failed }

    private func time(_ seconds: Double) -> CMTime { CMTime(seconds: seconds, preferredTimescale: 1_000_000) }

    func start(at t: Double, rate: Float) { seek(to: t, rate: rate) }

    func seek(to t: Double, rate: Float) {
        wantedRate = rate
        nudgeToken += 1
        synchronizer.setRate(0, time: time(t))
        let group = DispatchGroup()

        group.enter()
        videoQueue.async { [self] in
            layer.stopRequestingMediaData()
            layer.flush()
            videoIndex = keyframeIndex(at: t)
            videoTarget = t
            videoDraining = false
            if let d = videoDecoder { sw_flush(d) }
            lock.lock(); videoDone = false; lock.unlock()
            layer.requestMediaDataWhenReady(on: videoQueue) { [weak self] in self?.pumpVideo() }
            group.leave()
        }

        if audio != nil {
            group.enter()
            audioQueue.async { [self] in
                audioRenderer.stopRequestingMediaData()
                audioRenderer.flush()
                audioIndex = firstAudioIndex(at: t)
                audioTarget = t
                audioDraining = false
                audioExpectedPTS = nil
                if let d = audioDecoder { sw_flush(d) }
                lock.lock(); audioDone = false; lock.unlock()
                audioRenderer.requestMediaDataWhenReady(on: audioQueue) { [weak self] in self?.pumpAudio() }
                group.leave()
            }
        }

        group.notify(queue: .main) { [self] in
            synchronizer.setRate(wantedRate, time: time(t))
            if wantedRate == 0 { showFrameWhilePaused() }
        }
    }

    func setRate(_ rate: Float) {
        wantedRate = rate
        nudgeToken += 1
        synchronizer.rate = rate
    }

    /// A paused picture only updates when the clock moves, so run it for a moment (silently) after a seek.
    private func showFrameWhilePaused() {
        nudgeToken += 1
        let token = nudgeToken
        audioRenderer.isMuted = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            guard let self, token == self.nudgeToken else { return }
            self.synchronizer.rate = 1
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                guard let self else { return }
                self.audioRenderer.isMuted = false
                if token == self.nudgeToken { self.synchronizer.rate = self.wantedRate }
            }
        }
    }

    func switchAudio(to choice: AudioChoice) {
        let t = currentTime
        audioQueue.async { [self] in
            audioRenderer.stopRequestingMediaData()
            audioRenderer.flush()
            if let d = audioDecoder { sw_close(d); audioDecoder = nil }
            audio = choice.track
            audioPath = choice.path
            softAudioKey = ""
            if case .software(let name) = choice.path { audioDecoder = Pipeline.openAudioDecoder(name, choice.track) }
            audioIndex = firstAudioIndex(at: t)
            audioTarget = t
            audioDraining = false
            audioExpectedPTS = nil
            lock.lock(); audioDone = false; lock.unlock()
            audioRenderer.requestMediaDataWhenReady(on: audioQueue) { [weak self] in self?.pumpAudio() }
        }
    }

    func shutdown() {
        nudgeToken += 1
        synchronizer.rate = 0
        videoQueue.sync {
            layer.stopRequestingMediaData()
            if let d = videoDecoder { sw_close(d); videoDecoder = nil }
        }
        audioQueue.sync {
            audioRenderer.stopRequestingMediaData()
            if let d = audioDecoder { sw_close(d); audioDecoder = nil }
        }
        layer.flushAndRemoveImage()
        audioRenderer.flush()
        synchronizer.removeRenderer(layer, at: .zero, completionHandler: nil)
        if hasAudio { synchronizer.removeRenderer(audioRenderer, at: .zero, completionHandler: nil) }
    }

    // MARK: Finding places in the file

    /// The last key frame at or before time t (decoding has to start there).
    private func keyframeIndex(at t: Double) -> Int {
        let samples = video.samples
        guard !samples.isEmpty else { return 0 }
        var lo = 0, hi = samples.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if samples[mid].dts <= t { lo = mid + 1 } else { hi = mid }
        }
        var i = max(0, lo - 1)
        while i > 0 && !samples[i].sync { i -= 1 }
        return i
    }

    private func firstAudioIndex(at t: Double) -> Int {
        guard let samples = audio?.samples, !samples.isEmpty else { return 0 }
        var lo = 0, hi = samples.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if samples[mid].pts < t - 0.02 { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }

    // MARK: Video

    private func finishVideo() {
        lock.lock(); videoDone = true; lock.unlock()
        layer.stopRequestingMediaData()
    }

    private func pumpVideo() {
        guard layer.status != .failed else { layer.stopRequestingMediaData(); return }
        switch videoPath {
        case .hardware(let format):
            while layer.isReadyForMoreMediaData {
                if videoIndex >= video.samples.count { finishVideo(); return }
                let sample = video.samples[videoIndex]
                videoIndex += 1
                if let buffer = makeVideoBuffer(sample, format: format) { layer.enqueue(buffer) }
            }
        case .software:
            guard let decoder = videoDecoder else { finishVideo(); return }
            while layer.isReadyForMoreMediaData {
                if !stepSoftwareVideo(decoder) { return }
            }
        }
    }

    /// One step of software decoding: hand out a finished picture if there is one, otherwise feed the next packet.
    /// Returns false when there is nothing more to do.
    private func stepSoftwareVideo(_ d: OpaquePointer) -> Bool {
        let received = sw_receive(d)
        if received == 1 {
            let pts = Double(sw_frame_pts(d)) / 1_000_000
            if pts + 0.0005 >= videoTarget {
                if sw_video_kind(d) == 0 {
                    setProblem("This video uses a color format (4:2:2 or 4:4:4) that isn't supported yet.")
                    finishVideo()
                    return false
                }
                if let buffer = makePictureBuffer(d, pts: pts) { layer.enqueue(buffer) }
            }
            return true
        }
        if received < 0 {
            finishVideo()
            return false
        }
        // The decoder wants more input.
        if videoIndex >= video.samples.count {
            if videoDraining {
                finishVideo()
                return false
            }
            videoDraining = true
            _ = sw_send(d, nil, 0, 0, 0)
            return true
        }
        let sample = video.samples[videoIndex]
        videoIndex += 1
        let data = file.source.bytes(sample.offset, sample.size)
        data.withUnsafeBytes { raw in
            _ = sw_send(d, raw.bindMemory(to: UInt8.self).baseAddress, Int32(data.count), Int64(sample.pts * 1_000_000), Int64(sample.dts * 1_000_000))
        }
        return true
    }

    private func makePictureBuffer(_ d: OpaquePointer, pts: Double) -> CMSampleBuffer? {
        let tenBit = sw_video_kind(d) == 2
        let fullRange = sw_video_full_range(d) != 0
        let format: OSType
        switch (tenBit, fullRange) {
        case (true, true): format = kCVPixelFormatType_420YpCbCr10BiPlanarFullRange
        case (true, false): format = kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
        case (false, true): format = kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
        case (false, false): format = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        }
        let width = Int(sw_width(d))
        let height = Int(sw_height(d))
        let attributes = [kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any]()] as CFDictionary
        var pixels: CVPixelBuffer?
        guard CVPixelBufferCreate(kCFAllocatorDefault, width, height, format, attributes, &pixels) == kCVReturnSuccess, let pixels else { return nil }

        CVPixelBufferLockBaseAddress(pixels, [])
        guard let luma = CVPixelBufferGetBaseAddressOfPlane(pixels, 0), let chroma = CVPixelBufferGetBaseAddressOfPlane(pixels, 1) else {
            CVPixelBufferUnlockBaseAddress(pixels, [])
            return nil
        }
        sw_fill_biplanar(
            d, luma.assumingMemoryBound(to: UInt8.self), Int32(CVPixelBufferGetBytesPerRowOfPlane(pixels, 0)),
            chroma.assumingMemoryBound(to: UInt8.self), Int32(CVPixelBufferGetBytesPerRowOfPlane(pixels, 1)))
        CVPixelBufferUnlockBaseAddress(pixels, [])

        switch sw_video_matrix(d) {
        case 3:
            CVBufferSetAttachment(pixels, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_2020, .shouldPropagate)
            CVBufferSetAttachment(pixels, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_2020, .shouldPropagate)
            CVBufferSetAttachment(pixels, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2, .shouldPropagate)
        case 2:
            CVBufferSetAttachment(pixels, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_601_4, .shouldPropagate)
            CVBufferSetAttachment(pixels, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_SMPTE_C, .shouldPropagate)
            CVBufferSetAttachment(pixels, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2, .shouldPropagate)
        default:
            CVBufferSetAttachment(pixels, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)
            CVBufferSetAttachment(pixels, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2, .shouldPropagate)
            CVBufferSetAttachment(pixels, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2, .shouldPropagate)
        }

        var description: CMVideoFormatDescription?
        guard CMVideoFormatDescriptionCreateForImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: pixels, formatDescriptionOut: &description) == noErr,
              let description else { return nil }
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: time(pts), decodeTimeStamp: .invalid)
        var buffer: CMSampleBuffer?
        let status = CMSampleBufferCreateReadyWithImageBuffer(
            allocator: kCFAllocatorDefault, imageBuffer: pixels, formatDescription: description, sampleTiming: &timing, sampleBufferOut: &buffer)
        return status == noErr ? buffer : nil
    }

    // MARK: Audio

    private func finishAudio() {
        lock.lock(); audioDone = true; lock.unlock()
        audioRenderer.stopRequestingMediaData()
    }

    private func pumpAudio() {
        guard let track = audio, let path = audioPath, audioRenderer.status != .failed else {
            audioRenderer.stopRequestingMediaData()
            return
        }
        switch path {
        case .hardware(let format):
            while audioRenderer.isReadyForMoreMediaData {
                if audioIndex >= track.samples.count { finishAudio(); return }
                let sample = track.samples[audioIndex]
                audioIndex += 1
                if let buffer = makeAudioBuffer(sample, format: format) { audioRenderer.enqueue(buffer) }
            }
        case .software:
            guard let decoder = audioDecoder else { finishAudio(); return }
            while audioRenderer.isReadyForMoreMediaData {
                if !stepSoftwareAudio(decoder, track: track) { return }
            }
        }
    }

    private func stepSoftwareAudio(_ d: OpaquePointer, track: MediaTrack) -> Bool {
        let received = sw_receive(d)
        if received == 1 {
            if let buffer = makeSoftwareAudio(d) { audioRenderer.enqueue(buffer) }
            return true
        }
        if received < 0 {
            finishAudio()
            return false
        }
        if audioIndex >= track.samples.count {
            if audioDraining {
                finishAudio()
                return false
            }
            audioDraining = true
            _ = sw_send(d, nil, 0, 0, 0)
            return true
        }
        let sample = track.samples[audioIndex]
        audioIndex += 1
        let data = file.source.bytes(sample.offset, sample.size)
        data.withUnsafeBytes { raw in
            _ = sw_send(d, raw.bindMemory(to: UInt8.self).baseAddress, Int32(data.count), Int64(sample.pts * 1_000_000), Int64(sample.pts * 1_000_000))
        }
        return true
    }

    private func makeSoftwareAudio(_ d: OpaquePointer) -> CMSampleBuffer? {
        let frames = Int(sw_audio_frames(d))
        let channels = Int(sw_audio_channels_out(d))
        let rate = Double(sw_audio_rate(d))
        guard frames > 0, channels > 0, rate > 0 else { return nil }
        var pts = Double(sw_frame_pts(d)) / 1_000_000
        if pts + Double(frames) / rate < audioTarget { return nil }   // entirely before the place we jumped to
        if let expected = audioExpectedPTS, abs(expected - pts) < 0.05 { pts = expected }
        audioExpectedPTS = pts + Double(frames) / rate

        var samples = [Float](repeating: 0, count: frames * channels)
        samples.withUnsafeMutableBufferPointer { sw_audio_convert(d, $0.baseAddress) }
        let key = "\(Int(rate))/\(channels)"
        if key != softAudioKey {
            softAudioFormat = Codecs.pcmFormat(rate: rate, channels: channels)
            softAudioKey = key
        }
        guard let format = softAudioFormat else { return nil }
        let data = samples.withUnsafeBufferPointer { Data(buffer: $0) }
        guard let block = makeBlock(copying: data) else { return nil }
        var buffer: CMSampleBuffer?
        let status = CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: kCFAllocatorDefault, dataBuffer: block, formatDescription: format, sampleCount: frames,
            presentationTimeStamp: time(pts), packetDescriptions: nil, sampleBufferOut: &buffer)
        return status == noErr ? buffer : nil
    }

    // MARK: Packets straight to the iPhone's decoders

    private func makeBlock(copying data: Data) -> CMBlockBuffer? {
        let size = data.count
        guard size > 0 else { return nil }
        var block: CMBlockBuffer?
        let created = CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: size, blockAllocator: kCFAllocatorDefault,
            customBlockSource: nil, offsetToData: 0, dataLength: size, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block)
        guard created == kCMBlockBufferNoErr, let block else { return nil }
        let copied: OSStatus = data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return -1 }
            return CMBlockBufferReplaceDataBytes(with: base, blockBuffer: block, offsetIntoDestination: 0, dataLength: size)
        }
        return copied == kCMBlockBufferNoErr ? block : nil
    }

    private func makeBlock(for sample: MediaSample) -> CMBlockBuffer? {
        guard sample.size > 0 else { return nil }
        let data = file.source.bytes(sample.offset, sample.size)
        guard data.count == sample.size else { return nil }
        return makeBlock(copying: data)
    }

    private func makeVideoBuffer(_ sample: MediaSample, format: CMVideoFormatDescription) -> CMSampleBuffer? {
        guard let block = makeBlock(for: sample) else { return nil }
        var timing = CMSampleTimingInfo(
            duration: time(sample.duration), presentationTimeStamp: time(sample.pts), decodeTimeStamp: time(sample.dts))
        var sizes = [sample.size]
        var buffer: CMSampleBuffer?
        let status = CMSampleBufferCreateReady(
            allocator: kCFAllocatorDefault, dataBuffer: block, formatDescription: format, sampleCount: 1,
            sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleSizeEntryCount: 1, sampleSizeArray: &sizes,
            sampleBufferOut: &buffer)
        guard status == noErr, let buffer else { return nil }
        if !sample.sync,
           let attachments = CMSampleBufferGetSampleAttachmentsArray(buffer, createIfNecessary: true), CFArrayGetCount(attachments) > 0 {
            let dictionary = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(
                dictionary,
                Unmanaged.passUnretained(kCMSampleAttachmentKey_NotSync).toOpaque(),
                Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        }
        return buffer
    }

    private func makeAudioBuffer(_ sample: MediaSample, format: CMAudioFormatDescription) -> CMSampleBuffer? {
        guard let block = makeBlock(for: sample) else { return nil }
        let basic = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee
        let rate = (basic?.mSampleRate ?? 0) > 0 ? basic!.mSampleRate : 48000
        let frames = (basic?.mFramesPerPacket ?? 0) > 0 ? Double(basic!.mFramesPerPacket) : 1024
        var start = sample.pts
        if let expected = audioExpectedPTS, abs(expected - sample.pts) < 0.05 { start = expected }
        audioExpectedPTS = start + frames / rate
        var packet = AudioStreamPacketDescription(mStartOffset: 0, mVariableFramesInPacket: 0, mDataByteSize: UInt32(sample.size))
        var buffer: CMSampleBuffer?
        let status = CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: kCFAllocatorDefault, dataBuffer: block, formatDescription: format, sampleCount: 1,
            presentationTimeStamp: time(start), packetDescriptions: &packet, sampleBufferOut: &buffer)
        return status == noErr ? buffer : nil
    }
}

// MARK: - The surface the picture is drawn on

final class PlayerSurfaceView: UIView {
    override class var layerClass: AnyClass { AVSampleBufferDisplayLayer.self }
    var displayLayer: AVSampleBufferDisplayLayer { layer as! AVSampleBufferDisplayLayer }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        displayLayer.videoGravity = .resizeAspect
    }

    required init?(coder: NSCoder) { fatalError("not used") }
}

struct NativeVideoView: UIViewRepresentable {
    let engine: NativeEngine

    func makeUIView(context: Context) -> UIView { engine.surface }
    func updateUIView(_ uiView: UIView, context: Context) {}
}

// MARK: - The engine the player screen talks to

@MainActor
final class NativeEngine: ObservableObject {
    let surface = PlayerSurfaceView()
    private var pipeline: Pipeline?
    private var timer: Timer?
    private var loadToken = 0
    private var cueTable: [Int: [SubtitleCue]] = [:]
    private var externalCount = 0
    private var audioTracksByID: [Int: MediaTrack] = [:]
    private var reportedFailure = false
    private var currentFile: MediaFile?
    private var currentVideo: MediaTrack?
    private var audioPaths: [Int: AudioPath] = [:]
    private var forceSoftware = false
    private var hasStartedOnce = false
    private var recoveries = 0
    private var noticeToken = 0

    @Published var isPlaying = false
    @Published var isBuffering = true
    @Published var seconds: Double = 0
    @Published var duration: Double = 0
    @Published var ended = false
    @Published var failed = false
    @Published var failureText = ""
    @Published var notice = ""
    @Published var subtitleTracks: [PlayerTrack] = []
    @Published var audioTracks: [PlayerTrack] = []
    @Published var selectedSubtitle = -1
    @Published var selectedAudio = -1
    @Published var subtitleText = ""
    @Published var volume: Double = 100            // 0...100
    @Published var subtitleDelay: Double = 0       // seconds; positive shows the subtitles later
    @Published var rate: Double = 1
    @Published var style: SubtitleStyle = .load() {
        didSet { style.save() }
    }

    // MARK: Loading

    func load(_ url: URL, subtitles: [URL], startAt: Double) {
        teardown()
        loadToken += 1
        let token = loadToken
        isBuffering = true
        isPlaying = false
        ended = false
        failed = false
        failureText = ""
        notice = ""
        seconds = max(0, startAt)
        duration = 0
        subtitleTracks = []
        audioTracks = []
        subtitleText = ""
        selectedSubtitle = -1
        selectedAudio = -1
        subtitleDelay = 0
        cueTable = [:]
        audioTracksByID = [:]
        audioPaths = [:]
        reportedFailure = false
        forceSoftware = false
        hasStartedOnce = false
        recoveries = 0
        currentFile = nil
        currentVideo = nil

        Task.detached(priority: .userInitiated) { [weak self] in
            let result: Result<MediaFile, Error>
            do { result = .success(try NativeEngine.open(url)) } catch { result = .failure(error) }
            let sidecars = subtitles.map { (url: $0, cues: SubtitleParser.parseFile($0)) }
            await MainActor.run { self?.finishLoad(token, result, sidecars, startAt) }
        }
    }

    nonisolated static func open(_ url: URL) throws -> MediaFile {
        guard let source = ByteSource(url: url) else { throw DemuxError(message: "Couldn't open this file.") }
        switch url.pathExtension.lowercased() {
        case "mp4", "m4v", "mov", "m4a", "3gp":
            return try MP4Demuxer.parse(source)
        case "mkv", "mk3d", "webm", "mka":
            return try MKVDemuxer.parse(source)
        case "avi":
            throw DemuxError(message: "AVI files can't be played yet. Multitool plays MP4, MOV and MKV.")
        default:
            // Unknown extension: look at the first bytes (MKV starts with 1A 45 DF A3).
            if source.u32(0) == 0x1A45DFA3 { return try MKVDemuxer.parse(source) }
            if source.fourCC(4) == "ftyp" || source.fourCC(4) == "moov" { return try MP4Demuxer.parse(source) }
            throw DemuxError(message: "This file type can't be played yet. Multitool plays MP4, MOV and MKV.")
        }
    }

    private func finishLoad(_ token: Int, _ result: Result<MediaFile, Error>, _ sidecars: [(url: URL, cues: [SubtitleCue])], _ startAt: Double) {
        guard token == loadToken else { return }
        let file: MediaFile
        switch result {
        case .failure(let error): fail(error.localizedDescription); return
        case .success(let value): file = value
        }

        // Video: the iPhone's own decoder when it can, our software decoder otherwise.
        guard let video = file.tracks.first(where: {
            $0.kind == .video && Codecs.softwareVideo[$0.codec] != nil && !$0.encoded && !$0.samples.isEmpty
        }) else {
            let raw = file.tracks.first(where: { $0.kind == .video })?.rawCodec ?? ""
            fail("This video's format\(raw.isEmpty ? "" : " (\(raw))") isn't supported. Multitool plays H.264, H.265, VP9, AV1 and MPEG-4 video in MP4, MOV, MKV and WebM files.")
            return
        }
        currentFile = file
        currentVideo = video
        let tenBit = video.codec == "avc" && [110, 122, 244].contains(Codecs.h264Profile(video))
        forceSoftware = forceSoftware || tenBit
        if tenBit { showNotice("This is 10-bit video. The iPhone video chip can't decode that, so the app decodes it itself. It uses more battery.") }
        guard let videoPath = chooseVideoPath(video) else {
            fail("Couldn't read this video's settings.")
            return
        }

        // Audio: decoded by the iPhone when possible, in software for FLAC, Opus, Vorbis and DTS
        var audioList: [(track: MediaTrack, path: AudioPath)] = []
        var skippedAudio: [String] = []
        for track in file.tracks where track.kind == .audio && !track.samples.isEmpty {
            if track.encoded { skippedAudio.append(track.rawCodec); continue }
            if Codecs.supportedAudio.contains(track.codec), let format = Codecs.audioFormat(for: track) {
                audioList.append((track, .hardware(format)))
            } else if let name = Codecs.softwareAudio[track.codec] {
                audioList.append((track, .software(name)))
            } else {
                skippedAudio.append(track.rawCodec)
            }
        }
        audioTracks = audioList.map { PlayerTrack(id: $0.track.number, name: $0.track.displayName) }
        for item in audioList {
            audioTracksByID[item.track.number] = item.track
            audioPaths[item.track.number] = item.path
        }
        let chosen = audioList.first(where: { $0.track.isDefault }) ?? audioList.first
        if chosen == nil && !skippedAudio.isEmpty {
            notice = "This file's audio format (\(skippedAudio.joined(separator: ", "))) isn't supported, so it plays without sound."
        }
        selectedAudio = chosen?.track.number ?? -1

        // Subtitles inside the file
        var firstDefault: Int?
        for track in file.tracks where track.kind == .subtitle && !track.cues.isEmpty {
            cueTable[track.number] = track.cues
            subtitleTracks.append(PlayerTrack(id: track.number, name: track.displayName))
            if firstDefault == nil, track.isDefault, !track.isForced { firstDefault = track.number }
        }
        let embeddedFirst = subtitleTracks.first?.id
        // Subtitle files next to the video
        var firstSidecar: Int?
        for item in sidecars where !item.cues.isEmpty {
            externalCount += 1
            let id = 1000 + externalCount
            cueTable[id] = item.cues
            subtitleTracks.append(PlayerTrack(id: id, name: item.url.deletingPathExtension().lastPathComponent))
            if firstSidecar == nil { firstSidecar = id }
        }
        selectedSubtitle = firstDefault ?? embeddedFirst ?? firstSidecar ?? -1

        // Start
        duration = file.duration
        var start = startAt
        if duration > 0 && start >= duration - 2 { start = 0 }
        seconds = start
        guard startPipeline(videoPath, audio: chosen.map { AudioChoice(track: $0.track, path: $0.path) }, at: start) else {
            fail("Couldn't start the video decoder for this file.")
            return
        }
        isPlaying = true
        isBuffering = false
        startTimer()
    }

    private func chooseVideoPath(_ video: MediaTrack) -> VideoPath? {
        if !forceSoftware, let format = Codecs.videoFormat(for: video) { return .hardware(format) }
        if let name = Codecs.softwareVideo[video.codec] { return .software(name) }
        return nil
    }

    private func startPipeline(_ videoPath: VideoPath, audio: AudioChoice?, at start: Double) -> Bool {
        guard let file = currentFile, let video = currentVideo else { return false }
        guard let engine = Pipeline(file: file, video: video, videoPath: videoPath, audio: audio, layer: surface.displayLayer) else { return false }
        engine.audioRenderer.volume = Float(volume / 100)
        pipeline = engine
        if engine.audioUnavailable && notice.isEmpty { notice = "This file's audio couldn't be opened, so it plays without sound." }
        engine.start(at: start, rate: isPlaying || !hasStartedOnce ? Float(rate) : 0)
        hasStartedOnce = true
        return true
    }

    /// The iPhone's decoder gave up on this file: carry on with the software decoder from the same spot.
    private func fallBackToSoftware(reason: String) {
        guard let video = currentVideo, let name = Codecs.softwareVideo[video.codec] else { return }
        let t = seconds
        let wasPlaying = isPlaying
        let audio = audioTracksByID[selectedAudio].flatMap { track in audioPaths[track.number].map { AudioChoice(track: track, path: $0) } }
        pipeline?.shutdown()
        pipeline = nil
        forceSoftware = true
        showNotice("The iPhone video chip couldn't play this video, so the app decodes it itself. It uses more battery. (\(reason))")
        isPlaying = wasPlaying
        hasStartedOnce = false
        if !startPipeline(.software(name), audio: audio, at: t) {
            fail("Couldn't play this video.")
            return
        }
        if !wasPlaying { pipeline?.setRate(0) }
    }

    /// Shows a short message on screen for a few seconds.
    private func showNotice(_ text: String) {
        notice = text
        noticeToken += 1
        let token = noticeToken
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 8_000_000_000)
            if let self, self.noticeToken == token { self.notice = "" }
        }
    }

    /// The video decoder was taken away while the app was in the background: start again from the same place.
    private func recover() {
        recoveries += 1
        pipeline?.seek(to: seconds, rate: isPlaying ? Float(rate) : 0)
    }

    private func fail(_ text: String) {
        failed = true
        failureText = text
        isBuffering = false
        isPlaying = false
    }

    private func teardown() {
        timer?.invalidate()
        timer = nil
        pipeline?.shutdown()
        pipeline = nil
    }

    func stop() {
        loadToken += 1
        teardown()
    }

    // MARK: Controls

    func togglePlay() {
        if ended { restart(); return }
        if isPlaying { pause() } else { play() }
    }

    func play() {
        guard let pipeline else { return }
        pipeline.setRate(Float(rate))
        isPlaying = true
    }

    func pause() {
        pipeline?.setRate(0)
        isPlaying = false
    }

    func restart() {
        ended = false
        seek(toSeconds: 0)
        play()
    }

    func seek(toSeconds target: Double) {
        guard let pipeline, duration > 0 else { return }
        let clamped = min(max(target, 0), max(duration - 0.5, 0))
        ended = false
        seconds = clamped
        pipeline.seek(to: clamped, rate: isPlaying ? Float(rate) : 0)
    }

    func skip(by delta: Double) { seek(toSeconds: seconds + delta) }

    func setVolume(_ value: Double) {
        volume = min(max(value, 0), 100)
        pipeline?.audioRenderer.volume = Float(volume / 100)
    }

    func setRate(_ value: Double) {
        rate = value
        if isPlaying { pipeline?.setRate(Float(value)) }
    }

    func selectSubtitle(_ id: Int) {
        selectedSubtitle = id
        updateSubtitle(at: seconds)
    }

    func selectAudio(_ id: Int) {
        guard let pipeline, let track = audioTracksByID[id], let path = audioPaths[id] else { return }
        selectedAudio = id
        pipeline.switchAudio(to: AudioChoice(track: track, path: path))
    }

    func addSubtitleFile(_ url: URL, select: Bool = true) {
        let cues = SubtitleParser.parseFile(url)
        guard !cues.isEmpty else {
            notice = "Couldn't read any subtitles from \(url.lastPathComponent)."
            return
        }
        externalCount += 1
        let id = 1000 + externalCount
        cueTable[id] = cues
        subtitleTracks.append(PlayerTrack(id: id, name: url.deletingPathExtension().lastPathComponent))
        if select { selectSubtitle(id) }
    }

    func setSubtitleDelay(_ value: Double) {
        subtitleDelay = (min(max(value, -30), 30) * 10).rounded() / 10
        updateSubtitle(at: seconds)
    }

    // MARK: Clock

    private func startTimer() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
    }

    private func tick() {
        guard let pipeline, !failed else { return }
        let t = pipeline.currentTime
        if t.isFinite { seconds = duration > 0 ? min(max(t, 0), duration) : max(t, 0) }
        updateSubtitle(at: seconds)

        if pipeline.videoInterrupted && recoveries < 6 {
            recover()
            return
        }
        if let error = pipeline.videoError {
            if pipeline.isHardwareVideo && !forceSoftware {
                fallBackToSoftware(reason: error)
            } else if !reportedFailure {
                reportedFailure = true
                fail("The video decoder couldn't play this file. (\(error))")
            }
            return
        }
        if let problem = pipeline.problem, !reportedFailure {
            reportedFailure = true
            fail(problem)
            return
        }
        if pipeline.audioFailed {
            if recoveries < 6 {
                recover()
                return
            }
            if notice.isEmpty { showNotice("This file's audio couldn't be played, so it plays without sound.") }
        }
        if isPlaying && !ended {
            let nearEnd = duration > 0 && seconds >= duration - 0.3
            if nearEnd || (pipeline.finishedFeeding && duration > 0 && seconds >= duration - 1.0) {
                ended = true
                isPlaying = false
                pipeline.setRate(0)
            }
        }
    }

    private func updateSubtitle(at t: Double) {
        guard selectedSubtitle != -1, let cues = cueTable[selectedSubtitle], !cues.isEmpty else {
            if !subtitleText.isEmpty { subtitleText = "" }
            return
        }
        let time = t - subtitleDelay
        var lo = 0, hi = cues.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if cues[mid].start <= time { lo = mid + 1 } else { hi = mid }
        }
        var lines: [String] = []
        var i = lo - 1
        var checked = 0
        while i >= 0 && checked < 40 {
            if cues[i].end > time { lines.insert(cues[i].text, at: 0) }
            i -= 1
            checked += 1
        }
        let text = lines.joined(separator: "\n")
        if text != subtitleText { subtitleText = text }
    }
}
