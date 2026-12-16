import AppKit
import CoreImage
import ImageIO
import UniformTypeIdentifiers
import Vision

/// Makes the widget's large character art on this Mac: macOS's subject lifting (the same feature as
/// "Copy Subject" in Photos) cuts the main character out of a game's key art, background or box art.
/// Nothing is sent anywhere. A cut-out that is tiny, mostly lettering, or many small pieces is thrown
/// away, and the widget shows the game's background scene instead.
enum CharacterArt {
    enum Outcome { case made, rejected(String) }

    /// Tries each image in turn and saves the first good cut-out as a PNG at `dest`.
    static func make(from sources: [URL], to dest: URL) -> Outcome {
        var reasons: [String] = []
        for src in sources {
            switch cutOut(src, to: dest) {
            case .made: return .made
            case .rejected(let why): reasons.append("\(src.lastPathComponent): \(why)")
            }
        }
        return .rejected(reasons.isEmpty ? "no art to cut from" : reasons.joined(separator: "; "))
    }

    static func cutOut(_ src: URL, to dest: URL) -> Outcome {
        guard let source = CGImageSourceCreateWithURL(src as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return .rejected("couldn't read the image") }
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        let request = VNGenerateForegroundInstanceMaskRequest()
        do { try handler.perform([request]) } catch { return .rejected("subject lifting failed: \(error.localizedDescription)") }
        guard let obs = request.results?.first, !obs.allInstances.isEmpty else { return .rejected("no character found") }

        // Size of each subject, from the mask (one label per subject, 0 is the background).
        let mask = obs.instanceMask
        CVPixelBufferLockBaseAddress(mask, .readOnly)
        let mw = CVPixelBufferGetWidth(mask), mh = CVPixelBufferGetHeight(mask)
        let row = CVPixelBufferGetBytesPerRow(mask)
        var area: [Int: Int] = [:]
        if let base = CVPixelBufferGetBaseAddress(mask) {
            let p = base.assumingMemoryBound(to: UInt8.self)
            for y in 0..<mh {
                for x in 0..<mw {
                    let label = Int(p[y * row + x])
                    if label != 0 { area[label, default: 0] += 1 }
                }
            }
        }
        CVPixelBufferUnlockBaseAddress(mask, .readOnly)
        let total = Double(mw * mh)
        let ranked = area.sorted { $0.value > $1.value }
        guard let biggest = ranked.first, total > 0 else { return .rejected("no character found") }
        let allForeground = Double(ranked.reduce(0) { $0 + $1.value })

        // The main character, plus a second figure only when it's nearly as big (a duo on the cover).
        var picked = IndexSet(integer: biggest.key)
        if ranked.count > 1, Double(ranked[1].value) >= 0.6 * Double(biggest.value) { picked.insert(ranked[1].key) }
        let pickedArea = picked.reduce(0.0) { $0 + Double(area[$1] ?? 0) }

        if pickedArea / total < 0.06 { return .rejected("character too small (\(Int(pickedArea / total * 100))% of the picture)") }
        if ranked.count >= 5 && Double(biggest.value) / allForeground < 0.4 {
            return .rejected("several scattered subjects, no clear main character")
        }

        guard let buffer = try? obs.generateMaskedImage(ofInstances: picked, from: handler, croppedToInstancesExtent: true)
        else { return .rejected("couldn't cut the character out") }
        let ci = CIImage(cvPixelBuffer: buffer)
        let ctx = CIContext()
        guard var cut = ctx.createCGImage(ci, from: ci.extent) else { return .rejected("couldn't cut the character out") }

        // A wide, short cut-out is nearly always a title, not a character.
        let aspect = Double(cut.width) / Double(max(cut.height, 1))
        if aspect > 2.2 { return .rejected("cut-out is a wide strip, probably the title") }
        // Mostly lettering: the subject is the logo.
        let text = textCoverage(cut)
        if text > 0.25 { return .rejected("cut-out is mostly lettering (\(Int(text * 100))%)") }

        // Keep it a sensible size for the widget (it draws at most about 620 px).
        let longest = max(cut.width, cut.height)
        if longest > 1400, let small = scaled(cut, by: 1400.0 / Double(longest)) { cut = small }
        guard let out = CGImageDestinationCreateWithURL(dest as CFURL, UTType.png.identifier as CFString, 1, nil)
        else { return .rejected("couldn't save the cut-out") }
        CGImageDestinationAddImage(out, cut, nil)
        return CGImageDestinationFinalize(out) ? .made : .rejected("couldn't save the cut-out")
    }

    /// The share of the picture covered by text, from 0 to 1.
    static func textCoverage(_ image: CGImage) -> Double {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .fast
        request.usesLanguageCorrection = false
        let handler = VNImageRequestHandler(cgImage: flattened(image) ?? image, options: [:])
        guard (try? handler.perform([request])) != nil else { return 0 }
        let boxes = (request.results ?? []).map(\.boundingBox)
        return min(1, boxes.reduce(0) { $0 + Double($1.width * $1.height) })
    }

    /// The image over a mid-grey backdrop, so lettering on a transparent cut-out can be read.
    private static func flattened(_ image: CGImage) -> CGImage? {
        let w = image.width, h = image.height
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.setFillColor(CGColor(gray: 0.5, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage()
    }

    private static func scaled(_ image: CGImage, by f: Double) -> CGImage? {
        let w = max(1, Int(Double(image.width) * f)), h = max(1, Int(Double(image.height) * f))
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage()
    }

    /// For a background: true when it's mostly lettering (a title card) or mostly see-through.
    static func isPoorBackground(_ file: URL) -> String? {
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil) else { return "couldn't read it" }
        let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                     kCGImageSourceThumbnailMaxPixelSize: 400]
        guard let thumb = CGImageSourceCreateThumbnailAtIndex(source, 0, opts as CFDictionary) else { return "couldn't read it" }
        if transparentShare(thumb) > 0.3 { return "mostly see-through, a logo rather than a scene" }
        let text = textCoverage(thumb)
        if text > 0.2 { return "mostly lettering (\(Int(text * 100))%)" }
        return nil
    }

    private static func transparentShare(_ image: CGImage) -> Double {
        guard image.alphaInfo != .none, image.alphaInfo != .noneSkipLast, image.alphaInfo != .noneSkipFirst else { return 0 }
        let w = image.width, h = image.height
        var px = [UInt8](repeating: 0, count: w * h * 4)
        guard let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return 0 }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        var clear = 0
        for i in stride(from: 3, to: px.count, by: 4) where px[i] < 20 { clear += 1 }
        return Double(clear) / Double(w * h)
    }
}
