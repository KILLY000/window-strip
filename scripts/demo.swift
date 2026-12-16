// README screenshot: a real strip fed with made-up windows, composited over a plain wallpaper.
// Built only by scripts/screenshot.sh (-D DEMO); writes the path in WINDOW_STRIP_SHOT.
import AppKit

enum Demo {
    private struct Fake { let app: String; let size: CGSize; let dark: Bool; let accent: NSColor }

    private static let fakes: [Fake] = [
        Fake(app: "/System/Applications/Notes.app", size: CGSize(width: 1500, height: 1000), dark: false, accent: .systemYellow),
        Fake(app: "/System/Applications/Calendar.app", size: CGSize(width: 1400, height: 950), dark: false, accent: .systemRed),
        Fake(app: "/System/Applications/Utilities/Terminal.app", size: CGSize(width: 1000, height: 650), dark: true, accent: .systemGreen),
        Fake(app: "/System/Cryptexes/App/System/Applications/Safari.app", size: CGSize(width: 1700, height: 1150), dark: false, accent: .systemBlue),
        Fake(app: "/System/Library/CoreServices/Finder.app", size: CGSize(width: 1100, height: 700), dark: false, accent: .systemBlue),
        Fake(app: "/System/Applications/Music.app", size: CGSize(width: 1300, height: 900), dark: true, accent: .systemPink),
    ]
    private static var strip: Strip?

    static func start() {
        DispatchQueue.main.async { build() }
    }

    private static func build() {
        guard let screen = NSScreen.main else { exit(1) }
        let s = Strip(screen: screen)
        strip = s
        let vf = screen.visibleFrame
        // The first window is on stage and gets no card.
        let stage = WinInfo(id: 900_000, pid: getpid(), title: "", frame: CGRect(x: vf.minX + 400, y: vf.minY + 100, width: 1600, height: 1100))
        let windows = [stage] + fakes.enumerated().map { i, f in
            WinInfo(id: CGWindowID(900_001 + i), pid: getpid(), title: "",
                    frame: CGRect(origin: CGPoint(x: vf.minX + 300, y: vf.minY + 100), size: f.size))
        }
        s.update(windows: windows)
        for (i, f) in fakes.enumerated() {
            guard let card = s.card(for: CGWindowID(900_001 + i)) else { continue }
            card.setIcon(NSWorkspace.shared.icon(forFile: f.app))
            if let img = mockWindow(f.size, dark: f.dark, accent: f.accent) { card.setImage(img) }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { shoot(s, screen: screen) }
    }

    private static func shoot(_ s: Strip, screen: NSScreen) {
        let out = ProcessInfo.processInfo.environment["WINDOW_STRIP_SHOT"] ?? "screenshot.png"
        guard let panelImage = Capture.image(of: CGWindowID(s.panel.windowNumber)) else {
            FileHandle.standardError.write("capture failed (Screen Recording?)\n".data(using: .utf8)!)
            exit(1)
        }
        let scale = CGFloat(panelImage.width) / s.panel.frame.width
        let crop = CGRect(x: 0, y: (s.panel.frame.height - 900) / 2 * scale, width: s.panel.frame.width * scale, height: 900 * scale)
        guard let column = panelImage.cropping(to: crop) else { exit(1) }

        let size = CGSize(width: 1500 * scale, height: 900 * scale)
        guard let ctx = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { exit(1) }
        let wallpaper = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                                   colors: [NSColor(srgbRed: 0.16, green: 0.36, blue: 0.62, alpha: 1).cgColor,
                                            NSColor(srgbRed: 0.45, green: 0.30, blue: 0.62, alpha: 1).cgColor,
                                            NSColor(srgbRed: 0.93, green: 0.55, blue: 0.45, alpha: 1).cgColor] as CFArray,
                                   locations: [0, 0.55, 1])!
        ctx.drawLinearGradient(wallpaper, start: CGPoint(x: 0, y: size.height), end: CGPoint(x: size.width, y: 0), options: [])
        ctx.draw(column, in: CGRect(x: 0, y: 0, width: CGFloat(column.width), height: CGFloat(column.height)))
        // The windows stay stacked where they are: a few of the carded windows peek out behind the
        // front one, which is the window on stage.
        let stack: [(Fake, CGRect)] = [
            (fakes[3], CGRect(x: 540, y: 440, width: 820, height: 380)),
            (fakes[2], CGRect(x: 980, y: 140, width: 400, height: 290)),
            (fakes[0], CGRect(x: 460, y: 330, width: 760, height: 470)),
            (Fake(app: "", size: CGSize(width: 1600, height: 1100), dark: false, accent: .systemIndigo),
             CGRect(x: 380, y: 70, width: 820, height: 560)),
        ]
        for (f, r) in stack {
            let rect = CGRect(x: r.minX * scale, y: r.minY * scale, width: r.width * scale, height: r.height * scale)
            guard let img = mockWindow(r.size, dark: f.dark, accent: f.accent) else { continue }
            let path = CGPath(roundedRect: rect, cornerWidth: 12 * scale, cornerHeight: 12 * scale, transform: nil)
            ctx.saveGState()
            ctx.setShadow(offset: CGSize(width: 0, height: -10 * scale), blur: 36 * scale, color: NSColor(white: 0, alpha: 0.45).cgColor)
            ctx.addPath(path)
            ctx.setFillColor(.white)
            ctx.fillPath()
            ctx.restoreGState()
            ctx.saveGState()
            ctx.addPath(path)
            ctx.clip()
            ctx.draw(img, in: rect)
            ctx.restoreGState()
        }
        drawDock(ctx, canvas: size, scale: scale)
        drawMenuBar(ctx, canvas: size, scale: scale)
        guard let final = ctx.makeImage(),
              let png = NSBitmapImageRep(cgImage: final).representation(using: .png, properties: [:]) else { exit(1) }
        try? png.write(to: URL(fileURLWithPath: out))
        print("wrote \(out)")
        exit(0)
    }

