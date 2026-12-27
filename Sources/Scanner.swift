import AppKit
import Vision
import ImageIO

enum ScannerError: LocalizedError {
    case unreadableImage
    var errorDescription: String? { "无法读取这张图片，请换一张 PNG、JPEG 或其他常见格式的图片。" }
}

enum QRScanner {
    typealias Symbol = (text: String, box: CGRect)

    // A Retina screenshot can contain an alpha channel with no transparent
    // pixels. Use the same provider copy as the solid-color check. Other
    // formats use Core Graphics for the opacity plane.
    enum Raster { case solid, opaque, unknown }
    static func classify(_ image: CGImage) -> Raster {
        let width = image.width, height = image.height, stride = image.bytesPerRow
        guard width > 1, height > 0, width <= 10_000_000 / height,
              width * height > 2_000_000, image.bitsPerPixel == 32,
              image.bitsPerComponent == 8, image.colorSpace?.model == .rgb,
              stride >= width * 4, stride <= 40_000_000 / height,
              let data = image.dataProvider?.data, CFDataGetLength(data) == height * stride,
              let bytes = CFDataGetBytePtr(data) else { return .unknown }
        return withExtendedLifetime(data) {
            if memcmp(bytes, bytes + 4, (width - 1) * 4) == 0,
               (1..<height).allSatisfy({ memcmp(bytes, bytes + $0 * stride, width * 4) == 0 }) {
                return .solid
            }
            let component: Int
            switch image.alphaInfo {
            case .first, .premultipliedFirst: component = 0
            case .last, .premultipliedLast: component = 3
            default: return .unknown
            }
            let alpha: Int
            switch image.bitmapInfo.intersection(.byteOrderMask) {
            case .byteOrder32Little: alpha = 3 - component
            case .byteOrderDefault, .byteOrder32Big: alpha = component
            default: return .unknown
            }
            let raw = UnsafeRawPointer(bytes)
            let end = (width / 4) * 16
            for row in 0..<height {
                let start = row * stride
                var bits = SIMD16<UInt8>(repeating: 255)
                var x = 0
                while x < end {
                    bits &= raw.loadUnaligned(fromByteOffset: start + x, as: SIMD16<UInt8>.self)
                    x += 16
                }
                if (bits[alpha] & bits[alpha+4] & bits[alpha+8] & bits[alpha+12]) != 255 { return .unknown }
                while x < width * 4 {
                    if bytes[start + x + alpha] != 255 { return .unknown }
                    x += 4
                }
            }
            return .opaque
        }
    }

    struct Report {
        let values: [String]
        let failedRegions: Int
        let regionCount: Int

        init(values: [String], failedRegions: Int = 0, regionCount: Int = 0) {
            self.values = values
            self.failedRegions = failedRegions
            self.regionCount = regionCount
        }
    }

    // Fast scans keep their early returns even when a page contains several
    // codes. In detailed mode a large hit is not evidence that the page is done.
    static func read(_ image: CGImage) throws -> [String] {
        try scan(image, detailed: false).values
    }

    // White and black symbols can coexist on a transparent sheet. A grayscale
    // conversion reveals dark ink; an opacity mask also reveals white ink.
    static func scan(_ image: CGImage, detailed: Bool) throws -> Report {
        let raster = classify(image)
        if raster == .solid { return Report(values: []) }
        var seed = try detect(image)
        let alpha: Bool
        switch image.alphaInfo {
        case .first, .last, .premultipliedFirst, .premultipliedLast: alpha = true
        default: alpha = false
        }
        let whole = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        let opacity = alpha && raster != .opaque ? opacityPlane(image, rect: whole) : nil
        let mask = opacity?.makeImage()
        var tiles = regions(width: image.width, height: image.height, detailed: detailed)
        // When both layers are present, prefer smaller crops on large, sparse
        // sheets. Most of the transparent regions can be skipped entirely.
        if !detailed && mask != nil && !tiles.isEmpty {
            let fine = regions(width: image.width, height: image.height, detailed: true)
            if (1...24).contains(fine.count) { tiles = fine }
        }
        if !detailed && !seed.isEmpty && mask == nil { return Report(values: orderedPayloads(seed)) }
        if tiles.isEmpty {
            if let mask {
                // A mask is supplementary. Keep any valid color reading.
                merge((try? detect(mask)) ?? [], into: &seed)
            }
            if !seed.isEmpty || !alpha { return Report(values: orderedPayloads(seed)) }
        }
        guard let plane = grayscale(image), let gray = plane.makeImage() else {
            return Report(values: orderedPayloads(seed))
        }
        let flat = uniform(plane, in: whole)
        if seed.isEmpty && alpha && !flat {
            seed = try detect(gray)
            if !detailed && !seed.isEmpty && mask == nil { return Report(values: orderedPayloads(seed)) }
        }
        var ordinary = Set<Int>(), masked = Set<Int>()
        for (index, tile) in tiles.enumerated() {
            if !flat && !uniform(plane, in: tile) { ordinary.insert(index) }
            if let opacity, mask != nil, !uniform(opacity, in: tile), !identical(plane, opacity, in: tile) {
                masked.insert(index)
            }
        }
        // Both layers of a region share its coordinates and failure count.
        let grid = tiles
        let active = ordinary.union(masked).sorted().map { grid[$0] }
        func read(_ layer: CGImage, _ tile: CGRect) throws -> [Symbol] {
            guard let piece = layer.cropping(to: tile) else { throw ScannerError.unreadableImage }
            return try detect(piece)
        }
        return try supplement(seed, tiles: active, width: image.width, height: image.height,
                              allowingPartial: detailed || mask != nil, additional: { tile in
            guard let mask, let index = grid.firstIndex(of: tile), masked.contains(index) else { return [] }
            return try read(mask, tile)
        }) { tile in
            guard let index = grid.firstIndex(of: tile), ordinary.contains(index) else { return [] }
            return try read(gray, tile)
        }
    }

