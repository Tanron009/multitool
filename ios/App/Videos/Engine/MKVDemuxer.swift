import Foundation

/// Reads .mkv (Matroska) files. MKV is a tree of "elements", each with an id, a size and contents.
/// Only the headers of each block are read here; the video and audio data itself stays on disk until it is played.
final class MKVDemuxer {
    private let s: ByteSource
    private var timecodeScale = 1_000_000.0      // nanoseconds per timestamp tick
    private var durationTicks = 0.0
    private var tracksByNumber: [Int: MediaTrack] = [:]
    private var tracks: [MediaTrack] = []

    private init(_ source: ByteSource) { s = source }

    static func parse(_ source: ByteSource) throws -> MediaFile {
        let demuxer = MKVDemuxer(source)
        return try demuxer.run()
    }

    // IDs
    private enum ID {
        static let segment = 0x18538067
        static let info = 0x1549A966
        static let timecodeScale = 0x2AD7B1
        static let duration = 0x4489
        static let tracks = 0x1654AE6B
        static let trackEntry = 0xAE
        static let trackNumber = 0xD7
        static let trackType = 0x83
        static let flagDefault = 0x88
        static let flagForced = 0x55AA
        static let name = 0x536E
        static let language = 0x22B59C
        static let codecID = 0x86
        static let codecPrivate = 0x63A2
        static let defaultDuration = 0x23E383
        static let video = 0xE0
        static let pixelWidth = 0xB0
        static let pixelHeight = 0xBA
        static let audio = 0xE1
        static let samplingFrequency = 0xB5
        static let channels = 0x9F
        static let contentEncodings = 0x6D80
        static let cluster = 0x1F43B675
        static let clusterTimecode = 0xE7
        static let simpleBlock = 0xA3
        static let blockGroup = 0xA0
        static let block = 0xA1
        static let blockDuration = 0x9B
        static let referenceBlock = 0xFB
        static let cues = 0x1C53BB6B
        static let tags = 0x1254C367
        static let chapters = 0x1043A770
        static let attachments = 0x1941A469
        static let seekHead = 0x114D9B74
    }

    private struct Element {
        let id: Int
        let dataStart: Int
        let end: Int
        let unknownSize: Bool
    }

    private func readID(_ pos: Int) -> (id: Int, length: Int)? {
        let first = s.u8(pos)
        guard first != 0 else { return nil }
        var length = 1
        var mask = 0x80
        while first & mask == 0 { length += 1; mask >>= 1 }
        guard length <= 4 else { return nil }
        var id = 0
        for i in 0..<length { id = (id << 8) | s.u8(pos + i) }
        return (id, length)
    }

    private func readVint(_ pos: Int) -> (value: Int, length: Int, unknown: Bool)? {
        let first = s.u8(pos)
        guard first != 0 else { return nil }
        var length = 1
        var mask = 0x80
        while first & mask == 0 { length += 1; mask >>= 1 }
        var value = first & (mask - 1)
        var allOnes = value == (mask - 1)
        if length > 1 {
            for i in 1..<length {
                let b = s.u8(pos + i)
                value = (value << 8) | b
                if b != 0xFF { allOnes = false }
            }
        }
        return (value, length, allOnes)
    }

    private func readElement(_ pos: Int, limit: Int) -> Element? {
        guard pos < limit, let id = readID(pos), let size = readVint(pos + id.length) else { return nil }
        let dataStart = pos + id.length + size.length
        let end = size.unknown ? limit : min(dataStart + size.value, limit)
        guard dataStart <= limit else { return nil }
        return Element(id: id.id, dataStart: dataStart, end: end, unknownSize: size.unknown)
    }

    private func uint(_ e: Element) -> Int {
        var v = 0
        for i in e.dataStart..<min(e.end, e.dataStart + 8) { v = (v << 8) | s.u8(i) }
        return v
    }

    private func string(_ e: Element) -> String {
        let data = s.bytes(e.dataStart, e.end - e.dataStart)
        let trimmed = data.prefix { $0 != 0 }
        return String(data: Data(trimmed), encoding: .utf8) ?? ""
    }

    // MARK: Cover art stored inside the file

    /// A picture attached to the file as "cover.jpg" / "cover.png" (the Matroska convention), if there is one.
    static func embeddedCover(_ source: ByteSource) -> Data? {
        MKVDemuxer(source).findCover()
    }

