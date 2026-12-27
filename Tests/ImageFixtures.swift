import AppKit
import CoreImage
import ImageIO

enum ImageFixtures {
    static let ci = CIContext(options: [.cacheIntermediates: false])
    static let base = ["A-left-1", "B-right-2", "C-lower-3"]

    static func symbol(_ text: String, scale: CGFloat) -> CGImage {
        let generator = CIFilter(name: "CIQRCodeGenerator")!
        generator.setValue(Data(text.utf8), forKey: "inputMessage")
        generator.setValue("Q", forKey: "inputCorrectionLevel")
        let image = generator.outputImage!.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        return ci.createCGImage(image, from: image.extent)!
    }

    static func canvas(_ width: Int, _ height: Int, alpha: Bool = false) -> CGContext {
        let rect = CGRect(x: 0, y: 0, width: width, height: height)
        let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        if alpha { ctx.clear(rect) }
        else { ctx.setFillColor(CGColor(gray: 1, alpha: 1)); ctx.fill(rect) }
        ctx.interpolationQuality = .none
        return ctx
    }

    static func file(_ image: CGImage, in root: URL, named name: String, orientation: Int,
                     jpeg: Bool = true) -> URL {
        let url = root.appendingPathComponent(name + (jpeg ? ".jpg" : ".png"))
        let type = jpeg ? "public.jpeg" : "public.png"
        let writer = CGImageDestinationCreateWithURL(url as CFURL, type as CFString, 1, nil)!
        CGImageDestinationAddImage(writer, image, [
            kCGImagePropertyOrientation: orientation, kCGImageDestinationLossyCompressionQuality: 0.94] as CFDictionary)
        precondition(CGImageDestinationFinalize(writer))
        return url
    }

    static func verify(in root: URL) throws -> Bool {
        let sheet = canvas(1200, 900)
        for (i, pos) in [(90, 520),(720,510),(110,90),(770,90)].enumerated() {
            let symbol = symbol(base[i % base.count], scale: 12)
            sheet.draw(symbol, in: CGRect(x: pos.0, y: pos.1, width: symbol.width, height: symbol.height))
        }
        let source = CIImage(cgImage: sheet.makeImage()!)
        var order = 0, rotated = 0, decoded = 0
        for (idx, inverse) in [1,2,3,4,5,8,7,6].enumerated() {
            let value = source.oriented(forExifOrientation: Int32(inverse))
            let raw = ci.createCGImage(value, from: value.extent)!
            let file = file(raw, in: root, named: "sheet-\(idx+1)", orientation: idx+1)
            let corrected = try QRScanner.image(at: file)
            let result = try QRScanner.read(corrected)
            if result == base { order += 1 }
            if Set(result) == Set(base) { decoded += 1 }
            if corrected.width == 1200, corrected.height == 900 { rotated += 1 }
            print("EXIF \(idx+1)", corrected.width, corrected.height, result)
        }
        print("matches expected width and height \(rotated)/8, payloads \(decoded)/8, ordered \(order)/8")
        // A QR printed with black ink on a transparent background.
        let ink = symbol(base[0], scale: 10)
        var correctAlpha = true
        for name in ["black", "white"] {
            let transparent = canvas(ink.width + 160, ink.height + 160, alpha: true)
            let full = CGRect(x: 0, y: 0, width: transparent.width, height: transparent.height)
            transparent.setFillColor(CGColor(gray: 1, alpha: 1))
            transparent.fill(full)
            transparent.draw(ink, in: CGRect(x: 80, y: 80, width: ink.width, height: ink.height))
            let bytes = transparent.data!.assumingMemoryBound(to: UInt8.self)
            for y in 0..<transparent.height {
                for x in 0..<transparent.width {
                    let p = y * transparent.bytesPerRow + 4*x
                    if bytes[p] > 127 { for j in 0..<4 { bytes[p+j] = 0 } }
                    else if name == "white" { for j in 0..<3 { bytes[p+j] = 255 } }
                }
            }
            let path = file(transparent.makeImage()!, in: root, named: name + "-ink", orientation: 1, jpeg: false)
            let values = try QRScanner.read(QRScanner.image(at: path))
            print("transparent ink:", name, values)
            correctAlpha = correctAlpha && values == [base[0]]
        }
        return order == 8 && rotated == 8 && decoded == 8 && correctAlpha
    }
}
