# Window Strip

English | [中文](README.zh-CN.md)

A Stage Manager style strip of live window thumbnails on the left edge of every screen. Windows stay stacked where they are; clicking a card brings that one window to the front.

![Window Strip](docs/screenshot.png)

Requires macOS 14 or later, on Apple silicon or Intel. Turn Apple's Stage Manager off while it runs: Stage Manager hides every window outside the current stage.

## Install

1. Download `Window-Strip.zip` from the [latest release](https://github.com/KILLY000/window-strip/releases/latest) and unzip it.
2. Move `Window Strip.app` to Applications.
3. macOS blocks the first launch: try to open it once, then click Open Anyway in System Settings → Privacy & Security (on macOS 14, right-click it and choose Open). The release build is self-signed and not notarized.
4. Grant the two permissions below.

To start it at login, add it in System Settings → General → Login Items.

### Permissions

| Permission | Where | Used for |
|------------|-------|----------|
| Accessibility | System Settings → Privacy & Security → Accessibility | raising the clicked window |
| Screen Recording | System Settings → Privacy & Security → Screen & System Audio Recording | thumbnails; quit and reopen the app after granting |

Without Screen Recording a card shows the app icon instead of the window. Release builds use a fixed signing certificate, so both grants carry over to later updates; the first certificate-signed release asks for them once more.

## Usage

- Each screen has its own strip with the windows on that screen, one card per window: two windows of one app (two Chrome profiles, say) are two cards.
- The frontmost window is "on stage" and has no card. Click a card to bring that window to the front; the window you leave takes the slot of the card you clicked.
- Hovering a card grows it, makes it solid and shows the window title below it.
- The strip sits just above the desktop, so normal windows cover it. While a window overlaps the strip it slides away; rest the pointer on the screen's left edge to bring it back above all windows. Clicks outside the cards pass through to what is underneath.
- The menu bar icon (three cards beside two stacked windows) has one item: quit.

### Screen-recording indicator

Every window capture lights the menu bar screen-recording indicator, whichever capture call is used, and macOS turns it off 10–20 s after the last capture. Window Strip captures only when a window first gets a card, when a window leaves the stage, when the pointer reaches a card (that card), and when the strip comes into view, so the indicator shows only around a switch.

## Build from source

Needs Xcode's command line tools and an Apple Development certificate (free with an Apple ID in Xcode).

```sh
./build.sh   # builds with scripts/bundle.sh, copies the app to /Applications and restarts it
```

`build.sh` signs with `WINDOW_STRIP_IDENTITY` if set, else the certificate the installed copy carries, else the first Apple Development certificate in the keychain. A stable certificate keeps the Accessibility and Screen Recording grants across rebuilds, and the copy in /Applications is replaced in place, so a login item keeps working.

Tunables (card sizes, tilt, springs, edge delay) are the `Config` enum at the top of `Sources/main.swift`.

`scripts/screenshot.sh` renders `docs/screenshot.png` from a real strip fed with made-up windows (`scripts/demo.swift`, built with `-D DEMO`); the terminal running it needs Screen Recording.

### Icon

`design/icon/icon.py` draws the icon: three turned cards beside two stacked windows. It writes the SVG masters in `design/icon/` and, with `--icns`, renders `Resources/AppIcon.icns` (needs `pip install cairosvg`). 16 and 32 px use a small cut without the back window and title bar. The menu bar glyph is the same small cut with the back window added, drawn in code as a template image (`MenuBarIcon` in `Sources/main.swift`).

### CI and releases

- `.github/workflows/build.yml` compiles `Sources/main.swift` on macOS for every push and pull request.
- `.github/workflows/release.yml` runs on a pushed tag `vX.Y.Z`: it builds the universal app with `scripts/bundle.sh`, signed with the fixed self-signed certificate from the `MACOS_CERT_P12_BASE64` and `MACOS_CERT_P12_PASSWORD` secrets, and publishes `Window-Strip.zip` as release `vX.Y.Z`. Run by hand, it builds the zip as a run artifact without a release.

## How it works

| Part | Mechanism |
|------|-----------|
| Window list | `CGWindowListCopyWindowInfo`, on-screen layer-0 windows of regular apps, front to back, polled every 0.4 s. Dock replacements (Docky) are excluded, and so is any window Accessibility does not list as a standard window or dialog (an Electron app's untitled backdrop window) |
| Thumbnails | SkyLight `SLSHWCaptureWindowList` (the AltTab approach), falling back to `CGWindowListCreateImage`; both looked up with `dlsym`, one window at a time, downscaled to 640 px |
| Raising a window | SkyLight `_SLPSSetFrontProcessWithOptions` plus a synthetic key-window event record (the AltTab approach), then `AXRaise`; falls back to plain app activation |
| Strip window | borderless non-activating `NSPanel` at desktop-icon level + 1, raised to `.floating` while brought back at the edge |

Private calls (`_AXUIElementGetWindow`, SkyLight, `CGWindowListCreateImage`) can break after a macOS update; check thumbnails and clicking after each update.

## Stage Manager look

Card geometry, glass and motion use the values [eugene-tea/stage-manager](https://github.com/eugene-tea/stage-manager) v1.10.2 (MIT) measured on Apple's Stage Manager at 2560 × 1440 pt; they are the `Config` constants at the top of `Sources/main.swift`.

- One 3D scene per screen: cards turn back 47.9° around their left edge (15 pt from the screen edge), seen from an eye 2260 pt away at the cards' left line and the screen's vertical middle.
- Every window is drawn at the same scale (a full-height window → 161 pt tall card), at least 97 pt tall; 29.5 pt between cards; up to 6 cards on a 1410 pt tall screen.
- At rest the picture is 78 % opaque over the wallpaper darkened to 78 %; hovered it turns solid and grows 11 % about its centre on a spring that settles in about 400 ms; pressed it eases to 98.7 % in 100 ms.
- 8 pt corners, 0.5 pt white edge at 18 %, shadow 1 pt blur / 30 % / 1 pt down; 38 pt app icon centred 10.5 pt right of and below the card's bottom-left corner.
- Cards glide to new slots and the strip slides 286 pt out on critically damped springs (stiffness 289 and 282).
- Clicking a card grows its snapshot into the window while it turns flat (spring stiffness 272); the window is raised as the snapshot lands.
- Resting the pointer on the left edge for 0.13 s brings a covered strip back above all windows; it slides away again 0.5 s after the pointer leaves the cards.

## License

MIT, see [LICENSE](LICENSE). The Stage Manager measurements come from eugene-tea/stage-manager (MIT); the window-raising and capture calls follow [alt-tab-macos](https://github.com/lwouis/alt-tab-macos).