    private func findCover() -> Data? {
        var pos = 0
        var segment: Element?
        while let e = readElement(pos, limit: s.count) {
            if e.id == ID.segment { segment = e; break }
            pos = e.end
        }
        guard let segment else { return nil }
        pos = segment.dataStart
        while pos < segment.end, let e = readElement(pos, limit: segment.end) {
            if e.id == ID.attachments { return coverInAttachments(e) }
            pos = e.end
        }
        return nil
    }

    private func coverInAttachments(_ list: Element) -> Data? {
        var pos = list.dataStart
        while pos < list.end, let file = readElement(pos, limit: list.end) {
            if file.id == 0x61A7 {   // AttachedFile
                var name = ""
                var mime = ""
                var data: (start: Int, size: Int)?
                var q = file.dataStart
                while q < file.end, let f = readElement(q, limit: file.end) {
                    if f.id == 0x466E { name = string(f).lowercased() }                       // FileName
                    if f.id == 0x4660 { mime = string(f).lowercased() }                       // FileMediaType
                    if f.id == 0x465C { data = (f.dataStart, f.end - f.dataStart) }           // FileData
                    q = f.end
                }
                if mime.hasPrefix("image/"), name.contains("cover"), !name.hasPrefix("small_"), let data, data.size > 2000 {
                    return s.bytes(data.start, data.size)
                }
            }
            pos = file.end
        }
        return nil
    }

    // MARK: Main

    private func run() throws -> MediaFile {
        var pos = 0
        var segment: Element?
        while let e = readElement(pos, limit: s.count) {
            if e.id == ID.segment { segment = e; break }
            pos = e.end
        }
        guard let segment else { throw DemuxError(message: "This doesn't look like a valid MKV file.") }

        pos = segment.dataStart
        while pos < segment.end, let e = readElement(pos, limit: segment.end) {
            switch e.id {
            case ID.info: parseInfo(e)
            case ID.tracks: parseTracks(e)
            case ID.cluster:
                pos = parseCluster(e)
                continue
            default: break
            }
            pos = e.end
        }

        let file = MediaFile(source: s)
        guard tracks.contains(where: { !$0.samples.isEmpty }) else {
            throw DemuxError(message: "Couldn't find any video in this file.")
        }
        for track in tracks {
            switch track.kind {
            case .video: finishVideo(track)
            case .audio: finishAudio(track)
            case .subtitle: buildCues(track)
            case .other: break
            }
        }
        file.tracks = tracks
        var duration = durationTicks * timecodeScale / 1e9
        for track in tracks where track.kind == .video || track.kind == .audio {
            if let last = track.samples.last { duration = max(duration, last.pts + max(last.duration, 0)) }
        }
        file.duration = duration
        return file
    }

    private func parseInfo(_ info: Element) {
        var pos = info.dataStart
        while pos < info.end, let e = readElement(pos, limit: info.end) {
            if e.id == ID.timecodeScale { timecodeScale = Double(uint(e)) }
            if e.id == ID.duration { durationTicks = s.float(e.dataStart, size: e.end - e.dataStart) }
            pos = e.end
        }
    }

    // MARK: Tracks

    private func parseTracks(_ list: Element) {
        var pos = list.dataStart
        while pos < list.end, let e = readElement(pos, limit: list.end) {
            if e.id == ID.trackEntry, let track = parseTrackEntry(e) {
                tracks.append(track)
                tracksByNumber[track.number] = track
            }
            pos = e.end
        }
    }

