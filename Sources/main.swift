// Window Strip: a Stage Manager style strip of live window thumbnails on the
// left edge of every screen. Windows stay where they are; clicking a card
// brings that one window to the front.
import AppKit
import ApplicationServices
import QuartzCore

// MARK: - Tunables

enum Config {
    // Card look and motion: Apple's Stage Manager on a 2560 × 1440 pt screen, as measured by
    // eugene-tea/stage-manager v1.10.2 (docs/CONFIG.md).
    static let leftInset: CGFloat = 15        // cards' left edge from the screen edge
    static let eyeX: CGFloat = 15             // the eye's horizontal position from the screen edge
    static let fullHeight: CGFloat = 161      // a window as tall as the visible screen gets a card this tall
    static let minHeight: CGFloat = 97
    static let gap: CGFloat = 29.5
    static let tilt: CGFloat = 47.9 * .pi / 180
    static let perspective: CGFloat = 2260    // eye distance
    static let cornerRadius: CGFloat = 8
    static let borderWidth: CGFloat = 0.5
    static let borderColor = NSColor(white: 1, alpha: 0x2e / 255.0)
    static let shadowRadius: CGFloat = 1
    static let shadowOpacity: Float = 0.3
    static let shadowOffsetY: CGFloat = 1     // downwards
    static let windowOpacity: CGFloat = 0.78  // the wallpaper shows through a card at rest
    static let hoverWindowOpacity: CGFloat = 1
    static let backdropBrightness: CGFloat = 0.78
    static let iconSize: CGFloat = 38
    static let iconDX: CGFloat = 10.5         // icon centre, right of the card's bottom-left corner
    static let iconDY: CGFloat = 10.5         // ...and below it
    static let hoverScale: CGFloat = 1.11
    static let hoverStiffness: CGFloat = 276, hoverDamping: CGFloat = 33.2  // critically damped, 99 % by 400 ms
    static let pressScale: CGFloat = 0.987
    static let pressDuration: CFTimeInterval = 0.1
    static let fadeDuration: TimeInterval = 0.2
    static let glideStiffness: CGFloat = 289, glideDamping: CGFloat = 34
    static let slideStiffness: CGFloat = 282, slideDamping: CGFloat = 33.6
    static let slideDistance: CGFloat = 286
    static let switchStiffness: Double = 272
    static let landAt: Double = 0.99
    static let capacityPitch: CGFloat = 190, capacityMargin: CGFloat = 60
    static let capacityMin = 3, capacityMax = 9
    static let edgeWidth: CGFloat = 2
    static let edgeDwell: TimeInterval = 0.13
    static let peekLinger: TimeInterval = 0.5

    static let cardPadding: CGFloat = 24      // room around a card for the icon and the hover growth
    static let bandWidth: CGFloat = 180       // a window overlapping this much of the screen edge hides the strip
    static let stripWidth: CGFloat = 340      // wide enough for a card shown flat
    static let tickInterval: TimeInterval = 0.1
    static let listEveryTicks = 4             // window list every 0.4 s
    static let overlapSlack: CGFloat = 8
    static let captureWidth: CGFloat = 640    // pixels kept per thumbnail (also used for the switch animation)
    static let minWindowSize = CGSize(width: 160, height: 120)
}

// MARK: - Window list

struct WinInfo: Equatable {
    let id: CGWindowID
    let pid: pid_t
    let title: String
    let frame: CGRect   // AppKit global coordinates (origin bottom-left of the main screen)
}

enum WindowSource {
    static let excludedBundles: Set<String> = ["gt.quintero.Docky", "com.apple.dock"]
    private static var regularCache: [pid_t: Bool] = [:]

    /// On-screen, normal-level windows of regular apps, front to back.
    static func list() -> [WinInfo] {
        guard let raw = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                   kCGNullWindowID) as? [[String: Any]] else { return [] }
        let mainHeight = NSScreen.screens.first?.frame.height ?? 0
        let me = ProcessInfo.processInfo.processIdentifier
        var out: [WinInfo] = []
        for w in raw {
            guard (w[kCGWindowLayer as String] as? Int) == 0,
                  let id = w[kCGWindowNumber as String] as? CGWindowID,
                  let pid = w[kCGWindowOwnerPID as String] as? pid_t, pid != me,
                  (w[kCGWindowAlpha as String] as? Double ?? 1) > 0.01,
                  let boundsDict = w[kCGWindowBounds as String],
                  let r = CGRect(dictionaryRepresentation: boundsDict as! CFDictionary),
                  r.width >= Config.minWindowSize.width, r.height >= Config.minWindowSize.height,
                  isRegular(pid), isRealWindow(id, pid: pid) else { continue }
            let title = (w[kCGWindowName as String] as? String)
                ?? (w[kCGWindowOwnerName as String] as? String) ?? ""
            let frame = CGRect(x: r.minX, y: mainHeight - r.maxY, width: r.width, height: r.height)
            out.append(WinInfo(id: id, pid: pid, title: title, frame: frame))
        }
        return out
    }

    private static var verdicts: [CGWindowID: (real: Bool, at: Date)] = [:]

    /// A window counts when Accessibility lists it as a standard window or dialog. Electron apps
    /// such as Feishu keep an untitled backdrop window the same size as the real one; it has no
    /// Accessibility entry. Negative verdicts expire so a just-opened window is checked again.
    private static func isRealWindow(_ id: CGWindowID, pid: pid_t) -> Bool {
        if let v = verdicts[id], v.real || Date().timeIntervalSince(v.at) < 3 { return v.real }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.3)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value) == .success,
              let wins = value as? [AXUIElement] else { return true }
        let now = Date()
        for el in wins {
            var wid: CGWindowID = 0
            guard _AXUIElementGetWindow(el, &wid) == .success else { continue }
            var sub: CFTypeRef?
            AXUIElementCopyAttributeValue(el, kAXSubroleAttribute as CFString, &sub)
            let subrole = sub as? String ?? ""
            verdicts[wid] = (subrole == kAXStandardWindowSubrole || subrole == kAXDialogSubrole, now)
        }
        if verdicts[id]?.at != now { verdicts[id] = (false, now) }
        return verdicts[id]?.real ?? false
    }

    static func forget(except live: Set<CGWindowID>) {
        verdicts = verdicts.filter { live.contains($0.key) }
    }

    private static func isRegular(_ pid: pid_t) -> Bool {
        if let v = regularCache[pid] { return v }
        guard let app = NSRunningApplication(processIdentifier: pid) else { return false }
        let v = app.activationPolicy == .regular && !excludedBundles.contains(app.bundleIdentifier ?? "")
        regularCache[pid] = v
        return v
    }
}

