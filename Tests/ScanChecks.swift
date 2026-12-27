import Foundation
import CoreGraphics
import ImageIO

enum ScanChecks {
    typealias Hit = (text: String, box: CGRect)

    // Four intensity levels stand in for labelled corners in an asymmetric JPEG.
    // Using ImageIO throughout also exercises what the file picker actually reads.
    static func corners(width: Int = 360, height: Int = 200) -> CGImage {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(),
                                bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        for index in 0..<4 {
            context.setFillColor(gray: CGFloat(index) / 3, alpha: 1)
            context.fill(CGRect(x: index % 2 * width / 2, y: (1 - index / 2) * height / 2,
                                width: width / 2, height: height / 2))
        }
        return context.makeImage()!
    }

    static func jpeg(_ image: CGImage, orientation: Int, in directory: URL) throws -> URL {
        let path = directory.appendingPathComponent("direction-\(orientation).jpg")
        guard let out = CGImageDestinationCreateWithURL(path as CFURL, "public.jpeg" as CFString, 1, nil) else {
            throw ScannerError.unreadableImage
        }
        let parameters: [CFString: Any] = [kCGImagePropertyOrientation: orientation,
                                            kCGImageDestinationLossyCompressionQuality: 0.95]
        CGImageDestinationAddImage(out, image, parameters as CFDictionary)
        guard CGImageDestinationFinalize(out) else { throw ScannerError.unreadableImage }
        return path
    }

    static func signature(_ image: CGImage) -> String {
        let ctx = CGContext(data: nil, width: 2, height: 2, bitsPerComponent: 8,
                            bytesPerRow: 2, space: CGColorSpaceCreateDeviceGray(),
                            bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        ctx.interpolationQuality = .none
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: 2, height: 2))
        let bytes = ctx.data!.assumingMemoryBound(to: UInt8.self)
        return (0..<4).map { String(Int((Double(bytes[$0]) / 85).rounded())) }.joined()
    }

    static func permutations(_ hits: [Hit]) -> [[Hit]] {
        guard !hits.isEmpty else { return [[]] }
        return hits.indices.flatMap { index -> [[Hit]] in
            var rest = hits
            let item = rest.remove(at: index)
            return permutations(rest).map { [item] + $0 }
        }
    }

    static func alphaPNG(in directory: URL) throws -> Bool {
        // Tiny alternating opaque / transparent modules on a large raster.
        // Verify file decoding preserves their alpha and position before Vision.
        let width = 4096, height = 2048
        let space = CGColorSpaceCreateDeviceRGB()
        let info = CGImageAlphaInfo.premultipliedLast.rawValue
        let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                            bytesPerRow: 0, space: space, bitmapInfo: info)!
        ctx.setFillColor(gray: 0, alpha: 1)
        let strip = CGRect(x: width - 80, y: 15, width: 64, height: 1)
        for offset in stride(from: 0, to: 64, by: 2) {
            ctx.fill(CGRect(x: strip.minX + CGFloat(offset), y: strip.minY, width: 1, height: 1))
        }
        let url = directory.appendingPathComponent("transparent.png")
        guard let out = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil),
              let source = ctx.makeImage() else { return false }
        CGImageDestinationAddImage(out, source, nil)
        guard CGImageDestinationFinalize(out) else { return false }
        let result = try QRScanner.image(at: url)
        guard result.width == width, result.height == height,
              let crop = result.cropping(to: CGRect(x: strip.minX, y: CGFloat(height) - strip.maxY,
                                                    width: strip.width, height: strip.height)) else { return false }
        let sample = CGContext(data: nil, width: 64, height: 1, bitsPerComponent: 8,
                               bytesPerRow: 0, space: space, bitmapInfo: info)!
        sample.draw(crop, in: CGRect(x: 0, y: 0, width: 64, height: 1))
        let bytes = sample.data!.assumingMemoryBound(to: UInt8.self)
        return (0..<64).allSatisfy { bytes[$0 * 4 + 3] == ($0.isMultiple(of: 2) ? 255 : 0) }
    }

    static func benchmark(in directory: URL) throws {
        let source = corners(width: 4096, height: 3072)
        for orientation in [1, 6] {
            let url = try jpeg(source, orientation: orientation, in: directory)
            var raw: [Double] = [], oriented: [Double] = []
            for run in 0..<8 {
                for legacy in (run.isMultiple(of: 2) ? [true, false] : [false, true]) {
                    let duration = try autoreleasepool {
                        let start = DispatchTime.now().uptimeNanoseconds
                        let decoded: CGImage
                        if legacy {
                            let input = CGImageSourceCreateWithURL(url as CFURL, nil)!
                            decoded = CGImageSourceCreateImageAtIndex(input, 0, nil)!
                        } else {
                            decoded = try QRScanner.image(at: url)
                        }
                        let stamp = signature(decoded)
                        let rotated = !legacy && orientation == 6
                        precondition(stamp == (rotated ? "2031" : "0123"))
                        precondition(decoded.width == (rotated ? 3072 : 4096))
                        return Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
                    }
                    if run > 0 {
                        if legacy { raw.append(duration) } else { oriented.append(duration) }
                    }
                }
            }
            print("4096x3072 JPEG EXIF", orientation, "median ms old", raw.sorted()[3], "new", oriented.sorted()[3])
        }
    }

    static func run(in directory: URL, order: ([Hit]) -> [String]) throws -> Int {
        var failures = 0
        let corners = corners()
        let expected = ["0123", "1032", "3210", "2301", "0213", "2031", "3120", "1302"]
        for orientation in 1...8 {
            let url = try jpeg(corners, orientation: orientation, in: directory)
            let source = CGImageSourceCreateWithURL(url as CFURL, nil)!
            let metadata = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
            precondition((metadata?[kCGImagePropertyOrientation] as? Int ?? 1) == orientation)
            let decoded = try QRScanner.image(at: url)
            let signature = signature(decoded)
            let correct = signature == expected[orientation - 1] &&
                decoded.width == (orientation > 4 ? 200 : 360) && decoded.height == (orientation > 4 ? 360 : 200)
            if !correct { failures += 1 }
            print("EXIF", orientation, decoded.width, decoded.height, signature, correct ? "pass" : "FAIL")
        }
        func item(_ text: String, _ x: CGFloat, _ y: CGFloat, size: CGFloat = 0.14) -> Hit {
            (text, CGRect(x: x, y: y - size/2, width: size, height: size))
        }
        let samples: [([Hit], [String])] = [
            ([item("A", 0.7, 0.80), item("B", 0.4, 0.76), item("C", 0.1, 0.72)], ["B", "A", "C"]),
            ([item("top", 0.7, 0.9, size: 0.02), item("bottom", 0.1, 0.86, size: 0.02)], ["top", "bottom"]),
            ([item("right", 0.7, 0.5), item("left", 0.1, 0.49), item("left", 0.2, 0.2),
              item("last", 0.7, 0.2)], ["left", "right", "last"]),
            ([item("乙", 0.3, 0.5), item("甲", 0.3, 0.5)], ["乙", "甲"].sorted()),
            ([], [])
        ]
        for (hits, expected) in samples {
            let variants = permutations(hits)
            let results = variants.map(order)
            let wrong = results.filter { $0 != expected }.count
            failures += wrong
            print("order", expected, "wrong", wrong, "/", variants.count, "distinct", Set(results).count)
        }
        return failures
    }
}
