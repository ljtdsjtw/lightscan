import AppKit
import UniformTypeIdentifiers

// An image or PDF page produces at least one row. Values only deduplicate
// within that page, so a label on a second page keeps its own file reference.
struct ScanLedger {
    enum State: String, Codable {
        case found, empty, partial, unreadable, locked, failed
        var title: String {
            switch self {
            case .found: return "已识别"
            case .empty: return "未发现二维码"
            case .partial: return "分区未完成"
            case .unreadable: return "无法读取"
            case .locked: return "需要密码"
            case .failed: return "识别失败"
            }
        }
    }

    struct Entry: Encodable {
        let file: Int
        let name: String
        let page: Int?
        let status: State
        let failedRegions: Int
        let result: Int?
        let value: String?

        var source: String {
            let clean = name.components(separatedBy:.newlines).joined(separator:" ")
            return "\(file) · " + clean + (page.map { " · 第 \($0) 页" } ?? "")
        }
        var statusText: String { failedRegions > 0 ? "\(failedRegions) 区未完成" : status.title }
        enum CodingKeys: CodingKey { case file, name, page, status, failedRegions, result, value }
        func encode(to encoder: Encoder) throws {
            var row = encoder.container(keyedBy:CodingKeys.self)
            try row.encode(file,forKey:.file)
            try row.encode(name,forKey:.name)
            try row.encode(page,forKey:.page)
            try row.encode(status,forKey:.status)
            try row.encode(failedRegions,forKey:.failedRegions)
            try row.encode(result,forKey:.result)
            try row.encode(value,forKey:.value)
        }
    }

    private(set) var entries: [Entry] = []
    private(set) var hits: [Int] = []
    private(set) var reviewCount = 0
    private(set) var failedRegions = 0
    private(set) var regions = 0
    var fileCount: Int { entries.last?.file ?? 0 }
    var summary: String {
        "\(fileCount) 个文件 · \(hits.count) 条结果"
    }
    var report: QRScanner.Report {
        .init(values:hits.compactMap { entries[$0].value },failedRegions:failedRegions,regionCount:regions)
    }
    func source(at resultIndex: Int) -> String? {
        hits.indices.contains(resultIndex) ? entries[hits[resultIndex]].source : nil
    }

    mutating func add(file: Int, name: String, page: Int?, report: QRScanner.Report? = nil,
                      error: State? = nil) {
        let codes = report?.values.filter { !$0.isEmpty } ?? []
        let failed = report?.failedRegions ?? 0
        let state = error ?? (failed > 0 ? .partial : (codes.isEmpty ? .empty : .found))
        regions += report?.regionCount ?? 0
        failedRegions += failed
        if state != .found { reviewCount += 1 }
        if codes.isEmpty {
            entries.append(Entry(file:file,name:name,page:page,status:state,failedRegions:failed,result:nil,value:nil))
        } else {
            for code in codes {
                hits.append(entries.count)
                entries.append(Entry(file:file,name:name,page:page,status:state,failedRegions:failed,result:hits.count,value:code))
            }
        }
    }

    struct Group: Encodable {
        struct Source: Encodable {
            let file: Int
            let name: String
            let page: Int?
            let status: State
            let failedRegions: Int
            let result: Int
        }
        let value: String
        private(set) var sources: [Source] = []
        private(set) var reviewCount = 0
        var count: Int { sources.count }
        var firstResult: Int { sources[0].result }

        mutating func append(_ entry: Entry, result: Int) {
            sources.append(Source(file:entry.file,name:entry.name,page:entry.page,status:entry.status,
                                  failedRegions:entry.failedRegions,result:result))
            if entry.status != .found { reviewCount += 1 }
        }

