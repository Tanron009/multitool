import Foundation

// Our own video file reading. A file is read straight from disk (memory-mapped, so a 4 GB episode does not fill the
// phone's memory). The readers in MP4Demuxer.swift and MKVDemuxer.swift turn a file into a list of tracks, and each
// track into a list of samples (where each frame or audio packet sits in the file and when it plays).

final class ByteSource {
    private let data: Data
    let count: Int

    init?(url: URL) {
        guard let mapped = try? Data(contentsOf: url, options: .alwaysMapped) else { return nil }
        data = mapped
        count = mapped.count
    }

    // Reading outside the file gives 0 instead of crashing, so a damaged or half-copied file cannot take the app down.
    func u8(_ o: Int) -> Int { (o >= 0 && o < count) ? Int(data[data.startIndex + o]) : 0 }
    func u16(_ o: Int) -> Int { (u8(o) << 8) | u8(o + 1) }
    func u32(_ o: Int) -> Int { (u16(o) << 16) | u16(o + 2) }
    func u64(_ o: Int) -> Int { (u32(o) << 32) | u32(o + 4) }
    func i16(_ o: Int) -> Int { let v = u16(o); return v >= 0x8000 ? v - 0x10000 : v }
    func i32(_ o: Int) -> Int { let v = u32(o); return v >= 0x8000_0000 ? v - 0x1_0000_0000 : v }

    func fourCC(_ o: Int) -> String {
        let chars = [u8(o), u8(o + 1), u8(o + 2), u8(o + 3)].map { Character(UnicodeScalar(UInt8($0))) }
        return String(chars)
    }

    func bytes(_ o: Int, _ n: Int) -> Data {
        guard n > 0, o >= 0, o + n <= count else { return Data() }
        return data.subdata(in: (data.startIndex + o)..<(data.startIndex + o + n))
    }

    func float(_ o: Int, size: Int) -> Double {
        if size == 4 { return Double(Float(bitPattern: UInt32(truncatingIfNeeded: u32(o)))) }
        if size == 8 { return Double(bitPattern: UInt64(truncatingIfNeeded: u64(o))) }
        return 0
    }
}

struct MediaSample {
    var offset: Int
    var size: Int
    /// When it is shown, in seconds from the start of the video.
    var pts: Double
    /// When it must be decoded (differs from pts for videos with B-frames).
    var dts: Double
    var duration: Double
    var sync: Bool
}

enum TrackKind { case video, audio, subtitle, other }

final class MediaTrack {
    let number: Int
    var kind: TrackKind = .other
    /// Short name used by the player: avc, hevc, aac, ac3, eac3, mp3, flac, srt, ass, vtt, tx3g. Anything else keeps the file's own name.
    var codec = ""
    var rawCodec = ""
    var language = ""
    var name = ""
    var isDefault = false
    var isForced = false
    var codecPrivate = Data()
    var width = 0
    var height = 0
    var sampleRate = 0.0
    var channels = 0
    var defaultDuration = 0.0
    /// Compressed or encrypted tracks inside MKV files are not supported.
    var encoded = false
    var samples: [MediaSample] = []
    var cues: [SubtitleCue] = []

    init(number: Int) { self.number = number }

    var displayName: String {
        var parts: [String] = []
        if !name.isEmpty { parts.append(name) }
        if !language.isEmpty, language != "und" {
            parts.append(Locale.current.localizedString(forLanguageCode: language) ?? language)
        }
        if parts.isEmpty { return "Track \(number)" }
        return parts.joined(separator: " · ")
    }
}

final class MediaFile {
    let source: ByteSource
    var tracks: [MediaTrack] = []
    var duration: Double = 0
    init(source: ByteSource) { self.source = source }
}

struct DemuxError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

/// Pulls sample rate and channel count out of an AAC "AudioSpecificConfig".
enum AACConfig {
    static let rates: [Double] = [96000, 88200, 64000, 48000, 44100, 32000, 24000, 22050, 16000, 12000, 11025, 8000, 7350]

    static func parse(_ asc: Data) -> (sampleRate: Double, channels: Int)? {
        let b = [UInt8](asc)
        guard b.count >= 2 else { return nil }
        var bit = 0
        func read(_ n: Int) -> Int {
            var v = 0
            for _ in 0..<n {
                let byte = bit / 8
                let shift = 7 - (bit % 8)
                let value = byte < b.count ? Int((b[byte] >> UInt8(shift)) & 1) : 0
                v = (v << 1) | value
                bit += 1
            }
            return v
        }
        var objectType = read(5)
        if objectType == 31 { objectType = 32 + read(6) }
        let index = read(4)
        var rate = 0.0
        if index == 15 { rate = Double(read(24)) } else if index < rates.count { rate = rates[index] }
        let channels = read(4)
        guard rate > 0 else { return nil }
        return (rate, channels)
    }
}
