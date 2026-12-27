import AppKit
import Carbon
import UniformTypeIdentifiers

struct ScanSession {
    enum Phase: Equatable {
        case ready, permission, choosing, clipboard, capturing, decoding
    }
    private(set) var phase: Phase = .ready
    private(set) var ticket: UUID?
    private(set) var detailed = false
    private(set) var failedRegions = 0
    private(set) var results: [String] = []
    private(set) var index = 0
    private(set) var framed = Set<Int>()
    var busy: Bool { phase != .ready }
    var value: String? { results.indices.contains(index) ? results[index] : nil }
    var canCopy: Bool { !busy && value?.isEmpty == false }
    var link: URL? { canCopy ? value.flatMap(QRScanner.webURL) : nil }
    var position: String {
        let counter = results.count > 1 ? "\(index + 1) / \(results.count) · " : ""
        return counter + (failedRegions > 0 ? "\(failedRegions) 区未完成 · " : "")
    }

    mutating func begin(_ phase: Phase, detailed: Bool = false) -> UUID? {
        guard !busy, [.permission, .choosing, .clipboard].contains(phase) else { return nil }
        let token = UUID()
        ticket = token
        self.detailed = detailed
        self.phase = phase
        return token
    }

    mutating func advance(_ token: UUID, to target: Phase) -> Bool {
        guard ticket == token else { return false }
        switch (phase, target) {
        case (.permission, .capturing), (.choosing, .decoding), (.clipboard, .decoding):
            phase = target
            return true
        default: return false
        }
    }

    // Cancellation keeps the previous result without copying it again.
    mutating func finish(_ token: UUID, replacing report: QRScanner.Report? = nil) -> Bool {
        guard ticket == token else { return false }
        if let report, !report.values.isEmpty, phase != .decoding && phase != .capturing { return false }
        ticket = nil
        phase = .ready
        if let report {
            failedRegions = report.failedRegions
            results = report.values.filter { !$0.isEmpty }
            // Inspect once per scan, never normalize the payloads. The
            // line format is only offered for one-row values without tabs.
            framed = Set(results.indices.filter { BatchFormat.needsFraming(results[$0]) })
            index = 0
        }
        return true
    }

    mutating func select(_ newIndex: Int) -> Bool {
        guard !busy, results.indices.contains(newIndex), index != newIndex else { return false }
        index = newIndex
        return true
    }

    // Group equivalent strings for presentation only. Preserve byte identity in
    // the results, menu indices, search previews and text sent to the clipboard.
    static func titles(for values: [String]) -> [String] {
        guard values.count > 1 else { return [] }
        var labels = values.enumerated().map { title($0.element,at:$0.offset) }
        for group in Dictionary(grouping:values.indices, by:{ values[$0] }).values where group.count > 1 {
            for (length,rows) in Dictionary(grouping:group,by:{ values[$0].utf8.count }) {
                if rows.count == 1 {
                    labels[rows[0]] += " · \(length) 字节"
                    continue
                }
                // Equal-length encodings can differ solely in combining-mark
                // order. Show the first differing UTF-8 byte, not another copy
                // of the visually identical string.
                let bytes = rows.map { Array(values[$0].utf8) }
                guard let offset = (0..<length).first(where:{ col in
                    bytes.dropFirst().contains { $0[col] != bytes[0][col] }
                }) else { continue }
                for (i,row) in rows.enumerated() {
                    labels[row] += " · 第 \(offset+1) 字节 0x" + String(format:"%02X",bytes[i][offset])
                }
            }
        }
        return labels
    }

    static func title(_ value: String, at index: Int) -> String {
        let line = value.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
        let excerpt = line.count > 38 ? String(line.prefix(23)) + "…" + String(line.suffix(14)) : line
        return "\(index + 1) · " + (excerpt.isEmpty ? "空白文本" : excerpt)
    }
}

enum BatchFormat {
    case lines, json
    var title: String { self == .lines ? "每条一行" : "JSON 数组" }

    static func needsFraming(_ text: String) -> Bool {
        text.unicodeScalars.contains { $0.value == 0 || $0.value == 9 || CharacterSet.newlines.contains($0) }
    }

    func encode(_ values: [String]) -> String? {
        guard values.count > 1 else { return nil }
        switch self {
        case .lines:
            guard !values.contains(where: Self.needsFraming) else { return nil }
            return values.joined(separator:"\n")
        case .json:
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.withoutEscapingSlashes]
            guard let bytes = try? encoder.encode(values) else { return nil }
            return String(decoding:bytes, as:UTF8.self)
        }
    }
}

