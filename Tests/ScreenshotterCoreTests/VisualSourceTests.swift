import CoreGraphics
import ScreenshotterCore
import XCTest

final class EdgeMapTests: XCTestCase {
    func testHalvesTheResolution() throws {
        let image = Canvas.image(width: 400, height: 300) { $0.fill(CGRect(x: 0, y: 0, width: 400, height: 300), hex: 0x808080) }
        let map = try XCTUnwrap(EdgeMap(cgImage: image))
        XCTAssertEqual(map.width, 200)
        XCTAssertEqual(map.height, 150)
        XCTAssertEqual(map.downscale, 2)
        XCTAssertEqual(map.horizontal.count, 200 * 150)
        // A flat image has no edges at all.
        XCTAssertFalse(map.horizontal.contains(1))
        XCTAssertFalse(map.vertical.contains(1))
    }

    func testMarksBothSidesOfAStep() throws {
        // A white rectangle on gray, on even pixel coordinates.
        let image = Canvas.image(width: 400, height: 300) { c in
            c.fill(CGRect(x: 0, y: 0, width: 400, height: 300), hex: 0x808080)
            c.fill(CGRect(x: 100, y: 60, width: 200, height: 120), hex: 0xFFFFFF)
        }
        let map = try XCTUnwrap(EdgeMap(cgImage: image))
        // In map pixels the rectangle is x 50..<150, y 30..<90.
        func h(_ x: Int, _ y: Int) -> UInt8 { map.horizontal[y * map.width + x] }
        func v(_ x: Int, _ y: Int) -> UInt8 { map.vertical[y * map.width + x] }

        // Top edge between rows 29 and 30: both rows are marked, nothing else.
        XCTAssertEqual([h(100, 28), h(100, 29), h(100, 30), h(100, 31)], [0, 1, 1, 0])
        // Bottom edge between rows 89 and 90.
        XCTAssertEqual([h(100, 88), h(100, 89), h(100, 90), h(100, 91)], [0, 1, 1, 0])
        // Left edge between columns 49 and 50, right between 149 and 150.
        XCTAssertEqual([v(48, 60), v(49, 60), v(50, 60), v(51, 60)], [0, 1, 1, 0])
        XCTAssertEqual([v(148, 60), v(149, 60), v(150, 60), v(151, 60)], [0, 1, 1, 0])
        // No horizontal edge in the middle or outside the rectangle's span.
        XCTAssertEqual(h(100, 60), 0)
        XCTAssertEqual(h(20, 29), 0)
    }

    func testThresholdSeparatesSubtleFromInvisible() throws {
        let image = Canvas.image(width: 400, height: 200) { c in
            c.fill(CGRect(x: 0, y: 0, width: 400, height: 200), hex: 0xF5F5F5)
            c.fill(CGRect(x: 40, y: 40, width: 120, height: 120), hex: 0xFFFFFF)   // 10 levels brighter
            c.fill(CGRect(x: 240, y: 40, width: 120, height: 120), hex: 0xF7F7F7)  // 2 levels brighter
        }
        let map = try XCTUnwrap(EdgeMap(cgImage: image))
        XCTAssertEqual(map.vertical[50 * map.width + 20], 1, "white card on a light gray page")
        XCTAssertEqual(map.vertical[50 * map.width + 120], 0, "a 2-level difference is noise")
    }

    func testFullResolutionOption() throws {
        let image = Canvas.image(width: 200, height: 100) { c in
            c.fill(CGRect(x: 0, y: 0, width: 200, height: 100), hex: 0x202020)
            c.fill(CGRect(x: 50, y: 20, width: 100, height: 60), hex: 0xE0E0E0)
        }
        let map = try XCTUnwrap(EdgeMap(cgImage: image, options: .init(downscale: 1)))
        XCTAssertEqual(map.width, 200)
        XCTAssertEqual(map.downscale, 1)
        XCTAssertEqual(map.vertical[50 * 200 + 49], 1)
        XCTAssertEqual(map.vertical[50 * 200 + 50], 1)
        XCTAssertEqual(map.vertical[50 * 200 + 52], 0)
    }

