import AppKit

enum TextIdentityTests {
    static func run() throws -> (count:Int,sheets:Int) {
        let pairs = [("caf\u{e9}","cafe\u{301}"),("\u{c5}","A\u{30a}"),
                     ("\u{ac00}","\u{1100}\u{1161}"),("\u{304c}","\u{304b}\u{3099}"),
                     ("\u{2126}","\u{03a9}"),("a\u{323}\u{301}","a\u{301}\u{323}")]
        var count = 0, sheets = 0
        func expect(_ result: Bool, _ line: Int = #line) {
            precondition(result, "TextIdentity line \(line)")
            count += 1
        }
        let tile = CGRect(x:0,y:0,width:100,height:100)
        let box = CGRect(x:0.5,y:0.5,width:0.1,height:0.1)
        for (left,right) in pairs {
            let a = "unit-" + left, b = "unit-" + right
            let raw = [Data(a.utf8),Data(b.utf8)]
            expect(a == b && raw[0] != raw[1])
            // Composed and decomposed forms must survive all three merges.
            for seed in [false,true] {
                let report = try QRScanner.supplement(seed ? [(a,box)] : [],tiles:[tile],width:100,height:100,
                    allowingPartial:false,additional:{_ in [(b,box),(a,box)]},lookup:{_ in [(a,box)]})
                expect(Set(report.values.map { Data($0.utf8) }) == Set(raw))
                expect(report.values.count == 2)
            }
            for repeatCount in [1,2,8,100] {
                for reversed in [false,true] {
                    let points = (0..<(2*repeatCount)).map { index in
                        (text: (index % 2 == 0) == reversed ? b : a,
                         box:CGRect(x:Double(index)/500,y:0.1,width:0.01,height:0.01))
                    }
                    let sorted = QRScanner.orderedPayloads(Array(points.reversed()))
                    expect(sorted.map { Data($0.utf8) } == (reversed ? Array(raw.reversed()) : raw))
                }
            }

            let board = ImageFixtures.canvas(1600,560)
            for (i,value) in [a,b,a].enumerated() {
                let code = ImageFixtures.symbol(value,scale:13)
                board.draw(code,in:CGRect(x:70+i*530,y:100,width:code.width,height:code.height))
            }
            for detailed in [false,true] {
                let report = try QRScanner.scan(board.makeImage()!,detailed:detailed)
                expect(report.values.map { Data($0.utf8) } == raw)
                sheets += 1
            }
        }
        return (count,sheets)
    }
}
