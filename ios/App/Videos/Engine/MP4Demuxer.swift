import Foundation

/// Reads .mp4, .m4v and .mov files: finds the tracks and builds the list of every frame / audio packet.
enum MP4Demuxer {
    struct Box {
        let type: String
        let payload: Range<Int>
        let end: Int
    }

    static func readBox(_ s: ByteSource, _ pos: Int, _ limit: Int) -> Box? {
        guard pos + 8 <= limit else { return nil }
        var size = s.u32(pos)
        var header = 8
        if size == 1 {
            size = s.u64(pos + 8)
            header = 16
        } else if size == 0 {
            size = limit - pos
        }
        guard size >= header else { return nil }
        let end = min(pos + size, limit)
        guard pos + header <= end else { return nil }
        return Box(type: s.fourCC(pos + 4), payload: (pos + header)..<end, end: end)
    }

    static func children(_ s: ByteSource, _ range: Range<Int>) -> [Box] {
        var result: [Box] = []
        var pos = range.lowerBound
        while pos < range.upperBound, let box = readBox(s, pos, range.upperBound) {
            result.append(box)
            pos = box.end
        }
        return result
    }

    /// Cover art stored the iTunes way: moov > udta > meta > ilst > covr > data.
    static func embeddedCover(_ s: ByteSource) -> Data? {
        for moov in children(s, 0..<s.count) where moov.type == "moov" {
            for udta in children(s, moov.payload) where udta.type == "udta" {
                for meta in children(s, udta.payload) where meta.type == "meta" {
                    let inner = (meta.payload.lowerBound + 4)..<meta.payload.upperBound   // "meta" starts with 4 bytes of version/flags
                    guard inner.lowerBound < inner.upperBound else { continue }
                    for ilst in children(s, inner) where ilst.type == "ilst" {
                        for covr in children(s, ilst.payload) where covr.type == "covr" {
                            for data in children(s, covr.payload) where data.type == "data" {
                                let start = data.payload.lowerBound + 8   // 4 bytes type + 4 bytes locale
                                if start < data.payload.upperBound { return s.bytes(start, data.payload.upperBound - start) }
                            }
                        }
                    }
                }
            }
        }
        return nil
    }

    static func parse(_ s: ByteSource) throws -> MediaFile {
        let file = MediaFile(source: s)
        var moov: Range<Int>?
        var fragmented = false
        for box in children(s, 0..<s.count) {
            if box.type == "moov" { moov = box.payload }
            if box.type == "moof" { fragmented = true }
        }
        guard let moov else {
            throw DemuxError(message: "This video has no index yet. It may still be copying to your phone.")
        }

        var movieDuration = 0.0
        var trackNumber = 0
        for box in children(s, moov) {
            if box.type == "mvhd" {
                let p = box.payload.lowerBound
                if s.u8(p) == 1 {
                    let scale = Double(s.u32(p + 20))
                    if scale > 0 { movieDuration = Double(s.u64(p + 24)) / scale }
                } else {
                    let scale = Double(s.u32(p + 12))
                    if scale > 0 { movieDuration = Double(s.u32(p + 16)) / scale }
                }
            } else if box.type == "trak" {
                trackNumber += 1
                if let track = parseTrak(s, box.payload, number: trackNumber) { file.tracks.append(track) }
            }
        }

        let hasSamples = file.tracks.contains { !$0.samples.isEmpty }
        if !hasSamples {
            throw DemuxError(message: fragmented
                ? "This is a fragmented MP4 (the kind made for streaming), which Multitool can't play yet."
                : "Couldn't find any video in this file.")
        }

        var end = movieDuration
        for track in file.tracks where track.kind == .video || track.kind == .audio {
            if let last = track.samples.last { end = max(end, last.pts + last.duration) }
        }
        file.duration = end
        return file
    }

    // MARK: Track

    private static func parseTrak(_ s: ByteSource, _ range: Range<Int>, number: Int) -> MediaTrack? {
        let track = MediaTrack(number: number)
        var timescale = 1000.0
        var handler = ""
        var editShift = 0
        var stbl: Range<Int>?

        for box in children(s, range) {
            if box.type == "tkhd" {
                // Bit 0 of the flags is "enabled"; the track is still kept when it is off.
            } else if box.type == "edts" {
                for e in children(s, box.payload) where e.type == "elst" {
                    let p = e.payload.lowerBound
                    let version = s.u8(p)
                    let count = s.u32(p + 4)
                    var q = p + 8
                    for _ in 0..<min(count, 8) {
                        let mediaTime = version == 1 ? s.u64(q + 8) : s.i32(q + 4)
                        if mediaTime >= 0 { editShift = mediaTime; break }
                        q += version == 1 ? 20 : 12
                    }
                }
            } else if box.type == "mdia" {
                for m in children(s, box.payload) {
                    let p = m.payload.lowerBound
                    switch m.type {
                    case "mdhd":
                        var packed = 0
                        if s.u8(p) == 1 {
                            timescale = Double(s.u32(p + 20))
                            packed = s.u16(p + 32)
                        } else {
                            timescale = Double(s.u32(p + 12))
                            packed = s.u16(p + 20)
                        }
                        let letters = [(packed >> 10) & 31, (packed >> 5) & 31, packed & 31].map { Character(UnicodeScalar(UInt8(max(0, min(255, $0 + 0x60))))) }
                        let code = String(letters)
                        if code != "```" && code != "und" { track.language = code }
                    case "hdlr":
                        handler = s.fourCC(p + 8)
                    case "minf":
                        for st in children(s, m.payload) where st.type == "stbl" { stbl = st.payload }
                    default: break
                    }
                }
            }
        }
        if timescale <= 0 { timescale = 1000 }

        switch handler {
        case "vide": track.kind = .video
        case "soun": track.kind = .audio
        case "sbtl", "text", "subt": track.kind = .subtitle
        default: track.kind = .other
        }
        guard let stbl, track.kind != .other else { return nil }
        parseStbl(s, stbl, track: track, timescale: timescale, shift: editShift)
        if track.kind == .subtitle { buildCues(s, track) }
        return track
    }

