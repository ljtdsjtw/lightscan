import AppKit
import UniformTypeIdentifiers

final class FileDropView: NSView {
    var acceptsFiles: () -> Bool = { false }
    var receive: ([URL]) -> Void = { _ in }
    private var hovering = false {
        didSet {
            guard oldValue != hovering else { return }
            layer?.borderColor = NSColor.controlAccentColor.cgColor
            layer?.borderWidth = hovering ? 3 : 0
        }
    }

    override init(frame: NSRect) {
        super.init(frame:frame)
        wantsLayer = true
        registerForDraggedTypes([.fileURL])
    }
    required init?(coder: NSCoder) { return nil }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        hovering = acceptsFiles() && sender.draggingSourceOperationMask.contains(.copy)
            && sender.draggingPasteboard.canReadObject(forClasses:[NSURL.self],options:[.urlReadingFileURLsOnly:true])
        return hovering ? .copy : []
    }
    override func draggingExited(_ sender: NSDraggingInfo?) { hovering = false }
    override func draggingEnded(_ sender: NSDraggingInfo) { hovering = false }
    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool { hovering && acceptsFiles() }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        hovering = false
        return importFiles(sender.draggingPasteboard)
    }
    func importFiles(_ board: NSPasteboard) -> Bool {
        guard acceptsFiles() else { return false }
        let urls = ScanInput.files(on:board)
        guard !urls.isEmpty else { return false }
        receive(urls)
        return true
    }
}

// A read-only review sheet. Browsing rows never changes the clipboard.
// Saving uses exactly the rows currently shown, including any failed pages.
final class BatchPanel: NSObject, NSTableViewDelegate, NSTableViewDataSource {
    let window: NSPanel
    let table = NSTableView()
    let filter: NSSegmentedControl
    let export = NSPopUpButton(frame:.zero,pullsDown:true)
    let pick = NSButton(title:"选用并复制",target:nil,action:nil)
    private let closeButton = NSButton(title:"完成",target:nil,action:nil)
    private let summary = NSTextField(labelWithString:"")
    private let ledger: ScanLedger
    private let review: [Int]
    private lazy var groups = ledger.grouped()
    private enum Mode: Int {
        case all, review, byValue
        var name: String {
            switch self {
            case .all: return "扫描清单"
            case .review: return "待查项"
            case .byValue: return "内容汇总"
            }
        }
    }
    private var mode: Mode = .all
    private var caption: String {
        mode == .byValue ? "\(ledger.hits.count) 条结果 · \(groups.count) 种内容" : ledger.summary
    }
    private var writing = false
    private(set) var rows: [Int]
    var pickResult: ((Int) -> Void)?

