import AppKit
import CoreGraphics
import PDFKit

enum DocumentTests {
    static func pdf(locked: Bool = false, parts: [[String]] = [["LABEL-A"],[],["LABEL-A","LABEL-C"]]) -> Data {
        let buffer = NSMutableData()
        let sink = CGDataConsumer(data:buffer as CFMutableData)!
        var bounds = CGRect(x:0,y:0,width:480,height:350)
        let settings: [CFString:Any] = locked ? [kCGPDFContextUserPassword:"test-only", kCGPDFContextOwnerPassword:"test-owner"] : [:]
        let context = CGContext(consumer:sink,mediaBox:&bounds,settings as CFDictionary)!
        for values in parts {
            context.beginPDFPage(nil)
            for (idx, value) in values.enumerated() {
                let symbol = ImageFixtures.symbol(value,scale:10)
                context.interpolationQuality = .none
                context.draw(symbol,in:CGRect(x:30+idx*240,y:90,width:180,height:180))
            }
            context.endPDFPage()
        }
        context.closePDF()
        return buffer as Data
    }

    static func pictures(_ root: URL) -> [URL] {
        ["ONE","TWO","THREE"].map { value in
            let qr = ImageFixtures.symbol(value,scale:10)
            let page = ImageFixtures.canvas(512,512)
            page.draw(qr,in:CGRect(x:64,y:64,width:qr.width,height:qr.height))
            return ImageFixtures.file(page.makeImage()!,in:root,named:value,orientation:1,jpeg:false)
        }
    }

    static func verify(in root: URL) throws {
        let pictures = pictures(root)
        let file = root.appendingPathComponent("包裹,第三批.PDF")
        try pdf().write(to:file)
        let broken = root.appendingPathComponent("broken.jpg")
        try Data("fixture".utf8).write(to:broken)
        let locked = root.appendingPathComponent("private.pdf")
        try pdf(locked:true).write(to:locked)
        let urls = [pictures[0],file,broken,pictures[1],locked,pictures[2]]
        var steps:[FileBatch.Step] = []
        let output = FileBatch.scan(urls.map(ScanInput.file),recognize:QRScanner.readReport,
                                    progress:{steps.append($0)})!
        print("Document batch",output.summary,output.report.values,output.entries.map{$0.status.rawValue})
        precondition(output.report.values == ["ONE","LABEL-A","LABEL-A","LABEL-C","TWO","THREE"])
        precondition(output.entries.map{$0.file} == [1,2,2,2,2,3,4,5,6])
        precondition(output.entries.map{$0.page} == [nil,1,2,3,3,nil,nil,nil,nil])
        precondition(output.entries.map{$0.status} == [.found,.found,.empty,.found,.found,.unreadable,.found,.locked,.found])
        precondition(output.entries.map{$0.result} == [1,2,nil,3,4,nil,5,nil,6])
        precondition(output.reviewCount==3 && output.fileCount==6)
        precondition(output.source(at:2)=="2 · 包裹,第三批.PDF · 第 3 页")
        precondition(output.source(at:6)==nil && output.source(at:-1)==nil)
        precondition(steps.compactMap{$0.page} == [1,2,3])
        let direct = FileBatch.scan([.pdf(pdf())],recognize:QRScanner.readReport)!
        precondition(direct.report.values == ["LABEL-A","LABEL-A","LABEL-C"])
        // Only the right-hand label is visible after cropping, then rotating.
        let edited = PDFDocument(data:pdf())!
        let last = edited.page(at:2)!
        last.setBounds(CGRect(x:235,y:0,width:245,height:350),for:.cropBox)
        last.rotation = 90
        let rotated = edited.dataRepresentation()!
        let doc = CGPDFDocument(CGDataProvider(data:rotated as CFData)!)!
        let raster = try FileBatch.render(doc.page(at:3))
        precondition(raster.width == 1200 && raster.height == 840)
        let cropped = FileBatch.scan([.pdf(rotated)],recognize:QRScanner.readReport)!
        precondition(cropped.report.values == ["LABEL-A","LABEL-C"])
        precondition(cropped.entries.map{$0.page} == [1,2,3])
        print("PDF crop + rotation",raster.width,raster.height,cropped.report.values)
        let program = (1...24).map { $0 == 12 ? ["REGISTER","MAP"] : ["REGISTER"] }
        let booklet = FileBatch.scan([.pdf(pdf(parts:program))],recognize:QRScanner.readReport)!
        let grouped = booklet.grouped()
        precondition(booklet.hits.count == 25 && grouped.map{$0.value} == ["REGISTER","MAP"])
        precondition(grouped.map{$0.count} == [24,1] && grouped.map{$0.firstResult} == [1,13])
        precondition(grouped.map{$0.locations} == ["1 · 剪贴板.pdf · 第 1–24 页","1 · 剪贴板.pdf · 第 12 页"])
        precondition(grouped[0].sources.compactMap{$0.page} == Array(1...24))
        print("PDF booklet: 24 pages, 25 readings, REGISTER x24, MAP x1 on page 12")
        var tricky = ScanLedger()
        tricky.add(file:1,name:"a.pdf",page:1,report:.init(values:["é","e\u{301}"]))
        tricky.add(file:1,name:"a.pdf",page:2,error:.empty)
        tricky.add(file:1,name:"a.pdf",page:3,report:.init(values:["é"],failedRegions:1,regionCount:2))
        tricky.add(file:2,name:"a.pdf",page:4,report:.init(values:["é"]))
        let exact = tricky.grouped()
        precondition(exact.map{$0.count} == [3,1] && exact[0].reviewCount == 1)
        precondition(exact[0].locations == "1 · a.pdf · 第 1、3 页\n2 · a.pdf · 第 4 页")
        precondition(exact[0].sources.map{$0.result} == [1,3,4])
        let url = URL(string:"https://example.invalid/unused")!
        let invalid = FileBatch.scan([.pdf(Data()),.file(root),.file(url)],recognize:{ _ in fatalError() })!
        precondition(invalid.entries.map{$0.status} == [.unreadable,.unreadable,.unreadable])
        var stop = false
        var decoded = 0
        let abort = FileBatch.scan([.file(file),.file(pictures[1])],recognize:{ _ in
            decoded += 1
            stop = true
            return QRScanner.Report(values:["ignore"])
        },cancelled:{ stop })
        precondition(abort==nil && decoded==1)
        var attempt = 0
        let partial = FileBatch.scan(pictures.map(ScanInput.file),recognize:{ _ in
            attempt += 1
            if attempt==1 {throw ScannerError.unreadableImage}
            if attempt==2 {return .init(values:["A","B"],failedRegions:2,regionCount:5)}
            return .init(values:["last"])
        })!
        precondition(partial.reviewCount==2 && partial.failedRegions==2 && partial.report.regionCount==5)
        precondition(partial.entries.map{$0.status} == [.failed,.partial,.partial,.found])
        precondition(partial.hits == [1,2,3])
        let json = try ScanLedger.export(output.entries,as:.json)
        let rows = try JSONSerialization.jsonObject(with:json) as! [[String:Any]]
        precondition(rows.count==9 && rows[2]["value"] is NSNull && rows[3]["page"] as? Int == 3)
        precondition(!String(decoding:json,as:UTF8.self).contains(root.lastPathComponent))
        print("PASS mixed input, PDF pages, errors, cancellation, file order and source JSON")
    }
}
private extension QRScanner {
    static func readReport(_ image: CGImage) throws -> Report { try scan(image,detailed:false) }
}
