import AppKit

private let destination = URL(fileURLWithPath: CommandLine.arguments[1])
private let sampleURL = "https://example.com/" + String(repeating: "a", count: 200) + "?id=42"
private let rows = (0..<120).map { "第 \($0 + 1) 行 · 多行识别结果 👋" }.joined(separator: "\n")
private let codes = [sampleURL, rows, sampleURL.replacingOccurrences(of: "42", with: "83")]

extension AppDelegate {
    private func render(_ name: String, dark: Bool = false, small: Bool = false) throws {
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.setContentSize(small ? NSSize(width: 540, height: 452) : NSSize(width: 580, height: 500))
        check(!window.isVisible)
        let view = window.contentView!
        view.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.08))
        view.layoutSubtreeIfNeeded()
        let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
        view.cacheDisplay(in: view.bounds, to: rep)
        let probe = scanButton.convert(NSPoint(x: 40, y: scanButton.bounds.midY), to: view)
        let px = Int(probe.x * CGFloat(rep.pixelsWide) / view.bounds.width)
        let py = Int((view.bounds.height - probe.y) * CGFloat(rep.pixelsHigh) / view.bounds.height)
        let alpha = rep.colorAt(x: px, y: py)!.alphaComponent
        if name.hasSuffix("start") { print(name, "button alpha", alpha) }
        check(alpha > 0.05)
        let canvas = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: rep.pixelsWide, pixelsHigh: rep.pixelsHigh,
                                      bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                      colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        canvas.size = rep.size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: canvas)
        window.effectiveAppearance.performAsCurrentDrawingAppearance {
            NSColor.windowBackgroundColor.setFill()
            view.bounds.fill()
            NSImage(cgImage: rep.cgImage!, size: view.bounds.size)
                .draw(in: view.bounds, from: .zero, operation: .sourceOver, fraction: 1)
        }
        NSGraphicsContext.restoreGraphicsState()
        try canvas.representation(using: .png, properties: [:])!.write(to: destination.appendingPathComponent(name + ".png"))
        let scroll = textView.enclosingScrollView!
        check(textView.frame.width <= scroll.contentView.bounds.width + 1)
        check(textView.frame.width >= scroll.contentView.bounds.width - 2)
        check(scroll.frame.height >= 100)
        check(statusLabel.bounds.width >= 160 && statusLabel.bounds.height > 10 && !statusLabel.isHiddenOrHasHiddenAncestor)
        if !sourceLabel.isHidden { check(sourceLabel.bounds.width >= 450) }
        check(view.bounds.width <= (small ? 540 : 580))
        print(name, "view", view.bounds.size, "picker", picker.frame.width,
              "scroll", scroll.frame.size, "document", textView.frame.size, "offset", scroll.contentView.bounds.origin.y)
    }
}

