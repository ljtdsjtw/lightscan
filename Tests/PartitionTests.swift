import AppKit

enum PartitionTests {
    typealias Hit = QRScanner.Symbol

    static func run() throws -> Int {
        var checks = 0
        func expect(_ test: Bool, _ line: Int = #line) {
            precondition(test, "PartitionTests.swift line \(line)")
            checks += 1
        }

        // Validate the margins at and around every boundary with integer crops.
        for (w,h) in [(0,0), (768,768), (-4,20), (Int.max, Int.max), (8192,4096), (70_000,300)] {
            expect(QRScanner.regions(width: w, height: h, detailed: true).isEmpty)
        }
        for (w,h) in [(769,768), (2048,900), (900,2048), (4096,2048), (640,12000),
                      (5120,2880), (4800,4800), (6000,5200), (8000,4000)] {
            let boxes = QRScanner.regions(width: w, height: h, detailed: true)
            expect(!boxes.isEmpty && boxes.count <= 64 && Set(boxes.map { "\($0)" }).count == boxes.count)
            let whole = CGRect(x: 0, y: 0, width: w, height: h)
            expect(boxes.first?.origin == .zero && boxes.last?.maxX == whole.maxX && boxes.last?.maxY == whole.maxY)
            expect(boxes.allSatisfy { $0 == $0.integral && whole.contains($0) })
            for (dim,side) in [(w,true),(h,false)] {
                let end = dim - 112
                for pos in 0...end {
                    expect(boxes.contains { tile in
                        let range = side ? (tile.minX, tile.maxX) : (tile.minY, tile.maxY)
                        return range.0 <= CGFloat(pos) && range.1 >= CGFloat(pos + 112)
                    })
                }
            }
        }
        // Whole-image and tile readings can disagree by two pixels.
        let canvas = CGRect(x: 0, y: 0, width: 4096, height: 2048)
        func point(_ name: String, _ x: CGFloat, _ top: CGFloat) -> Hit {
            (name, CGRect(x: x/4096, y: 1 - (top+64)/2048, width: 64/4096, height: 64/2048))
        }
        let seed = [point("left", 200, 332),point("right",400,300)]
        let jitter = point("right",400,298)
        let nearby = point("small", 510, 308)
        expect(QRScanner.orderedPayloads(seed + [jitter]) == ["right", "left"])
        let pages = [canvas,canvas,canvas]
        enum Lost: Error { case region }
        var calls = 0
        let kept = try QRScanner.supplement(seed, tiles: pages, width: 4096, height: 2048,
                                            allowingPartial: true) { _ in
            calls += 1
            if calls == 2 { throw Lost.region }
            return [nearby, jitter]
        }
        expect(kept.values == ["left","right","small"] && kept.failedRegions == 1 && kept.regionCount == 3)
        let top = try QRScanner.supplement(seed, tiles: [canvas], width: 4096, height: 2048,
                                           allowingPartial: true) { _ in [point("right",300,42)] }
        expect(top.values == ["right","left"] && top.failedRegions == 0)
        let lost = try QRScanner.supplement(seed, tiles: pages, width: 4096, height: 2048,
                                            allowingPartial: true) { _ in throw Lost.region }
        expect(lost.values == ["left","right"] && lost.failedRegions == 3)
        do {
            _ = try QRScanner.supplement([], tiles: pages, width: 4096, height: 2048,
                                          allowingPartial: false) { _ in throw Lost.region }
            expect(false)
        } catch Lost.region { expect(true) }
        let layerLoss = try QRScanner.supplement([seed[0]], tiles: [canvas], width: 4096, height: 2048,
                                                allowingPartial: true, additional: { _ in [seed[1]] }) { _ in
            throw Lost.region
        }
        expect(layerLoss.failedRegions == 1 && layerLoss.regionCount == 1 && layerLoss.values == ["left","right"])
        let maskLoss = try QRScanner.supplement([], tiles: [canvas], width: 4096, height: 2048,
                                               allowingPartial: true, additional: { _ in throw Lost.region }) { _ in seed }
        expect(maskLoss.failedRegions == 1 && maskLoss.values == ["left","right"])
        let bothLost = try QRScanner.supplement([], tiles: [canvas], width: 4096, height: 2048,
                                               allowingPartial: true, additional: { _ in throw Lost.region }) { _ in
            throw Lost.region
        }
        expect(bothLost.failedRegions == 1 && bothLost.values.isEmpty)
        let twice = try QRScanner.supplement([], tiles: [canvas], width: 4096, height: 2048,
                                            allowingPartial: true, additional: { _ in [jitter] }) { _ in seed }
        expect(twice.failedRegions == 0 && twice.values == ["left","right"])
        return checks
    }

    static func pages(_ code: (String) -> CGImage) throws -> Int {
        let cases: [[(String,Int,Int,Int)]] = [
            [("NW",140,144,64), ("MID",1400,904,64), ("SE",3520,1700,320)],
            [("Left",3100,1700,64), ("SE",3520,1700,320)],
            [("NW",140,144,64), ("NE",3570,144,320)],
            [("SE",140,144,64), ("MID",1400,904,64), ("SE",3520,1700,320)]
        ]
        var passed = 0
        for page in cases {
            let image = ImageFixtures.canvas(4096,2048)
            var expected: [String] = []
            for (message,x,y,side) in page {
                let rect = CGRect(x:x-side/2, y:2048-y-side/2, width:side, height:side)
                image.draw(code(message), in: rect)
                if !expected.contains(message) { expected.append(message) }
            }
            let raster = image.makeImage()!
            let report = try QRScanner.scan(raster, detailed: true)
            guard report.values == expected, report.failedRegions == 0, report.regionCount <= 21 else {
                print("Mixed page", report.values, "expected", expected, "regions", report.regionCount)
                continue
            }
            passed += 1
        }
        return passed
    }
}