// MARK: - Thumbnails

enum Capture {
    private typealias CreateImage = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
    // CGWindowListCreateImage is hidden from the Swift SDK but still exported by CoreGraphics.
    private static let createImage: CreateImage? = {
        guard let h = dlopen("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics", RTLD_NOW),
              let p = dlsym(h, "CGWindowListCreateImage") else { return nil }
        return unsafeBitCast(p, to: CreateImage.self)
    }()

    private typealias MainConnection = @convention(c) () -> Int32
    private typealias HWCapture = @convention(c) (Int32, UnsafeMutablePointer<CGWindowID>, UInt32, UInt32) -> Unmanaged<CFArray>?
    // SkyLight's window capture reads the window's backing store directly (the AltTab approach).
    private static let sky = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_NOW)
    private static let mainConnection: MainConnection? = sky.flatMap { dlsym($0, "SLSMainConnectionID") }
        .map { unsafeBitCast($0, to: MainConnection.self) }
    private static let hwCapture: HWCapture? = sky.flatMap { dlsym($0, "SLSHWCaptureWindowList") }
        .map { unsafeBitCast($0, to: HWCapture.self) }

    private static func fullImage(of id: CGWindowID) -> CGImage? {
        if let mainConnection, let hwCapture {
            var wid = id
            // ignoreGlobalClipShape = 1 << 11, nominalResolution = 1 << 9
            if let images = hwCapture(mainConnection(), &wid, 1, (1 << 11) | (1 << 9))?.takeRetainedValue() as? [CGImage],
               let first = images.first { return first }
        }
        // optionIncludingWindow = 1 << 3; boundsIgnoreFraming = 1 << 0, nominalResolution = 1 << 4
        return createImage?(.null, 1 << 3, id, (1 << 0) | (1 << 4))?.takeRetainedValue()
    }

    static func image(of id: CGWindowID) -> CGImage? {
        guard let full = fullImage(of: id), full.width > 1, full.height > 1 else { return nil }
        let scale = min(1, Config.captureWidth / CGFloat(full.width))
        if scale >= 1 { return full }
        let w = Int(CGFloat(full.width) * scale), h = Int(CGFloat(full.height) * scale)
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                                      | CGBitmapInfo.byteOrder32Little.rawValue) else { return full }
        ctx.interpolationQuality = .high
        ctx.draw(full, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage() ?? full
    }
}

// MARK: - Focusing one window

@_silgen_name("_AXUIElementGetWindow")
private func _AXUIElementGetWindow(_ element: AXUIElement, _ id: UnsafeMutablePointer<CGWindowID>) -> AXError

enum Focus {
    private typealias GetPSN = @convention(c) (pid_t, UnsafeMutableRawPointer) -> Int32
    private typealias SetFront = @convention(c) (UnsafeMutableRawPointer, CGWindowID, UInt32) -> Int32
    private typealias PostEvent = @convention(c) (UnsafeMutableRawPointer, UnsafeMutablePointer<UInt8>) -> Int32