    init(_ ledger: ScanLedger, current: Int?) {
        self.ledger = ledger
        rows = Array(ledger.entries.indices)
        review = rows.filter { ledger.entries[$0].status != .found }
        filter = NSSegmentedControl(labels:["全部","待查 \(ledger.reviewCount)","按内容"],
                                    trackingMode:.selectOne,target:nil,action:nil)
        window = NSPanel(contentRect:NSRect(x:0,y:0,width:760,height:450),
                         styleMask:[.titled,.resizable],backing:.buffered,defer:false)
        super.init()
        window.title = "扫描清单"
        window.isReleasedWhenClosed = false
        window.contentMinSize = NSSize(width:620,height:320)
        let root = window.contentView!
        let title = NSTextField(labelWithString:"扫描清单")
        title.font = .systemFont(ofSize:22,weight:.semibold)
        summary.stringValue = ledger.summary
        summary.font = .systemFont(ofSize:13)
        summary.textColor = .secondaryLabelColor
        summary.lineBreakMode = .byTruncatingTail
        summary.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        filter.selectedSegment = 0
        filter.setEnabled(!review.isEmpty,forSegment:1)
        filter.setEnabled(!ledger.hits.isEmpty,forSegment:2)
        filter.target = self
        filter.action = #selector(changeFilter)
        filter.setAccessibilityLabel("筛选清单")
        let header = NSStackView(views:[title,summary,NSView(),filter])
        header.spacing = 12
        header.alignment = .centerY
        let scroll = NSScrollView()
        scroll.borderType = .bezelBorder
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        table.style = .inset
        table.usesAlternatingRowBackgroundColors = true
        table.rowHeight = 31
        table.intercellSpacing = NSSize(width:10,height:1)
        table.allowsColumnReordering = false
        table.allowsMultipleSelection = false
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.setAccessibilityLabel("各文件和页面的扫码结果")
        for (key,label,width,minimum) in [("file","来源文件",222,140),("page","页码",52,40),
                                           ("state","状态",112,88),("content","二维码内容",265,140)] {
            let column = NSTableColumn(identifier:NSUserInterfaceItemIdentifier(key))
            column.title = label
            column.minWidth = CGFloat(minimum)
            column.width = CGFloat(width)
            column.resizingMask = key == "content" ? [.autoresizingMask,.userResizingMask] : .userResizingMask
            table.addTableColumn(column)
        }
        table.delegate = self
        table.dataSource = self
        table.target = self
        table.doubleAction = #selector(doubleClick)
        scroll.documentView = table
        export.addItem(withTitle:"导出清单")
        export.menu?.autoenablesItems = false
        export.menu?.addItem(withTitle:"CSV 表格…",action:#selector(saveCSV),keyEquivalent:"").target = self
        export.menu?.addItem(withTitle:"JSON 原文…",action:#selector(saveJSON),keyEquivalent:"").target = self
        pick.target = self
        pick.action = #selector(select)
        closeButton.target = self
        closeButton.action = #selector(close)
        closeButton.keyEquivalent = "\u{1b}"
        for button in [export,pick,closeButton] {
            button.bezelStyle = .rounded
            button.controlSize = .large
        }
        let footer = NSStackView(views:[export,NSView(),pick,closeButton])
        footer.alignment = .centerY
        footer.spacing = 10
        let stack = NSStackView(views:[header,scroll,footer])
        stack.orientation = .vertical
        stack.spacing = 16
        stack.alignment = .leading
        stack.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo:root.topAnchor,constant:18),
            stack.bottomAnchor.constraint(equalTo:root.bottomAnchor,constant:-16),
            stack.leadingAnchor.constraint(equalTo:root.leadingAnchor,constant:20),
            stack.trailingAnchor.constraint(equalTo:root.trailingAnchor,constant:-20)
        ])
        for view in [header,scroll,footer] { view.widthAnchor.constraint(equalTo:stack.widthAnchor).isActive = true }
        scroll.setContentHuggingPriority(.defaultLow,for:.vertical)
        table.reloadData()
        if let current, ledger.hits.indices.contains(current) {
            let row = ledger.hits[current]
            table.selectRowIndexes(IndexSet(integer:row),byExtendingSelection:false)
            table.scrollRowToVisible(row)
        }
        updateControls()
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard rows.indices.contains(row), let column = tableColumn else { return nil }
        let item = ledger.entries[rows[row]]
        let id = column.identifier
        let view = table.makeView(withIdentifier:id,owner:self) as? NSTableCellView ?? NSTableCellView()
        if view.textField == nil {
            view.identifier = id
            let label = NSTextField(labelWithString:"")
            label.maximumNumberOfLines = 1
            label.lineBreakMode = .byTruncatingMiddle
            label.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(label)
            view.textField = label
            NSLayoutConstraint.activate([
                label.leadingAnchor.constraint(equalTo:view.leadingAnchor),
                label.trailingAnchor.constraint(equalTo:view.trailingAnchor),
                label.centerYAnchor.constraint(equalTo:view.centerYAnchor)
            ])
        }
        guard let cell = view.textField else { return nil }
        cell.font = .systemFont(ofSize:13)
        cell.textColor = .labelColor
        let value: String
        let group = mode == .byValue && groups.indices.contains(row) ? groups[row] : nil
        switch id.rawValue {
        case "file": value = group?.locations ?? "\(item.file)   " + item.name
        case "page": value = group.map { String($0.count) } ?? item.page.map(String.init) ?? "—"
        case "state":
            if let group {
                value = group.reviewCount == 0 ? "已识别" : "待查 \(group.reviewCount)"
            } else { value = item.statusText }
            if group?.reviewCount == 0 || (group == nil && item.status == .found) {
                cell.textColor = .secondaryLabelColor
            } else {
                cell.font = .systemFont(ofSize:13,weight:.medium)
            }
        default: value = item.value ?? "—"
        }
        cell.stringValue = value.components(separatedBy:.newlines).joined(separator:id.rawValue == "file" ? "  /  " : " ")
        cell.toolTip = value
        cell.setAccessibilityLabel(column.title)
        cell.setAccessibilityValue(value)
        return view
    }
    func tableViewSelectionDidChange(_ notification: Notification) { updateControls() }
    private var selected: Int? {
        guard rows.indices.contains(table.selectedRow) else { return nil }
        return ledger.entries[rows[table.selectedRow]].result.map { $0 - 1 }
    }
    private func updateControls() {
        pick.isEnabled = !writing && selected != nil
        export.isEnabled = !writing && !rows.isEmpty
        filter.isEnabled = !writing
        closeButton.isEnabled = !writing
        export.item(at:0)?.title = mode == .all ? "导出清单" : "导出" + mode.name
        export.synchronizeTitleAndSelectedItem()
    }
    @objc func changeFilter() {
        guard !writing, let next = Mode(rawValue:filter.selectedSegment) else { return }
        table.deselectAll(nil)
        mode = next
        switch mode {
        case .all: rows = Array(ledger.entries.indices)
        case .review: rows = review
        case .byValue: rows = groups.map { ledger.hits[$0.firstResult - 1] }
        }
        summary.stringValue = caption
        table.tableColumns[0].title = mode == .byValue ? "来源" : "来源文件"
        table.tableColumns[1].title = mode == .byValue ? "次数" : "页码"
        table.reloadData()
        if !rows.isEmpty { table.scrollRowToVisible(0) }
        updateControls()
    }
    @objc private func doubleClick() {
        guard table.clickedRow >= 0 && table.clickedRow == table.selectedRow else { return }
        select()
    }
    @objc func select() {
        guard !writing, let selected else { return }
        close()
        pickResult?(selected)
    }
    @objc private func close() {
        guard !writing else { return }
        window.sheetParent?.endSheet(window)
    }
    @objc private func saveCSV() { save(.csv) }
    @objc private func saveJSON() { save(.json) }
    func visibleEntries() -> [ScanLedger.Entry] { rows.map { ledger.entries[$0] } }
    @discardableResult
    func writeSelection(to url: URL, as format: ScanLedger.Format,
                        completion: @escaping (Result<Void,Error>) -> Void) -> Bool {
        guard !writing, !rows.isEmpty else { return false }
        let grouped = mode == .byValue ? groups : nil
        let entries = grouped == nil ? visibleEntries() : []
        let count = rows.count
        writing = true
        summary.stringValue = "正在导出…"
        updateControls()
        DispatchQueue.global(qos:.userInitiated).async {
            let result = Result {
                let data = try grouped.map { try ScanLedger.exportGroups($0,as:format) }
                    ?? ScanLedger.export(entries,as:format)
                try data.write(to:url,options:.atomic)
            }
            DispatchQueue.main.async { [self] in
                writing = false
                updateControls()
                switch result {
                case .success: summary.stringValue = "已导出 \(count) 行"
                case .failure: summary.stringValue = caption
                }
                completion(result)
            }
        }
        return true
    }
    private func save(_ format: ScanLedger.Format) {
        guard !writing, !rows.isEmpty else { return }
        let panel = NSSavePanel()
        let name = mode.name
        panel.allowedContentTypes = [format == .csv ? .commaSeparatedText : .json]
        panel.nameFieldStringValue = name + (format == .csv ? ".csv" : ".json")
        panel.beginSheetModal(for:window) { [weak self] answer in
            guard let self, answer == .OK, let url = panel.url else { return }
            self.writeSelection(to:url,as:format) { result in
                if case .failure(let error) = result {
                    NSAlert(error:error).beginSheetModal(for:self.window)
                }
            }
        }
    }
}
