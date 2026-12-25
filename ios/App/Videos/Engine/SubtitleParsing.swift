import Foundation

struct SubtitleCue {
    var start: Double
    var end: Double
    var text: String
}

/// Our own subtitle reader: SRT, WebVTT and ASS/SSA files, plus the text subtitles stored inside MKV and MP4 files.
/// Styling (fonts, positions, karaoke effects) is dropped on purpose; only the words and their timing are kept.
enum SubtitleParser {
    static func parseFile(_ url: URL) -> [SubtitleCue] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        var text: String
        let head = [UInt8](data.prefix(2))
        if head == [0xFF, 0xFE] || head == [0xFE, 0xFF] {
            text = String(data: data, encoding: .utf16) ?? ""
        } else {
            text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) ?? ""
        }
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
        text = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")

        var cues: [SubtitleCue]
        switch url.pathExtension.lowercased() {
        case "ass", "ssa": cues = parseASS(text)
        default: cues = parseCueBlocks(text)
        }
        cues.sort { $0.start < $1.start }
        return cues
    }

    // MARK: SRT and WebVTT

    static func parseCueBlocks(_ text: String) -> [SubtitleCue] {
        var cues: [SubtitleCue] = []
        let normalized = text.replacingOccurrences(of: "\n[ \t]+\n", with: "\n\n", options: .regularExpression)
        for block in normalized.components(separatedBy: "\n\n") {
            let lines = block.components(separatedBy: "\n")
            guard let index = lines.firstIndex(where: { $0.contains("-->") }) else { continue }
            let parts = lines[index].components(separatedBy: "-->")
            guard parts.count >= 2 else { continue }
            let endText = parts[1].trimmingCharacters(in: .whitespaces).split(separator: " ").first.map(String.init) ?? ""
            guard let start = parseTime(parts[0]), let end = parseTime(endText) else { continue }
            let body = lines[(index + 1)...].joined(separator: "\n")
            let cleaned = clean(body)
            if !cleaned.isEmpty { cues.append(SubtitleCue(start: start, end: end, text: cleaned)) }
        }
        return cues
    }

    /// "01:02:03,500", "01:02:03.500" or "02:03.500" -> seconds.
    static func parseTime(_ raw: String) -> Double? {
        let t = raw.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
        let parts = t.split(separator: ":").map(String.init)
        guard parts.count >= 2, parts.count <= 3 else { return nil }
        var seconds = 0.0
        for part in parts {
            guard let value = Double(part) else { return nil }
            seconds = seconds * 60 + value
        }
        return seconds
    }

    // MARK: ASS / SSA

    static func parseASS(_ text: String) -> [SubtitleCue] {
        var inEvents = false
        var format: [String] = []
        var cues: [SubtitleCue] = []
        for rawLine in text.components(separatedBy: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("[") {
                inEvents = line.lowercased() == "[events]"
                continue
            }
            guard inEvents else { continue }
            let lower = line.lowercased()
            if lower.hasPrefix("format:") {
                format = line.dropFirst(7).split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
            } else if lower.hasPrefix("dialogue:") {
                let columns = max(format.count, 10)
                let fields = splitLimited(String(line.dropFirst(9)).trimmingCharacters(in: .whitespaces), columns)
                let startIndex = format.firstIndex(of: "start") ?? 1
                let endIndex = format.firstIndex(of: "end") ?? 2
                let textIndex = format.firstIndex(of: "text") ?? (columns - 1)
                guard fields.count > max(startIndex, endIndex, textIndex),
                      let start = parseTime(fields[startIndex]), let end = parseTime(fields[endIndex]) else { continue }
                if let cue = makeASSCue(fields[textIndex], start: start, end: end) { cues.append(cue) }
            }
        }
        return cues
    }

    /// The text of a subtitle block inside an MKV file: "ReadOrder,Layer,Style,Name,MarginL,MarginR,MarginV,Effect,Text".
    static func assBlock(_ raw: String, start: Double, end: Double) -> SubtitleCue? {
        let fields = splitLimited(raw, 9)
        guard let text = fields.last, fields.count == 9 else { return nil }
        return makeASSCue(text, start: start, end: end)
    }

    private static func makeASSCue(_ text: String, start: Double, end: Double) -> SubtitleCue? {
        if text.contains("\\p1") { return nil }   // vector drawings, not words
        let cleaned = clean(text)
        return cleaned.isEmpty ? nil : SubtitleCue(start: start, end: end, text: cleaned)
    }

    /// Splits at commas, but at most `n - 1` times (the last field may contain commas).
    static func splitLimited(_ s: String, _ n: Int) -> [String] {
        var out: [String] = []
        var current = ""
        for ch in s {
            if ch == "," && out.count < n - 1 {
                out.append(current)
                current = ""
            } else {
                current.append(ch)
            }
        }
        out.append(current)
        return out
    }

    // MARK: Text

    static func clean(_ raw: String) -> String {
        var s = raw
        s = s.replacingOccurrences(of: "\\N", with: "\n").replacingOccurrences(of: "\\n", with: "\n").replacingOccurrences(of: "\\h", with: " ")
        s = s.replacingOccurrences(of: "\\{[^}]*\\}", with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: "&nbsp;", with: " ").replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">").replacingOccurrences(of: "&amp;", with: "&")
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