extension AppDelegate {
    func exercise(dark: Bool) throws {
        let prefix = dark ? "dark-" : "light-"
        NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        makeWindow()
        var copies: [String] = []
        var openings: [URL] = []
        writeText = { copies.append($0); return true }
        openURL = { openings.append($0); return false }
        try render(prefix + "start", dark: dark)
        check(!copyButton.isEnabled && !openButton.isEnabled && choices.isHidden)
        check(detailedButton.isEnabled && detailedButton.state == .off)
        check(fileButton.keyEquivalent == "o" && clipboardButton.keyEquivalent == "v")
        check(previousButton.keyEquivalent == "[" && nextButton.keyEquivalent == "]")
        check([previousButton!, nextButton!, fileButton!, clipboardButton!].allSatisfy {
            $0.keyEquivalentModifierMask == .command
        })
        let first = begin(.choosing, "正在选择图片…")!
        for action in [#selector(scanFile), #selector(scanClipboard), #selector(scanScreen)] {
            check(!validateMenuItem(NSMenuItem(title: "", action: action, keyEquivalent: "")))
        }
        check(!scanButton.isEnabled && !clipboardButton.isEnabled && !fileButton.isEnabled)
        check(begin(.permission, "") == nil && begin(.clipboard, "") == nil)
        check(session.advance(first, to: .decoding))
        display(.init(values: codes), first)
        try render(prefix + "multi", dark: dark, small: true)
        check(!choices.isHidden && picker.numberOfItems == 3)
        check(picker.itemTitle(at: 0).hasSuffix("id=42") && picker.itemTitle(at: 2).hasSuffix("id=83"))
        check(!previousButton.isEnabled && nextButton.isEnabled && openButton.isEnabled)
        check(copies == [sampleURL] && openings.isEmpty)
        check(textView.string == sampleURL && !textView.isEditable)
        picker.selectItem(at: 1)
        selectResult()
        try render(prefix + "long", dark: dark)
        check(copies == [sampleURL, rows] && picker.indexOfSelectedItem == 1)
        check(!openButton.isEnabled && statusLabel.stringValue.contains("2 / 3"))
        openLink()
        check(openings.isEmpty)
        textView.scrollToEndOfDocument(nil)
        check(textView.enclosingScrollView!.contentView.bounds.origin.y > 0)
        let second = begin(.clipboard, "正在读取剪贴板…")!
        check(session.advance(second, to: .decoding))
        nextResult()
        copyResult()
        check(!copyButton.isEnabled && !openButton.isEnabled && copies.count == 2)
        display(.init(values: ["stale"]), first)
        showError("stale", first)
        check(session.ticket == second && copies.count == 2)
        display(.init(values: [rows + "首条", rows + "末条"]), second)
        try render(prefix + "second", dark: dark)
        check(copies.count == 3 && textView.enclosingScrollView!.contentView.bounds.origin.y == 0)
        textView.scrollToEndOfDocument(nil)
        nextResult()
        check(textView.enclosingScrollView!.contentView.bounds.origin.y == 0)
        check(!nextButton.isEnabled && previousButton.isEnabled && copies.count == 4)
        let capture = begin(.permission, "正在检查屏幕录制权限…")!
        check(session.advance(capture, to: .capturing))
        cancel(capture, "已取消框选")
        check(session.index == 1 && textView.string == rows + "末条" && copies.count == 4)
        check(statusLabel.stringValue.contains("保留上次结果"))
        let chosen = begin(.choosing, "正在选择图片…")!
        cancel(chosen, "已取消选择")
        check(session.index == 1 && session.canCopy && copies.count == 4)
        let denied = begin(.permission, "正在检查屏幕录制权限…")!
        cancel(denied, "未开启屏幕录制")
        check(fileButton.isEnabled && copies.count == 4)
        let third = begin(.clipboard, "正在读取剪贴板…")!
        check(session.advance(third, to: .decoding))
        writeText = { _ in false }
        display(.init(values: [sampleURL]), third)
        check(statusLabel.stringValue.contains("复制失败") && copyButton.isEnabled && openButton.isEnabled)
        check(choices.isHidden && picker.numberOfItems == 0)
        check(window.firstResponder === textView)
        check(textView.selectedRange() == NSRange(location: 0, length: sampleURL.utf16.count))
        try render(prefix + "copy-failed", dark: dark)
        openLink()
        check(openings.count == 1 && statusLabel.stringValue.contains("无法打开"))
        let fail = begin(.clipboard, "正在读取剪贴板…")!
        showError("剪贴板里没有图片，请先复制图片。", fail)
        check(textView.string.isEmpty && !openButton.isEnabled && !copyButton.isEnabled)
        let empty = begin(.choosing, "正在选择图片…")!
        check(session.advance(empty, to: .decoding))
        display(.init(values: []), empty)
        check(!session.canCopy && textView.string.isEmpty && statusLabel.stringValue.contains("未识别"))
        check(openings.count == 1 && copies.count == 4)
        let thirdScan = begin(.permission, "正在检查屏幕录制权限…")!
        check(session.advance(thirdScan, to: .capturing))
        writeText = { copies.append($0); return true }
        display(.init(values: [rows, sampleURL]), thirdScan)
        nextResult()
        check(openButton.isEnabled && copies.last == sampleURL)
        previousResult()
        check(!openButton.isEnabled && copies.last == rows && copies.count == 7)
    }
}

