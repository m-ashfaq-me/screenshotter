import AppKit
import ScreenshotterCore

/// `Screenshotter --dump-candidates X,Y`: writes the candidate pool for a
/// point as JSON, without showing any UI. This is how the sources can be
/// checked remotely, from a terminal or over SSH.
enum CandidateDumper {
    static let usage = """
    usage: Screenshotter --dump-candidates X,Y [--out FILE] [--visual] [--no-accessibility]

      X,Y                 point in global coordinates (points, origin top-left of the main display)
      --out FILE          write JSON to FILE instead of standard output
      --visual            also capture the screen and add visual candidates (needs Screen Recording)
      --no-accessibility  skip the accessibility source
    """

    private struct Dump: Encodable {
        struct Point: Encodable { var x: Double; var y: Double }
        struct Display: Encodable { var x, y, width, height, scale: Double }
        struct Permissions: Encodable { var screenRecording: Bool; var accessibility: Bool }

        var point: Point
        var display: Display?
        var permissions: Permissions
        var window: WindowRecord?
        /// Every rectangle each source returned, before the pool's rules.
        var raw: [Candidate]
        /// After filtering, merging and sorting: what scrolling walks through.
        var pool: [Candidate]
        var initialIndex: Int?
        /// How likely each pool candidate is to be wanted; the highest is
        /// the starting selection.
        var initialScores: [Double]
        var notes: [String]
    }

    @MainActor
    static func run(arguments: [String]) -> Int32 {
        guard let first = arguments.first, let point = parsePoint(first) else {
            FileHandle.standardError.write(Data((usage + "\n").utf8))
            return 64
        }
        var outputPath: String?
        var wantsVisual = false
        var wantsAccessibility = true
        var index = 1
        while index < arguments.count {
            switch arguments[index] {
            case "--out":
                index += 1
                guard index < arguments.count else {
                    FileHandle.standardError.write(Data((usage + "\n").utf8))
                    return 64
                }
                outputPath = arguments[index]
            case "--visual": wantsVisual = true
            case "--no-accessibility": wantsAccessibility = false
            default:
                FileHandle.standardError.write(Data("unknown option \(arguments[index])\n\(usage)\n".utf8))
                return 64
            }
            index += 1
        }

        var notes: [String] = []
        let displays = WindowSource.displays()
        let display = Geometry.displayIndex(containing: point, in: displays).map { displays[$0] }
        let windows = WindowSource.snapshot()
        let window = WindowPicker.topmost(at: point, in: windows, displays: displays.map(\.frame), excluding: getpid())

        var raw: [Candidate] = []
        if let display { raw.append(Candidate(rect: display.frame, sources: .display, label: "Display")) }
        if let window { raw.append(Candidate(rect: window.bounds, sources: .window, label: window.ownerName)) }

        if wantsAccessibility, let window {
            if Permissions.hasAccessibility {
                let source = AccessibilitySource()
                let started = CFAbsoluteTimeGetCurrent()
                let chain = source.chain(pid: window.pid, at: point)
                notes.append("accessibility: \(chain.count) elements in \(Log.milliseconds(since: started))")
                for candidate in chain {
                    let visible = candidate.rect.intersection(window.bounds)
                    if !visible.isNull {
                        var clipped = candidate
                        clipped.rect = visible
                        raw.append(clipped)
                    }
                }
            } else {
                notes.append("accessibility: skipped, this process is not trusted for Accessibility")
            }
        }

        if wantsVisual {
            if Permissions.hasScreenRecording {
                raw.append(contentsOf: visualCandidates(at: point, notes: &notes))
            } else {
                notes.append("visual: skipped, this process has no Screen Recording permission")
            }
        }

        let pool = CandidatePool(raw, cursor: point, bounds: display?.frame)
        let dump = Dump(
            point: .init(x: point.x, y: point.y),
            display: display.map { .init(x: $0.frame.minX, y: $0.frame.minY, width: $0.frame.width, height: $0.frame.height, scale: $0.scale) },
            permissions: .init(screenRecording: Permissions.hasScreenRecording, accessibility: Permissions.hasAccessibility),
            window: window, raw: raw, pool: pool.candidates, initialIndex: pool.initialIndex,
            initialScores: pool.initialScores().map { (Double($0) * 100).rounded() / 100 }, notes: notes
        )

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard var data = try? encoder.encode(dump) else { return 70 }
        data.append(0x0A)
        if let outputPath {
            do {
                try data.write(to: URL(fileURLWithPath: outputPath))
            } catch {
                FileHandle.standardError.write(Data("cannot write \(outputPath): \(error.localizedDescription)\n".utf8))
                return 73
            }
        } else {
            FileHandle.standardOutput.write(data)
        }
        return 0
    }

    private static func parsePoint(_ text: String) -> CGPoint? {
        let parts = text.split(separator: ",").map { Double($0.trimmingCharacters(in: .whitespaces)) }
        guard parts.count == 2, let x = parts[0], let y = parts[1] else { return nil }
        return CGPoint(x: x, y: y)
    }

    /// Captures the screen once and runs the visual source at the point.
    @MainActor
    private static func visualCandidates(at point: CGPoint, notes: inout [String]) -> [Candidate] {
        let grabber = ScreenGrabber()
        var outcome: Result<[DisplayFrame], Error>?
        Task { @MainActor in
            do { outcome = .success(try await grabber.grabAll()) } catch { outcome = .failure(error) }
        }
        let deadline = Date().addingTimeInterval(5)
        while outcome == nil, Date() < deadline {
            RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.02))
        }
        switch outcome {
        case .success(let frames):
            guard let index = Geometry.displayIndex(containing: point, in: frames.map(\.geometry)) else { return [] }
            let started = CFAbsoluteTimeGetCurrent()
            guard let source = VisualSource(frame: frames[index]) else {
                notes.append("visual: could not build the edge map")
                return []
            }
            let mapTime = Log.milliseconds(since: started)
            let walkStarted = CFAbsoluteTimeGetCurrent()
            let found = source.candidates(at: point)
            notes.append("visual: \(found.count) boxes, edge map \(mapTime), walk \(String(format: "%.2f ms", (CFAbsoluteTimeGetCurrent() - walkStarted) * 1000))")
            return found
        case .failure(let error):
            notes.append("visual: capture failed, \(error.localizedDescription)")
            return []
        case nil:
            notes.append("visual: capture timed out")
            return []
        }
    }
}