    private static let sky = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_NOW)
    private static let getPSN: GetPSN? = sym(dlopen(nil, RTLD_NOW), "GetProcessForPID")
    private static let setFront: SetFront? = sym(sky, "_SLPSSetFrontProcessWithOptions")
    private static let postEvent: PostEvent? = sym(sky, "SLPSPostEventRecordTo")

    private static func sym<T>(_ handle: UnsafeMutableRawPointer?, _ name: String) -> T? {
        guard let handle, let p = dlsym(handle, name) else { return nil }
        return unsafeBitCast(p, to: T.self)
    }

    /// Brings exactly this window to the front, leaving the app's other windows where they are.
    static func raise(_ w: WinInfo) {
        var done = false
        if let getPSN, let setFront, let postEvent {
            var psn: (UInt32, UInt32) = (0, 0)
            withUnsafeMutableBytes(of: &psn) { buf in
                let p = buf.baseAddress!
                guard getPSN(w.pid, p) == 0 else { return }
                _ = setFront(p, w.id, 0x200)   // kCPSUserGenerated
                // Synthetic "make key window" event record, the same one AltTab sends.
                var bytes = [UInt8](repeating: 0, count: 0xf8)
                bytes[0x04] = 0xf8
                bytes[0x3a] = 0x10
                withUnsafeBytes(of: w.id) { for i in 0..<4 { bytes[0x3c + i] = $0[i] } }
                for i in 0..<0x10 { bytes[0x20 + i] = 0xff }
                bytes[0x08] = 0x01; _ = postEvent(p, &bytes)
                bytes[0x08] = 0x02; _ = postEvent(p, &bytes)
                done = true
            }
        }
        if let ax = axWindow(for: w) {
            AXUIElementPerformAction(ax, kAXRaiseAction as CFString)
        }
        if !done { NSRunningApplication(processIdentifier: w.pid)?.activate(options: []) }
    }

    private static func axWindow(for w: WinInfo) -> AXUIElement? {
        let app = AXUIElementCreateApplication(w.pid)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value) == .success,
              let wins = value as? [AXUIElement] else { return nil }
        for el in wins {
            var wid: CGWindowID = 0
            if _AXUIElementGetWindow(el, &wid) == .success, wid == w.id { return el }
        }
        return nil
    }
}

// MARK: - Card geometry (Stage Manager's measured values, after denis-fadeev/stage-manager)

/// One shared 3D scene per screen: every card is turned back around its left edge and seen
/// from an eye at the strip's left line, at the screen's vertical middle.
enum Scene {
    /// Transform for a layer whose anchor is the middle of its left edge.
    /// `eye`: the eye relative to that anchor. `scale` grows the plane about its own centre.
    static func transform(width: CGFloat, tilt: CGFloat, eye: CGPoint, scale: CGFloat = 1) -> CATransform3D {
        var t = CATransform3DMakeTranslation(-width / 2, 0, 0)
        t = CATransform3DConcat(t, CATransform3DMakeScale(scale, scale, 1))
        t = CATransform3DConcat(t, CATransform3DMakeTranslation(width / 2, 0, 0))
        t = CATransform3DConcat(t, CATransform3DMakeRotation(tilt, 0, 1, 0))
        t = CATransform3DConcat(t, CATransform3DMakeTranslation(-eye.x, -eye.y, 0))
        var p = CATransform3DIdentity
        p.m34 = -1 / Config.perspective
        t = CATransform3DConcat(t, p)
        return CATransform3DConcat(t, CATransform3DMakeTranslation(eye.x, eye.y, 0))
    }

    /// Eye relative to a point given in global coordinates.
    static func eye(from anchor: CGPoint, on screen: NSScreen) -> CGPoint {
        CGPoint(x: screen.frame.minX + Config.eyeX - anchor.x, y: screen.frame.midY - anchor.y)
    }

    /// A window's card before the turn: every window at the same scale, at least `minHeight` tall.
    static func flatSize(for size: CGSize, on screen: NSScreen) -> CGSize {
        let vf = screen.visibleFrame
        let k = Config.fullHeight / vf.height
        var w = size.width * k, h = size.height * k
        if h < Config.minHeight { w *= Config.minHeight / h; h = Config.minHeight }
        let maxW = vf.width * k
        if w > maxW { h *= maxW / w; w = maxW }
        return CGSize(width: w.rounded(), height: h.rounded())
    }

    /// Critically damped spring progress (mass 1) at time `t`.
    static func spring(_ t: Double, stiffness: Double) -> Double {
        let w = stiffness.squareRoot()
        return 1 - (1 + w * t) * exp(-w * t)
    }

    static func springAnimation(_ keyPath: String, from: Any, to: Any, stiffness: CGFloat, damping: CGFloat) -> CASpringAnimation {
        let a = CASpringAnimation(keyPath: keyPath)
        a.fromValue = from
        a.toValue = to
        a.mass = 1
        a.stiffness = stiffness
        a.damping = damping
        a.duration = a.settlingDuration
        return a
    }
}

// MARK: - Card

final class CardView: NSView {
    private(set) var info: WinInfo
    var onClick: ((WinInfo, CardView) -> Void)?
    var onHover: ((WinInfo) -> Void)?
    var flatSize: CGSize = .zero
    private let holder = CALayer()       // turned plane; carries the shadow
    private let backdrop = CALayer()     // darkens the wallpaper seen through the picture
    private let imageLayer = CALayer()
    private let borderLayer = CALayer()
    private let iconView = NSImageView()
    private let titleField = NSTextField(labelWithString: "")
    private var hovering = false
    private var pressed = false
    private var tracking: NSTrackingArea?
    private(set) var image: CGImage?
    private var eye = CGPoint.zero

