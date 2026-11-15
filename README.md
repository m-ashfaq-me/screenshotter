# Screenshotter

A menu bar app for macOS with one feature: press a hotkey, hover any spot on screen, **scroll to grow or shrink the selection** one meaningful step at a time, click to capture.

The capture goes to the clipboard and appears as a floating thumbnail you can drag into any app.

> Demo GIF: to be recorded once the app has its permissions on a real machine.

## How it works

1. The hotkey (default **⌘⇧2**) freezes every display with ScreenCaptureKit and covers each one with a borderless overlay showing the frozen frame. The overlay takes the mouse and scroll events, so the app underneath does not react.
2. For the spot under the cursor, three sources each propose rectangles:
   - **Windows**: the frontmost window there, plus the whole display.
   - **Accessibility**: the element under the cursor and each of its parents.
   - **Visual**: boxes found in the pixels of the frozen frame, by walking outward from the cursor through an edge map.
3. All rectangles go into one pool, which is deduplicated and sorted by area. This is the **size dial**: scrolling moves to the next rectangle that is at least 30% larger or smaller. It is not a walk up the accessibility tree, so redundant wrappers do not cost a scroll step and apps with no tree still work.
4. Click crops the frozen frame at full resolution.

| Input | Action |
|---|---|
| Scroll, ↑ ↓, + − | Larger or smaller selection |
| Click, Return, Space | Capture |
| T | Text mode: select text instead of an element |
| Esc, right click, hotkey again | Cancel |
| D | Show every candidate, colour coded by source |

After a capture: drag the thumbnail into another app, click it to open in Preview, or hover for copy, save and close.

### Text mode

Press **T** on the frozen screen to copy text instead of taking a picture. The text on screen stays bright while everything else dims, so you can see what can be selected. Drag across it as you would in a document and let go: the selection is copied as plain text and the overlay closes. Double-click copies a word, triple-click a line. **T** again returns to elements.

The text is read on this Mac with the Vision framework. The copy keeps line breaks, blank lines and indentation as closely as it can, and leaves out text in a neighbouring column such as a sidebar.

## Build and run

Requires macOS 14 or later and Xcode (for the Swift toolchain). There are no dependencies.

```bash
scripts/build-app.sh --run
```

This builds `build/Screenshotter.app`, signs it and launches it. On first launch the app asks for two permissions and links to the right System Settings panes:

- **Screen Recording** (required): to freeze and crop the screen.
- **Accessibility** (recommended): to read element outlines in other apps. Without it, selection uses windows and the visual source only.

### Sign with a stable identity

macOS ties both grants to the app's code signature. Without a certificate the script signs ad hoc, the signature changes on every build, and **the grants are lost each time you rebuild**. A free Apple Development certificate fixes that:

1. Xcode → Settings → Accounts → add your Apple Account.
2. Manage Certificates → **+** → Apple Development.
3. Run `scripts/build-app.sh` again. It picks the certificate up by itself (or set `SIGN_IDENTITY`).

The app is not notarized. If you download a build instead of building it, right-click the app and choose Open the first time.

## Development

```bash
swift test                # unit tests, no permissions or screen needed
swift test -c release     # same, asserting the performance budget as written
```

```
Sources/
  ScreenshotterCore/      pure logic, no UI, fully unit tested
    Geometry.swift        the three coordinate systems and conversions
    Candidate.swift       rectangle + the sources that found it
    CandidatePool.swift   filter, merge, sort, step
    ScrollStepper.swift   wheel and trackpad events to dial steps
    WindowPicker.swift    frontmost real window under a point
    TextLayout.swift      recognised text pieces back into laid-out plain text
    TextSelection.swift   drag-to-select over recognised lines and words
    EdgeMap.swift         grayscale, downscale, edge filter (Accelerate)
    OutwardWalk.swift     enclosing boxes from the cursor
  ScreenshotterApp/       the app
    AppDelegate.swift     menu bar item, wiring
    Hotkey.swift          Carbon global hotkey
    Permissions.swift     checks and the onboarding window
    ScreenGrabber.swift   ScreenCaptureKit frame per display
    WindowSource.swift, AccessibilitySource.swift, VisualSource.swift
    CaptureController.swift   one capture, hotkey to click
    OverlayWindow.swift   frozen frame, highlight, events
    CaptureWriter.swift   PNG, clipboard, files
    PreviewPanel.swift    floating thumbnail, drag out
    TextRecognizer.swift  lines and words on the frozen screen (Vision)
    Toast.swift           short confirmation after copying text
    Settings.swift        preferences and the settings window
    CandidateDumper.swift, UISnapshots.swift   remote checks, see below
Tests/ScreenshotterCoreTests/
  Fixtures/               images + expected rectangles for the visual source
scripts/
  build-app.sh            build, bundle, sign
  make-icon.swift         draws Resources/AppIcon.icns
```

### Checking things without sitting at the Mac

The binary has two modes that show no UI and are meant for working remotely.

Write the candidate pool for a point as JSON (points, origin top-left of the main display):

```bash
swift run Screenshotter --dump-candidates 400,300 --visual
```

Draw the app's own windows, and the selection pipeline run on a saved image, to PNG files. This needs no permission:

```bash
swift run Screenshotter --render-ui out --frame Tests/ScreenshotterCoreTests/Fixtures/chat-dark.png --point 450,260
```

Logs go to stderr and to the unified log under the subsystem `dev.screenshotter`. Every capture logs its hotkey-to-overlay time and the edge map time.

### Performance budget

| Step | Target | Measured (Apple silicon, `swift test -c release`) |
|---|---|---|
| Edge map, 2880×1800 frame, once per capture | under 50 ms | 3 ms |
| Outward walk, per mouse move | under 2 ms | 0.02 ms mean, 0.2 ms worst |
| Hotkey to overlay visible | under 150 ms | not yet measured, logged on every capture |

## Scope

Element screenshots with scroll, plus selecting text on the frozen screen. No annotation, long-page capture, recording or cloud upload.

## License

MIT. See [LICENSE](LICENSE).
