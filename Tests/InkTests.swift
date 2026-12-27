import AppKit
import CoreImage

enum InkTests {
    // Positive tones draw that gray level on a clear background.
    // -1 and -2 place solid, respectively dark and inverted, labels.
    static func page(_ tones: [Int], width: Int, height: Int, side: Int) -> CGImage {
        let ctx = ImageFixtures.canvas(width, height, alpha:true)
        let step = width / tones.count
        for index in tones.indices {
            let text = "Q\(index)"
            let raw = ImageFixtures.symbol(text, scale:10)
            let cx = (index * step) + step / 2
            ctx.draw(raw, in:CGRect(x:cx-side/2,y:height/2-side/2,width:side,height:side))
        }
        let bytes = ctx.data!.assumingMemoryBound(to: UInt8.self)
        for y in (height/2-side/2)..<(height/2+side/2) {
            for x in 0..<width {
                let p = y * ctx.bytesPerRow + x*4
                if bytes[p+3] == 0 { continue }
                let tone = tones[min(tones.count-1,x/step)]
                let white = bytes[p] > 127
                if tone >= 0 && white {
                    for j in 0...3 { bytes[p+j] = 0 }
                } else {
                    let luminance = tone == -1 ? (white ? 255 : 0) : tone == -2 ? (white ? 0 : 255) : tone
                    for j in 0..<3 { bytes[p+j] = UInt8(luminance) }
                }
            }
        }
        return ctx.makeImage()!
    }
    // Check the SIMD lanes, unaligned row starts, padding and 1–3 pixel tails.
    static func layouts() -> Int {
        var n = 0
        let orders: [(CGBitmapInfo, Bool)] = [(.byteOrder32Little,true),(.byteOrder32Big,false),
                                              (.byteOrderDefault,false)]
        for (order, little) in orders {
            for first in [true,false] {
                let mode: CGImageAlphaInfo = first ? .premultipliedFirst : .premultipliedLast
                let alpha = first == little ? 3 : 0
                for extra in 0...3 {
                    autoreleasepool {
                        let width = 2048 + extra, height = 984, stride = 4 * width + 4
                        let storage = UnsafeMutablePointer<UInt8>.allocate(capacity: stride * height)
                        defer { storage.deallocate() }
                        let space = CGColorSpaceCreateDeviceRGB()
                        func image() -> CGImage {
                            let content = Data(bytes:storage, count:stride*height)
                            return CGImage(width:width, height:height, bitsPerComponent:8, bitsPerPixel:32,
                                           bytesPerRow:stride, space:space,
                                           bitmapInfo:CGBitmapInfo(rawValue:order.rawValue | mode.rawValue),
                                           provider:CGDataProvider(data:content as CFData)!, decode:nil,
                                           shouldInterpolate:false, intent:.defaultIntent)!
                        }
                        memset(storage,255,stride*height)
                        for row in 0..<height { storage[row*stride + width*4 + alpha] = 0 }
                        precondition(QRScanner.classify(image()) == .solid)
                        for offset in 0...3 where offset != alpha { storage[offset] = 0 }
                        precondition(QRScanner.classify(image()) == .opaque)
                        n += 2
                        for x in [0,1,2,3,width-1] {
                            let pixel = (height-1)*stride + x*4
                            memset(storage + pixel,0,4)
                            precondition(QRScanner.classify(image()) != .opaque)
                            memset(storage + pixel,255,4)
                            n += 1
                        }
                    }
                }
            }
        }
        return n
    }

    static func run(in folder: URL) throws -> Int {
        var valid = 0
        let test: [(String,[Int])] = [
            ("single-dark",[0]),("single-light",[255]),("mixed",[0,255]),("reversed",[255,0]),
            ("low",[55,225]),("middle",[130,140]), ("outside",[-1,-2]),
            ("four",[0,255,0,255]),("solid",[0,0,0,0]),("highlight",[-1,255,0,-2])]
        let sizes = [(750,360,120),(1600,720,160),(3780,1700,72)]
        for (w,h,side) in sizes {
            for (name,ink) in test {
                valid += try autoreleasepool { () throws -> Int in
                    let source = page(ink,width:w,height:h,side:side)
                    let file = ImageFixtures.file(source,in:folder,named:name,orientation:1,jpeg:false)
                    let input = try QRScanner.image(at:file)
                    let expected = ink.indices.map { "Q\($0)" }
                    let simple = try QRScanner.read(input)
                    let output = try QRScanner.scan(input,detailed:true)
                    if simple != expected || output.values != expected || output.failedRegions != 0 {
                        print("Transparency mismatch", w, name, simple, output.values, expected)
                        return 0
                    }
                    return 1
                }
            }
        }
        return valid
    }
}