    private static func merge(_ hits: [Symbol], into result: inout [Symbol]) {
        for hit in hits {
            if !result.contains(where: { $0.box.intersects(hit.box) && $0.text.utf8.elementsEqual(hit.text.utf8) }) {
                result.append(hit)
            }
        }
    }

    static func supplement(_ seed: [Symbol], tiles: [CGRect], width: Int, height: Int,
                           allowingPartial: Bool, additional: ((CGRect) throws -> [Symbol])? = nil,
                           lookup: (CGRect) throws -> [Symbol]) throws -> Report {
        var hits = seed
        var failures = 0
        for tile in tiles {
            var observations = [Symbol]()
            var failed = false
            func accept(_ read: (CGRect) throws -> [Symbol]) throws {
                do {
                    let layer = try autoreleasepool { try read(tile) }
                    merge(layer, into: &observations)
                } catch {
                    if !allowingPartial { throw error }
                    failed = true
                }
            }
            try accept(lookup)
            if let additional { try accept(additional) }
            if failed { failures += 1 }
            for hit in observations {
                let box = projected(hit.box, tile: tile, width: width, height: height)
                // Prefer the original position over a jittered duplicate.
                if seed.contains(where: { $0.box.intersects(box) && $0.text.utf8.elementsEqual(hit.text.utf8) }) { continue }
                hits.append((hit.text, box))
            }
        }
        return Report(values: orderedPayloads(hits), failedRegions: failures, regionCount: tiles.count)
    }

    private static func identical(_ a: CGContext, _ b: CGContext, in tile: CGRect) -> Bool {
        guard let ax = a.data, let bx = b.data else { return false }
        let row = Int(tile.minY), column = Int(tile.minX)
        for y in row..<(row + Int(tile.height)) {
            let left = ax.advanced(by: y * a.bytesPerRow + column)
            let right = bx.advanced(by: y * b.bytesPerRow + column)
            if memcmp(left, right, Int(tile.width)) != 0 { return false }
        }
        return true
    }

    // Draw into the same 8-bit storage used for Vision. Destination-out maps
    // solid ink to black, empty space to white, retaining antialiased edges.
    private static func opacityPlane(_ image: CGImage, rect: CGRect) -> CGContext? {
        guard let gray = makePlane(image), let storage = gray.data,
              let mask = CGContext(data: storage, width: image.width, height: image.height,
                                   bitsPerComponent: 8, bytesPerRow: gray.bytesPerRow,
                                   space: CGColorSpaceCreateDeviceGray(),
                                   bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue) else { return nil }
        memset(storage, 255, image.height * gray.bytesPerRow)
        mask.setBlendMode(.destinationOut)
        mask.interpolationQuality = .none
        mask.draw(image, in: rect)
        mask.flush()
        return uniform(gray, in: rect) ? nil : gray
    }

    // Only called with integer rectangles inside an 8-bit grayscale context.
    // Skip blank tiles without downsampling away a small code.
    private static func uniform(_ context: CGContext, in tile: CGRect) -> Bool {
        guard let bytes = context.data else { return false }
        let row = context.bytesPerRow, width = Int(tile.width)
        let origin = bytes.advanced(by: Int(tile.minY) * row + Int(tile.minX))
        if width > 1, memcmp(origin, origin.advanced(by: 1), width - 1) != 0 { return false }
        for y in 1..<Int(tile.height) {
            if memcmp(origin, origin.advanced(by: y * row), width) != 0 { return false }
        }
        return true
    }

    static func regions(width: Int, height: Int, detailed: Bool = false) -> [CGRect] {
        guard width > 0, height > 0, width <= 32_000_000 / height else { return [] }
        if detailed && max(width, height) > 768 {
            let fine = grid(width, height, side: 768, overlap: 112, cap: 64)
            if !fine.isEmpty { return fine }
            let medium = grid(width, height, side: 1024, overlap: 144, cap: 64)
            if !medium.isEmpty { return medium }
        }
        guard max(width, height) > 2200 else { return [] }
        return grid(width, height, side: 1536, overlap: 200, cap: 16)
    }

