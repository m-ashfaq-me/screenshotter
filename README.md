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
| Move the pointer | Select what is under it, at the current size level |
| Scroll or pinch | Larger or smaller selection, toward what's under the pointer |
| + − | Parent, or first child in reading order. − after + goes back to the child you came from |
| ← → ↑ ↓, or swipe sideways with two fingers | Move to the neighbouring box in that direction |
| ⇧↓ ⇧↑ (⇧→ ⇧← for cards side by side) | Add the next item of a list to the selection, or give one back: several emails, files or rows in one capture |
| Click, Return, Space | Capture |
| T | Text mode: select text inside the highlighted box |
| − + and the arrows on the chip | Same as the − + and arrow keys |
| **Text** on the chip | Same as T |
| Drag the box's edges or corners | Any size. The box then stays put until you scroll or use the arrow keys |
| Esc, the ✕ on the hint bar, hotkey again | Cancel |
| D | Show every candidate, colour coded by source |

The box is outlined like the macOS screenshot tool's selection, with round grips on its corners and edges. Its edges can always be dragged: with the pointer on an edge the box stops following it, and the drag makes the box any size. A click then captures it as it is, and text mode reads the text inside it. Scrolling or the arrow keys return to an element's own box.

When the box has stayed put for a moment, a small chip appears against it. Its − and + buttons do what the keys do: + goes to the parent, − to the first child in reading order, and + dims when nothing is larger. Its arrows move the box to the next one over at the same size, like the arrow keys. Its **Text** button switches to text mode and back. Scrolling shows the chip at once. At either end of the levels the outline bounces, with a tap on trackpads that have haptics, to show there is nothing further that way.

After a capture: drag the thumbnail into another app, click it to open in Preview, or hover for Quick Look, copy, save and remove. The strip above it pastes the capture into an open app, and its ✕ hides the preview.

### Text mode

Press **T** on the frozen screen to copy text instead of taking a picture. Text mode works on the box that is highlighted when you press it: the text inside that box stays bright while everything else dims, and a selection cannot run into what is beside the box. Scroll or pinch to make the box larger or smaller, or drag its edges to any size; the text is read again for the new box.

Drag across the text as you would in a document. Double-click selects a word, triple-click a line, **⌘A** everything in the box. Nothing is copied until you ask, and the overlay stays open so you can adjust the selection or copy several pieces:

| Input | Action |
|---|---|
| **Return** | Copy and close. With nothing selected, copies all the text in the box |
| **⌘C**, or **Copy** in the bar beside the selection | Copy and stay open |
| **Copy All** in the bar, which is up as soon as text mode opens | Copy all the text in the box and stay open |
| **T** | Back to elements |
| **Esc** | Close |

The text is read on this Mac with the Vision framework. The copy keeps line breaks, blank lines and indentation as closely as it can, and leaves out text in a neighbouring column such as a sidebar.

## Install

Requires macOS 14 or later, on Apple silicon or Intel.

1. Download `Screenshotter-<version>.zip` from the [latest release](https://github.com/m-ashfaq-me/screenshotter/releases/latest), unzip it, and move **Screenshotter.app** into Applications.
2. Open it. The first time, macOS stops it, because the app is not notarized by Apple. Click **Done**, not Move to Trash.
3. Open **System Settings › Privacy & Security**, scroll down to **Security**, and click **Open Anyway** next to the message about Screenshotter. Confirm with your password or Touch ID. The button is there for about an hour after the blocked launch.
4. When the app asks, allow **Screen Recording** and **Accessibility**, then quit and reopen it.

You only do this once. After that, updates install from **Check for Updates…** in the menu bar menu, and the permissions carry over.

## Build and run

Requires macOS 14 or later and Xcode (for the Swift toolchain). The one dependency, [Sparkle](https://sparkle-project.org) for updates, is fetched by Swift Package Manager.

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

The app is not notarized, so a downloaded copy needs **Open Anyway** once, as described under [Install](#install).

### Updates

Installed copies update themselves through [Sparkle](https://sparkle-project.org). On the second launch the app asks whether to check automatically; **Check for Updates…** in the menu bar menu works either way. A check in the background never pops a window over your work: the menu item turns into "Update to X…" and the menu bar icon gets a blue dot.

The app reads `appcast.xml` from the latest GitHub release and installs only updates signed with the private key that matches `Resources/SparklePublicKey.txt`. Without that file, builds have updates turned off. The sandbox build never updates itself.

To ship a version, after the one-time key setup described at the top of `scripts/release.sh`:

```bash
scripts/release.sh 0.2.0 --notes release-notes/0.2.0.md --publish
```

It builds the app, zips and signs it, writes the appcast, tags the commit and creates the GitHub release with both files attached. Leave out `--publish` to look at the files first. Release builds must be signed with the same certificate every time, or users must grant Screen Recording and Accessibility again after updating.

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
    Updater.swift         Sparkle: update checks, the menu item, the reminder dot
    CandidateDumper.swift, UISnapshots.swift   remote checks, see below
Tests/ScreenshotterCoreTests/
  Fixtures/               images + expected rectangles for the visual source
scripts/
  build-app.sh            build, bundle, sign
  release.sh              build, sign and publish an update
  make-icon.swift         draws Resources/AppIcon.icns
release-notes/            what changed in each version, shown in the update window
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