    private func parseTrackEntry(_ entry: Element) -> MediaTrack? {
        var number = 0
        var type = 0
        var isDefault = true
        var isForced = false
        var name = ""
        var language = ""
        var codecID = ""
        var priv = Data()
        var width = 0, height = 0, channels = 0
        var frequency = 0.0
        var defaultDuration = 0.0
        var encoded = false

        var pos = entry.dataStart
        while pos < entry.end, let e = readElement(pos, limit: entry.end) {
            switch e.id {
            case ID.trackNumber: number = uint(e)
            case ID.trackType: type = uint(e)
            case ID.flagDefault: isDefault = uint(e) != 0
            case ID.flagForced: isForced = uint(e) != 0
            case ID.name: name = string(e)
            case ID.language: language = string(e)
            case ID.codecID: codecID = string(e)
            case ID.codecPrivate: priv = s.bytes(e.dataStart, e.end - e.dataStart)
            case ID.defaultDuration: defaultDuration = Double(uint(e)) / 1e9
            case ID.contentEncodings: encoded = true
            case ID.video:
                var q = e.dataStart
                while q < e.end, let v = readElement(q, limit: e.end) {
                    if v.id == ID.pixelWidth { width = uint(v) }
                    if v.id == ID.pixelHeight { height = uint(v) }
                    q = v.end
                }
            case ID.audio:
                var q = e.dataStart
                while q < e.end, let a = readElement(q, limit: e.end) {
                    if a.id == ID.samplingFrequency { frequency = s.float(a.dataStart, size: a.end - a.dataStart) }
                    if a.id == ID.channels { channels = uint(a) }
                    q = a.end
                }
            default: break
            }
            pos = e.end
        }
        guard number > 0 else { return nil }

        let track = MediaTrack(number: number)
        switch type {
        case 1: track.kind = .video
        case 2: track.kind = .audio
        case 17: track.kind = .subtitle
        default: track.kind = .other
        }
        track.rawCodec = codecID
        track.codec = Self.normalize(codecID)
        track.isDefault = isDefault
        track.isForced = isForced
        track.name = name
        track.language = language
        track.codecPrivate = priv
        track.width = width
        track.height = height
        track.channels = channels
        track.sampleRate = frequency
        track.defaultDuration = defaultDuration
        track.encoded = encoded
        if track.codec == "aac", let info = AACConfig.parse(priv) {
            track.sampleRate = info.sampleRate
            if info.channels > 0 { track.channels = info.channels }
        }
        return track
    }

    private static func normalize(_ id: String) -> String {
        if id.hasPrefix("A_AAC") { return "aac" }
        if id.hasPrefix("A_DTS") { return "dts" }
        switch id {
        case "V_MPEG4/ISO/AVC": return "avc"
        case "V_MPEGH/ISO/HEVC": return "hevc"
        case "A_AC3": return "ac3"
        case "A_EAC3": return "eac3"
        case "A_MPEG/L3": return "mp3"
        case "A_FLAC": return "flac"
        case "A_OPUS": return "opus"
        case "A_VORBIS": return "vorbis"
        case "V_VP9": return "vp9"
        case "V_AV1": return "av1"
        case "V_VP8": return "vp8"
        case "V_MPEG4/ISO/ASP", "V_MPEG4/ISO/SP", "V_MPEG4/ISO/AP": return "mpeg4"
        case "S_TEXT/UTF8": return "srt"
        case "S_TEXT/ASS", "S_TEXT/SSA": return "ass"
        case "S_TEXT/WEBVTT": return "vtt"
        default: return id
        }
    }

    // MARK: Clusters and blocks

    private func isTopLevel(_ id: Int) -> Bool {
        id == ID.cluster || id == ID.cues || id == ID.tags || id == ID.chapters || id == ID.attachments
            || id == ID.seekHead || id == ID.info || id == ID.tracks
    }

    /// Returns where the next element after this cluster starts.
    private func parseCluster(_ cluster: Element) -> Int {
        var clusterTime = 0
        var pos = cluster.dataStart
        while pos < cluster.end, let e = readElement(pos, limit: cluster.end) {
            if cluster.unknownSize && isTopLevel(e.id) { return pos }
            switch e.id {
            case ID.clusterTimecode:
                clusterTime = uint(e)
            case ID.simpleBlock:
                addBlock(e.dataStart, e.end, clusterTime: clusterTime, syncOverride: nil, blockDuration: 0)
            case ID.blockGroup:
                var blockStart = 0, blockEnd = 0
                var duration = 0
                var hasReference = false
                var q = e.dataStart
                while q < e.end, let g = readElement(q, limit: e.end) {
                    if g.id == ID.block { blockStart = g.dataStart; blockEnd = g.end }
                    if g.id == ID.blockDuration { duration = uint(g) }
                    if g.id == ID.referenceBlock { hasReference = true }
                    q = g.end
                }
                if blockEnd > blockStart {
                    addBlock(blockStart, blockEnd, clusterTime: clusterTime, syncOverride: !hasReference, blockDuration: duration)
                }
            default: break
            }
            pos = e.end
        }
        return max(cluster.end, pos)
    }