    // MARK: Sample tables

    private static func parseStbl(_ s: ByteSource, _ range: Range<Int>, track: MediaTrack, timescale: Double, shift: Int) {
        var stts: [(count: Int, delta: Int)] = []
        var ctts: [(count: Int, offset: Int)] = []
        var stsc: [(first: Int, perChunk: Int)] = []
        var sizes: [Int] = []
        var chunkOffsets: [Int] = []
        var syncSamples: Set<Int>?
        let limit = range.count

        for box in children(s, range) {
            let p = box.payload.lowerBound
            let available = box.payload.count
            switch box.type {
            case "stsd":
                parseStsd(s, p, box.payload.upperBound, track: track)
            case "stts":
                let n = min(s.u32(p + 4), available / 8)
                for i in 0..<n { stts.append((s.u32(p + 8 + i * 8), s.u32(p + 12 + i * 8))) }
            case "ctts":
                let n = min(s.u32(p + 4), available / 8)
                for i in 0..<n { ctts.append((s.u32(p + 8 + i * 8), s.i32(p + 12 + i * 8))) }
            case "stsc":
                let n = min(s.u32(p + 4), available / 12)
                for i in 0..<n { stsc.append((s.u32(p + 8 + i * 12), s.u32(p + 12 + i * 12))) }
            case "stsz":
                let fixed = s.u32(p + 4)
                let count = s.u32(p + 8)
                if fixed != 0 {
                    sizes = Array(repeating: fixed, count: min(count, limit * 8))
                } else {
                    let n = min(count, available / 4)
                    sizes.reserveCapacity(n)
                    for i in 0..<n { sizes.append(s.u32(p + 12 + i * 4)) }
                }
            case "stco":
                let n = min(s.u32(p + 4), available / 4)
                chunkOffsets.reserveCapacity(n)
                for i in 0..<n { chunkOffsets.append(s.u32(p + 8 + i * 4)) }
            case "co64":
                let n = min(s.u32(p + 4), available / 8)
                chunkOffsets.reserveCapacity(n)
                for i in 0..<n { chunkOffsets.append(s.u64(p + 8 + i * 8)) }
            case "stss":
                let n = min(s.u32(p + 4), available / 4)
                var set = Set<Int>()
                for i in 0..<n { set.insert(s.u32(p + 8 + i * 4)) }
                syncSamples = set
            default: break
            }
        }

        guard !sizes.isEmpty, !chunkOffsets.isEmpty, !stsc.isEmpty else { return }

        var samples: [MediaSample] = []
        samples.reserveCapacity(sizes.count)
        var sampleIndex = 0
        var dts = 0
        var sttsIndex = 0
        var sttsLeft = stts.first?.count ?? 0
        var cttsIndex = 0
        var cttsLeft = ctts.first?.count ?? 0
        var stscIndex = 0

        for chunk in 0..<chunkOffsets.count {
            while stscIndex + 1 < stsc.count, stsc[stscIndex + 1].first <= chunk + 1 { stscIndex += 1 }
            var offset = chunkOffsets[chunk]
            for _ in 0..<stsc[stscIndex].perChunk {
                guard sampleIndex < sizes.count else { break }
                let size = sizes[sampleIndex]

                while sttsLeft == 0, sttsIndex + 1 < stts.count {
                    sttsIndex += 1
                    sttsLeft = stts[sttsIndex].count
                }
                let delta = sttsIndex < stts.count ? stts[sttsIndex].delta : 0
                if sttsLeft > 0 { sttsLeft -= 1 }

                var composition = 0
                if !ctts.isEmpty {
                    while cttsLeft == 0, cttsIndex + 1 < ctts.count {
                        cttsIndex += 1
                        cttsLeft = ctts[cttsIndex].count
                    }
                    composition = cttsIndex < ctts.count ? ctts[cttsIndex].offset : 0
                    if cttsLeft > 0 { cttsLeft -= 1 }
                }

                let sync = syncSamples == nil || syncSamples!.contains(sampleIndex + 1)
                samples.append(MediaSample(
                    offset: offset, size: size,
                    pts: Double(dts + composition - shift) / timescale,
                    dts: Double(dts - shift) / timescale,
                    duration: Double(delta) / timescale,
                    sync: sync))
                offset += size
                dts += delta
                sampleIndex += 1
            }
        }
        track.samples = samples
    }

