private func drawSheet(_ panel: BatchPanel,_ name: String,_ dark: Bool,compact: Bool = false) throws {
    let w = panel.window
    w.appearance = NSAppearance(named:dark ? .darkAqua : .aqua)
    w.setContentSize(compact ? NSSize(width:620,height:340) : NSSize(width:760,height:450))
    let root = w.contentView!
    root.layoutSubtreeIfNeeded()
    w.displayIfNeeded()
    RunLoop.main.run(until:Date(timeIntervalSinceNow:0.08))
    root.layoutSubtreeIfNeeded()
    check(!w.isVisible)
    check(panel.table.numberOfRows == panel.rows.count)
    for item in [panel.filter,panel.export,panel.pick] as [NSView] {
        let frame = item.convert(item.bounds,to:root)
        check(root.bounds.contains(frame) && frame.width > 48)
    }
    let rep = root.bitmapImageRepForCachingDisplay(in:root.bounds)!
    root.cacheDisplay(in:root.bounds,to:rep)
    let canvas = NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:rep.pixelsWide,pixelsHigh:rep.pixelsHigh,
                                bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,isPlanar:false,
                                colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0)!
    canvas.size = rep.size
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep:canvas)
    w.effectiveAppearance.performAsCurrentDrawingAppearance {
        NSColor.windowBackgroundColor.setFill()
        root.bounds.fill()
        NSImage(cgImage:rep.cgImage!,size:root.bounds.size).draw(in:root.bounds)
    }
    NSGraphicsContext.restoreGraphicsState()
    try canvas.representation(using:.png,properties:[:])!.write(to:destination.appendingPathComponent(name + ".png"))
    print(name,root.frame.size,panel.table.numberOfRows,"rows")
}