    init(info: WinInfo) {
        self.info = info
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = false

        holder.anchorPoint = CGPoint(x: 0, y: 0.5)
        holder.shadowColor = NSColor.black.cgColor
        holder.shadowOpacity = Config.shadowOpacity
        holder.shadowRadius = Config.shadowRadius
        holder.shadowOffset = CGSize(width: 0, height: -Config.shadowOffsetY)
        for l in [backdrop, imageLayer, borderLayer] {
            l.cornerRadius = Config.cornerRadius
            l.masksToBounds = true
            holder.addSublayer(l)
        }
        backdrop.backgroundColor = NSColor(white: 0, alpha: 1 - Config.backdropBrightness).cgColor
        imageLayer.opacity = Float(Config.windowOpacity)
        imageLayer.contentsGravity = .resizeAspectFill
        borderLayer.borderWidth = Config.borderWidth
        borderLayer.borderColor = Config.borderColor.cgColor
        layer?.addSublayer(holder)

        iconView.imageScaling = .scaleProportionallyUpOrDown
        iconView.image = NSRunningApplication(processIdentifier: info.pid)?.icon
        let shadow = NSShadow()
        shadow.shadowBlurRadius = 4
        shadow.shadowOffset = NSSize(width: 0, height: -2)
        shadow.shadowColor = NSColor(white: 0, alpha: 0.3)
        iconView.shadow = shadow
        addSubview(iconView)
        iconView.wantsLayer = true
        iconView.layer?.zPosition = 100   // stay above the turned thumbnail

        titleField.font = .systemFont(ofSize: 11, weight: .medium)
        titleField.textColor = .white
        titleField.lineBreakMode = .byTruncatingTail
        titleField.maximumNumberOfLines = 1
        titleField.drawsBackground = true
        titleField.backgroundColor = NSColor(white: 0, alpha: 0.72)
        titleField.alphaValue = 0
        addSubview(titleField)
        titleField.wantsLayer = true
        titleField.layer?.zPosition = 100
        update(info)
    }

    required init?(coder: NSCoder) { fatalError() }

    func update(_ info: WinInfo) {
        self.info = info
        titleField.stringValue = " " + info.title.filter { !$0.isZeroWidth } + " "
        if image == nil, let icon = iconView.image {
            imageLayer.contents = icon
            imageLayer.contentsGravity = .resizeAspect
        }
    }

    func setIcon(_ icon: NSImage) { iconView.image = icon }

    func setImage(_ image: CGImage) {
        self.image = image
        imageLayer.contentsGravity = .resizeAspectFill
        imageLayer.contents = image
    }

    /// The thumbnail's left edge (its anchor), in global coordinates.
    var globalAnchor: CGPoint {
        let r = bounds.insetBy(dx: Config.cardPadding, dy: Config.cardPadding)
        let p = convert(CGPoint(x: r.minX, y: r.midY), to: nil)
        return CGPoint(x: (window?.frame.minX ?? 0) + p.x, y: (window?.frame.minY ?? 0) + p.y)
    }

    /// A strip brought back at the screen edge shows its cards flat, facing the viewer.
    private(set) var facing = false

    private func pose(scale: CGFloat) -> CATransform3D {
        Scene.transform(width: flatSize.width, tilt: facing ? 0 : Config.tilt, eye: eye, scale: scale)
    }
    private var currentScale: CGFloat { pressed ? Config.pressScale : hovering ? Config.hoverScale : 1 }

    override func layout() {
        super.layout()
        let r = bounds.insetBy(dx: Config.cardPadding, dy: Config.cardPadding)
        let anchor = CGPoint(x: r.minX, y: r.midY)
        if let window, let screen = window.screen {
            let p = convert(anchor, to: nil)
            // Only the vertical offset depends on where the card sits; horizontally the eye is on
            // the cards' left line, whether or not the strip is slid away.
            eye = CGPoint(x: Config.eyeX - Config.leftInset,
                          y: Scene.eye(from: CGPoint(x: 0, y: window.frame.minY + p.y), on: screen).y)
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        holder.bounds = CGRect(origin: .zero, size: flatSize)
        holder.position = anchor
        holder.transform = pose(scale: currentScale)
        for l in [backdrop, imageLayer, borderLayer] { l.frame = holder.bounds }
        holder.shadowPath = CGPath(roundedRect: holder.bounds, cornerWidth: Config.cornerRadius,
                                   cornerHeight: Config.cornerRadius, transform: nil)
        CATransaction.commit()
        let icon = Config.iconSize
        iconView.frame = CGRect(x: r.minX + Config.iconDX - icon / 2, y: r.minY - Config.iconDY - icon / 2,
                                width: icon, height: icon)
        titleField.sizeToFit()
        let tw = min(titleField.frame.width, r.width)
        titleField.frame = CGRect(x: r.minX + 30, y: r.minY - 18, width: max(0, tw), height: 16)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let t = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                               owner: self, userInfo: nil)
        addTrackingArea(t)
        tracking = t
    }

    /// The card's picture in its own coordinates: full width when facing the viewer, foreshortened when tilted.
    private var pictureRect: CGRect {
        let r = bounds.insetBy(dx: Config.cardPadding, dy: Config.cardPadding)
        let width = facing ? flatSize.width : flatSize.width * cos(Config.tilt)
        return CGRect(x: r.minX, y: r.minY, width: width, height: r.height)
    }

    /// The card's picture in the strip container's coordinates.
    var pictureFrame: CGRect { convert(pictureRect, to: superview) }

    /// Only the card's picture, title and icon take clicks; the padding around them lets clicks through.
    private func clickable(_ p: NSPoint) -> Bool {
        let grown = pictureRect.insetBy(dx: -12, dy: -12)
        return grown.contains(p) || iconView.frame.contains(p) || titleField.frame.contains(p)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard clickable(convert(point, from: superview)) else { return nil }
        return super.hitTest(point)
    }

    /// Whether a global screen point lies on the card's picture, title or icon.
    func takesClick(atScreen point: CGPoint) -> Bool {
        guard let window else { return false }
        return clickable(convert(window.convertPoint(fromScreen: point), from: nil))
    }