    /// A Dock on the right edge, as a Dock replacement such as Docky shows it.
    private static func drawDock(_ ctx: CGContext, canvas: CGSize, scale: CGFloat) {
        let apps = ["/System/Library/CoreServices/Finder.app", "/System/Cryptexes/App/System/Applications/Safari.app",
                    "/System/Applications/Mail.app", "/System/Applications/Notes.app", "/System/Applications/Calendar.app",
                    "/System/Applications/Music.app", "/System/Applications/Utilities/Terminal.app",
                    "/System/Applications/System Settings.app"]
        let icon: CGFloat = 48, pad: CGFloat = 8
        let h = CGFloat(apps.count) * (icon + pad) + pad
        let dock = CGRect(x: canvas.width - (icon + 2 * pad + 8) * scale, y: (canvas.height - 24 * scale - h * scale) / 2,
                          width: (icon + 2 * pad) * scale, height: h * scale)
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -4 * scale), blur: 20 * scale, color: NSColor(white: 0, alpha: 0.3).cgColor)
        ctx.addPath(CGPath(roundedRect: dock, cornerWidth: 18 * scale, cornerHeight: 18 * scale, transform: nil))
        ctx.setFillColor(NSColor(white: 1, alpha: 0.28).cgColor)
        ctx.fillPath()
        ctx.restoreGState()
        ctx.addPath(CGPath(roundedRect: dock, cornerWidth: 18 * scale, cornerHeight: 18 * scale, transform: nil))
        ctx.setStrokeColor(NSColor(white: 1, alpha: 0.35).cgColor)
        ctx.setLineWidth(1 * scale)
        ctx.strokePath()
        for (i, app) in apps.enumerated() {
            let y = dock.maxY - (pad + CGFloat(i) * (icon + pad) + icon) * scale
            draw(NSWorkspace.shared.icon(forFile: app),
                 in: CGRect(x: dock.minX + pad * scale, y: y, width: icon * scale, height: icon * scale), ctx: ctx)
        }
    }

    /// A translucent menu bar: Apple menu, app menus, a clock.
    private static func drawMenuBar(_ ctx: CGContext, canvas: CGSize, scale: CGFloat) {
        let bar = CGRect(x: 0, y: canvas.height - 24 * scale, width: canvas.width, height: 24 * scale)
        ctx.setFillColor(NSColor(white: 1, alpha: 0.22).cgColor)
        ctx.fill(bar)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        if let apple = NSImage(systemSymbolName: "applelogo", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 13 * scale, weight: .medium)) {
            let tinted = NSImage(size: apple.size, flipped: false) { r in
                apple.draw(in: r)
                NSColor.white.set()
                r.fill(using: .sourceAtop)
                return true
            }
            tinted.draw(in: CGRect(x: 16 * scale, y: bar.midY - tinted.size.height / 2, width: tinted.size.width, height: tinted.size.height))
        }
        var x = 44 * scale
        for (i, item) in ["Mail", "File", "Edit", "View", "Mailbox", "Message", "Window", "Help"].enumerated() {
            let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 13 * scale, weight: i == 0 ? .bold : .regular),
                                                        .foregroundColor: NSColor.white]
            let str = NSAttributedString(string: item, attributes: attrs)
            str.draw(at: CGPoint(x: x, y: bar.midY - str.size().height / 2))
            x += str.size().width + 18 * scale
        }
        let clock = NSAttributedString(string: "Tue 9:41", attributes: [.font: NSFont.systemFont(ofSize: 13 * scale), .foregroundColor: NSColor.white])
        clock.draw(at: CGPoint(x: canvas.width - clock.size().width - 16 * scale, y: bar.midY - clock.size().height / 2))
        NSGraphicsContext.restoreGraphicsState()
    }

    private static func draw(_ image: NSImage, in rect: CGRect, ctx: CGContext) {
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        image.draw(in: rect)
        NSGraphicsContext.restoreGraphicsState()
    }

    /// A plain window: title bar with traffic lights, a sidebar, and grey lines of "text".
    private static func mockWindow(_ size: CGSize, dark: Bool, accent: NSColor) -> CGImage? {
        let w = 800, h = Int(800 * size.height / size.width)
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        let H = CGFloat(h), W = CGFloat(w)
        let bg = dark ? NSColor(white: 0.13, alpha: 1) : NSColor(white: 0.99, alpha: 1)
        let side = dark ? NSColor(white: 0.18, alpha: 1) : NSColor(white: 0.93, alpha: 1)
        let ink = dark ? NSColor(white: 0.45, alpha: 1) : NSColor(white: 0.78, alpha: 1)
        ctx.setFillColor(bg.cgColor); ctx.fill(CGRect(x: 0, y: 0, width: W, height: H))
        ctx.setFillColor(side.cgColor); ctx.fill(CGRect(x: 0, y: 0, width: 190, height: H))
        let bar: CGFloat = 52
        ctx.setFillColor(side.cgColor); ctx.fill(CGRect(x: 0, y: H - bar, width: W, height: bar))
        for (i, c) in [NSColor.systemRed, .systemYellow, .systemGreen].enumerated() {
            ctx.setFillColor(c.cgColor)
            ctx.fillEllipse(in: CGRect(x: 18 + CGFloat(i) * 22, y: H - bar / 2 - 7, width: 14, height: 14))
        }
        var y = H - bar - 40
        var row = 0
        while y > 30 {
            ctx.setFillColor((row == 0 ? accent.withAlphaComponent(0.85) : ink).cgColor)
            ctx.fill(CGRect(x: 22, y: y, width: CGFloat(110 - (row * 17) % 50), height: 12))
            let len = W - 250 - CGFloat((row * 97) % 260)
            ctx.setFillColor((row % 5 == 0 ? accent.withAlphaComponent(0.7) : ink).cgColor)
            ctx.fill(CGRect(x: 220, y: y, width: len, height: row % 5 == 0 ? 18 : 11))
            y -= row % 5 == 0 ? 42 : 30
            row += 1
        }
        return ctx.makeImage()
    }
}