// The fake decoder never calls Vision, a pasteboard, a capture process or a file picker.
extension AppDelegate {
    func exerciseRegions(dark: Bool) throws {
        let prefix = dark ? "dark-" : "light-"
        NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        makeWindow()
        check(!window.isVisible && detailedButton.state == .off)
        var copies = [String]()
        writeText = { copies.append($0); return true }
        let pixels = CGContext(data: nil, width: 2, height: 2, bitsPerComponent: 8,
                               bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(),
                               bitmapInfo: CGImageAlphaInfo.none.rawValue)!.makeImage()!
        let seed: QRScanner.Symbol = ("整图结果", CGRect(x: 0.7, y: 0.1, width: 0.15, height: 0.2))
        let tiles = [CGRect(x: 0, y: 0, width: 200, height: 200), CGRect(x: 200, y: 0, width: 200, height: 200)]
        let partial = try QRScanner.supplement([seed], tiles: tiles, width: 400, height: 200, allowingPartial: true) { tile in
            guard tile.minX == 0 else { throw ScannerError.unreadableImage }
            return [("左上小码", CGRect(x: 0.1, y: 0.8, width: 0.07, height: 0.07))]
        }
        check(partial.values == ["左上小码", seed.text] && partial.failedRegions == 1 && partial.regionCount == 2)
        let retained = try QRScanner.supplement([seed], tiles: tiles, width: 400, height: 200, allowingPartial: true) { _ in
            throw ScannerError.unreadableImage
        }
        check(retained.values == [seed.text] && retained.failedRegions == 2)
        let normal = QRScanner.Report(values: [seed.text])
        scanImage = { _, detailed in detailed ? partial : normal }
        func waitForReport() {
            let deadline = Date().addingTimeInterval(3)
            while session.busy && Date() < deadline {
                RunLoop.main.run(until: Date().addingTimeInterval(0.01))
            }
            check(!session.busy && detailedButton.isEnabled && !window.isVisible)
        }
        for mode in [false, true] {
            if mode { detailedButton.performClick(nil) }
            check(detailedButton.state == (mode ? .on : .off))
            for phase in [ScanSession.Phase.choosing, .clipboard, .permission] {
                let prior = copies.count
                let token = begin(phase, "模拟输入")!
                check(!detailedButton.isEnabled && session.detailed == mode)
                check(begin(.choosing, "") == nil && begin(.clipboard, "") == nil && begin(.permission, "") == nil)
                // Even a programmatic change to the disabled control cannot alter this ticket.
                detailedButton.state = mode ? .off : .on
                if phase == .permission {
                    check(session.advance(token, to: .capturing))
                    let recognize = scanner()
                    display(try recognize(pixels), token)
                } else {
                    decode(token) { pixels }
                    check(copies.count == prior && !copyButton.isEnabled && !detailedButton.isEnabled)
                    check(statusLabel.stringValue == (mode ? "正在分区识别…" : "正在识别…"))
                }
                waitForReport()
                detailedButton.state = mode ? .on : .off
                let expected = mode ? partial : normal
                check(copies.count == prior + 1 && copies.last == expected.values.first)
                check(textView.string == expected.values.first && session.results == expected.values)
                check(statusLabel.stringValue.contains("1 区未完成") == mode)
                display(normal, token)
                showError("过期回调", token)
                selectResult()
                check(copies.count == prior + 1 && textView.string == expected.values.first)
            }
        }
        try render(prefix + "partial", dark: dark, small: true)
        let before = copies.count
        nextResult()
        check(copies.count == before + 1 && copies.last == seed.text)
        check(statusLabel.stringValue.contains("2 / 2") && statusLabel.stringValue.contains("1 区未完成"))
        let cancelled = begin(.choosing, "")!
        cancel(cancelled, "已取消选择")
        check(session.index == 1 && session.failedRegions == 1 && copies.count == before + 1)
        check(detailedButton.state == .on && detailedButton.isEnabled)
        let batch = (1...84).map { String(format: "样本标签 %02d", $0) }
        let large = begin(.clipboard, "")!
        check(session.advance(large, to: .decoding))
        display(.init(values: batch, regionCount: 8), large)
        check(copies.count == before + 2 && copies.last == batch.first)
        check(picker.numberOfItems == 84 && statusLabel.stringValue.contains("1 / 84"))
        try render(prefix + "labels", dark: dark, small: true)
        picker.selectItem(at: 83)
        selectResult()
        check(textView.string == batch.last && copies.count == before + 3 && copies.last == batch.last)
        selectResult()
        nextResult()
        check(copies.count == before + 3 && !nextButton.isEnabled)
        let retry = begin(.clipboard, "")!
        check(session.advance(retry, to: .decoding))
        display(retained, retry)
        check(choices.isHidden && copies.last == seed.text && copies.count == before + 4)
        check(statusLabel.stringValue.contains("2 区未完成"))
        let stable = copies.count
        for failed in [0, 1, 2] {
            let empty = begin(.clipboard, "")!
            check(session.advance(empty, to: .decoding))
            display(.init(values: [], failedRegions: failed, regionCount: 2), empty)
            check(!session.canCopy && copies.count == stable && !openButton.isEnabled && textView.string.isEmpty)
            check(statusLabel.stringValue.contains(failed == 2 ? "识别失败" : "未识别"))
            check(statusLabel.stringValue.contains("1 区未完成") == (failed == 1))
            if failed == 2 { try render(prefix + "failed-regions", dark: dark) }
        }
        let unreadable = begin(.choosing, "")!
        decode(unreadable) { throw ScannerError.unreadableImage }
        waitForReport()
        check(copies.count == stable && statusLabel.stringValue.contains("无法读取") && session.failedRegions == 0)
        let noRegions = begin(.clipboard, "")!
        check(session.advance(noRegions, to: .decoding))
        display(normal, noRegions)
        check(copies.count == stable + 1 && copies.last == seed.text && choices.isHidden)
        check(statusLabel.stringValue == "已复制到剪贴板")
        let copyFailed = begin(.choosing, "")!
        check(session.advance(copyFailed, to: .decoding))
        writeText = { _ in false }
        display(partial, copyFailed)
        check(statusLabel.stringValue.contains("复制失败") && statusLabel.stringValue.contains("1 区未完成"))
        check(copies.count == stable + 1 && session.canCopy && textView.string == partial.values.first)
        check(!window.isVisible)
    }
}