    /// Hover state driven by the strip, which knows when the pointer is over a card.
    func setHovered(_ on: Bool) {
        guard on != hovering else { return }
        hovering = on
        springPose(solid: on)
        if on { onHover?(info) }
    }

    override func mouseEntered(with event: NSEvent) { setHovered(true) }
    override func mouseExited(with event: NSEvent) { setHovered(false) }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { pressed = true; animatePose(Config.pressDuration, solid: true) }
    override func mouseUp(with event: NSEvent) {
        pressed = false
        if bounds.contains(convert(event.locationInWindow, from: nil)) {
            onClick?(info, self)
        } else {
            animatePose(Config.pressDuration, solid: hovering)
        }
    }

    /// Hover grows the card about its centre and makes the picture solid; press shrinks it a touch.
    private func animatePose(_ duration: CFTimeInterval, solid: Bool) {
        CATransaction.begin()
        CATransaction.setAnimationDuration(duration)
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
        holder.transform = pose(scale: currentScale)
        imageLayer.opacity = Float(solid ? Config.hoverWindowOpacity : Config.windowOpacity)
        CATransaction.commit()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = duration
            titleField.animator().alphaValue = hovering ? 1 : 0
        }
    }

    /// Hover growth and its undoing run on Stage Manager's hover spring.
    private func springPose(solid: Bool) {
        let from = holder.presentation()?.transform ?? holder.transform
        let to = pose(scale: currentScale)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        holder.transform = to
        CATransaction.commit()
        holder.add(Scene.springAnimation("transform", from: NSValue(caTransform3D: from), to: NSValue(caTransform3D: to),
                                         stiffness: Config.hoverStiffness, damping: Config.hoverDamping), forKey: "hover")
        let o = Float(solid ? Config.hoverWindowOpacity : Config.windowOpacity)
        let fromO = imageLayer.presentation()?.opacity ?? imageLayer.opacity
        imageLayer.opacity = o
        imageLayer.add(Scene.springAnimation("opacity", from: fromO, to: o,
                                             stiffness: Config.hoverStiffness, damping: Config.hoverDamping), forKey: "hover")
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.2
            titleField.animator().alphaValue = hovering ? 1 : 0
        }
    }

    /// Turns the card to face the viewer or back, on the strip's slide spring.
    func setFacing(_ on: Bool) {
        guard on != facing else { return }
        facing = on
        let from = holder.presentation()?.transform ?? holder.transform
        let to = pose(scale: currentScale)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        holder.transform = to
        CATransaction.commit()
        holder.add(Scene.springAnimation("transform", from: NSValue(caTransform3D: from), to: NSValue(caTransform3D: to),
                                         stiffness: Config.slideStiffness, damping: Config.slideDamping), forKey: "facing")
    }

    /// Hides the card while its window flies out of it.
    func vanish() {
        alphaValue = 0
        hovering = false
        pressed = false
    }
}

private extension Character {
    var isZeroWidth: Bool {
        unicodeScalars.allSatisfy { $0.properties.generalCategory == .format }
    }
}

// MARK: - Switch animation

/// A snapshot that grows from a card into its window, turning flat on the way.
enum Flight {
    private static var running: [NSWindow] = []

    static func run(image: CGImage, card: CardView, to window: CGRect, on screen: NSScreen, landed: @escaping () -> Void) {
        let overlay = NSWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        overlay.isOpaque = false
        overlay.backgroundColor = .clear
        overlay.hasShadow = false
        overlay.level = .floating
        overlay.ignoresMouseEvents = true
        overlay.isReleasedWhenClosed = false
        overlay.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .transient]
        let view = NSView(frame: CGRect(origin: .zero, size: screen.frame.size))
        view.wantsLayer = true
        overlay.contentView = view

        let plane = CALayer()
        plane.anchorPoint = CGPoint(x: 0, y: 0.5)
        plane.contents = image
        plane.contentsGravity = .resizeAspectFill
        plane.cornerRadius = Config.cornerRadius
        plane.masksToBounds = true
        view.layer?.addSublayer(plane)
        overlay.orderFrontRegardless()
        running.append(overlay)

        let origin = screen.frame.origin
        let startAnchor = card.globalAnchor
        let startSize = card.flatSize
        let startTilt = card.facing ? 0 : Config.tilt
        let endAnchor = CGPoint(x: window.minX, y: window.midY)
        let start = Date()

        func frame(_ p: CGFloat) {
            let anchor = CGPoint(x: startAnchor.x + (endAnchor.x - startAnchor.x) * p,
                                 y: startAnchor.y + (endAnchor.y - startAnchor.y) * p)
            let size = CGSize(width: startSize.width + (window.width - startSize.width) * p,
                              height: startSize.height + (window.height - startSize.height) * p)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            plane.bounds = CGRect(origin: .zero, size: size)
            plane.position = CGPoint(x: anchor.x - origin.x, y: anchor.y - origin.y)
            plane.transform = Scene.transform(width: size.width, tilt: startTilt * (1 - p),
                                              eye: Scene.eye(from: anchor, on: screen))
            plane.opacity = Float(Config.hoverWindowOpacity)
            CATransaction.commit()
        }
        frame(0)
        Timer.scheduledTimer(withTimeInterval: 1.0 / 120, repeats: true) { timer in
            let p = Scene.spring(Date().timeIntervalSince(start), stiffness: Config.switchStiffness)
            frame(CGFloat(min(p, 1)))
            guard p >= Config.landAt else { return }
            timer.invalidate()
            landed()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) {
                overlay.orderOut(nil)
                running.removeAll { $0 === overlay }
            }
        }
    }
}