    func testAllPixelLayoutsGiveTheSameEdges() throws {
        // The same picture, a red square on blue, stored four ways.
        func buffer(_ order: [Int]) -> [UInt8] {   // order: index of r, g, b, a in memory
            var bytes = [UInt8](repeating: 0, count: 64 * 64 * 4)
            for y in 0..<64 {
                for x in 0..<64 {
                    let inside = (16..<48).contains(x) && (16..<48).contains(y)
                    let rgba: [UInt8] = inside ? [255, 0, 0, 255] : [0, 0, 255, 255]
                    for channel in 0..<4 { bytes[(y * 64 + x) * 4 + order[channel]] = rgba[channel] }
                }
            }
            return bytes
        }
        let layouts: [(EdgeMap.PixelFormat, [Int])] = [
            (.rgba, [0, 1, 2, 3]), (.bgra, [2, 1, 0, 3]), (.argb, [1, 2, 3, 0]), (.abgr, [3, 2, 1, 0]),
        ]
        var maps: [EdgeMap] = []
        for (format, order) in layouts {
            let bytes = buffer(order)
            let map = try bytes.withUnsafeBytes {
                try XCTUnwrap(EdgeMap(pixels: $0.baseAddress!, width: 64, height: 64, bytesPerRow: 256, format: format))
            }
            maps.append(map)
        }
        XCTAssertEqual(maps[0].vertical[16 * 32 + 8], 1)
        for map in maps.dropFirst() {
            XCTAssertEqual(map.vertical, maps[0].vertical)
            XCTAssertEqual(map.horizontal, maps[0].horizontal)
        }
    }

    func testRejectsImagesTooSmallToHaveEdges() {
        let image = Canvas.image(width: 4, height: 4) { $0.fill(CGRect(x: 0, y: 0, width: 4, height: 4), hex: 0) }
        XCTAssertNil(EdgeMap(cgImage: image))
    }
}

final class OutwardWalkTests: XCTestCase {
    /// Boxes around a pixel of the source image, converted back to source pixels.
    private func boxes(in image: CGImage, x: Int, y: Int) throws -> [PixelBox] {
        let map = try XCTUnwrap(EdgeMap(cgImage: image))
        return OutwardWalk.boxes(in: map, x: x / map.downscale, y: y / map.downscale).map { $0.scaled(by: map.downscale) }
    }

    private func box(_ x: Int, _ y: Int, _ w: Int, _ h: Int) -> PixelBox {
        PixelBox(minX: x, minY: y, maxX: x + w, maxY: y + h)
    }

    func testFindsAFlatCardExactly() throws {
        let image = Canvas.image(width: 800, height: 600) { c in
            c.fill(CGRect(x: 0, y: 0, width: 800, height: 600), hex: 0xF5F5F5)
            c.fill(CGRect(x: 200, y: 160, width: 400, height: 240), hex: 0xFFFFFF)
        }
        let found = try boxes(in: image, x: 400, y: 280)
        // The card, then the whole image. Nothing else.
        XCTAssertEqual(found, [box(200, 160, 400, 240), box(0, 0, 800, 600)])
    }

    func testIncludesTheBorderLineInABorderedBox() throws {
        let image = Canvas.image(width: 800, height: 600) { c in
            c.fill(CGRect(x: 0, y: 0, width: 800, height: 600), hex: 0xFFFFFF)
            c.box(CGRect(x: 200, y: 160, width: 400, height: 240), fill: 0xFFFFFF, border: 0x999999, borderWidth: 2)
        }
        let found = try boxes(in: image, x: 400, y: 280)
        XCTAssertEqual(found.first, box(200, 160, 400, 240))
    }

    func testFindsNestedBoxesFromInnermostOutward() throws {
        let image = Canvas.image(width: 1000, height: 800) { c in
            c.fill(CGRect(x: 0, y: 0, width: 1000, height: 800), hex: 0xEEEEEE)
            c.fill(CGRect(x: 100, y: 100, width: 800, height: 600), hex: 0xFFFFFF)
            c.fill(CGRect(x: 200, y: 200, width: 400, height: 300), hex: 0xDDE8F5)
            c.fill(CGRect(x: 260, y: 260, width: 120, height: 60), hex: 0x2060C0)
        }
        let found = try boxes(in: image, x: 300, y: 290)
        XCTAssertEqual(found, [box(260, 260, 120, 60), box(200, 200, 400, 300), box(100, 100, 800, 600), box(0, 0, 1000, 800)])
    }

    func testNoBoxWhenTheCursorIsOutsideEverything() throws {
        let image = Canvas.image(width: 800, height: 600) { c in
            c.fill(CGRect(x: 0, y: 0, width: 800, height: 600), hex: 0xF5F5F5)
            c.fill(CGRect(x: 200, y: 160, width: 400, height: 240), hex: 0xFFFFFF)
        }
        // Left of the card: only the whole image encloses the point.
        XCTAssertEqual(try boxes(in: image, x: 60, y: 280), [box(0, 0, 800, 600)])
    }

    func testRoundedCornersDoNotHideACard() throws {
        let image = Canvas.image(width: 800, height: 600) { c in
            c.fill(CGRect(x: 0, y: 0, width: 800, height: 600), hex: 0xF0F0F0)
            c.fillRounded(CGRect(x: 200, y: 160, width: 400, height: 240), radius: 32, hex: 0xFFFFFF)
        }
        XCTAssertEqual(try boxes(in: image, x: 400, y: 280).first, box(200, 160, 400, 240))
    }

