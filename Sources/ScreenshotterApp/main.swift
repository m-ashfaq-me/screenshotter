import AppKit

// Screenshotter: press the hotkey, hover, scroll to grow or shrink the
// selection, click to capture.

// Top-level code runs on the main thread; say so to the compiler.
MainActor.assumeIsolated {
    let arguments = Array(CommandLine.arguments.dropFirst())

    if arguments.contains("--help") || arguments.contains("-h") {
        print("""
        Screenshotter – element screenshots with a scroll wheel.

        Run with no arguments to start the menu bar app.

        \(CandidateDumper.usage)

        \(UISnapshots.usage)

        usage: Screenshotter --read-text PNG
          Prints the text found in an image, laid out as Copy Text would copy it.
        """)
        exit(0)
    }

    if let index = arguments.firstIndex(of: "--render-ui") {
        exit(UISnapshots.run(arguments: Array(arguments[(index + 1)...])))
    }

    if let index = arguments.firstIndex(of: "--read-text") {
        guard arguments.count > index + 1,
              let data = FileManager.default.contents(atPath: arguments[index + 1]),
              let text = TextRecognizer.recognize(png: data)
        else {
            FileHandle.standardError.write(Data("usage: Screenshotter --read-text PNG\n".utf8))
            exit(64)
        }
        print(text)
        exit(0)
    }

    if let index = arguments.firstIndex(of: "--dump-candidates") {
        exit(CandidateDumper.run(arguments: Array(arguments[(index + 1)...])))
    }

    let application = NSApplication.shared
    let delegate = AppDelegate()
    application.delegate = delegate
    // Menu bar only: no Dock icon, no app switcher entry. The built .app also
    // sets LSUIElement so the Dock icon never flashes at launch.
    application.setActivationPolicy(.accessory)
    application.run()
}