    // MARK: Sample description (codec)

    private static func parseStsd(_ s: ByteSource, _ p: Int, _ end: Int, track: MediaTrack) {
        let e = p + 8                       // first entry (after version/flags and the entry count)
        guard s.u32(p + 4) >= 1, e + 16 <= end else { return }
        let entrySize = s.u32(e)
        let entryEnd = min(e + entrySize, end)
        let format = s.fourCC(e + 4)
        track.rawCodec = format

        switch track.kind {
        case .video:
            track.width = s.u16(e + 32)
            track.height = s.u16(e + 34)
            guard e + 86 <= entryEnd else { return }
            for child in children(s, (e + 86)..<entryEnd) {
                if child.type == "avcC" { track.codec = "avc"; track.codecPrivate = s.bytes(child.payload.lowerBound, child.payload.count) }
                if child.type == "hvcC" { track.codec = "hevc"; track.codecPrivate = s.bytes(child.payload.lowerBound, child.payload.count) }
                if child.type == "av1C" { track.codec = "av1"; track.codecPrivate = s.bytes(child.payload.lowerBound, child.payload.count) }
            }
            if track.codec.isEmpty { track.codec = format == "vp09" ? "vp9" : (format == "av01" ? "av1" : format) }
        case .audio:
            let version = s.u16(e + 16)
            track.channels = s.u16(e + 24)
            track.sampleRate = Double(s.u16(e + 32))
            let childStart = e + 36 + (version == 1 ? 16 : (version == 2 ? 32 : 0))
            guard childStart <= entryEnd else { return }
            switch format {
            case "ac-3": track.codec = "ac3"
            case "ec-3": track.codec = "eac3"
            case "fLaC": track.codec = "flac"
            case "Opus": track.codec = "opus"
            case ".mp3": track.codec = "mp3"
            case "mp4a": track.codec = "aac"
            default: track.codec = format
            }
            var boxes = children(s, childStart..<entryEnd)
            for box in boxes where box.type == "wave" { boxes += children(s, box.payload) }
            for box in boxes where box.type == "esds" {
                if let es = parseESDS(s, box.payload) {
                    if es.objectType == 0x69 || es.objectType == 0x6B { track.codec = "mp3" }
                    track.codecPrivate = es.asc
                    if let info = AACConfig.parse(es.asc), track.codec == "aac" {
                        track.sampleRate = info.sampleRate
                        if info.channels > 0 { track.channels = info.channels }
                    }
                }
            }
        case .subtitle:
            if format == "tx3g" { track.codec = "tx3g" } else { track.codec = format }
        case .other: break
        }
    }

    private static func parseESDS(_ s: ByteSource, _ range: Range<Int>) -> (objectType: Int, asc: Data)? {
        var p = range.lowerBound + 4
        func descriptor(_ pos: inout Int) -> (tag: Int, size: Int)? {
            guard pos < range.upperBound else { return nil }
            let tag = s.u8(pos)
            pos += 1
            var size = 0
            for _ in 0..<4 {
                let b = s.u8(pos)
                pos += 1
                size = (size << 7) | (b & 0x7F)
                if b & 0x80 == 0 { break }
            }
            return (tag, size)
        }
        guard let es = descriptor(&p), es.tag == 3 else { return nil }
        p += 2
        let flags = s.u8(p)
        p += 1
        if flags & 0x80 != 0 { p += 2 }
        if flags & 0x40 != 0 { p += 1 + s.u8(p) }
        if flags & 0x20 != 0 { p += 2 }
        guard let config = descriptor(&p), config.tag == 4 else { return nil }
        let objectType = s.u8(p)
        p += 13
        guard let specific = descriptor(&p), specific.tag == 5 else { return (objectType, Data()) }
        return (objectType, s.bytes(p, specific.size))
    }

    // MARK: Text subtitles (tx3g)

    private static func buildCues(_ s: ByteSource, _ track: MediaTrack) {
        guard track.codec == "tx3g" else { return }
        var cues: [SubtitleCue] = []
        for sample in track.samples where sample.size > 2 {
            let length = s.u16(sample.offset)
            guard length > 0, length <= sample.size - 2 else { continue }
            let text = String(data: s.bytes(sample.offset + 2, length), encoding: .utf8) ?? ""
            let cleaned = SubtitleParser.clean(text)
            if !cleaned.isEmpty {
                cues.append(SubtitleCue(start: sample.pts, end: sample.pts + max(sample.duration, 0.5), text: cleaned))
            }
        }
        track.cues = cues
    }
}
