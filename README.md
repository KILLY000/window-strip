# window-strip

A Stage Manager style strip of live window thumbnails on the left edge of every screen. Windows stay stacked where they are; clicking a card brings that one window to the front.

Requires macOS 14 or later and an Apple Development certificate for signing (free with an Apple ID in Xcode).

## Behaviour

- Each screen has its own strip showing the windows on that screen, one card per window (two Chrome profiles are two cards).
- The frontmost window on the screen is "on stage" and has no card. The window you leave takes the slot of the card you clicked; a window that leaves the stage any other way goes on top.
- Thumbnails are captured on events only, as eugene-tea/stage-manager does: when a window first gets a card, when a window leaves the stage, when the pointer reaches a card (that card), and when the strip comes into view (uncovered or brought back at the screen edge). Without the Screen Recording grant a card shows the app icon instead.
- Every window capture lights the menu bar screen-recording indicator; replayd turns it off 10–20 s after the last capture. Every window-capture call lights it (`SLSHWCaptureWindowList`, `SLSCaptureWindowsContentsToRectWithOptions`, `CGWindowListCreateImage`, ScreenCaptureKit), so captures run only on the events above and the indicator shows only around a switch.
- The strip sits just above the desktop, so normal windows cover it. While a window overlaps the strip area it slides away; resting the pointer on the screen's left edge for 0.13 s brings it back above all windows, cards facing the viewer, until the pointer leaves.
- Hovering a card grows it, makes it solid and shows the window title below it.
- Menu bar icon (stacked rectangles) has a single item: quit.

Tunables (card sizes, tilt, springs, edge delay) are the `Config` enum at the top of `Sources/main.swift`.

## Download

Each release on the GitHub Releases page carries `Window-Strip.zip`, a universal (Apple silicon and Intel) app with an ad-hoc signature. Unzip it, move `Window Strip.app` to Applications, then right-click it and choose Open the first time (macOS blocks unsigned downloads on a plain double-click). Grant Accessibility and Screen Recording as below; an ad-hoc signed app needs the grants again after each update.

## Build and install

```sh
./build.sh   # signs with your certificate via scripts/bundle.sh, copies the app to ~/Applications and restarts it
```

GitHub Actions compiles `Sources/main.swift` on macOS for every push and pull request (`.github/workflows/build.yml`). Pushing a tag `vX.Y.Z` builds the universal app with `scripts/bundle.sh` and publishes it as release `vX.Y.Z` (`.github/workflows/release.yml`); running that workflow by hand builds the zip as a run artifact without a release.

The app is signed with `WINDOW_STRIP_IDENTITY` if set, else the certificate the installed copy carries, else the first Apple Development certificate in the keychain, so the Accessibility and Screen Recording grants survive rebuilds. First launch needs both:

- Accessibility: System Settings → Privacy & Security → Accessibility → Window Strip on (used to raise windows).
- Screen Recording: System Settings → Privacy & Security → Screen & System Audio Recording → Window Strip on, then quit and reopen the app (used for thumbnails).

The app is a login item (System Settings → General → Login Items); `build.sh` replaces the app in place, so the login item keeps working after rebuilds.

## How it works

| Part | Mechanism |
|------|-----------|
| Window list | `CGWindowListCopyWindowInfo`, on-screen layer-0 windows of regular apps, front to back, polled every 0.4 s; Docky's window is excluded, and so is any window Accessibility does not list as a standard window or dialog (Feishu's untitled backdrop window) |
| Thumbnails | SkyLight `SLSHWCaptureWindowList` (the AltTab approach), falling back to `CGWindowListCreateImage`; both looked up with `dlsym`, one window at a time, downscaled to 640 px |
| Raising a window | SkyLight `_SLPSSetFrontProcessWithOptions` plus a synthetic key-window event record (the AltTab approach), then `AXRaise`; falls back to plain app activation |
| Strip window | borderless non-activating `NSPanel` at desktop-icon level + 1, raised to `.floating` while peeking |

Private calls (`_AXUIElementGetWindow`, SkyLight, `CGWindowListCreateImage`) can break after a macOS update; check thumbnails and clicking after each update.

## Stage Manager look

Card geometry, glass and motion use the values [eugene-tea/stage-manager](https://github.com/eugene-tea/stage-manager) v1.10.2 (MIT) measured on Apple's Stage Manager at 2560 × 1440 pt; they are the `Config` constants at the top of `Sources/main.swift`.

- One 3D scene per screen: cards turn back 47.9° around their left edge (15 pt from the screen edge), seen from an eye 2260 pt away at the cards' left line and the screen's vertical middle.
- Every window is drawn at the same scale (a full-height window → 161 pt tall card), at least 97 pt tall; 29.5 pt between cards; up to 6 cards on a 1410 pt tall screen.
- At rest the picture is 78 % opaque over the wallpaper darkened to 78 %; hovered it turns solid and grows 11 % about its centre on a spring that settles in about 400 ms; pressed it eases to 98.7 % in 100 ms.
- 8 pt corners, 0.5 pt white edge at 18 %, shadow 1 pt blur / 30 % / 1 pt down; 38 pt app icon centred 10.5 pt right of and below the card's bottom-left corner.
- Cards glide to new slots and the strip slides 286 pt out on critically damped springs (stiffness 289 and 282). The window you leave takes the slot of the card you clicked.
- Clicking a card grows its snapshot into the window while it turns flat (spring stiffness 272); the window is raised as the snapshot lands.
- A strip brought back at the screen edge shows its cards flat, facing the viewer, and turns them back as it slides away.

## License

MIT, see [LICENSE](LICENSE). The Stage Manager measurements come from eugene-tea/stage-manager (MIT); the window-raising and capture calls follow [alt-tab-macos](https://github.com/lwouis/alt-tab-macos).
