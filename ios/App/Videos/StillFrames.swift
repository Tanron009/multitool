import CoreImage
import UIKit
import Vision

/// Picks a nice picture out of an episode: a few random moments are decoded (only key frames, so it is fast),
/// each one is rated (not too dark, some detail, a face if one can be found) and the best one is cropped
/// around the face or the main subject. Used for the banner on the home screen.
enum StillFrames {
    private static let ciContext = CIContext(options: [.cacheIntermediates: false])

    static func bestFrameJPEG(of url: URL, cropRatio: CGFloat = 0.82, samples: Int = 5, maxHeight: CGFloat = 1080, quality: CGFloat = 0.85) -> Data? {
        guard let file = try? NativeEngine.open(url) else { return nil }
        guard let video = file.tracks.first(where: {
            $0.kind == .video && Codecs.softwareVideo[$0.codec] != nil && !$0.encoded && !$0.samples.isEmpty
        }), let decoderName = Codecs.softwareVideo[video.codec] else { return nil }

        let keyframes = video.samples.filter { $0.sync }
        guard !keyframes.isEmpty else { return nil }
        let duration = max(file.duration, keyframes.last?.pts ?? 0)
        let low = duration > 600 ? 0.15 : 0.08      // skip the opening
        let high = duration > 600 ? 0.78 : 0.92     // and the ending credits

        var chosen: [MediaSample] = []
        var tries = 0
        while chosen.count < samples && tries < samples * 6 {
            tries += 1
            let target = duration * Double.random(in: low...high)
            guard let nearest = keyframes.min(by: { abs($0.pts - target) < abs($1.pts - target) }) else { break }
            if !chosen.contains(where: { abs($0.pts - nearest.pts) < 1 }) { chosen.append(nearest) }
        }

        var best: (score: Double, image: CGImage, focus: CGFloat)?
        for sample in chosen {
            guard let image = decode(sample, file: file, video: video, decoderName: decoderName, maxHeight: maxHeight) else { continue }
            let rated = rate(image)
            if best == nil || rated.score > best!.score { best = (rated.score, image, rated.focus) }
        }
        guard let best else { return nil }

        let width = CGFloat(best.image.width)
        let height = CGFloat(best.image.height)
        let cropWidth = min(width, height * cropRatio)
        let x = min(max(best.focus * width - cropWidth / 2, 0), width - cropWidth)
        let cropped = best.image.cropping(to: CGRect(x: x, y: 0, width: cropWidth, height: height)) ?? best.image
        return UIImage(cgImage: cropped).jpegData(compressionQuality: quality)
    }

    // MARK: Decoding one key frame

    private static func decode(_ sample: MediaSample, file: MediaFile, video: MediaTrack, decoderName: String, maxHeight: CGFloat) -> CGImage? {
        let extra = [UInt8](video.codecPrivate)
        guard let d = extra.withUnsafeBufferPointer({ buffer in sw_open(decoderName, buffer.baseAddress, Int32(extra.count), 0, 0, 1) }) else { return nil }
        defer { sw_close(d) }

        let packet = file.source.bytes(sample.offset, sample.size)
        guard sample.size > 0, packet.count == sample.size else { return nil }
        packet.withUnsafeBytes { raw in
            _ = sw_send(d, raw.bindMemory(to: UInt8.self).baseAddress, Int32(packet.count), 0, 0)
        }
        _ = sw_send(d, nil, 0, 0, 0)

        var received: Int32 = 0
        for _ in 0..<6 {
            received = sw_receive(d)
            if received != 0 { break }
        }
        guard received == 1, sw_video_kind(d) != 0 else { return nil }

        let tenBit = sw_video_kind(d) == 2
        let fullRange = sw_video_full_range(d) != 0
        let format: OSType
        switch (tenBit, fullRange) {
        case (true, true): format = kCVPixelFormatType_420YpCbCr10BiPlanarFullRange
        case (true, false): format = kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
        case (false, true): format = kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
        case (false, false): format = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        }
        let attributes = [kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any]()] as CFDictionary
        var pixels: CVPixelBuffer?
        guard CVPixelBufferCreate(kCFAllocatorDefault, Int(sw_width(d)), Int(sw_height(d)), format, attributes, &pixels) == kCVReturnSuccess,
              let pixels else { return nil }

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
        case 2:
            CVBufferSetAttachment(pixels, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_601_4, .shouldPropagate)
            CVBufferSetAttachment(pixels, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_SMPTE_C, .shouldPropagate)
        default:
            CVBufferSetAttachment(pixels, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)
            CVBufferSetAttachment(pixels, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2, .shouldPropagate)
        }
        CVBufferSetAttachment(pixels, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2, .shouldPropagate)

        var picture = CIImage(cvPixelBuffer: pixels)
        let scale = min(1, maxHeight / picture.extent.height)
        if scale < 1 { picture = picture.transformed(by: CGAffineTransform(scaleX: scale, y: scale)) }
        return ciContext.createCGImage(picture, from: picture.extent, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
    }

    // MARK: Rating a picture

    /// Higher is better. `focus` is where the main subject sits from left (0) to right (1).
    private static func rate(_ image: CGImage) -> (score: Double, focus: CGFloat) {
        var score = 0.0
        var focus: CGFloat = 0.5

        // Brightness and contrast, measured on a tiny grey copy.
        let w = 64, h = 36
        var grey = [UInt8](repeating: 0, count: w * h)
        grey.withUnsafeMutableBytes { buffer in
            if let context = CGContext(
                data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) {
                context.interpolationQuality = .low
                context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            }
        }
        let values = grey.map { Double($0) / 255 }
        let mean = values.reduce(0, +) / Double(values.count)
        let variance = values.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(values.count)
        if mean < 0.14 || mean > 0.93 { score -= 3 }
        score += min(variance.squareRoot() / 0.2, 1.2)

        // A face if one can be found, otherwise whatever stands out the most.
        let faceRequest = VNDetectFaceRectanglesRequest()
        let saliencyRequest = VNGenerateAttentionBasedSaliencyImageRequest()
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        try? handler.perform([faceRequest, saliencyRequest])

        let faces = faceRequest.results ?? []
        if let biggest = faces.max(by: { $0.boundingBox.width * $0.boundingBox.height < $1.boundingBox.width * $1.boundingBox.height }) {
            let area = Double(biggest.boundingBox.width * biggest.boundingBox.height)
            score += 3 + 4 * min(area / 0.05, 1.5) + (faces.count > 1 ? 0.5 : 0)
            focus = biggest.boundingBox.midX
        } else if let object = saliencyRequest.results?.first?.salientObjects?.first {
            score += min(Double(object.boundingBox.width * object.boundingBox.height) / 0.3, 1)
            focus = object.boundingBox.midX
        }
        return (score, focus)
    }
}
