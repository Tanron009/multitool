import Foundation
import AVFoundation

enum VideoPrepError: LocalizedError {
    case tooLong
    case tooLarge
    case failed

    var errorDescription: String? {
        switch self {
        case .tooLong: return "That video is longer than 6 minutes. Trim it and try again."
        case .tooLarge: return "That video is still too large after compressing. Try a shorter clip."
        case .failed: return "Couldn't prepare that video."
        }
    }
}

/// Shrinks a video before upload. Gemini samples video at roughly one frame per second, so a
/// 540p copy loses nothing it can use, and the upload is a fraction of the size.
enum VideoPrep {
    static let maxSeconds: Double = 6 * 60
    static let maxBytes: Int64 = 70 * 1024 * 1024 // the backend refuses anything over 80 MB

    static func prepare(_ input: URL) async throws -> URL {
        let asset = AVURLAsset(url: input)
        let duration = try await asset.load(.duration).seconds
        if duration.isFinite && duration > maxSeconds { throw VideoPrepError.tooLong }

        for preset in [AVAssetExportPreset960x540, AVAssetExportPreset640x480] {
            let out = try await export(asset, preset: preset)
            if fileSize(out) <= maxBytes { return out }
            try? FileManager.default.removeItem(at: out)
        }
        throw VideoPrepError.tooLarge
    }

    private static func export(_ asset: AVAsset, preset: String) async throws -> URL {
        guard let session = AVAssetExportSession(asset: asset, presetName: preset) else { throw VideoPrepError.failed }
        let out = FileManager.default.temporaryDirectory.appendingPathComponent("recipe-\(UUID().uuidString).mp4")
        session.outputURL = out
        session.outputFileType = .mp4
        session.shouldOptimizeForNetworkUse = true
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            session.exportAsynchronously { cont.resume() }
        }
        guard session.status == .completed else {
            try? FileManager.default.removeItem(at: out)
            throw VideoPrepError.failed
        }
        return out
    }

    private static func fileSize(_ url: URL) -> Int64 {
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        return (attrs?[.size] as? NSNumber)?.int64Value ?? 0
    }
}