        // A repeated footer occupies one line per file. Never join across a
        // skipped page, even when both files happen to have the same name.
        var locations: String {
            var lines: [String] = []
            var i = 0
            while i < sources.count {
                let start = sources[i]
                var spans: [String] = []
                while i < sources.count && sources[i].file == start.file {
                    let first = sources[i].page
                    i += 1
                    guard let first else { continue }
                    var last = first
                    while i < sources.count && sources[i].file == start.file && sources[i].page == last + 1 {
                        last += 1
                        i += 1
                    }
                    spans.append(first == last ? "\(first)" : "\(first)–\(last)")
                }
                let pages = spans.isEmpty ? "" : " · 第 " + spans.joined(separator:"、") + " 页"
                let name = start.name.components(separatedBy:.newlines).joined(separator:" ")
                lines.append("\(start.file) · \(name)" + pages)
            }
            return lines.joined(separator:"\n")
        }

        enum CodingKeys: CodingKey { case count, value, sources, reviewCount }
        func encode(to encoder: Encoder) throws {
            var row = encoder.container(keyedBy:CodingKeys.self)
            try row.encode(count,forKey:.count)
            try row.encode(value,forKey:.value)
            try row.encode(sources,forKey:.sources)
            try row.encode(reviewCount,forKey:.reviewCount)
        }
    }

    func grouped() -> [Group] {
        // String equality would merge canonically equivalent QR payloads.
        var indices: [Data:Int] = [:]
        var groups: [Group] = []
        for row in hits {
            let entry = entries[row]
            guard let value = entry.value, let result = entry.result else { continue }
            let key = Data(value.utf8)
            let index = indices[key] ?? groups.count
            if index == groups.count {
                indices[key] = index
                groups.append(Group(value:value))
            }
            groups[index].append(entry,result:result)
        }
        return groups
    }

    enum Format { case csv, json }
    private static func json<T: Encodable>(_ rows: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted,.sortedKeys,.withoutEscapingSlashes]
        return try encoder.encode(rows)
    }
    // CSV targets spreadsheet viewing. The JSON export keeps every
    // payload byte, including embedded NULs and leading control characters.
    private static func field(_ raw: String) -> String {
        var s = raw.replacingOccurrences(of:"\0",with:"\u{2400}")
        let ignore = CharacterSet.whitespacesAndNewlines.union(.controlCharacters)
        let first = s.unicodeScalars.first { !ignore.contains($0) }
        if let first, "=+-@＝＋－＠".unicodeScalars.contains(first) { s = "\t" + s }
        return "\"" + s.replacingOccurrences(of:"\"",with:"\"\"") + "\""
    }
    static func exportGroups(_ groups: [Group], as format: Format) throws -> Data {
        if format == .json { return try json(groups) }
        var bytes = Data("\u{feff}来源,次数,待查次数,内容\r\n".utf8)
        for g in groups {
            let fields = [field(g.locations),String(g.count),String(g.reviewCount),field(g.value)]
            bytes.append(contentsOf:(fields.joined(separator:",") + "\r\n").utf8)
        }
        return bytes
    }
    static func export(_ entries: [Entry], as format: Format) throws -> Data {
        if format == .json { return try json(entries) }
        var bytes = Data("\u{feff}文件序号,文件名,页码,状态,未完成分区,结果序号,内容\r\n".utf8)
        for e in entries {
            let fields = [String(e.file),field(e.name),e.page.map(String.init) ?? "",field(e.status.title),
                          String(e.failedRegions),e.result.map(String.init) ?? "",field(e.value ?? "")]
            bytes.append(contentsOf:(fields.joined(separator:",") + "\r\n").utf8)
        }
        return bytes
    }
}

enum ScanInput {
    case file(URL)
    case pdf(Data)

    var name: String {
        switch self {
        case .file(let url): return url.lastPathComponent
        case .pdf: return "剪贴板.pdf"
        }
    }
    var isPDF: Bool {
        switch self {
        case .file(let url): return url.pathExtension.lowercased() == "pdf"
        case .pdf: return true
        }
    }

    static func files(on board: NSPasteboard) -> [URL] {
        let files = board.readObjects(forClasses:[NSURL.self],options:[.urlReadingFileURLsOnly:true]) as? [URL]
        return files ?? []
    }
}