    private func addBlock(_ start: Int, _ end: Int, clusterTime: Int, syncOverride: Bool?, blockDuration: Int) {
        guard let number = readVint(start), let track = tracksByNumber[number.value] else { return }
        var p = start + number.length
        let relative = s.i16(p)
        p += 2
        let flags = s.u8(p)
        p += 1
        guard p <= end else { return }

        let time = Double(clusterTime + relative) * timecodeScale / 1e9
        let duration = Double(blockDuration) * timecodeScale / 1e9
        let sync = syncOverride ?? (flags & 0x80 != 0)
        let lacing = (flags >> 1) & 3

        if lacing == 0 {
            track.samples.append(MediaSample(offset: p, size: end - p, pts: time, dts: time, duration: duration, sync: sync))
            return
        }

        // Several frames packed into one block (mostly audio).
        let count = s.u8(p) + 1
        p += 1
        var sizes: [Int] = []
        switch lacing {
        case 1:   // Xiph
            for _ in 0..<(count - 1) {
                var size = 0
                while true {
                    let b = s.u8(p)
                    p += 1
                    size += b
                    if b != 255 || p >= end { break }
                }
                sizes.append(size)
            }
        case 3:   // EBML
            guard count >= 2, let first = readVint(p) else { return }
            p += first.length
            var previous = first.value
            sizes.append(previous)
            if count > 2 {
                for _ in 0..<(count - 2) {
                    guard let v = readVint(p) else { return }
                    p += v.length
                    let bias = (1 << (7 * v.length - 1)) - 1
                    previous += v.value - bias
                    sizes.append(previous)
                }
            }
        default:  // fixed size
            let each = (end - p) / count
            sizes = Array(repeating: each, count: count - 1)
        }
        let used = sizes.reduce(0, +)
        let last = end - p - used
        guard last >= 0, sizes.allSatisfy({ $0 >= 0 }) else { return }
        sizes.append(last)

        let step = track.defaultDuration > 0 ? track.defaultDuration : (duration > 0 ? duration / Double(count) : 0)
        var offset = p
        for (i, size) in sizes.enumerated() {
            let t = time + Double(i) * step
            track.samples.append(MediaSample(offset: offset, size: size, pts: t, dts: t, duration: step, sync: sync))
            offset += size
        }
    }

    // MARK: After reading

    /// MKV only stores when a frame is shown. A decoder also needs the order frames were decoded in, so this works out
    /// decode times from the show times (frames are stored in decode order).
    private func finishVideo(_ track: MediaTrack) {
        let count = track.samples.count
        guard count > 0 else { return }
        let pts = track.samples.map { $0.pts }
        let sorted = pts.sorted()
        var shift = 0.0
        for i in 0..<count { shift = max(shift, sorted[i] - pts[i]) }
        for i in 0..<count {
            track.samples[i].dts = sorted[i] - shift
            let next = i + 1 < count ? sorted[i + 1] : sorted[i] + (track.defaultDuration > 0 ? track.defaultDuration : 1.0 / 24.0)
            track.samples[i].duration = max(0, next - sorted[i])
        }
    }

    private func finishAudio(_ track: MediaTrack) {
        let count = track.samples.count
        for i in 0..<count where track.samples[i].duration <= 0 {
            if i + 1 < count {
                track.samples[i].duration = max(0, track.samples[i + 1].pts - track.samples[i].pts)
            } else if i > 0 {
                track.samples[i].duration = track.samples[i - 1].duration
            }
        }
    }

    private func buildCues(_ track: MediaTrack) {
        var cues: [SubtitleCue] = []
        for sample in track.samples where sample.size > 0 {
            let raw = String(data: s.bytes(sample.offset, sample.size), encoding: .utf8) ?? ""
            let end = sample.pts + (sample.duration > 0 ? sample.duration : 3)
            switch track.codec {
            case "ass":
                if let cue = SubtitleParser.assBlock(raw, start: sample.pts, end: end) { cues.append(cue) }
            case "srt", "vtt":
                let cleaned = SubtitleParser.clean(raw)
                if !cleaned.isEmpty { cues.append(SubtitleCue(start: sample.pts, end: end, text: cleaned)) }
            default: break
            }
        }
        cues.sort { $0.start < $1.start }
        track.cues = cues
    }
}