// MARK: - Strip (one per screen)

/// Panel content that lets clicks outside the cards pass through to the windows below.
final class StripContentView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        var v: NSView? = hit
        while let cur = v {
            if cur is CardView { return hit }
            v = cur.superview
        }
        return nil
    }
}

final class Strip {
    enum Mode { case shown, hidden, peek }

    let screen: NSScreen
    let panel: NSPanel
    private let container = NSView()
    private var cards: [CGWindowID: CardView] = [:]
    /// Card order. The window you leave takes the slot of the card you clicked; any other new
    /// card goes on top.
    private var slots: [CGWindowID] = []
    private var lastFront: CGWindowID?
    private(set) var shownIDs: [CGWindowID] = []
    private(set) var mode: Mode = .shown
    private var edgeSince: Date?
    private var outsideSince: Date?
    var onClick: ((WinInfo, CardView) -> Void)?
    var onHover: ((WinInfo) -> Void)?
    /// The strip came into view (uncovered, or brought back at the screen edge).
    var onAppear: ((Strip) -> Void)?

    /// Just above the desktop icons, so every normal window covers the strip.
    static let baseLevel = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + 1)

    init(screen: NSScreen) {
        self.screen = screen
        let vf = screen.visibleFrame
        let frame = CGRect(x: vf.minX, y: vf.minY, width: Config.stripWidth, height: vf.height)
        panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = Strip.baseLevel
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        let root = StripContentView(frame: CGRect(origin: .zero, size: frame.size))
        root.wantsLayer = true
        container.frame = root.bounds
        container.wantsLayer = true
        root.addSubview(container)
        panel.contentView = root
        panel.orderFrontRegardless()
    }

    /// The area the cards occupy, in global coordinates.
    var bandRect: CGRect {
        let vf = screen.visibleFrame
        return CGRect(x: vf.minX, y: vf.minY, width: Config.bandWidth, height: vf.height)
    }

    var isShowing: Bool { mode != .hidden }

    /// Screen area covered by the visible cards; the edge peek stays while the pointer is inside it.
    private var cardsRect: CGRect {
        var rect = CGRect.null
        for card in cards.values where card.alphaValue > 0 {
            rect = rect.union(panel.convertToScreen(container.convert(card.pictureFrame, to: nil)))
        }
        return rect
    }

    func card(for id: CGWindowID) -> CardView? { cards[id] }

    private var capacity: Int {
        let n = Int((screen.visibleFrame.height - 2 * Config.capacityMargin) / Config.capacityPitch)
        return min(max(n, Config.capacityMin), Config.capacityMax)
    }

    /// `windows` are this screen's windows front to back; the frontmost one is "on stage" and has no card.
    func update(windows: [WinInfo]) {
        let byID = Dictionary(windows.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let front = windows.first?.id
        if front != lastFront {
            let leaving = lastFront.flatMap { byID[$0] != nil ? $0 : nil }
            if let front, let i = slots.firstIndex(of: front) {
                if let leaving, !slots.contains(leaving) { slots[i] = leaving } else { slots.remove(at: i) }
            } else if let leaving, !slots.contains(leaving) {
                slots.insert(leaving, at: 0)
            }
            lastFront = front
        }
        slots = slots.filter { byID[$0] != nil && $0 != front }
        for w in windows.dropFirst() where !slots.contains(w.id) { slots.append(w.id) }

        // Fit the column: at most `capacity` cards, and only as many as the height allows.
        let available = screen.visibleFrame.height - 2 * Config.capacityMargin
        var chosen: [(WinInfo, CGSize)] = []
        var total: CGFloat = 0
        for id in slots {
            guard chosen.count < capacity, let w = byID[id] else { break }
            let s = Scene.flatSize(for: w.frame.size, on: screen)
            let add = s.height + (chosen.isEmpty ? 0 : Config.gap)
            if total + add > available { break }
            total += add
            chosen.append((w, s))
        }
        slots = Array(slots.prefix(chosen.count)) + slots.dropFirst(chosen.count).filter { _ in false }

        let keep = Set(chosen.map { $0.0.id })
        for (id, card) in cards where !keep.contains(id) {
            cards[id] = nil
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = Config.fadeDuration
                card.animator().alphaValue = 0
            }, completionHandler: { card.removeFromSuperview() })
        }

        let pad = Config.cardPadding
        var top = container.bounds.midY + total / 2
        for (w, s) in chosen {
            let f = CGRect(x: Config.leftInset - pad, y: top - s.height - pad,
                           width: s.width * cos(Config.tilt) + 2 * pad, height: s.height + 2 * pad)
            top -= s.height + Config.gap
            if let card = cards[w.id] {
                card.update(w)
                card.flatSize = s
                if card.frame != f { glide(card, to: f) }
                card.needsLayout = true
            } else {
                let card = CardView(info: w)
                card.onClick = { [weak self] info, card in self?.onClick?(info, card) }
                card.onHover = { [weak self] info in self?.onHover?(info) }
                card.flatSize = s
                card.frame = f
                card.alphaValue = 0
                container.addSubview(card)
                card.needsLayout = true
                if mode == .peek { card.setFacing(true) }
                cards[w.id] = card
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = Config.fadeDuration
                    card.animator().alphaValue = 1
                }
            }
        }
        shownIDs = chosen.map { $0.0.id }
        syncMouse()
    }

    /// Moves a card to its new slot on Stage Manager's glide spring.
    private func glide(_ card: CardView, to f: CGRect) {
        guard let layer = card.layer else { card.frame = f; return }
        let from = layer.presentation()?.position ?? layer.position
        card.frame = f
        layer.add(Scene.springAnimation("position", from: NSValue(point: from), to: NSValue(point: layer.position),
                                        stiffness: Config.glideStiffness, damping: Config.glideDamping),
                  forKey: "glide")
    }

    func setImages(_ images: [CGWindowID: CGImage]) {
        for (id, card) in cards { if let img = images[id], img !== card.image { card.setImage(img) } }
    }

    /// The panel takes mouse events only over a card; everywhere else clicks reach the windows below.
    func syncMouse(_ mouse: CGPoint = NSEvent.mouseLocation) {
        let hit: CardView? = mode == .hidden ? nil : cards.values.first {
            $0.alphaValue > 0 && $0.takesClick(atScreen: mouse)
        }
        panel.ignoresMouseEvents = mode == .hidden || hit == nil
        for card in cards.values { card.setHovered(card === hit) }
    }

    func tick(mouse: CGPoint, overlapping: Bool) {
        let now = Date()
        defer { syncMouse(mouse) }
        switch mode {
        case .peek:
            let f = screen.frame
            let onEdge = mouse.y >= f.minY && mouse.y < f.maxY && mouse.x >= f.minX && mouse.x <= f.minX + Config.edgeWidth
            if onEdge || cardsRect.insetBy(dx: -6, dy: -6).contains(mouse) {
                outsideSince = nil
            } else if let s = outsideSince {
                if now.timeIntervalSince(s) >= Config.peekLinger { set(overlapping ? .hidden : .shown) }
            } else {
                outsideSince = now
            }
        case .shown:
            if overlapping { set(.hidden) }
        case .hidden:
            if !overlapping { set(.shown); return }
            let f = screen.frame
            let onEdge = mouse.y >= f.minY && mouse.y < f.maxY && mouse.x >= f.minX && mouse.x <= f.minX + Config.edgeWidth
            if onEdge && !shownIDs.isEmpty {
                if let s = edgeSince {
                    if now.timeIntervalSince(s) >= Config.edgeDwell { set(.peek) }
                } else {
                    edgeSince = now
                }
            } else {
                edgeSince = nil
            }
        }
    }

    private func set(_ m: Mode) {
        guard m != mode else { return }
        mode = m
        edgeSince = nil
        outsideSince = nil
        panel.level = m == .peek ? .floating : Strip.baseLevel
        if m != .hidden { onAppear?(self) }
        if m == .peek { panel.orderFrontRegardless() }
        for card in cards.values { card.setFacing(m == .peek) }
        defer { syncMouse() }
        guard let layer = container.layer else { return }
        let from = layer.presentation()?.position ?? layer.position
        container.setFrameOrigin(CGPoint(x: m == .hidden ? -Config.slideDistance : 0, y: 0))
        layer.add(Scene.springAnimation("position", from: NSValue(point: from), to: NSValue(point: layer.position),
                                        stiffness: Config.slideStiffness, damping: Config.slideDamping),
                  forKey: "slide")
    }

    func close() { panel.orderOut(nil) }
}