    private static func grid(_ width: Int, _ height: Int, side: Int, overlap: Int, cap: Int) -> [CGRect] {
        func starts(_ total: Int) -> [Int] {
            if total <= side { return [0] }
            let count = (total - overlap + (side - overlap) - 1) / (side - overlap)
            guard count <= cap else { return [] }
            return (0..<count).map { $0 * (total - side) / (count - 1) }
        }
        let xs = starts(width), ys = starts(height)
        guard xs.count * ys.count <= cap else { return [] }
        return ys.flatMap { y in xs.map { x in
            CGRect(x: x, y: y, width: min(width, side), height: min(height, side))
        } }
    }

    // Core Graphics crops count y from the top. Vision boxes point up.
    static func projected(_ box: CGRect, tile: CGRect, width: Int, height: Int) -> CGRect {
        let w = CGFloat(width), h = CGFloat(height)
        return CGRect(x: (tile.minX + tile.width * box.minX) / w,
                      y: (h - tile.maxY + tile.height * box.minY) / h,
                      width: tile.width * box.width / w,
                      height: tile.height * box.height / h)
    }

    private static func makePlane(_ image: CGImage) -> CGContext? {
        guard image.width > 0, image.height > 0, image.width <= 32_000_000 / image.height,
              let plane = CGContext(data: nil, width: image.width, height: image.height,
                bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        return plane
    }

    private static func grayscale(_ image: CGImage) -> CGContext? {
        guard let plane = makePlane(image) else { return nil }
        let rect = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        plane.setFillColor(gray: 1, alpha: 1)
        plane.fill(rect)
        plane.interpolationQuality = .none
        plane.draw(image, in: rect)
        return plane
    }

    private static func detect(_ image: CGImage) throws -> [Symbol] {
        let request = VNDetectBarcodesRequest()
        request.symbologies = [.qr]
        try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        return (request.results ?? []).compactMap { result in
            guard let text = result.payloadStringValue else { return nil }
            return (text, result.boundingBox)
        }
    }

    // Vision's origin is at the bottom left. A pairwise "nearly the same
    // height" comparator is not transitive. Build each row from a fixed anchor.
    static func orderedPayloads(_ hits: [(text: String, box: CGRect)]) -> [String] {
        let topDown = hits.sorted {
            if $0.box.midY != $1.box.midY { return $0.box.midY > $1.box.midY }
            if $0.box.minX != $1.box.minX { return $0.box.minX < $1.box.minX }
            if $0.box.height != $1.box.height { return $0.box.height > $1.box.height }
            return $0.text.utf8.lexicographicallyPrecedes($1.text.utf8)
        }
        // Two distinct QR labels can render identically. Keep the decoded UTF-8
        // sequence intact, while coalescing repeated detections across tiles.
        var seen = Set<Data>()
        var result: [String] = []
        var start = 0
        while start < topDown.count {
            let anchor = topDown[start].box
            var end = start + 1
            while end < topDown.count {
                let box = topDown[end].box
                let tolerance = min(0.05, min(anchor.height, box.height) / 2)
                guard anchor.midY - box.midY <= tolerance else { break }
                end += 1
            }
            // Use the original top-down rank as a deterministic tie breaker.
            let row = (start..<end).sorted { a, b in
                let x = topDown[a].box.minX, y = topDown[b].box.minX
                return x == y ? a < b : x < y
            }
            for index in row {
                let value = topDown[index].text
                if seen.insert(Data(value.utf8)).inserted { result.append(value) }
            }
            start = end
        }
        return result
    }

    static func image(at url: URL) throws -> CGImage {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              CGImageSourceGetCount(source) > 0 else { throw ScannerError.unreadableImage }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        if let orientation = properties?[kCGImagePropertyOrientation] as? Int, (2...8).contains(orientation) {
            // Apply EXIF before Vision computes coordinates. Force the full source
            // rather than an embedded thumbnail so small codes retain their pixels.
            guard let width = properties?[kCGImagePropertyPixelWidth] as? Int, width > 0,
                  let height = properties?[kCGImagePropertyPixelHeight] as? Int, height > 0 else {
                throw ScannerError.unreadableImage
            }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: max(width, height)
            ]
            guard let displayed = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
                throw ScannerError.unreadableImage
            }
            return displayed
        }
        guard let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw ScannerError.unreadableImage
        }
        return image
    }

    static func webURL(_ text: String) -> URL? {
        guard let url = URL(string: text),
              let scheme = url.scheme?.lowercased(),
              ["https", "http"].contains(scheme),
              let host = url.host, !host.isEmpty else { return nil }
        return url
    }
}