private var count = 0
private func check(_ condition: Bool, line: Int = #line) {
    precondition(condition, "Assertion at line \(line)")
    count += 1
}
private func testState() {
    var state = ScanSession()
    check(!state.busy && !state.canCopy && state.link == nil)
    check(state.begin(.ready) == nil && state.begin(.decoding) == nil)
    for phase in [ScanSession.Phase.permission, .choosing, .clipboard] {
        let token = state.begin(phase)!
        check(!state.finish(token, replacing: .init(values: ["premature"])))
        check(state.begin(.permission) == nil && state.begin(.choosing) == nil && state.begin(.clipboard) == nil)
        check(!state.advance(UUID(), to: .decoding))
        let target = phase == .permission ? ScanSession.Phase.capturing : .decoding
        check(state.advance(token, to: target))
        check(!state.advance(token, to: target))
        check(!state.select(1) && state.link == nil && !state.canCopy)
        check(state.finish(token, replacing: .init(values: ["", sampleURL, rows])))
        check(state.results.count == 2 && state.index == 0 && state.link != nil)
        check(!state.select(-1) && !state.select(2) && !state.select(0))
        check(state.select(1) && state.link == nil && state.value == rows)
        let another = state.begin(phase)!
        check(!state.finish(token, replacing: .init(values: ["stale"])))
        check(state.finish(another) && state.value == rows && state.canCopy)
    }
    check(ScanSession.title("a\r\n\tb", at: 2) == "3 · a b")
    check(ScanSession.title(" \t\n", at: 3) == "4 · 空白文本")
    let emoji = String(repeating: "👩🏽‍💻", count: 120)
    check(ScanSession.title(emoji, at: 4).hasSuffix(String(emoji.suffix(14))))
}
testState()
print("state checks", count)
let stateCount = count
_ = NSApplication.shared
try AppDelegate().exercise(dark: false)
try AppDelegate().exercise(dark: true)
print("AppKit checks", count - stateCount)
let previous = count
try AppDelegate().exerciseRegions(dark: false)
try AppDelegate().exerciseRegions(dark: true)
print("region checks", count - previous)

