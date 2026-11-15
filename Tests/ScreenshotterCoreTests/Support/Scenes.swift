import CoreGraphics
import Foundation

/// A mock UI and the rectangles the visual source is expected to find in it.
/// All numbers are pixels of a 2x display, top-left origin.
struct Scene {
    struct Case: Codable {
        var name: String
        var cursor: [Int]      // x, y
        var expect: [Int]      // x, y, width, height
    }

    var name: String
    var width: Int
    var height: Int
    var cases: [Case]
    var draw: (CGContext) -> Void

    func render() -> CGImage { Canvas.image(width: width, height: height, draw) }
}

/// What is stored next to each fixture image.
struct FixtureManifest: Codable {
    var image: String
    var scale: Int
    var note: String?
    var cases: [Scene.Case]
}

/// Mock layouts in the style of the apps on the plan's test matrix. They are
/// drawn, not captured: real screenshots of Chrome, Slack, VS Code and Figma
/// can be dropped into `Fixtures/` next to these and are picked up by the same
/// test (see `Fixtures/README.md`).
enum Scenes {
    static let all: [Scene] = [webCards, chatDark, editorDark, designCanvas]

    /// Light web page: toolbar, grid of bordered rounded cards with an image
    /// and text.
    static let webCards = Scene(
        name: "web-cards-light",
        width: 1600, height: 1000,
        cases: [
            .init(name: "card from its text", cursor: [300, 440], expect: [100, 200, 440, 300]),
            .init(name: "image inside card", cursor: [320, 290], expect: [124, 224, 392, 140]),
            .init(name: "card from its image", cursor: [320, 290], expect: [100, 200, 440, 300]),
            .init(name: "middle card, second row", cursor: [800, 760], expect: [580, 540, 440, 300]),
        ],
        draw: { c in
            c.fill(CGRect(x: 0, y: 0, width: 1600, height: 1000), hex: 0xF5F5F5)
            c.fill(CGRect(x: 0, y: 0, width: 1600, height: 120), hex: 0xE8EAED)
            c.fill(CGRect(x: 0, y: 118, width: 1600, height: 2), hex: 0xD0D0D0)
            c.fillRounded(CGRect(x: 240, y: 36, width: 1120, height: 52), radius: 26, hex: 0xFFFFFF)
            var seed: UInt64 = 1
            for row in 0..<2 {
                for column in 0..<3 {
                    let card = CGRect(x: 100 + column * 480, y: 200 + row * 340, width: 440, height: 300)
                    c.box(card, fill: 0xFFFFFF, border: 0xE0E0E0, borderWidth: 2, radius: 16)
                    c.fill(CGRect(x: card.minX + 24, y: card.minY + 24, width: 392, height: 140), hex: [0x4A90D9, 0xD98A4A, 0x5BB974][column])
                    c.textBlock(in: CGRect(x: card.minX + 24, y: card.minY + 188, width: 392, height: 90), hex: 0x3C4043, seed: seed)
                    seed += 1
                }
            }
        }
    )

    /// Dark chat app: sidebar, top bar, message text, an attachment card and a
    /// bordered composer.
    static let chatDark = Scene(
        name: "chat-dark",
        width: 1600, height: 1000,
        cases: [
            .init(name: "attachment card", cursor: [900, 520], expect: [520, 400, 700, 220]),
            .init(name: "composer", cursor: [1000, 910], expect: [480, 860, 1080, 100]),
            .init(name: "sidebar", cursor: [200, 600], expect: [0, 88, 442, 912]),
        ],
        draw: { c in
            c.fill(CGRect(x: 0, y: 0, width: 1600, height: 1000), hex: 0x1A1D21)
            c.fill(CGRect(x: 0, y: 0, width: 440, height: 1000), hex: 0x19171D)
            c.fill(CGRect(x: 440, y: 0, width: 2, height: 1000), hex: 0x3F4247)
            c.fill(CGRect(x: 0, y: 0, width: 1600, height: 88), hex: 0x121016)
            c.fill(CGRect(x: 0, y: 88, width: 1600, height: 2), hex: 0x3F4247)
            for i in 0..<12 {
                c.textBlock(in: CGRect(x: 40, y: 130 + i * 64, width: 300, height: 12), hex: 0x9A9B9E, seed: UInt64(100 + i))
            }
            c.textBlock(in: CGRect(x: 520, y: 140, width: 900, height: 220), hex: 0xD1D2D3, seed: 7)
            c.box(CGRect(x: 520, y: 400, width: 700, height: 220), fill: 0x222529, border: 0x4A4D52, borderWidth: 2, radius: 12)
            c.fill(CGRect(x: 540, y: 420, width: 8, height: 180), hex: 0x36C5F0)
            c.textBlock(in: CGRect(x: 572, y: 430, width: 600, height: 160), hex: 0xD1D2D3, seed: 8)
            c.textBlock(in: CGRect(x: 520, y: 660, width: 900, height: 160), hex: 0xD1D2D3, seed: 9)
            c.box(CGRect(x: 480, y: 860, width: 1080, height: 100), fill: 0x222529, border: 0x6B6E73, borderWidth: 2, radius: 16)
        }
    )