// MARK: - Controller

final class Controller {
    private var strips: [Strip] = []
    private var windows: [WinInfo] = []
    private var images: [CGWindowID: CGImage] = [:]
    private var tickCount = 0
    private var capturing = false
    private var pending: [CGWindowID] = []
    private var mouseMonitors: [Any] = []
    private var frontByStrip: [ObjectIdentifier: CGWindowID] = [:]
    private let captureQueue = DispatchQueue(label: "window-strip.capture", qos: .utility)

    func start() {
        rebuildStrips()
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                               object: nil, queue: .main) { [weak self] _ in self?.rebuildStrips() }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification,
                                                          object: nil, queue: .main) { [weak self] _ in self?.refreshList() }
        Timer.scheduledTimer(withTimeInterval: Config.tickInterval, repeats: true) { [weak self] _ in self?.tick() }
        let events: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .rightMouseDragged]
        if let m = NSEvent.addLocalMonitorForEvents(matching: events, handler: { [weak self] event in
            self?.syncMouse()
            return event
        }) { mouseMonitors.append(m) }
        if let g = NSEvent.addGlobalMonitorForEvents(matching: events, handler: { [weak self] _ in
            DispatchQueue.main.async { self?.syncMouse() }
        }) { mouseMonitors.append(g) }
        refreshList()
    }

    private func syncMouse() { strips.forEach { $0.syncMouse() } }

    private func rebuildStrips() {
        strips.forEach { $0.close() }
        strips = NSScreen.screens.map { screen in
            let s = Strip(screen: screen)
            s.onClick = { [weak self, weak s] w, card in if let s { self?.focus(w, card: card, strip: s) } }
            // Thumbnails are captured on events only, as Stage Manager does: a window leaving the
            // stage, the pointer reaching a card, the strip coming into view.
            s.onHover = { [weak self] w in self?.capture([w.id]) }
            s.onAppear = { [weak self] strip in self?.capture(strip.shownIDs) }
            return s
        }
        windows = []
        refreshList()
    }

    private func tick() {
        tickCount += 1
        if tickCount % Config.listEveryTicks == 0 { refreshList() }
        let mouse = NSEvent.mouseLocation
        for s in strips {
            let band = s.bandRect
            let covered = windows(on: s).contains { w in
                let i = w.frame.intersection(band)
                return !i.isNull && i.width > Config.overlapSlack && i.height > Config.overlapSlack
            }
            s.tick(mouse: mouse, overlapping: covered)
        }
    }

    private func refreshList() {
        let list = WindowSource.list()
        if list != windows {
            windows = list
            let live = Set(list.map { $0.id })
            for s in strips {
                let mine = windows(on: s)
                s.update(windows: mine)
                // The window that just left the stage gets a fresh picture as it becomes a card.
                let key = ObjectIdentifier(s)
                if let old = frontByStrip[key], old != mine.first?.id, live.contains(old) { capture([old]) }
                frontByStrip[key] = mine.first?.id
            }
            images = images.filter { live.contains($0.key) }
            WindowSource.forget(except: live)
            strips.forEach { $0.setImages(images) }
        }
        let missing = strips.flatMap { $0.shownIDs }.filter { images[$0] == nil }
        if !missing.isEmpty { capture(missing) }
    }

    private func windows(on strip: Strip) -> [WinInfo] {
        windows.filter { screen(of: $0) === strip.screen }
    }

    private func screen(of w: WinInfo) -> NSScreen? {
        var best: NSScreen?
        var bestArea: CGFloat = 0
        for s in NSScreen.screens {
            let i = s.frame.intersection(w.frame)
            let area = i.isNull ? 0 : i.width * i.height
            if area > bestArea { bestArea = area; best = s }
        }
        return best
    }

    private func capture(_ ids: [CGWindowID]) {
        pending += ids.filter { !pending.contains($0) }
        guard !capturing, !pending.isEmpty else { return }
        let ids = pending
        pending = []
        capturing = true
        captureQueue.async {
            var out: [CGWindowID: CGImage] = [:]
            for id in ids { if let img = Capture.image(of: id) { out[id] = img } }
            DispatchQueue.main.async {
                self.capturing = false
                let live = Set(self.windows.map { $0.id })
                for (id, img) in out where live.contains(id) { self.images[id] = img }
                self.strips.forEach { $0.setImages(self.images) }
                self.capture([])
            }
        }
    }

    /// Like Stage Manager, the window grows out of its card and is raised as the snapshot lands.
    private func focus(_ w: WinInfo, card: CardView, strip: Strip) {
        let raise = {
            Focus.raise(w)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { self.refreshList() }
        }
        guard strip.isShowing, let image = card.image else { raise(); return }
        Flight.run(image: image, card: card, to: w.frame, on: strip.screen, landed: raise)
        card.vanish()
    }
}