// A match is only a preview until the user explicitly selects it.
struct ResultSearch {
    let matches: [Int]
    var row = 0
    var index: Int? { matches.indices.contains(row) ? matches[row] : nil }

    init?(_ query: String, values: [String]) {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return nil }
        if needle.hasPrefix("#"), needle.count > 1, needle.dropFirst().allSatisfy(\.isNumber) {
            if let n = Int(needle.dropFirst()), n > 0 && n <= values.count { matches = [n - 1] }
            else { matches = [] }
        } else {
            matches = values.indices.filter {
                values[$0].range(of: needle, options: [.caseInsensitive, .widthInsensitive, .diacriticInsensitive]) != nil
            }
        }
    }
}

private final class ScanWindow: NSWindow {
    var focusChanged: (() -> Void)?
    override func makeFirstResponder(_ responder: NSResponder?) -> Bool {
        let accepted = super.makeFirstResponder(responder)
        if accepted { focusChanged?() }
        return accepted
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation, NSSearchFieldDelegate {
    private var window: NSWindow!
    private var statusItem: NSStatusItem!
    private var statusLabel: NSTextField!
    private var shortcutHint: NSTextField!
    private var textView: NSTextView!
    private var picker: NSPopUpButton!
    private var findField: NSSearchField!
    private var pasteItem: NSMenuItem?
    private var search: ResultSearch?
    private var priorStatus = ""
    private var titles: [String] = []
    private var choices: NSStackView!
    private var previousButton: NSButton!
    private var nextButton: NSButton!
    private var detailedButton: NSButton!
    private var scanButton: NSButton!
    private var fileButton: NSButton!
    private var clipboardButton: NSButton!
    private var copyButton: NSButton!
    private var batchButton: NSPopUpButton!
    private var openButton: NSButton!
    private var hotKey: EventHotKeyRef?
    private var eventHandler: EventHandlerRef?
    private var session = ScanSession()
    private var ledger: ScanLedger?
    private var reviewPanel: BatchPanel?
    private var ledgerButton: NSButton!
    private var stopButton: NSButton!
    private var sourceLabel: NSTextField!
    private var fileProgress: Progress?
    private let fileQueue = DispatchQueue(label:"LightScan.documents",qos:.userInitiated)
    #if OFFLINE_UI
    private var scanImage: (CGImage, Bool) throws -> QRScanner.Report = { _, _ in throw ScannerError.unreadableImage }
    private var writeText: (String) -> Bool = { _ in false }
    private var openURL: (URL) -> Bool = { _ in false }
    #else
    private let scanImage = QRScanner.scan
    private let writeText: (String) -> Bool = { text in
        NSPasteboard.general.clearContents()
        return NSPasteboard.general.setString(text, forType: .string)
    }
    private let openURL: (URL) -> Bool = { NSWorkspace.shared.open($0) }
    #endif

    func applicationDidFinishLaunching(_ notification: Notification) {
        makeMenu()
        makeWindow()
        makeStatusItem()
        registerShortcut()
        showWindow()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showWindow()
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let hotKey { UnregisterEventHotKey(hotKey) }
        if let eventHandler { RemoveEventHandler(eventHandler) }
    }

    private func makeMenu() {
        let menu = NSMenu()
        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "关于轻扫码", action: #selector(about), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "退出轻扫码", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        menu.addItem(appItem)
        let editItem = NSMenuItem()
        let editMenu = NSMenu(title: "编辑")
        editMenu.addItem(withTitle: "复制", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        pasteItem = editMenu.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "查找扫码结果", action: #selector(findResult), keyEquivalent: "f").target = self
        editItem.submenu = editMenu
        menu.addItem(editItem)
        NSApp.mainMenu = menu
    }

    private func label(_ text: String, size: CGFloat = 13, color: NSColor = .labelColor) -> NSTextField {
        let view = NSTextField(wrappingLabelWithString: text)
        view.font = .systemFont(ofSize: size)
        view.textColor = color
        return view
    }

    private func button(_ title: String, action: Selector) -> NSButton {
        let button = NSButton(title: title, target: self, action: action)
        button.bezelStyle = .rounded
        button.controlSize = .large
        return button
    }

    private func makeWindow() {
        window = ScanWindow(contentRect: NSRect(x: 0, y: 0, width: 580, height: 500),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable],
                          backing: .buffered, defer: false)
        window.title = "轻扫码"
        window.minSize = NSSize(width: 540, height: 480)
        window.isReleasedWhenClosed = false
        #if !OFFLINE_UI
        window.center()
        #endif
        let root = FileDropView(frame:window.contentView!.bounds)
        root.acceptsFiles = { [weak self] in
            guard let self else { return false }
            return !self.session.busy && self.window.attachedSheet == nil
        }
        root.receive = { [weak self] urls in
            guard let self, let token = self.begin(.choosing,"正在读取文件…") else { return }
            self.readFiles(urls.map(ScanInput.file),token:token)
        }
        window.contentView = root
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -24),
            stack.topAnchor.constraint(equalTo: root.topAnchor, constant: 24),
            stack.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -20)
        ])

        let heading = label("轻扫码", size: 26)
        heading.font = .systemFont(ofSize: 26, weight: .semibold)
        detailedButton = NSButton(checkboxWithTitle: "分区识别小码", target: nil, action: nil)
        detailedButton.state = .off
        detailedButton.toolTip = "大图分区补扫，退出后关闭"
        detailedButton.setAccessibilityHelp(detailedButton.toolTip)
        let header = NSStackView(views: [heading, detailedButton])
        header.distribution = .equalSpacing
        header.alignment = .centerY
        stack.addArrangedSubview(header)
        header.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        scanButton = button("框选屏幕扫码     ⌥⇧Q", action: #selector(scanScreen))
        scanButton.image = NSImage(systemSymbolName: "viewfinder", accessibilityDescription: nil)
        scanButton.imagePosition = .imageLeading
        scanButton.imageHugsTitle = true
        scanButton.font = .systemFont(ofSize: 16, weight: .medium)
        scanButton.keyEquivalent = "\r"
        scanButton.setAccessibilityLabel("框选屏幕扫码")
        scanButton.toolTip = "拖动框选，按 Esc 取消"
        stack.addArrangedSubview(scanButton)
        scanButton.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        scanButton.heightAnchor.constraint(equalToConstant: 38).isActive = true

        fileButton = button("选择图片或 PDF…", action: #selector(scanFile))
        clipboardButton = button("识别剪贴板", action: #selector(scanClipboard))
        fileButton.keyEquivalent = "o"
        clipboardButton.keyEquivalent = "v"
        for control in [fileButton!, clipboardButton!] { control.keyEquivalentModifierMask = .command }
        fileButton.toolTip = "多选图片或 PDF（⌘O）"
        clipboardButton.toolTip = "识别已复制的图片、文件或 PDF（⌘V）"
        let inputs = NSStackView(views: [fileButton, clipboardButton])
        inputs.distribution = .fillEqually
        inputs.spacing = 10
        stack.addArrangedSubview(inputs)
        inputs.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        let separator = NSBox()
        separator.boxType = .separator
        stack.addArrangedSubview(separator)
        separator.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        statusLabel = label("等待扫码", color: .secondaryLabelColor)
        statusLabel.setAccessibilityLabel("扫码状态")
        statusLabel.maximumNumberOfLines = 2
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        sourceLabel = NSTextField(labelWithString:"")
        sourceLabel.font = .systemFont(ofSize:12)
        sourceLabel.textColor = .secondaryLabelColor
        sourceLabel.lineBreakMode = .byTruncatingMiddle
        sourceLabel.maximumNumberOfLines = 1
        sourceLabel.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        sourceLabel.isHidden = true
        ledgerButton = button("扫描清单",action:#selector(review))
        ledgerButton.image = NSImage(systemSymbolName:"list.bullet.rectangle",accessibilityDescription:nil)
        ledgerButton.imagePosition = .imageLeading
        ledgerButton.controlSize = .regular
        ledgerButton.toolTip = "核对每个文件和页码，导出 CSV 或 JSON"
        stopButton = button("取消",action:#selector(stopFiles))
        stopButton.controlSize = .regular
        stopButton.keyEquivalent = "\u{1b}"
        let statusRow = NSStackView(views:[statusLabel,ledgerButton,stopButton])
        statusRow.alignment = .centerY
        statusRow.spacing = 8
        statusRow.distribution = .fill
        statusLabel.setContentHuggingPriority(.defaultLow,for:.horizontal)
        statusLabel.widthAnchor.constraint(greaterThanOrEqualToConstant:160).isActive = true
        ledgerButton.setContentCompressionResistancePriority(.required,for:.horizontal)
        stack.addArrangedSubview(statusRow)
        statusRow.widthAnchor.constraint(equalTo:stack.widthAnchor).isActive = true
        stack.addArrangedSubview(sourceLabel)
        sourceLabel.widthAnchor.constraint(equalTo:stack.widthAnchor).isActive = true
        picker = NSPopUpButton()
        picker.target = self
        picker.action = #selector(selectResult)
        picker.setAccessibilityLabel("识别结果")
        picker.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        picker.lineBreakMode = .byTruncatingMiddle
        previousButton = NSButton(image: NSImage(systemSymbolName: "chevron.left", accessibilityDescription: "上一个结果")!,
                                  target: self, action: #selector(previousResult))
        nextButton = NSButton(image: NSImage(systemSymbolName: "chevron.right", accessibilityDescription: "下一个结果")!,
                              target: self, action: #selector(nextResult))
        previousButton.keyEquivalent = "["
        nextButton.keyEquivalent = "]"
        previousButton.toolTip = "上一个结果（⌘[）"
        nextButton.toolTip = "下一个结果（⌘]）"
        for control in [previousButton!, nextButton!] {
            control.bezelStyle = .rounded
            control.keyEquivalentModifierMask = .command
            control.widthAnchor.constraint(equalToConstant: 36).isActive = true
        }
        findField = NSSearchField()
        findField.controlSize = .regular
        findField.placeholderString = "查找内容或 #序号"
        findField.setAccessibilityLabel("查找扫码结果")
        findField.toolTip = "按内容查找，输入 #12 直达第 12 条（⌘F）"
        findField.delegate = self
        findField.maximumRecents = 0
        findField.widthAnchor.constraint(equalToConstant: 172).isActive = true
        picker.setContentHuggingPriority(.defaultLow, for: .horizontal)
        choices = NSStackView(views: [picker, previousButton, nextButton, findField])
        choices.alignment = .centerY
        choices.distribution = .fill
        choices.spacing = 6
        choices.isHidden = true
        stack.addArrangedSubview(choices)
        choices.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        scroll.drawsBackground = true
        textView = NSTextView(frame: .zero)
        textView.setAccessibilityLabel("二维码内容")
        textView.minSize = .zero
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.isEditable = false
        textView.isSelectable = true
        textView.isRichText = false
        textView.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
        textView.textContainerInset = NSSize(width: 10, height: 10)
        textView.autoresizingMask = [.width]
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.textContainer?.containerSize = NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude)
        textView.textContainer?.widthTracksTextView = true
        scroll.documentView = textView
        textView.unregisterDraggedTypes()
        stack.addArrangedSubview(scroll)
        scroll.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 100).isActive = true
        scroll.setContentHuggingPriority(.defaultLow, for: .vertical)

        copyButton = button("复制内容", action: #selector(copyResult))
        openButton = button("打开链接 ↗", action: #selector(openLink))
        copyButton.isEnabled = false
        openButton.isEnabled = false
        batchButton = NSPopUpButton(frame:.zero, pullsDown:true)
        batchButton.bezelStyle = .rounded
        batchButton.controlSize = .large
        batchButton.addItem(withTitle:"批量复制")
        let formats = batchButton.menu!
        formats.autoenablesItems = false
        formats.addItem(withTitle:BatchFormat.lines.title, action:#selector(copyLines), keyEquivalent:"").target = self
        formats.addItem(withTitle:BatchFormat.json.title, action:#selector(copyJSON), keyEquivalent:"").target = self
        let actions = NSStackView(views: [copyButton, openButton, batchButton])
        actions.spacing = 10
        stack.addArrangedSubview(actions)
        shortcutHint = label("", size: 12, color: .secondaryLabelColor)
        stack.addArrangedSubview(shortcutHint)
        (window as? ScanWindow)?.focusChanged = { [weak self] in self?.updateShortcuts() }
        updateControls()
    }

    private func makeStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = NSImage(systemSymbolName: "qrcode.viewfinder", accessibilityDescription: "轻扫码")
        let menu = NSMenu()
        let scan = NSMenuItem(title: "框选屏幕扫码", action: #selector(scanScreen), keyEquivalent: "q")
        scan.keyEquivalentModifierMask = [.option, .shift]
        menu.addItem(scan)
        menu.addItem(withTitle: "选择图片或 PDF…", action: #selector(scanFile), keyEquivalent: "")
        menu.addItem(withTitle: "识别剪贴板", action: #selector(scanClipboard), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: "显示主窗口", action: #selector(showWindow), keyEquivalent: "")
        menu.addItem(withTitle: "退出", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "")
        for item in menu.items where item.action != nil && item.action != #selector(NSApplication.terminate(_:)) {
            item.target = self
        }
        statusItem.menu = menu
    }

    private func registerShortcut() {
        var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let context = Unmanaged.passUnretained(self).toOpaque()
        let handlerStatus = InstallEventHandler(GetApplicationEventTarget(), { _, _, context in
            guard let context else { return OSStatus(eventNotHandledErr) }
            let delegate = Unmanaged<AppDelegate>.fromOpaque(context).takeUnretainedValue()
            delegate.scanScreen()
            return noErr
        }, 1, &type, context, &eventHandler)
        let id = EventHotKeyID(signature: 0x5152534E, id: 1)
        let shortcutStatus = RegisterEventHotKey(UInt32(kVK_ANSI_Q), UInt32(optionKey | shiftKey), id,
                                                GetApplicationEventTarget(), 0, &hotKey)
        if handlerStatus != noErr || shortcutStatus != noErr {
            if let hotKey { UnregisterEventHotKey(hotKey); self.hotKey = nil }
            if let eventHandler { RemoveEventHandler(eventHandler); self.eventHandler = nil }
            statusItem.menu?.items.first?.keyEquivalent = ""
            scanButton.title = "框选屏幕扫码"
            status("⌥⇧Q 不可用，请点击按钮框选。", error: true)
        }
    }

    @objc func showWindow() {
        NSApp.unhide(nil)
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(scanScreen), #selector(scanFile), #selector(scanClipboard): return !session.busy
        case #selector(findResult): return !session.busy && session.results.count > 1
        default: return true
        }
    }

    private func updateControls() {
        let available = !session.busy
        stopButton.isHidden = fileProgress == nil
        ledgerButton.isHidden = !available || ledger == nil
        ledgerButton.isEnabled = available && ledger != nil
        if let ledger {
            ledgerButton.title = ledger.reviewCount == 0 ? "扫描清单" : "扫描清单 · 待查 \(ledger.reviewCount)"
        }
        let shown = search?.index ?? (search == nil ? session.index : -1)
        let origin = available ? ledger?.source(at:shown) : nil
        sourceLabel.stringValue = origin ?? ""
        sourceLabel.toolTip = origin
        sourceLabel.isHidden = origin == nil
        for button in [scanButton!, fileButton!, clipboardButton!] { button.isEnabled = available }
        detailedButton.isEnabled = available
        let row = search?.row ?? session.index
        let count = search?.matches.count ?? session.results.count
        findField.isEnabled = available && session.results.count > 1
        picker.isEnabled = available && count > 0
        previousButton.isEnabled = available && row > 0
        nextButton.isEnabled = available && row + 1 < count
        copyButton.title = search == nil ? "复制内容" : "选用并复制"
        copyButton.isEnabled = session.canCopy && count > 0
        batchButton.isHidden = count < 2
        batchButton.isEnabled = available && count > 1
        if count > 1 {
            let label = search == nil ? "复制 \(count) 条" : "复制匹配的 \(count) 条"
            batchButton.item(at:0)?.title = label
            batchButton.synchronizeTitleAndSelectedItem()
            batchButton.setAccessibilityLabel(label)
            let needsJSON = search.map { !session.framed.isDisjoint(with:$0.matches) } ?? !session.framed.isEmpty
            batchButton.item(at:1)?.isEnabled = !needsJSON
            batchButton.item(at:1)?.title = needsJSON ? "每条一行（含分隔符）" : BatchFormat.lines.title
            batchButton.toolTip = needsJSON ? "内容含分隔符，用 JSON 数组保留每条原文" : "每条一行或 JSON 数组"
        }
        openButton.isEnabled = search == nil && session.link != nil
        textView.isSelectable = available
        updateShortcuts()
    }

    private func updateShortcuts() {
        let editing = findField.currentEditor() != nil
        // Return confirms a preview; paste goes to the field editor while searching.
        scanButton.keyEquivalent = editing || search != nil ? "" : "\r"
        copyButton.keyEquivalent = !editing && search != nil ? "\r" : ""
        clipboardButton.keyEquivalent = editing ? "" : "v"
        pasteItem?.keyEquivalent = editing ? "v" : ""
        if fileProgress != nil {
            shortcutHint.stringValue = "Esc 取消扫描"
        } else if editing {
            shortcutHint.stringValue = search?.index == nil
                ? "输入内容或 #序号    Esc 退出查找"
                : "↑ ↓ 预览    回车选用并复制    Esc 退出查找"
        } else if let search {
            shortcutHint.stringValue = search.index == nil ? "⌘F 继续查找" : "⌘F 继续查找    回车选用并复制"
        } else {
            shortcutHint.stringValue = session.results.count > 1
                ? "⌘O 选文件    ⌘V 粘贴    ⌘[ / ⌘] 切换    ⌘F 查找"
                : "拖入图片或 PDF    ⌘O 选文件    ⌘V 粘贴"
        }
    }

    @objc func findResult() {
        guard !session.busy, session.results.count > 1 else { return }
        window.makeFirstResponder(findField)
        findField.selectText(nil)
        updateShortcuts()
    }

    func controlTextDidChange(_ notification: Notification) {
        guard notification.object as? NSSearchField === findField, !session.busy,
              (findField.currentEditor() as? NSTextView)?.hasMarkedText() != true else { return }
        filterResults()
    }

    func searchFieldDidEndSearching(_ sender: NSSearchField) {
        if sender === findField, sender.stringValue.isEmpty, search != nil { filterResults() }
    }

    private func filterResults() {
        guard !session.busy, session.results.count > 1 else { return }
        if search == nil { priorStatus = statusLabel.stringValue }
        search = ResultSearch(findField.stringValue, values: session.results)
        populatePicker()
        previewMatch()
    }

    private func populatePicker() {
        picker.removeAllItems()
        picker.addItems(withTitles: search?.matches.map { titles[$0] } ?? titles)
    }

    private func previewMatch() {
        if let search {
            if let index = search.index {
                picker.selectItem(at: search.row)
                showText(session.results[index])
                status("预览 \(search.row + 1) / \(search.matches.count) · 第 \(index + 1) 条" + partitionStatus)
            } else {
                showText("")
                status("没有匹配的结果" + partitionStatus)
            }
        } else {
            picker.selectItem(at: session.index)
            showText(session.value ?? "")
            status(priorStatus)
        }
        updateControls()
    }

    private var partitionStatus: String {
        session.failedRegions > 0 ? " · \(session.failedRegions) 区未完成" : ""
    }

    private func endSearch() {
        if findField.currentEditor() != nil { window.makeFirstResponder(nil) }
        if !findField.stringValue.isEmpty { findField.stringValue = "" }
        if search != nil {
            search = nil
            populatePicker()
            previewMatch()
        }
        updateShortcuts()
    }

    func control(_ control: NSControl, textView editor: NSTextView, doCommandBy command: Selector) -> Bool {
        guard control === findField, !session.busy, !editor.hasMarkedText() else { return false }
        switch command {
        case #selector(NSResponder.moveUp(_:)), #selector(NSResponder.moveDown(_:)):
            guard let match = search else { return false }
            let row = match.row + (command == #selector(NSResponder.moveDown(_:)) ? 1 : -1)
            if match.matches.indices.contains(row) {
                search?.row = row
                previewMatch()
            }
        case #selector(NSResponder.insertNewline(_:)):
            if search == nil { endSearch() }
            else if let index = search?.index { select(index) }
        case #selector(NSResponder.cancelOperation(_:)): endSearch()
        default: return false
        }
        return true
    }

    private func status(_ message: String, error: Bool = false) {
        statusLabel.stringValue = message
        statusLabel.textColor = error || session.canCopy ? .labelColor : .secondaryLabelColor
        statusLabel.toolTip = message
        statusLabel.setAccessibilityValue(message)
    }

    private func begin(_ phase: ScanSession.Phase, _ message: String) -> UUID? {
        guard !session.busy, window.attachedSheet == nil else { return nil }
        endSearch()
        guard let token = session.begin(phase, detailed: detailedButton.state == .on) else { return nil }
        updateControls()
        status(message)
        return token
    }

    private func cancel(_ token: UUID, _ message: String) {
        guard session.finish(token) else { return }
        updateControls()
        status(message + (session.canCopy ? " · 保留上次结果" : ""))
    }

    // Capture the mode on the main thread, before handing off any image work.
    private func scanner() -> (CGImage) throws -> QRScanner.Report {
        let detailed = session.detailed
        let scan = scanImage
        return { try scan($0, detailed) }
    }

    @objc func scanScreen() {
        guard let token = begin(.permission, "正在检查屏幕录制权限…") else { return }
        guard CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess() else {
            showWindow()
            let alert = NSAlert()
            alert.messageText = "框选扫码需要屏幕录制权限"
            alert.informativeText = "在“隐私与安全性”的“屏幕与系统音频录制”或“屏幕录制”中开启轻扫码，再按提示重新打开应用。"
            alert.addButton(withTitle: "打开系统设置")
            alert.addButton(withTitle: "选择图片或 PDF…")
            alert.addButton(withTitle: "取消").keyEquivalent = "\u{1b}"
            let answer = alert.runModal()
            cancel(token, "未开启屏幕录制")
            if answer == .alertSecondButtonReturn { scanFile(); return }
            if answer == .alertFirstButtonReturn,
               let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
                NSWorkspace.shared.open(url)
            }
            return
        }
        guard session.advance(token, to: .capturing) else { return }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("LightScan-" + UUID().uuidString)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
        } catch { showError(error.localizedDescription, token); return }
        let imageURL = directory.appendingPathComponent("selection.png")
        let recognize = scanner()
        status("框住二维码，按 Esc 取消。")
        window.orderOut(nil)
        NSApp.hide(nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [self] in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            process.arguments = ["-i", "-x", "-t", "png", imageURL.path]
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            process.terminationHandler = { [self] process in
                // Decode before deleting the private temporary screenshot.
                let result: Result<QRScanner.Report?, Error>
                if process.terminationStatus != 0 || !FileManager.default.fileExists(atPath: imageURL.path) {
                    result = process.terminationReason == .uncaughtSignal
                        ? .failure(ScannerError.unreadableImage) : .success(nil)
                } else {
                    result = Result { try recognize(QRScanner.image(at: imageURL)) }
                        .map { Optional($0) }
                }
                try? FileManager.default.removeItem(at: directory)
                DispatchQueue.main.async { [self] in
                    guard session.ticket == token else { return }
                    showWindow()
                    switch result {
                    case .success(nil): cancel(token, "已取消框选")
                    case .success(let report?): display(report, token)
                    case .failure(let error): showError(error.localizedDescription, token)
                    }
                }
            }
            do { try process.run() }
            catch {
                try? FileManager.default.removeItem(at: directory)
                showWindow()
                showError(error.localizedDescription, token)
            }
        }
    }

    @objc func scanFile() {
        guard let token = begin(.choosing, "正在选择文件…") else { return }
        showWindow()
        let panel = NSOpenPanel()
        panel.title = "选择图片或 PDF"
        panel.allowedContentTypes = [.image,.pdf]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.beginSheetModal(for:window) { [self] response in
            guard response == .OK, !panel.urls.isEmpty else { cancel(token,"已取消选择"); return }
            readFiles(panel.urls.map(ScanInput.file),token:token)
        }
    }

    @objc func scanClipboard() {
        guard let token = begin(.clipboard,"正在读取剪贴板…") else { return }
        showWindow()
        readClipboard(.general,token:token)
    }

    private func readClipboard(_ board: NSPasteboard, token: UUID) {
        // Finder can offer both a file list and a preview of its first item.
        let files = ScanInput.files(on:board)
        if !files.isEmpty {
            readFiles(files.map(ScanInput.file),token:token)
        } else if let pdf = board.data(forType:.pdf) {
            readFiles([.pdf(pdf)],token:token)
        } else if let image = NSImage(pasteboard: board),
                  let cgImage = image.cgImage(forProposedRect:nil,context:nil,hints:nil) {
            decode(token) { cgImage }
        } else {
            showError("请先复制图片或 PDF",token)
        }
    }

    private func readFiles(_ inputs: [ScanInput], token: UUID) {
        guard session.advance(token,to:.decoding) else { return }
        let operation = Progress(totalUnitCount:Int64(inputs.count))
        fileProgress = operation
        updateControls()
        status("正在识别 \(inputs.count) 个文件…")
        let recognize = scanner()
        let automaticCopy = inputs.count == 1 && !inputs[0].isPDF
        fileQueue.async { [weak self] in
            var last = -Double.infinity
            let ledger = FileBatch.scan(inputs,recognize:recognize,cancelled:{ operation.isCancelled }) { step in
                let now = ProcessInfo.processInfo.systemUptime
                guard now-last >= 0.10 else { return }
                last = now
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.session.ticket == token, !operation.isCancelled else { return }
                    self.status(step.label)
                }
            }
            guard let ledger, !operation.isCancelled else { return }
            let report = ledger.report
            DispatchQueue.main.async { [weak self] in
                guard let self, self.session.ticket == token, !operation.isCancelled else { return }
                self.fileProgress = nil
                self.display(report,token,ledger:ledger,automaticCopy:automaticCopy)
            }
        }
    }

    @objc private func stopFiles() {
        guard let fileProgress, let token = session.ticket else { return }
        fileProgress.cancel()
        self.fileProgress = nil
        cancel(token,"已取消扫描")
    }

    @objc private func review() {
        guard !session.busy, let ledger, window.attachedSheet == nil else { return }
        let current = search?.index ?? (search == nil ? session.index : -1)
        let panel = BatchPanel(ledger,current:current)
        reviewPanel = panel
        panel.pickResult = { [weak self] index in
            guard let self else { return }
            if self.session.index == index && self.search == nil { self.copyResult() }
            else { self.select(index) }
        }
        window.beginSheet(panel.window) { [weak self] _ in self?.reviewPanel = nil }
    }

    private func decode(_ token: UUID, _ source: @escaping () throws -> CGImage) {
        guard session.advance(token, to: .decoding) else { return }
        let recognize = scanner()
        status(session.detailed ? "正在分区识别…" : "正在识别…")
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            let result = Result { try recognize(source()) }
            DispatchQueue.main.async { [self] in
                switch result {
                case .success(let report): display(report, token)
                case .failure(let error): showError(error.localizedDescription, token)
                }
            }
        }
    }

    private func display(_ report: QRScanner.Report, _ token: UUID, error: String? = nil,
                         ledger: ScanLedger? = nil, automaticCopy: Bool = true) {
        guard session.finish(token, replacing: report) else { return }
        self.ledger = ledger
        titles = ScanSession.titles(for:session.results)
        populatePicker()
        choices.isHidden = session.results.count < 2
        showSelection(copy:automaticCopy)
        if let error {
            status(error, error: true)
        } else if let ledger, !automaticCopy || !session.canCopy {
            if ledger.entries.count == 1, let row = ledger.entries.first, row.value == nil {
                status(row.name + " · " + row.statusText,error:true)
            } else {
                status(ledger.summary)
            }
        } else if !session.canCopy {
            if report.failedRegions > 0 && report.failedRegions == report.regionCount {
                status("\(report.failedRegions) 个分区识别失败", error: true)
            } else {
                status(session.position + "未识别到二维码", error: report.failedRegions > 0)
            }
        }
    }

    private func showText(_ value: String) {
        textView.string = value
        textView.setSelectedRange(NSRange(location: 0, length: 0))
        textView.scrollRangeToVisible(NSRange(location: 0, length: 0))
    }

    private func showSelection(copy: Bool = true) {
        if !choices.isHidden { picker.selectItem(at: session.index) }
        showText(session.value ?? "")
        updateControls()
        if copy && session.canCopy { copyResult() }
    }

    private func showError(_ message: String, _ token: UUID) {
        display(.init(values: []), token, error: message)
    }

    private func select(_ index: Int) {
        guard !session.busy, session.results.indices.contains(index) else { return }
        let confirming = search != nil
        endSearch()
        guard session.select(index) || confirming else { return }
        showSelection()
    }

    private func selectRow(_ row: Int) {
        if let search {
            guard search.matches.indices.contains(row) else { return }
            select(search.matches[row])
        } else { select(row) }
    }

    @objc func previousResult() { selectRow((search?.row ?? session.index) - 1) }
    @objc func nextResult() { selectRow((search?.row ?? session.index) + 1) }
    @objc func selectResult() { selectRow(picker.indexOfSelectedItem) }

    @objc func copyResult() {
        if let search {
            if let index = search.index { select(index) }
            return
        }
        guard session.canCopy, let text = session.value else { return }
        if writeText(text) {
            status(session.position + "已复制到剪贴板")
        } else {
            let focused = window.makeFirstResponder(textView)
            if focused { textView.selectAll(nil) }
            let recovery = focused ? "复制失败，按 ⌘C 重试。" : "复制失败，请选中文字后按 ⌘C。"
            status(session.position + recovery, error: true)
        }
    }

    @objc func copyLines() { copyBatch(.lines) }
    @objc func copyJSON() { copyBatch(.json) }

    private func copyBatch(_ format: BatchFormat) {
        guard session.canCopy, (findField.currentEditor() as? NSTextView)?.hasMarkedText() != true else { return }
        let current = search.map { $0.matches.map { session.results[$0] } } ?? session.results
        guard let value = format.encode(current) else { return }
        let success = writeText(value)
        let result = (success ? "已复制 \(current.count) 条 · " + format.title : "批量复制失败，请重试") + partitionStatus
        // Copying matches does not commit the preview. On Esc, restore the
        // prior selection without claiming it is still on the clipboard.
        if search != nil { priorStatus = result }
        status(result,error:!success)
    }

    @objc func openLink() {
        guard search == nil, let url = session.link else { return }
        if !openURL(url) { status(session.position + "无法打开链接，请复制到浏览器。", error: true) }
    }

    @objc func about() {
        NSApp.orderFrontStandardAboutPanel(options: [
            .applicationName: "轻扫码",
            .credits: NSAttributedString(string: "框选即扫码。使用 Apple Vision 在本机识别二维码。\n快捷键：⌥⇧Q\n关闭窗口后，可从菜单栏再次打开；⌘Q 完全退出。")
        ])
    }
}

#if !OFFLINE_UI
let app = NSApplication.shared
app.setActivationPolicy(.regular)
let delegate = AppDelegate()
app.delegate = delegate
app.run()
#endif