private final class ComposingEditor: NSTextView {
    override func hasMarkedText() -> Bool { true }
}

extension AppDelegate {
    func exerciseSearch(dark: Bool) throws {
        let prefix = dark ? "dark-" : "light-"
        NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        makeWindow()
        var copies: [String] = []
        writeText = { copies.append($0); return true }
        openURL = { _ in fatalError("Unexpected preview link") }
        let command = NSMenuItem(title: "", action: #selector(findResult), keyEquivalent: "f")
        check(!validateMenuItem(command))
        var values = (1...84).map { String(format: "货架标签 %02d", $0) }
        values[0] = sampleURL
        values[17] = rows + "\n零件批次 A · 水泵"
        values[47] = "零件批次 B · 密封圈"
        values[71] = String(repeating: "密集长码", count: 35) + " 重要部分 FOO-42 " + String(repeating: "格", count: 100)
        values[82] = "零件批次 C · 扳手"
        let first = begin(.choosing, "")!
        check(session.advance(first, to: .decoding))
        display(.init(values: values, failedRegions: 1, regionCount: 8), first)
        check(copies == [sampleURL] && validateMenuItem(command))
        check(!window.isVisible && scanButton.keyEquivalent == "\r")
        let initial = statusLabel.stringValue
        func type(_ string: String) {
            findField.stringValue = string
            controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: findField))
        }
        func key(_ command: Selector) {
            guard let editor = findField.currentEditor() as? NSTextView else { fatalError("missing editor") }
            check(control(findField, textView: editor, doCommandBy: command))
        }
        let confirm = #selector(NSResponder.insertNewline(_:))
        let down = #selector(NSResponder.moveDown(_:))
        let up = #selector(NSResponder.moveUp(_:))
        let escape = #selector(NSResponder.cancelOperation(_:))
        findResult()
        check(findField.currentEditor() != nil && clipboardButton.keyEquivalent.isEmpty && scanButton.keyEquivalent.isEmpty)
        type("零件")
        let composing = ComposingEditor(frame: .zero)
        check(!control(findField, textView: composing, doCommandBy: confirm))
        check(!control(findField, textView: composing, doCommandBy: down))
        check(!control(findField, textView: composing, doCommandBy: escape))
        check(search?.matches == [17,47,82] && textView.string == values[17])
        check(picker.numberOfItems == 3 && !openButton.isEnabled && !previousButton.isEnabled)
        openLink()
        textView.scrollToEndOfDocument(nil)
        key(down)
        check(textView.string == values[47] && textView.enclosingScrollView!.contentView.bounds.origin.y == 0)
        key(down)
        key(down)
        check(search?.index == 82 && !nextButton.isEnabled)
        key(up)
        check(search?.index == 47 && statusLabel.stringValue.contains("第 48 条"))
        check(copies.count == 1 && session.index == 0 && statusLabel.stringValue.contains("1 区未完成"))
        try render(prefix + "preview", dark: dark, small: true)
        key(escape)
        check(copies == [sampleURL] && search == nil && textView.string == sampleURL && session.index == 0)
        check(statusLabel.stringValue == initial && openButton.isEnabled && picker.numberOfItems == 84)
        check(clipboardButton.keyEquivalent == "v" && scanButton.keyEquivalent == "\r")
        findResult()
        type("#84")
        check(search?.index == 83 && picker.numberOfItems == 1 && copies.count == 1)
        try render(prefix + "jump", dark: dark)
        key(confirm)
        check(copies == [sampleURL, values[83]] && session.index == 83 && !nextButton.isEnabled)
        check(search == nil && findField.stringValue.isEmpty && picker.indexOfSelectedItem == 83)
        try render(prefix + "confirmed", dark: dark, small: true)
        findResult()
        for invalid in ["#0", "#85", "#" + String(repeating: "9", count: 60), "无此标签"] {
            type(invalid)
            check(search?.matches == [] && !copyButton.isEnabled && !openButton.isEnabled && !picker.isEnabled)
            key(confirm)
            copyResult()
            check(copies.count == 2 && textView.string.isEmpty && !window.isVisible)
        }
        try render(prefix + "no-match", dark: dark)
        findField.stringValue = ""
        searchFieldDidEndSearching(findField)
        check(copies.count == 2 && textView.string == values[83] && search == nil)
        type("零件")
        check(window.makeFirstResponder(textView))
        check(clipboardButton.keyEquivalent == "v" && copyButton.keyEquivalent == "\r")
        check(scanButton.keyEquivalent.isEmpty && search?.index == 17 && copies.count == 2)
        findResult()
        type("")
        check(search == nil && copies.count == 2 && textView.string == values[83])
        var elapsed = [Double]()
        for n in 0..<30 {
            let start = DispatchTime.now().uptimeNanoseconds
            type(n % 2 == 0 ? "货架" : "零件")
            elapsed.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6)
        }
        print(prefix, "84 results, 30 filters median ms", elapsed.sorted()[15])
        check(copies.count == 2 && session.index == 83)
        type("foo-42")
        check(search?.index == 71 && textView.string == values[71])
        copyButton.performClick(nil)
        check(copies.count == 3 && copies.last == values[71] && session.index == 71 && search == nil)
        findResult()
        type("零件")
        picker.selectItem(at: 2)
        selectResult()
        check(session.index == 82 && copies.count == 4 && copies.last == values[82])
        previousResult()
        nextResult()
        check(session.index == 82 && copies.count == 6)
        findResult()
        type("零件")
        key(confirm)
        check(copies.last == values[17] && copies.count == 7)
        try render(prefix + "found-long", dark: dark)
        textView.scrollToEndOfDocument(nil)
        check(textView.enclosingScrollView!.contentView.bounds.origin.y > 1000 && textView.string.hasSuffix("水泵"))
        findResult()
        type("零件")
        nextResult()
        check(session.index == 47 && copies.count == 8 && copies.last == values[47])
        findResult()
        type("#18")
        key(confirm)
        check(copies.count == 9 && session.index == 17)
        findResult()
        type("货架")
        let token = begin(.choosing, "模拟")!
        check(search == nil && !findField.isEnabled && !validateMenuItem(command))
        check(copies.count == 9)
        cancel(token,"取消")
        check(session.index == 17 && copies.count == 9 && textView.string == values[17])
        findResult()
        type("#12")
        writeText = { _ in false }
        key(confirm)
        check(session.index == 11 && statusLabel.stringValue.contains("复制失败"))
        check(textView.string == values[11] && window.firstResponder === textView)
        let next = begin(.clipboard, "")!
        check(session.advance(next, to: .decoding))
        display(.init(values: ["新单码"]), next)
        check(search == nil && choices.isHidden && !validateMenuItem(command))
        check(!window.isVisible && copies.count == 9)
        writeText = { copies.append($0); return true }
        let twin = ["unit-caf\u{e9}", "unit-cafe\u{301}"]
        let twinScan = begin(.choosing,"")!
        check(session.advance(twinScan,to:.decoding))
        display(.init(values:twin),twinScan)
        check(titles[0].hasSuffix("10 字节") && titles[1].hasSuffix("11 字节"))
        check(copies.count == 10 && copies.last!.utf8.elementsEqual(twin[0].utf8))
        findResult()
        type("cafe")
        check(search?.matches == [0,1])
        key(down)
        check(search?.index == 1 && session.index == 0 && copies.count == 10)
        check(textView.string.utf8.elementsEqual(twin[1].utf8))
        try render(prefix + "encoding",dark:dark,small:true)
        key(confirm)
        check(copies.count == 11 && copies.last!.utf8.elementsEqual(twin[1].utf8))
        check(session.index == 1 && picker.indexOfSelectedItem == 1)
        let equalLength = ["a\u{323}\u{301}", "a\u{301}\u{323}"]
        let reordered = begin(.choosing,"")!
        check(session.advance(reordered,to:.decoding))
        display(.init(values:equalLength),reordered)
        check(titles[0].hasSuffix("第 3 字节 0xA3") && titles[1].hasSuffix("第 3 字节 0x81"))
        select(1)
        check(copies.count == 13 && copies.last!.utf8.elementsEqual(equalLength[1].utf8))
        try render(prefix + "marks",dark:dark,small:true)
        check(!window.isVisible)
    }
}
let beforeSearch = count
check(ResultSearch("  ", values: ["A"]) == nil)
check(ResultSearch("cafe", values: ["CAFÉ", "ＣＡＦＥ", "café"])?.matches == [0,1,2])
check(ResultSearch("#1", values: ["A", "B"])?.index == 0)
check(ResultSearch("👋", values: [rows, sampleURL])?.index == 0)
try AppDelegate().exerciseSearch(dark: false)
try AppDelegate().exerciseSearch(dark: true)
print("search checks", count - beforeSearch)