// MARK: - App

/// Menu bar glyph, 19 × 16 pt template image: three turned cards beside two stacked windows, the
/// small cut of the app icon. A gap cleared around the front window separates the two windows.
enum MenuBarIcon {
    static let image: NSImage = {
        let img = NSImage(size: NSSize(width: 19, height: 16), flipped: false) { _ in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            NSColor.black.set()
            for i in 0..<3 {
                let y = 1.6 + CGFloat(i) * 4.6, w: CGFloat = 4.8, h: CGFloat = 3.6, s: CGFloat = 0.6
                let p = NSBezierPath()
                p.move(to: NSPoint(x: 0.5, y: y))
                p.line(to: NSPoint(x: 0.5 + w, y: y + s))
                p.line(to: NSPoint(x: 0.5 + w, y: y + h - s))
                p.line(to: NSPoint(x: 0.5, y: y + h))
                p.close()
                p.lineJoinStyle = .round
                p.lineWidth = 0.9
                p.fill()
                p.stroke()
            }
            let back = NSRect(x: 9.0, y: 5.8, width: 9.5, height: 9.4)
            let front = NSRect(x: 6.6, y: 0.6, width: 9.6, height: 9.6)
            let gap: CGFloat = 1.2
            NSBezierPath(roundedRect: back, xRadius: 2, yRadius: 2).fill()
            ctx.saveGState()
            ctx.setBlendMode(.clear)
            NSBezierPath(roundedRect: front.insetBy(dx: -gap, dy: -gap), xRadius: 2 + gap, yRadius: 2 + gap).fill()
            ctx.restoreGState()
            NSBezierPath(roundedRect: front, xRadius: 2, yRadius: 2).fill()
            return true
        }
        img.isTemplate = true
        img.accessibilityDescription = "Window Strip"
        return img
    }()
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let controller = Controller()
    private var statusItem: NSStatusItem?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(opts)
        if !CGPreflightScreenCaptureAccess() { CGRequestScreenCaptureAccess() }

        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = MenuBarIcon.image
        let menu = NSMenu()
        menu.addItem(withTitle: "退出 Window Strip", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        item.menu = menu
        statusItem = item

        controller.start()
    }
}

let app = NSApplication.shared
#if DEMO
Demo.start()   // scripts/screenshot.sh: renders the README screenshot from made-up windows
#else
let delegate = AppDelegate()
app.delegate = delegate
#endif
app.setActivationPolicy(.accessory)
app.run()