extension AppDelegate {
    func exerciseFiles(dark: Bool) throws {
        let prefix = dark ? "dark-" : "light-"
        makeWindow()
        var copied:[String] = []
        writeText = { value in copied.append(value); return true }
        openURL = { _ in fatalError("No automatic links") }
        scanImage = QRScanner.scan
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:false)
        defer {try? FileManager.default.removeItem(at:folder)}
        let urls = DocumentTests.pictures(folder)
        let board = NSPasteboard.withUniqueName()
        defer {board.releaseGlobally()}
        check(board.writeObjects(urls as [NSURL]))
        let start = begin(.clipboard,"")!
        readClipboard(board,token:start)
        check(session.busy && !stopButton.isHidden && !copyButton.isEnabled)
        func idle() {
            let deadline = Date(timeIntervalSinceNow:15)
            while session.busy && Date()<deadline { RunLoop.main.run(until:Date(timeIntervalSinceNow:0.01)) }
            check(!session.busy && !window.isVisible && fileProgress == nil && stopButton.isHidden)
        }
        idle()
        check(session.results == ["ONE","TWO","THREE"] && copied.isEmpty)
        check(ScanInput.files(on:board).count == 3)
        print("Finder private board 3/3",session.results)
        check(ledger?.fileCount == 3 && !ledgerButton.isHidden && sourceLabel.stringValue == "1 · ONE.png")
        nextResult()
        check(copied == ["TWO"] && sourceLabel.stringValue == "2 · TWO.png")
        board.clearContents()
        check(board.setData(DocumentTests.pdf(),forType:.pdf))
        readClipboard(board,token:begin(.clipboard,"")!)
        idle()
        check(ledger?.reviewCount == 1 && session.results == ["LABEL-A","LABEL-A","LABEL-C"])
        check(copied == ["TWO"])
        check((window.contentView as! FileDropView).importFiles(board) == false)
        board.clearContents()
        check(board.writeObjects([urls[2] as NSURL]))
        check((window.contentView as! FileDropView).importFiles(board))
        check(!(window.contentView as! FileDropView).importFiles(board))
        idle()
        check(session.results == ["THREE"] && copied == ["TWO","THREE"])
        let previous = copied
        let delayed = DispatchSemaphore(value:0)
        let started = DispatchSemaphore(value:0)
        scanImage = { _,_ in
            started.signal()
            precondition(delayed.wait(timeout:.now()+4) == .success)
            return .init(values:["late"])
        }
        readFiles([.file(urls[0])],token:begin(.choosing,"")!)
        check(started.wait(timeout:.now()+4) == .success)
        stopButton.performClick(nil)
        check(!session.busy && session.results == ["THREE"] && copied == previous)
        check(sourceLabel.stringValue == "1 · THREE.png" && !ledgerButton.isHidden)
        delayed.signal()
        scanImage = QRScanner.scan
        readFiles([.file(urls[0])],token:begin(.choosing,"")!)
        idle()
        check(session.results == ["ONE"] && copied == previous + ["ONE"])
        var book = ScanLedger()
        book.add(file:1,name:"仓库 A · 货架标签.png",page:nil,report:.init(values:["A-0017","A-0018"]))
        book.add(file:2,name:"十二月发货单.pdf",page:1,report:.init(values:["A-0017"]))
        book.add(file:2,name:"十二月发货单.pdf",page:2,report:.init(values:[]))
        book.add(file:2,name:"十二月发货单.pdf",page:3,report:.init(values:["B-0021","B-0022"]))
        book.add(file:3,name:"西区货架.jpeg",page:nil,error:.unreadable)
        book.add(file:4,name:"包装箱.png",page:nil,report:.init(values:["C-2408"]))
        let token = begin(.choosing,"")!
        check(session.advance(token,to:.decoding))
        display(book.report,token,ledger:book,automaticCopy:false)
        check(copied == previous + ["ONE"])
        check(ledgerButton.title.contains("待查 2") && statusLabel.stringValue == book.summary)
        try render(prefix+"files",dark:dark,small:true)
        findField.stringValue="B-0"
        filterResults()
        check(sourceLabel.stringValue.contains("第 3 页"))
        try render(prefix+"files-search",dark:dark)
        endSearch()
        check(sourceLabel.stringValue.hasPrefix("1 ·"))
        let panel = BatchPanel(book,current:2)
        func write(_ file:URL, _ format:ScanLedger.Format, expectSuccess:Bool = true) {
            var saved:Bool?
            check(panel.writeSelection(to:file,as:format) { result in
                check(Thread.isMainThread)
                switch result {
                case .success: saved = true
                case .failure: saved = false
                }
            })
            check(!panel.pick.isEnabled && !panel.filter.isEnabled && !panel.export.isEnabled)
            check(!panel.writeSelection(to:file,as:format) { _ in fatalError("Duplicate write") })
            let deadline = Date(timeIntervalSinceNow:5)
            while saved == nil && Date()<deadline { RunLoop.main.run(until:Date(timeIntervalSinceNow:0.01)) }
            check(saved == expectSuccess && panel.export.isEnabled && panel.filter.isEnabled)
        }
        var pickIndex:Int?
        panel.pickResult = { pickIndex = $0 }
        check(panel.pick.isEnabled && panel.visibleEntries().count == 8)
        try drawSheet(panel,prefix+"ledger",dark)
        let csv = folder.appendingPathComponent("all.csv")
        write(folder,.csv,expectSuccess:false)
        write(csv,.csv)
        let allRows = try Data(contentsOf:csv)
        let expected = try ScanLedger.export(book.entries,as:.csv)
        check(allRows == expected && panel.pick.isEnabled)
        panel.select()
        check(pickIndex == 2)
        panel.filter.selectedSegment = 1
        panel.changeFilter()
        check(panel.visibleEntries().map{$0.status} == [.empty,.unreadable] && panel.table.selectedRow == -1)
        check(!panel.pick.isEnabled && panel.export.isEnabled && panel.export.itemTitle(at:0)=="导出待查项")
        try drawSheet(panel,prefix+"review",dark,compact:true)
        let json = folder.appendingPathComponent("review.json")
        write(json,.json)
        let saved = try JSONSerialization.jsonObject(with:Data(contentsOf:json)) as! [[String:Any]]
        check(saved.compactMap { $0["status"] as? String } == ["empty","unreadable"])
        check(saved[0]["page"] as? Int == 2 && saved[1]["file"] as? Int == 3)
        print("PASS save failure recovery, duplicate write prevention, CSV all, JSON review only")
        panel.filter.selectedSegment = 2
        panel.changeFilter()
        check(panel.rows == [0,1,4,5,7] && panel.export.itemTitle(at:0) == "导出内容汇总")
        check(panel.table.tableColumns[1].title == "次数")
        write(json,.json)
        let grouped = try JSONSerialization.jsonObject(with:Data(contentsOf:json)) as! [[String:Any]]
        check(grouped.compactMap { $0["count"] as? Int } == [2,1,1,1,1])
        let sources = grouped[0]["sources"] as! [[String:Any]]
        check(sources.compactMap { $0["result"] as? Int } == [1,3])
        panel.table.selectRowIndexes(IndexSet(integer:2),byExtendingSelection:false)
        panel.select()
        check(pickIndex == 3)
        var program = ScanLedger()
        for n in 1...24 {
            program.add(file:1,name:"活动手册.pdf",page:n,report:.init(values:n == 12 ? ["报名登记","会场地图"] : ["报名登记"]))
        }
        let booklet = BatchPanel(program,current:nil)
        booklet.filter.selectedSegment = 2
        booklet.changeFilter()
        check(booklet.rows == [0,12])
        try drawSheet(booklet,prefix+"booklet",dark,compact:true)
        panel.filter.selectedSegment = 0
        panel.changeFilter()
        check(panel.rows.count == 8 && !panel.pick.isEnabled && panel.table.tableColumns[1].title == "页码")
        let other = begin(.choosing,"")!
        check(session.advance(other,to:.decoding))
        display(.init(values:["new"]),other)
        check(ledger==nil && sourceLabel.isHidden && ledgerButton.isHidden)
        let bad = folder.appendingPathComponent("no-file.pdf")
        readFiles([.file(bad)],token:begin(.choosing,"")!)
        idle()
        check(session.results.isEmpty && ledger?.reviewCount==1 && ledgerButton.isEnabled && !copyButton.isEnabled)
        check(copied.last == "new")
    }
}
let beforeDocuments = count
try AppDelegate().exerciseFiles(dark:false)
try AppDelegate().exerciseFiles(dark:true)
print("Document UI checks",count-beforeDocuments,"total",count)