    /// Dark code editor: activity bar, sidebar, tabs, editor with a current-line
    /// box, bottom panel, status bar.
    static let editorDark = Scene(
        name: "editor-dark",
        width: 1600, height: 1000,
        cases: [
            .init(name: "activity bar", cursor: [48, 500], expect: [0, 0, 96, 956]),
            .init(name: "sidebar", cursor: [300, 500], expect: [96, 0, 480, 956]),
            .init(name: "bottom panel", cursor: [1000, 850], expect: [576, 700, 1024, 256]),
            .init(name: "status bar", cursor: [800, 980], expect: [0, 956, 1600, 44]),
        ],
        draw: { c in
            c.fill(CGRect(x: 0, y: 0, width: 1600, height: 1000), hex: 0x1E1E1E)
            c.fill(CGRect(x: 0, y: 0, width: 96, height: 956), hex: 0x333333)
            c.fill(CGRect(x: 96, y: 0, width: 480, height: 956), hex: 0x252526)
            c.fill(CGRect(x: 576, y: 0, width: 1024, height: 70), hex: 0x2D2D2D)
            c.fill(CGRect(x: 576, y: 0, width: 240, height: 70), hex: 0x1E1E1E)
            for i in 0..<16 {
                c.textBlock(in: CGRect(x: 130, y: 60 + i * 44, width: 380, height: 12), hex: 0xCCCCCC, seed: UInt64(200 + i))
            }
            c.textBlock(in: CGRect(x: 640, y: 110, width: 800, height: 560), hex: 0x9CDCFE, lineSpacing: 36, seed: 11)
            c.box(CGRect(x: 576, y: 396, width: 1024, height: 40), fill: 0x1E1E1E, border: 0x3A3A3A, borderWidth: 2)
            c.fill(CGRect(x: 576, y: 700, width: 1024, height: 256), hex: 0x1E1E1E)
            c.fill(CGRect(x: 576, y: 700, width: 1024, height: 2), hex: 0x505050)
            c.textBlock(in: CGRect(x: 610, y: 760, width: 800, height: 160), hex: 0xCCCCCC, seed: 12)
            c.fill(CGRect(x: 0, y: 956, width: 1600, height: 44), hex: 0x007ACC)
        }
    )

    /// Design tool: side panels around a gray canvas holding a borderless white
    /// frame with shapes on it.
    static let designCanvas = Scene(
        name: "design-canvas",
        width: 1600, height: 1000,
        cases: [
            .init(name: "frame on canvas", cursor: [800, 560], expect: [560, 160, 480, 640]),
            .init(name: "shape in frame", cursor: [800, 300], expect: [600, 200, 400, 200]),
            .init(name: "rounded button in frame", cursor: [800, 720], expect: [640, 680, 320, 80]),
            .init(name: "left panel", cursor: [200, 600], expect: [0, 80, 482, 920]),
        ],
        draw: { c in
            c.fill(CGRect(x: 0, y: 0, width: 1600, height: 1000), hex: 0xE5E5E5)
            c.fill(CGRect(x: 0, y: 0, width: 480, height: 1000), hex: 0xFFFFFF)
            c.fill(CGRect(x: 480, y: 0, width: 2, height: 1000), hex: 0xCFCFCF)
            c.fill(CGRect(x: 1120, y: 0, width: 480, height: 1000), hex: 0xFFFFFF)
            c.fill(CGRect(x: 1118, y: 0, width: 2, height: 1000), hex: 0xCFCFCF)
            c.fill(CGRect(x: 0, y: 0, width: 1600, height: 80), hex: 0x2C2C2C)
            for i in 0..<14 {
                c.textBlock(in: CGRect(x: 40, y: 130 + i * 56, width: 360, height: 12), hex: 0x333333, seed: UInt64(300 + i))
                c.textBlock(in: CGRect(x: 1160, y: 130 + i * 56, width: 360, height: 12), hex: 0x333333, seed: UInt64(400 + i))
            }
            c.fill(CGRect(x: 560, y: 160, width: 480, height: 640), hex: 0xFFFFFF)
            c.fill(CGRect(x: 600, y: 200, width: 400, height: 200), hex: 0x0D99FF)
            c.textBlock(in: CGRect(x: 600, y: 440, width: 400, height: 200), hex: 0x333333, seed: 13)
            c.fillRounded(CGRect(x: 640, y: 680, width: 320, height: 80), radius: 16, hex: 0x14AE5C)
        }
    )
}