enum FileBatch {
    struct Step {
        let file: Int
        let total: Int
        let name: String
        let page: Int?
        let pages: Int?
        var label: String {
            let position = page.flatMap { n in pages.map { " · 第 \(n)/\($0) 页" } } ?? ""
            return "正在识别 \(file)/\(total)" + position + " · " + name
        }
    }

    // Keep each page in its own autorelease pool. Only text and source
    // indices survive to the next iteration.
    static func scan(_ inputs: [ScanInput], recognize: (CGImage) throws -> QRScanner.Report,
                     cancelled: () -> Bool = { false }, progress: (Step) -> Void = { _ in }) -> ScanLedger? {
        var ledger = ScanLedger()
        for (offset, input) in inputs.enumerated() {
            if cancelled() { return nil }
            let file = offset + 1, name = input.name
            func read(_ page: Int?, _ image: () throws -> CGImage) {
                guard let raster = try? image() else {
                    ledger.add(file:file,name:name,page:page,error:.unreadable)
                    return
                }
                guard !cancelled() else { return }
                do { ledger.add(file:file,name:name,page:page,report:try recognize(raster)) }
                catch { ledger.add(file:file,name:name,page:page,error:.failed) }
            }
            autoreleasepool {
                progress(Step(file:file,total:inputs.count,name:name,page:nil,pages:nil))
                if case .file(let url) = input {
                    guard url.isFileURL, (try? url.resourceValues(forKeys:[.isRegularFileKey]).isRegularFile) == true else {
                        ledger.add(file:file,name:name,page:nil,error:.unreadable)
                        return
                    }
                    if !input.isPDF {
                        read(nil) { try QRScanner.image(at:url) }
                        return
                    }
                }
                let pdf: CGPDFDocument?
                switch input {
                case .file(let url): pdf = CGPDFDocument(url as CFURL)
                case .pdf(let data): pdf = CGDataProvider(data:data as CFData).flatMap { CGPDFDocument($0) }
                }
                guard let pdf else {
                    ledger.add(file:file,name:name,page:nil,error:.unreadable)
                    return
                }
                guard pdf.isUnlocked else {
                    ledger.add(file:file,name:name,page:nil,error:.locked)
                    return
                }
                let count = pdf.numberOfPages
                guard count > 0 else {
                    ledger.add(file:file,name:name,page:nil,error:.unreadable)
                    return
                }
                for n in 1...count {
                    if cancelled() { return }
                    autoreleasepool {
                        progress(Step(file:file,total:inputs.count,name:name,page:n,pages:count))
                        read(n) { try render(pdf.page(at:n)) }
                    }
                }
            }
        }
        return cancelled() ? nil : ledger
    }

    static func render(_ page: CGPDFPage?) throws -> CGImage {
        guard let page else { throw ScannerError.unreadableImage }
        let box = page.getBoxRect(.cropBox).intersection(page.getBoxRect(.mediaBox))
        guard !box.isEmpty, !box.isNull, !box.isInfinite, box.minX.isFinite, box.minY.isFinite,
              box.width.isFinite, box.height.isFinite else { throw ScannerError.unreadableImage }
        let rotated = page.rotationAngle % 180 != 0
        let width = rotated ? box.height : box.width
        let height = rotated ? box.width : box.height
        let longest = max(width,height)
        let limit = min(3200,max(1200,longest * 3))
        let w = max(1,Int(ceil(width / longest * limit)))
        let h = max(1,Int(ceil(height / longest * limit)))
        guard let ctx = CGContext(data:nil,width:w,height:h,bitsPerComponent:8,bytesPerRow:0,
                                  space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue)
        else { throw ScannerError.unreadableImage }
        let rect = CGRect(x:0,y:0,width:w,height:h)
        ctx.setFillColor(CGColor(gray:1,alpha:1))
        ctx.fill(rect)
        ctx.concatenate(page.getDrawingTransform(.cropBox,rect:rect,rotate:0,preserveAspectRatio:true))
        ctx.clip(to:box)
        ctx.drawPDFPage(page)
        guard let image = ctx.makeImage() else { throw ScannerError.unreadableImage }
        return image
    }
}
