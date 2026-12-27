// Exercise native bezel rendering in a nonvisible window. No activation.
import AppKit

private final class ProbeWindow: NSWindow {
    var pretendKey = false
    override var isKeyWindow: Bool { pretendKey }
    override var isMainWindow: Bool { pretendKey }
}
_ = NSApplication.shared
private let out = URL(fileURLWithPath: CommandLine.arguments[1])
for key in [false, true] {
    let window = ProbeWindow(contentRect: CGRect(x: 0, y: 0, width: 600, height: 360),
                             styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
    window.pretendKey = key
    window.appearance = NSAppearance(named: .aqua)
    let root = window.contentView!
    for (i,h) in [48, 32].enumerated() {
        for (j,setting) in ["手动配色","仅回车","仅边框色","系统按钮","仅内容色","无边框"].enumerated() {
            let b = NSButton(title: "\(setting) · \(h)", target: nil, action: nil)
            b.bezelStyle = .rounded
            b.controlSize = .large
            b.frame = NSRect(x: 15 + 300*i, y: 303-j*58, width: 262, height: h)
            b.font = .systemFont(ofSize: 16, weight: .medium)
            if [0,2].contains(j) { b.bezelColor = .controlAccentColor }
            if [0,4].contains(j) { b.contentTintColor = .white }
            if [0,1].contains(j) { b.keyEquivalent = "\r" }
            if j == 5 { b.isBordered = false }
            root.addSubview(b)
        }
    }
    window.displayIfNeeded()
    RunLoop.main.run(until: Date().addingTimeInterval(0.08))
    let rep = root.bitmapImageRepForCachingDisplay(in: root.bounds)!
    root.cacheDisplay(in: root.bounds, to: rep)
    precondition(!window.isVisible)
    for case let button as NSButton in root.subviews {
        let x = Int((button.frame.minX + 30) * CGFloat(rep.pixelsWide) / root.bounds.width)
        let y = Int((root.bounds.height - button.frame.midY) * CGFloat(rep.pixelsHigh) / root.bounds.height)
        print(key, button.title, "key", button.keyEquivalent == "\r", rep.colorAt(x: x, y: y)!.alphaComponent)
    }
    try rep.representation(using: .png, properties: [:])!.write(to: out.appendingPathComponent("probe-\(key).png"))
}