extension AppDelegate {
    func exerciseBatch(dark:Bool) throws {
        let prefix = dark ? "dark-" : "light-"
        NSApp.appearance = NSAppearance(named:dark ? .darkAqua : .aqua)
        makeWindow()
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        var writes = 0
        writeText = { value in
            writes += 1
            board.clearContents()
            return board.setString(value,forType:.string)
        }
        openURL = { _ in fatalError("batch must not launch a URL") }
        func picked(_ value: String) {
            check(board.data(forType:.string) == Data(value.utf8))
            check(board.string(forType:.string)?.utf8.elementsEqual(value.utf8) == true)
        }
        func array(_ original:[String]) throws {
            let bytes = board.data(forType:.string)!
            let decoded = try JSONDecoder().decode([String].self,from:bytes)
            check(decoded.count == original.count)
            for (a,b) in zip(decoded,original) { check(a.utf8.elementsEqual(b.utf8)) }
        }
        func type(_ value:String) {
            findField.stringValue = value
            controlTextDidChange(Notification(name:NSControl.textDidChangeNotification,object:findField))
        }
        func inject(_ values:[String], failed:Int = 0) {
            let ticket = begin(.choosing,"")!
            check(session.advance(ticket,to:.decoding))
            display(.init(values:values,failedRegions:failed,regionCount:failed > 0 ? 8 : 0),ticket)
        }
        let pickerMenu = batchButton.menu!
        func trigger(_ item:Int) {
            check(pickerMenu.item(at:item)?.target as? AppDelegate === self)
            check(pickerMenu.item(at:item)?.isEnabled == true)
            pickerMenu.performActionForItem(at:item)
        }
        check(batchButton.isHidden && !batchButton.isEnabled)
        copyLines()
        copyJSON()
        check(writes == 0)
        let normal = (1...84).map { String(format:"货架-%02d", $0) }
        inject(normal)
        check(!batchButton.isHidden && batchButton.isEnabled)
        check(batchButton.item(at:0)?.title == "复制 84 条" && writes == 1)
        picked(normal[0])
        trigger(1)
        check(writes == 2 && session.index == 0)
        picked(normal.joined(separator:"\n"))
        check(statusLabel.stringValue == "已复制 84 条 · 每条一行")
        try render(prefix + "batch-all",dark:dark,small:true)
        trigger(2)
        check(writes == 3 && session.index == 0)
        try array(normal)
        findResult()
        type("货架-8")
        check(search?.matches == [79,80,81,82,83])
        check(batchButton.item(at:0)?.title == "复制匹配的 5 条")
        let original = Array(normal.suffix(5))
        trigger(1)
        check(writes == 4 && session.index == 0 && search?.index == 79)
        check(textView.string == original[0] && picker.indexOfSelectedItem == 0)
        picked(original.joined(separator:"\n"))
        check(statusLabel.stringValue == "已复制 5 条 · 每条一行")
        try render(prefix + "batch-filter",dark:dark,small:true)
        let rect = batchButton.convert(batchButton.bounds,to:window.contentView!)
        check(rect.maxX < window.contentView!.bounds.maxX && rect.minX > 0)
        trigger(2)
        try array(original)
        check(writes == 5 && search?.index == 79)
        endSearch()
        check(session.index == 0 && textView.string == normal[0] && writes == 5)
        check(statusLabel.stringValue == "已复制 5 条 · JSON 数组")
        findResult()
        for request in ["#84","no-hit"] {
            type(request)
            check(batchButton.isHidden && !batchButton.isEnabled)
            copyLines()
            copyJSON()
            check(writes == 5)
        }
        endSearch()
        let mixed = ["批次 A","批次 B","批次 C", "备注\r\n两行","制表\t符","空\u{0}字符",
                     "复合 e\u{301}","复合 é","复合 a\u{301}\u{323}","复合 a\u{323}\u{301}",
                     "引号\"与斜杠\\","网址 https://example.com/","表情 🐱","  两侧空格  "]
        inject(mixed,failed:2)
        check(writes == 6 && !batchButton.item(at:1)!.isEnabled && batchButton.item(at:2)!.isEnabled)
        copyLines()
        check(writes == 6)
        trigger(2)
        check(writes == 7 && statusLabel.stringValue.contains("2 区未完成"))
        try array(mixed)
        findResult()
        type("批次")
        check(batchButton.item(at:1)?.isEnabled == true)
        trigger(1)
        check(writes == 8)
        picked("批次 A\n批次 B\n批次 C")
        type("复合")
        trigger(1)
        check(writes == 9)
        picked(mixed[6...9].joined(separator:"\n"))
        trigger(2)
        check(writes == 10)
        try array(Array(mixed[6...9]))
        check(statusLabel.stringValue == "已复制 4 条 · JSON 数组 · 2 区未完成")
        try render(prefix + "batch-json", dark:dark)
        endSearch()
        let token = begin(.clipboard,"")!
        check(!batchButton.isEnabled)
        copyJSON()
        check(writes == 10)
        cancel(token,"已取消")
        check(batchButton.isEnabled)
        writeText = { _ in false }
        copyJSON()
        check(statusLabel.stringValue.contains("批量复制失败") && statusLabel.stringValue.contains("2 区未完成"))
        check(session.index == 0 && textView.string == mixed[0])
        try array(Array(mixed[6...9]))
        inject(["single"])
        check(batchButton.isHidden && !batchButton.isEnabled)
        check(session.framed.isEmpty)
        check(!window.isVisible)
    }
}
let beforeBatch = count
for separator in ["\n","\r","\r\n","\t","\u{0000}","\u{0B}","\u{0C}","\u{0085}","\u{2028}","\u{2029}"] {
    let input = ["a","b"+separator+"c"]
    check(BatchFormat.lines.encode(input) == nil)
    let array = try JSONDecoder().decode([String].self,from:Data(BatchFormat.json.encode(input)!.utf8))
    check(array.map{Data($0.utf8)} == input.map{Data($0.utf8)})
}
check(BatchFormat.json.encode([]) == nil && BatchFormat.lines.encode(["one"]) == nil)
try AppDelegate().exerciseBatch(dark:false)
try AppDelegate().exerciseBatch(dark:true)
print("batch checks", count - beforeBatch, "total",count)