    func testTextDoesNotMakeBoxes() throws {
        let image = Canvas.image(width: 800, height: 600) { c in
            c.fill(CGRect(x: 0, y: 0, width: 800, height: 600), hex: 0xFFFFFF)
            c.textBlock(in: CGRect(x: 40, y: 40, width: 720, height: 520), hex: 0x222222, seed: 5)
        }
        XCTAssertEqual(try boxes(in: image, x: 400, y: 300), [box(0, 0, 800, 600)])
    }

    func testListOffersOneRowAndTheWholeListButNotRunsOfRows() throws {
        // A bordered list of ten 60-pixel rows separated by lines.
        let list = CGRect(x: 100, y: 100, width: 600, height: 600)
        let image = Canvas.image(width: 800, height: 800) { c in
            c.fill(CGRect(x: 0, y: 0, width: 800, height: 800), hex: 0xF5F5F5)
            c.box(list, fill: 0xFFFFFF, border: 0xB0B0B0, borderWidth: 2)
            for row in 1..<10 {
                c.fill(CGRect(x: 100, y: 100 + row * 60, width: 600, height: 2), hex: 0xB0B0B0)
            }
        }
        // Cursor in the fifth row (y 340..<400).
        let found = try boxes(in: image, x: 400, y: 370)
        XCTAssertEqual(found.count, 3, "\(found)")
        let row = try XCTUnwrap(found.first)
        XCTAssertEqual(row.minX, 100)
        XCTAssertEqual(row.maxX, 700)
        XCTAssertEqual(row.minY, 340, accuracy: 2)
        XCTAssertEqual(row.maxY, 400, accuracy: 2)
        XCTAssertEqual(found[1], box(100, 100, 600, 600))
        XCTAssertEqual(found[2], box(0, 0, 800, 800))
    }

    func testGridOffersCellRowColumnAndGridButNotSpans() throws {
        // 6x6 grid of 100-pixel cells with 2-pixel lines.
        let image = Canvas.image(width: 800, height: 800) { c in
            c.fill(CGRect(x: 0, y: 0, width: 800, height: 800), hex: 0xFFFFFF)
            for i in 0...6 {
                c.fill(CGRect(x: 100 + i * 100, y: 100, width: 2, height: 602), hex: 0x909090)
                c.fill(CGRect(x: 100, y: 100 + i * 100, width: 602, height: 2), hex: 0x909090)
            }
        }
        // Cursor in the cell at column 2, row 3.
        let found = try boxes(in: image, x: 350, y: 450)
        func near(_ a: PixelBox, _ b: PixelBox) -> Bool {
            abs(a.minX - b.minX) <= 2 && abs(a.minY - b.minY) <= 2 && abs(a.maxX - b.maxX) <= 2 && abs(a.maxY - b.maxY) <= 2
        }
        let expected = [
            box(300, 400, 102, 102),   // the cell
            box(100, 400, 602, 102),   // its row
            box(300, 100, 102, 602),   // its column
            box(100, 100, 602, 602),   // the grid
            box(0, 0, 800, 800),
        ]
        for want in expected {
            XCTAssertTrue(found.contains { near($0, want) }, "missing \(want) in \(found)")
        }
        XCTAssertEqual(found.count, expected.count, "\(found)")
    }

    func testSidebarAgainstTheScreenEdge() throws {
        // A sidebar with no left edge of its own: it runs to the edge of the screen.
        let image = Canvas.image(width: 1000, height: 600) { c in
            c.fill(CGRect(x: 0, y: 0, width: 1000, height: 600), hex: 0x1E1E1E)
            c.fill(CGRect(x: 0, y: 0, width: 300, height: 600), hex: 0x2A2A2A)
            c.fill(CGRect(x: 0, y: 0, width: 1000, height: 60), hex: 0x3A3A3A)
        }
        let found = try boxes(in: image, x: 150, y: 300)
        XCTAssertEqual(found.first, box(0, 60, 300, 540))
    }

    func testBoxesAlwaysContainTheCursorAndStayInsideTheImage() throws {
        let scene = Scenes.webCards
        let image = scene.render()
        let map = try XCTUnwrap(EdgeMap(cgImage: image))
        var random = Lehmer(seed: 42)
        for _ in 0..<300 {
            let x = random.next(map.width)
            let y = random.next(map.height)
            for found in OutwardWalk.boxes(in: map, x: x, y: y) {
                XCTAssertTrue(found.minX <= x && x < found.maxX && found.minY <= y && y < found.maxY, "\(found) misses \(x),\(y)")
                XCTAssertTrue(found.minX >= 0 && found.minY >= 0 && found.maxX <= map.width && found.maxY <= map.height)
                XCTAssertTrue(found.width >= 12 && found.height >= 12)
            }
        }
        XCTAssertEqual(OutwardWalk.boxes(in: map, x: -1, y: 5), [])
        XCTAssertEqual(OutwardWalk.boxes(in: map, x: 5, y: map.height), [])
    }
}
