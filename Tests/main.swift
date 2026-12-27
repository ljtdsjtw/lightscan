import AppKit
import CoreImage

let directory = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : ".build/fixtures")
try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
var passed = 0

func check(_ condition: Bool, _ message: String) {
    guard condition else {
        FileHandle.standardError.write(Data("FAIL: \(message)\n".utf8))
        exit(1)
    }
    passed += 1
    print("PASS: \(message)")
}

func unavailable(_ reason: String) -> Never {
    FileHandle.standardError.write(Data(("UNAVAILABLE: " + reason + "\n").utf8))
    exit(77)
}

func qr(_ text: String) -> CGImage {
    let filter = CIFilter(name: "CIQRCodeGenerator")!
    filter.setValue(Data(text.utf8), forKey: "inputMessage")
    filter.setValue("M", forKey: "inputCorrectionLevel")
    let scaled = filter.outputImage!.transformed(by: CGAffineTransform(scaleX: 8, y: 8))
    let padded = scaled.extent.insetBy(dx: -32, dy: -32)
    let background = CIImage(color: .white).cropped(to: padded)
    guard let result = context.createCGImage(scaled.composited(over: background), from: padded) else {
        unavailable("Core Image 无法生成测试图，尚未执行 Vision 识别。")
    }
    return result
}

func save(_ image: CGImage, _ filename: String) throws -> URL {
    let destination = directory.appendingPathComponent(filename)
    let rep = NSBitmapImageRep(cgImage: image)
    try rep.representation(using: .png, properties: [:])!.write(to: destination)
    return destination
}

check(QRScanner.webURL("https://example.com/path") != nil, "允许手动打开 HTTPS 链接")
for value in ["javascript:alert(1)", "file:///tmp/test", "WIFI:T:WPA;;", "https://", "plain text"] {
    check(QRScanner.webURL(value) == nil, "普通文本和非网页协议不启用打开按钮：\(value)")
}

let broken = directory.appendingPathComponent("broken.png")
try Data("not an image".utf8).write(to: broken)
do {
    _ = try QRScanner.image(at: broken)
    check(false, "损坏图片应返回错误")
} catch {
    check(error is ScannerError, "损坏图片返回可读错误")
}

let tiles = QRScanner.regions(width: 4096, height: 2048)
check(tiles.count == 6 && tiles.first?.minY == 0 && tiles.last?.maxY == 2048, "4K 分区边界")
check(QRScanner.regions(width: 0, height: 0).isEmpty && QRScanner.regions(width: 2048, height: 200).isEmpty &&
      QRScanner.regions(width: 20_000_000, height: 1).isEmpty &&
      QRScanner.regions(width: Int.max, height: Int.max).isEmpty, "跳过小图和超出分区上限的图片")
let unit = CGRect(x: 0, y: 0, width: 1, height: 1)
let top = QRScanner.projected(unit, tile: tiles.first!, width: 4096, height: 2048)
let bottom = QRScanner.projected(unit, tile: tiles.last!, width: 4096, height: 2048)
check(top.maxY == 1 && top.minX == 0 && bottom.maxX == 1 && bottom.minY == 0, "分区坐标还原")
let identity = try TextIdentityTests.run()
check(identity.sheets == 12, "\(identity.count) 项 UTF-8 逐字节顺序与去重检查，含 \(identity.sheets) 次 Vision 识别")
let partitions = try PartitionTests.run()
check(partitions > 1_000, "\(partitions) 项分区、重复框和中途失败检查")
check(try ScanChecks.run(in: directory, order: QRScanner.orderedPayloads) == 0, "JPEG 方向、顺序与去重")
check(try ScanChecks.alphaPNG(in: directory), "大图透明 PNG 保留单像素细节")
check(InkTests.layouts() == 168, "168 项透明通道、字节序、分行及边缘检查")
if CommandLine.arguments.contains("--benchmark") { try ScanChecks.benchmark(in: directory) }
if CommandLine.arguments.contains("--pixels") {
    print("像素和排序测试通过，未运行 Vision。")
    exit(0)
}
check(try InkTests.run(in: directory) == 30, "30 组透明图与实心底混排的整图及分区顺序")
let context = CIContext()
let examples = [
    "https://example.com/scan?source=lightscan&value=42",
    "你好，这是离线扫码测试。🍵",
    "WIFI:T:WPA;S:Test Network;P:sample-only-123;;",
    "第一行\n第二行\n第三行",
    "plain text 0123456789"
]
for (index, text) in examples.enumerated() {
    let url = try save(qr(text), "qr-\(index).png")
    let decoded = try QRScanner.read(QRScanner.image(at: url))
    check(decoded == [text], "二维码内容完整往返：样例 \(index + 1)")
}

let canvas = CGContext(data: nil, width: 1000, height: 600, bitsPerComponent: 8,
                       bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                       bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
canvas.setFillColor(CGColor(gray: 1, alpha: 1))
canvas.fill(CGRect(x: 0, y: 0, width: 1000, height: 600))
let blank = canvas.makeImage()!
check(try QRScanner.read(blank).isEmpty, "无二维码图片返回空结果")
_ = try save(blank, "blank.png")
canvas.interpolationQuality = .none
for (index, text) in [examples[0], examples[1], examples[0]].enumerated() {
    let x = CGFloat(index) * 320 + 20
    canvas.draw(qr(text), in: CGRect(x: x, y: 130, width: 300, height: 300))
}
let multiple = canvas.makeImage()!
_ = try save(multiple, "multiple.png")
let decoded = try QRScanner.read(multiple)
check(decoded == [examples[0], examples[1]], "多二维码按行识别并去重")

// Two distinct payloads in a rotated file exercise visual order end to end.
canvas.setFillColor(CGColor(gray: 1, alpha: 1))
canvas.fill(CGRect(x: 0, y: 0, width: 1000, height: 600))
for (index, text) in ["LEFT", "RIGHT"].enumerated() {
    canvas.draw(qr(text), in: CGRect(x: 100 + index * 500, y: 150, width: 300, height: 300))
}
for orientation in [1, 3, 6, 8] {
    let url = try ScanChecks.jpeg(canvas.makeImage()!, orientation: orientation, in: directory)
    let result = try QRScanner.read(QRScanner.image(at: url))
    let expected = orientation == 1 || orientation == 6 ? ["LEFT", "RIGHT"] : ["RIGHT", "LEFT"]
    check(result == expected, "JPEG 多码按显示方向排序 EXIF \(orientation)")
}

check(try ImageFixtures.verify(in: directory), "八种方向多码排序及透明底黑白码")

try DocumentTests.verify(in:directory)

if CommandLine.arguments.contains("--probe") {
    check(try PartitionTests.pages(qr) == 4, "四种大小混排，包括相邻、同行和重复内容")
    let code = qr("TINY")
    for side in [64, 96, 160, 320] {
        let large = CGContext(data: nil, width: 4096, height: 2048, bitsPerComponent: 8,
                              bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        large.setFillColor(CGColor(gray: 1, alpha: 1))
        large.fill(CGRect(x: 0, y: 0, width: 4096, height: 2048))
        large.interpolationQuality = .none
        large.draw(code, in: CGRect(x: 3430, y: 1050, width: side, height: side))
        let image = large.makeImage()!
        let before = DispatchTime.now().uptimeNanoseconds
        let found = try QRScanner.read(image)
        let ms = Double(DispatchTime.now().uptimeNanoseconds - before) / 1e6
        check(found == ["TINY"], "大图中的小码，边长 \(side) 像素")
        print("large raster QR", side, found == ["TINY"], "ms", ms)
    }
}

print("\(passed) checks passed.")
