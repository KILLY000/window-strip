// Window Strip: a Stage Manager style strip of live window thumbnails on the
// left edge of every screen. Windows stay where they are; clicking a card
// brings that one window to the front.
import AppKit
import ApplicationServices
import QuartzCore

// MARK: - Tunables

enum Config {
    // Card look and motion: Apple's Stage Manager as measured by eugene-tea/stage-manager
    // v1.10.2 (docs/CONFIG.md). The card turn and eye distance follow the screen's visible
    // width (Scene.camera).
    static let leftInset: CGFloat = 15        // cards' left edge from the screen edge
    static let eyeX: CGFloat = 15             // the eye's horizontal position from the screen edge
    static let fullHeight: CGFloat = 161      // a window as tall as the visible screen gets a card this tall
    static let minHeight: CGFloat = 97
    static let gap: CGFloat = 29.5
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
    static let iconDX: CGFloat = 10.5         // icon centre, right of the card's left edge
    static let iconDY: CGFloat = 10.5         // ...and above the card's bottom edge
    static let hoverScale: CGFloat = 1.11
    static let hoverStiffness: CGFloat = 276, hoverDamping: CGFloat = 33.2  // critically damped, 99 % by 400 ms
    static let pressScale: CGFloat = 0.987
    static let pressDuration: CFTimeInterval = 0.1
    static let fadeDuration: TimeInterval = 0.2
    static let glassFadeDuration: TimeInterval = 0.3  // over-window cards turn solid and back (ease out)
    static let glideStiffness: CGFloat = 289, glideDamping: CGFloat = 34
    static let slideStiffness: CGFloat = 282, slideDamping: CGFloat = 33.6
    static let slideDistance: CGFloat = 286
    static let switchStiffness: Double = 289  // critically damped (damping 34), 99 % by 390 ms
    static let landAt: Double = 0.99          // animation.unpark_at: a floor; the landing also waits for 1 pt
    static let snapshotCornerRadius: CGFloat = 0
    static let flightDistance: CGFloat = 1.17  // flight eye in front of the display, in display widths
    static let flightOriginX: CGFloat = -0.08  // sideways lead scales about this x, in display widths
    static let unveilTolerance: CGFloat = 1
    static let presentationLag: TimeInterval = 0.05
    static let afterUnveil: TimeInterval = 0.02   // one frame after the raise at the unveil; the fade also waits for isFront
    static let landingFade: TimeInterval = 0.08
    static let shownMax: TimeInterval = 0.3    // the landing fade waits at most this long past the unveil for the raised window
    static let shownPoll: TimeInterval = 1.0 / 120.0  // ...checking the window list this often (reference shown_at poll)
    static let endTolerance: CGFloat = 0.1
    static let flightSamplesPerSecond: Double = 120
    static let edgeHideSidewaysTrail: CGFloat = 0.3
    static let edgeRestTolerance: CGFloat = 0.5
    static let edgePollInterval: TimeInterval = 0.03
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
    static let captureWidth: CGFloat = 640    // pixels kept per thumbnail
    static let minWindowSize = CGSize(width: 160, height: 120)
}

/// Settings kept across launches. The switch animation is on until turned off in the menu bar menu.
enum Preferences {
    private static let animateSwitchKey = "animateSwitch"

    static var animateSwitch: Bool {
        get { UserDefaults.standard.object(forKey: animateSwitchKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: animateSwitchKey) }
    }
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

    private static let verdictTTL: TimeInterval = 3

    /// True when the window server lists `id` as the frontmost on-screen window of a regular
    /// app. Reads only the window list (no Accessibility query) so the landing path can poll it;
    /// windows known to be helpers (an Electron backdrop) are skipped, so one in front of the
    /// raised window does not keep the landing fade waiting.
    static func isFront(_ id: CGWindowID) -> Bool {
        guard let raw = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                   kCGNullWindowID) as? [[String: Any]] else { return false }
        let me = ProcessInfo.processInfo.processIdentifier
        let now = Date()
        for w in raw {
            guard (w[kCGWindowLayer as String] as? Int) == 0,
                  let cid = w[kCGWindowNumber as String] as? CGWindowID,
                  let pid = w[kCGWindowOwnerPID as String] as? pid_t, pid != me,
                  (w[kCGWindowAlpha as String] as? Double ?? 1) > 0.01,
                  let boundsDict = w[kCGWindowBounds as String],
                  let r = CGRect(dictionaryRepresentation: boundsDict as! CFDictionary),
                  r.width >= Config.minWindowSize.width, r.height >= Config.minWindowSize.height,
                  isRegular(pid) else { continue }
            if cid != id, let v = verdicts[cid], !v.real, now.timeIntervalSince(v.at) < verdictTTL { continue }
            return cid == id
        }
        return false
    }

    private static var verdicts: [CGWindowID: (real: Bool, at: Date)] = [:]

    /// A window counts when Accessibility lists it as a standard window or dialog. Electron apps
    /// such as Feishu keep an untitled backdrop window the same size as the real one; it has no
    /// Accessibility entry. Negative verdicts expire so a just-opened window is checked again.
    private static func isRealWindow(_ id: CGWindowID, pid: pid_t) -> Bool {
        if let v = verdicts[id], v.real || Date().timeIntervalSince(v.at) < verdictTTL { return v.real }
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
        // Keep fresh negative verdicts: helpers (an Electron backdrop, a sheet) are never in
        // `live` (real windows only), and the raise itself reorders the list, so `forget` runs
        // right as the landing asks `isFront`; dropping them made a helper in front of the
        // raised window look like a blocker until the next verdict.
        let now = Date()
        verdicts = verdicts.filter { live.contains($0.key) || (!($0.value.real) && now.timeIntervalSince($0.value.at) < verdictTTL) }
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

    /// The switch flight takes the window's own pixels on a queue of its own (one call, 12-14 ms
    /// measured by the reference library), so waiting for a switch never slows a click.
    static let switchQueue = DispatchQueue(label: "window-strip.snapshot", qos: .userInitiated)

    private static func fullImage(of id: CGWindowID, bestResolution: Bool = false) -> CGImage? {
        if let mainConnection, let hwCapture {
            var wid = id
            // ignoreGlobalClipShape = 1 << 11; bestResolution = 1 << 8, nominalResolution = 1 << 9
            let options: UInt32 = (1 << 11) | (bestResolution ? (1 << 8) : (1 << 9))
            if let images = hwCapture(mainConnection(), &wid, 1, options)?.takeRetainedValue() as? [CGImage],
               let first = images.first { return first }
        }
        // optionIncludingWindow = 1 << 3; boundsIgnoreFraming = 1 << 0,
        // bestResolution = 1 << 3, nominalResolution = 1 << 4
        let options: UInt32 = (1 << 0) | (bestResolution ? (1 << 3) : (1 << 4))
        return createImage?(.null, 1 << 3, id, options)?.takeRetainedValue()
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

    /// The window at its own pixels for the switch flight, so the snapshot enlarged to window
    /// size stays sharp. It is held only by the running flight, never in the thumbnail cache.
    static func snapshot(of id: CGWindowID) -> CGImage? {
        guard let full = fullImage(of: id, bestResolution: true), full.width > 1, full.height > 1 else { return nil }
        return full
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
    private static let axQueue = DispatchQueue(label: "window-strip.focus.ax", qos: .userInitiated)
    private static let axTimeout: Float = 0.3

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
        if !done { NSRunningApplication(processIdentifier: w.pid)?.activate(options: []) }
        // The Accessibility query and raise are IPC round trips into the app. They run off the
        // main thread with a bounded timeout so a busy app never stalls the landing (the old
        // Flight called them on the main run loop, freezing its 120 Hz timer at the hand-over).
        axQueue.async {
            guard let ax = axWindow(for: w) else { return }
            AXUIElementSetMessagingTimeout(ax, axTimeout)
            AXUIElementPerformAction(ax, kAXRaiseAction as CFString)
        }
    }

    private static func axWindow(for w: WinInfo) -> AXUIElement? {
        let app = AXUIElementCreateApplication(w.pid)
        AXUIElementSetMessagingTimeout(app, axTimeout)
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
    /// A screen's card turn and eye distance.
    struct Camera {
        let tilt: CGFloat          // radians
        let perspective: CGFloat   // eye distance in points
    }

    /// Apple's turn and eye distance for a screen whose visible frame is `visibleWidth` wide:
    /// straight between the two measured displays (1800 pt: 44.2°, 1346 pt; 2560 pt: 47.9°,
    /// 2260 pt), held at the nearer one outside them (eugene-tea/stage-manager v1.10.2,
    /// src/engine/perspective.rs).
    static func camera(forVisibleWidth visibleWidth: CGFloat) -> Camera {
        let low = (width: CGFloat(1800), tilt: CGFloat(44.2), eye: CGFloat(1346))
        let high = (width: CGFloat(2560), tilt: CGFloat(47.9), eye: CGFloat(2260))
        let u = visibleWidth.isFinite ? min(max((visibleWidth - low.width) / (high.width - low.width), 0), 1) : 1
        let distance = low.eye + (high.eye - low.eye) * u
        return Camera(tilt: (low.tilt + (high.tilt - low.tilt) * u) * .pi / 180, perspective: distance)
    }

    /// Transform for a layer whose anchor is the middle of its left edge.
    /// `eye`: the eye relative to that anchor. `perspective`: eye distance in points.
    /// `scale` grows the plane about its own centre.
    static func transform(width: CGFloat, tilt: CGFloat, eye: CGPoint, perspective: CGFloat, scale: CGFloat = 1) -> CATransform3D {
        var t = CATransform3DMakeTranslation(-width / 2, 0, 0)
        t = CATransform3DConcat(t, CATransform3DMakeScale(scale, scale, 1))
        t = CATransform3DConcat(t, CATransform3DMakeTranslation(width / 2, 0, 0))
        t = CATransform3DConcat(t, CATransform3DMakeRotation(tilt, 0, 1, 0))
        t = CATransform3DConcat(t, CATransform3DMakeTranslation(-eye.x, -eye.y, 0))
        var p = CATransform3DIdentity
        p.m34 = -1 / perspective
        t = CATransform3DConcat(t, p)
        return CATransform3DConcat(t, CATransform3DMakeTranslation(eye.x, eye.y, 0))
    }

    /// Eye relative to a point given in global coordinates: `eyeX` right of the visible
    /// frame's left edge, at the display's vertical middle.
    static func eye(from anchor: CGPoint, on screen: NSScreen) -> CGPoint {
        CGPoint(x: screen.visibleFrame.minX + Config.eyeX - anchor.x, y: screen.frame.midY - anchor.y)
    }

    /// A window's card before the turn: every window at the same scale, at least `minHeight`
    /// tall, at most as wide as a card of the whole screen.
    static func flatSize(for size: CGSize, on screen: NSScreen) -> CGSize {
        let vf = screen.visibleFrame
        let k = Config.fullHeight / vf.height
        var w = size.width * k, h = size.height * k
        if h < Config.minHeight { w *= Config.minHeight / h; h = Config.minHeight }
        let maxW = vf.width * k
        if w > maxW { h *= maxW / w; w = maxW }
        return CGSize(width: w, height: h)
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

// MARK: - Motion math (Stage Manager's measured flight path and edge-reveal pose, after eugene-tea/stage-manager)

/// A perspective whose eye sits `distance` points in front of the screen at `at`, in the
/// same coordinates as the planes drawn through it.
struct Eye: Equatable {
    var at: CGPoint
    var distance: CGFloat
}

/// A turned rectangle as drawn on the screen: its left edge's x and y range, its right edge's
/// x and y range (the vertical sides stay upright for a turn about a vertical axis).
struct DrawnTrapezoid: Equatable {
    var left: CGFloat, leftMinY: CGFloat, leftMaxY: CGFloat
    var right: CGFloat, rightMinY: CGFloat, rightMaxY: CGFloat

    var bounds: CGRect {
        let x0 = min(left, right), x1 = max(left, right)
        let y0 = min(leftMinY, rightMinY), y1 = max(leftMaxY, rightMaxY)
        return CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
    }
}

/// A picture's plane turned about its left edge (radians, the right side away), seen through an eye.
struct Plane: Equatable {
    var leftMid: CGPoint
    var size: CGSize
    var tilt: CGFloat
    var corner: CGFloat

    func drawn(_ eye: Eye) -> DrawnTrapezoid {
        let d = max(eye.distance, 1)
        let f = d / max(d + size.width * sin(tilt), 1)
        let far = leftMid.x + size.width * cos(tilt)
        let rx = eye.at.x + (far - eye.at.x) * f
        let y0 = leftMid.y - size.height / 2, y1 = leftMid.y + size.height / 2
        let ry0 = eye.at.y + (y0 - eye.at.y) * f, ry1 = eye.at.y + (y1 - eye.at.y) * f
        return DrawnTrapezoid(left: leftMid.x, leftMinY: min(y0, y1), leftMaxY: max(y0, y1),
                              right: rx, rightMinY: min(ry0, ry1), rightMaxY: max(ry0, ry1))
    }

    static func fromDrawn(_ d: DrawnTrapezoid, eye: Eye, corner: CGFloat) -> Plane {
        let dist = max(eye.distance, 1)
        let hl = max(d.leftMaxY - d.leftMinY, 1e-9)
        let hr = max(d.rightMaxY - d.rightMinY, 1e-9)
        let f = max(hr / hl, 1e-9)
        let wSin = dist * (1 / f - 1)
        let wCos = eye.at.x + (d.right - eye.at.x) / f - d.left
        return Plane(leftMid: CGPoint(x: d.left, y: (d.leftMinY + d.leftMaxY) / 2),
                     size: CGSize(width: hypot(wSin, wCos), height: hl),
                     tilt: atan2(wSin, wCos), corner: corner)
    }

    /// The pose that draws the same through `flight`'s eye as this plane does through `strip`'s.
    func pose(_ strip: Eye, _ flight: Eye) -> Pose {
        var p = Pose.fromDrawn(drawn(strip), eye: flight, corner: 0)
        p.corner = corner * p.size.height / max(size.height, 1e-9)
        return p
    }

    func shifted(dx: CGFloat, dy: CGFloat) -> Plane {
        Plane(leftMid: CGPoint(x: leftMid.x + dx, y: leftMid.y + dy), size: size, tilt: tilt, corner: corner)
    }
}

/// A snapshot's pose in flight: a flat rectangle turned about its vertical middle line.
struct Pose: Equatable {
    var middle: CGPoint
    var size: CGSize
    var tilt: CGFloat
    var corner: CGFloat

    func drawn(_ eye: Eye) -> DrawnTrapezoid {
        let d = max(eye.distance, 1)
        let half = size.width / 2
        func side(_ u: CGFloat) -> (x: CGFloat, y0: CGFloat, y1: CGFloat) {
            let s = d / max(d + u * sin(tilt), 1)
            let x = eye.at.x + (middle.x + u * cos(tilt) - eye.at.x) * s
            let a = eye.at.y + (middle.y - size.height / 2 - eye.at.y) * s
            let b = eye.at.y + (middle.y + size.height / 2 - eye.at.y) * s
            return (x, min(a, b), max(a, b))
        }
        let l = side(-half), r = side(half)
        return DrawnTrapezoid(left: l.x, leftMinY: l.y0, leftMaxY: l.y1,
                              right: r.x, rightMinY: r.y0, rightMaxY: r.y1)
    }

    static func fromDrawn(_ d: DrawnTrapezoid, eye: Eye, corner: CGFloat) -> Pose {
        let dist = max(eye.distance, 1)
        let hl = max(d.leftMaxY - d.leftMinY, 1e-9)
        let hr = max(d.rightMaxY - d.rightMinY, 1e-9)
        let depth = dist * (hl - hr) / max(hl + hr, 1e-9)
        let sl = dist / max(dist - depth, 1)
        let sr = dist / max(dist + depth, 1)
        let left = eye.at.x + (d.left - eye.at.x) / sl
        let right = eye.at.x + (d.right - eye.at.x) / sr
        let across = (right - left) / 2
        let midLeftY = (d.leftMinY + d.leftMaxY) / 2
        return Pose(middle: CGPoint(x: (left + right) / 2, y: eye.at.y + (midLeftY - eye.at.y) / sl),
                    size: CGSize(width: 2 * hypot(depth, across), height: hl / sl),
                    tilt: atan2(depth, across), corner: corner)
    }

    /// The left-edge plane that `strip`'s eye draws as `flight`'s eye draws this pose.
    func plane(_ flight: Eye, _ strip: Eye) -> Plane {
        var p = Plane.fromDrawn(drawn(flight), eye: strip, corner: 0)
        p.corner = corner * p.size.height / max(size.height, 1e-9)
        return p
    }
}

/// A snapshot flying from one pose to another on a spring: size, turn, height and corner on
/// the spring, the sideways place ahead toward the window by k · p(1 − p).
struct Path {
    var from: Pose
    var to: Pose
    var originX: CGFloat

    /// The k of `p + k · p (1 − p)`: Apple scales the sideways place about `originX` while the
    /// place it is scaled from moves on the spring, kept within 0...1 (never past the window).
    var sidewaysLead: CGFloat {
        let s = from.size.height / max(to.size.height, 1e-9)
        let span = to.middle.x - from.middle.x
        if s <= 0 || abs(span) < 1 { return 0 }
        let scaledOut = originX + (from.middle.x - originX) / s
        return min(max((1 - s) * (scaledOut - to.middle.x) / span, 0), 1)
    }

    func at(_ p: CGFloat) -> Pose {
        func lerp(_ a: CGFloat, _ b: CGFloat, _ u: CGFloat) -> CGFloat { a + (b - a) * u }
        let side = p + sidewaysLead * p * (1 - p)
        return Pose(middle: CGPoint(x: lerp(from.middle.x, to.middle.x, side), y: lerp(from.middle.y, to.middle.y, p)),
                    size: CGSize(width: lerp(from.size.width, to.size.width, p), height: lerp(from.size.height, to.size.height, p)),
                    tilt: lerp(from.tilt, to.tilt, p),
                    corner: lerp(from.corner, to.corner, p))
    }
}

/// The eyes and sideways origin a screen's cards and flights are drawn through, in a view
/// whose origin lies at `origin` on `screen`. The strip's eye sits at the screen's camera
/// (`Scene.camera`), `eyeX` right of the visible frame's left edge and at the display's
/// vertical middle; the flight's eye is at the display's middle.
struct ScreenSpace {
    var stripEye: Eye
    var flightEye: Eye
    var originX: CGFloat
    var camera: Scene.Camera

    static func of(_ screen: NSScreen, origin: CGPoint) -> ScreenSpace {
        let frame = screen.frame
        let visible = screen.visibleFrame
        let left = frame.minX - origin.x
        let middleY = frame.midY - origin.y
        let width = frame.width
        let camera = Scene.camera(forVisibleWidth: visible.width)
        return ScreenSpace(
            stripEye: Eye(at: CGPoint(x: visible.minX + Config.eyeX - origin.x, y: middleY), distance: camera.perspective),
            flightEye: Eye(at: CGPoint(x: left + width / 2, y: middleY), distance: Config.flightDistance * width),
            originX: left + Config.flightOriginX * width,
            camera: camera)
    }
}

extension Scene {
    /// The transform that draws a layer laid out at `baseSize` (anchor at its left-middle,
    /// bounds origin 0) as `target`'s plane, seen from `eyeRel` (the eye relative to that anchor).
    static func planeTransform(baseSize: CGSize, target: Plane, anchor: CGPoint, eyeRel: CGPoint, perspective: CGFloat) -> CATransform3D {
        let sx = target.size.width / max(baseSize.width, 1e-9)
        let sy = target.size.height / max(baseSize.height, 1e-9)
        let shift = CGPoint(x: target.leftMid.x - anchor.x, y: target.leftMid.y - anchor.y)
        var t = CATransform3DMakeScale(sx, sy, 1)
        t = CATransform3DConcat(t, CATransform3DMakeRotation(target.tilt, 0, 1, 0))
        t = CATransform3DConcat(t, CATransform3DMakeTranslation(shift.x, shift.y, 0))
        t = CATransform3DConcat(t, CATransform3DMakeTranslation(-eyeRel.x, -eyeRel.y, 0))
        var p = CATransform3DIdentity
        p.m34 = -1 / max(perspective, 1)
        t = CATransform3DConcat(t, p)
        return CATransform3DConcat(t, CATransform3DMakeTranslation(eyeRel.x, eyeRel.y, 0))
    }

    /// Applies a 4×4 transform with its perspective divide to a point (z = 0).
    static func project(_ t: CATransform3D, _ p: CGPoint) -> CGPoint {
        let w = t.m14 * p.x + t.m24 * p.y + t.m44
        return CGPoint(x: (t.m11 * p.x + t.m21 * p.y + t.m41) / w,
                       y: (t.m12 * p.x + t.m22 * p.y + t.m42) / w)
    }

    /// When the spring first covers `fraction` of the way (seconds).
    static func timeToProgress(_ fraction: Double, stiffness: Double) -> Double {
        var t = 0.0
        while t < 10 {
            if spring(t, stiffness: stiffness) >= fraction { return t }
            t += 0.001
        }
        return 10
    }

    /// When the spring stays within `tolerance` of its target for good (seconds).
    static func settleTime(_ tolerance: Double, stiffness: Double) -> Double {
        var lastOut = 0.0, t = 0.0
        while t < 10 {
            if abs(1 - spring(t, stiffness: stiffness)) > tolerance { lastOut = t }
            t += 0.001
        }
        return min(lastOut + 0.001, 10)
    }

    /// How long a spring animation of `travel` points runs: until it stays within
    /// `Config.endTolerance` of its end, so it comes to rest on the curve.
    static func springDuration(travel: CGFloat, stiffness: Double) -> Double {
        let d = Double(travel)
        if d <= Double(Config.endTolerance) { return 0.001 }
        return settleTime(Double(Config.endTolerance) / min(d, 5000), stiffness: stiffness)
    }

    /// When an incoming window takes its place behind its growing snapshot: within
    /// `Config.unveilTolerance` of its window on every edge (by the farthest edge's travel),
    /// not before `unparkAt` of the way, plus the presentation lag.
    static func unveilTime(travel: CGFloat, stiffness: Double, unparkAt: Double) -> Double {
        let floor = timeToProgress(unparkAt, stiffness: stiffness)
        let near = Double(travel) > Double(Config.unveilTolerance)
            ? settleTime(Double(Config.unveilTolerance) / min(Double(travel), 5000), stiffness: stiffness) : 0
        return max(floor, near) + Config.presentationLag
    }

    /// Edge reveal hide: the pose of a revealed card's window as it turns back on the slide's
    /// spring, from the flat card to the turned card off the screen, both seen through the
    /// flight's eye; its sideways place trails the spring by `edgeHideSidewaysTrail` of p(1-p).
    static func hidePose(flat: Pose, turned: Pose, p: CGFloat) -> Pose {
        func lerp(_ a: CGFloat, _ b: CGFloat, _ u: CGFloat) -> CGFloat { a + (b - a) * u }
        let side = p - Config.edgeHideSidewaysTrail * p * (1 - p)
        return Pose(middle: CGPoint(x: lerp(flat.middle.x, turned.middle.x, side), y: lerp(flat.middle.y, turned.middle.y, p)),
                    size: CGSize(width: lerp(flat.size.width, turned.size.width, p), height: lerp(flat.size.height, turned.size.height, p)),
                    tilt: lerp(flat.tilt, turned.tilt, p),
                    corner: lerp(flat.corner, turned.corner, p))
    }

    static func hidePlane(flat: Plane, turned: Plane, strip: Eye, flight: Eye, p: CGFloat) -> Plane {
        if p <= 0 { return flat }
        if p >= 1 { return turned }
        let pose = hidePose(flat: flat.pose(strip, flight), turned: turned.pose(strip, flight), p: p)
        var plane = pose.plane(flight, strip)
        plane.corner = flat.corner + (turned.corner - flat.corner) * p
        return plane
    }

    /// Keyframes (fraction of `duration`, plane in the card's own slid coordinates) drawing a
    /// revealed card turning back while the strip slides from `fromDX` to `toDX` on the
    /// slide's spring. `base` is the card's flat plane at rest, unslid.
    static func hideKeyframes(base: Plane, tilt: CGFloat, fromDX: CGFloat, toDX: CGFloat,
                              strip: Eye, flight: Eye, stiffness: Double, duration: CFTimeInterval) -> [(CGFloat, Plane)] {
        let flat = Plane(leftMid: base.leftMid, size: base.size, tilt: 0, corner: base.corner).shifted(dx: fromDX, dy: 0)
        let turned = Plane(leftMid: base.leftMid, size: base.size, tilt: tilt, corner: base.corner).shifted(dx: toDX, dy: 0)
        let d = max(duration, 0)
        let n = max(1, min(2400, Int(ceil(d * Config.flightSamplesPerSecond))))
        var keys: [(CGFloat, Plane)] = []
        keys.reserveCapacity(n + 1)
        for i in 0...n {
            let f = CGFloat(i) / CGFloat(n)
            if i == n {
                keys.append((f, Plane(leftMid: base.leftMid, size: base.size, tilt: tilt, corner: base.corner)))
            } else {
                let p = CGFloat(spring(Double(f) * d, stiffness: stiffness))
                let dx = fromDX + (toDX - fromDX) * p
                keys.append((f, hidePlane(flat: flat, turned: turned, strip: strip, flight: flight, p: p).shifted(dx: -dx, dy: 0)))
            }
        }
        return keys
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
    private var overWindows = false
    private var tracking: NSTrackingArea?
    private(set) var image: CGImage?
    private var eye = CGPoint.zero
    private(set) var camera = Scene.camera(forVisibleWidth: 2560)
    /// The card's scale at the click, for the snapshot that grows out of it.
    private(set) var flightScale: CGFloat = 1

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
        shadow.shadowBlurRadius = 2
        shadow.shadowOffset = NSSize(width: 0, height: -1)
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
        Scene.transform(width: flatSize.width, tilt: facing ? 0 : camera.tilt, eye: eye,
                        perspective: camera.perspective, scale: scale)
    }
    private var currentScale: CGFloat { pressed ? Config.pressScale : hovering ? Config.hoverScale : 1 }

    /// The picture's opacity as the card draws it now: solid while hovered or while the strip
    /// shows over a window, the glass otherwise.
    private var pictureOpacity: Float {
        hovering || overWindows ? Float(Config.hoverWindowOpacity) : Float(Config.windowOpacity)
    }
    var drawnPictureOpacity: Float { imageLayer.presentation()?.opacity ?? imageLayer.opacity }

    /// The card's picture as drawn (turned or flat, at `scale`), in global screen coordinates.
    func drawnTrapezoid(scale: CGFloat) -> DrawnTrapezoid {
        let w = flatSize.width, h = flatSize.height
        let t = Scene.transform(width: w, tilt: facing ? 0 : camera.tilt, eye: eye,
                                perspective: camera.perspective, scale: scale)
        let anchor = globalAnchor
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            let p = Scene.project(t, CGPoint(x: x, y: y))
            return CGPoint(x: anchor.x + p.x, y: anchor.y + p.y)
        }
        let a = point(0, -h / 2), b = point(w, -h / 2), c = point(0, h / 2), d = point(w, h / 2)
        return DrawnTrapezoid(left: a.x, leftMinY: min(a.y, c.y), leftMaxY: max(a.y, c.y),
                              right: b.x, rightMinY: min(b.y, d.y), rightMaxY: max(b.y, d.y))
    }

    override func layout() {
        super.layout()
        let r = bounds.insetBy(dx: Config.cardPadding, dy: Config.cardPadding)
        let anchor = CGPoint(x: r.minX, y: r.midY)
        if let window, let screen = window.screen {
            let p = convert(anchor, to: nil)
            camera = Scene.camera(forVisibleWidth: screen.visibleFrame.width)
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
        iconView.frame = CGRect(x: r.minX + Config.iconDX - icon / 2, y: r.minY + Config.iconDY - icon / 2,
                                width: icon, height: icon)
        titleField.sizeToFit()
        let titleX = r.minX + Config.iconDX + icon / 2 + 4
        let tw = min(titleField.frame.width, r.width)
        titleField.frame = CGRect(x: titleX, y: r.minY + 2 - 15, width: max(0, tw), height: 15)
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
        let width = facing ? flatSize.width : flatSize.width * cos(camera.tilt)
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
        springPose()
        if on { onHover?(info) }
    }

    /// The strip shows over a window (`on`) or back over the desktop: the picture turns solid
    /// or eases back to the glass on the 300 ms glass fade while the strip is in view.
    func setOverWindows(_ on: Bool, animated: Bool) {
        guard on != overWindows else { return }
        overWindows = on
        let to = pictureOpacity
        let from = imageLayer.presentation()?.opacity ?? imageLayer.opacity
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        imageLayer.removeAnimation(forKey: "hover")
        imageLayer.opacity = to
        CATransaction.commit()
        guard animated, abs(from - to) > 0.001 else { return }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = from
        fade.toValue = to
        fade.duration = Config.glassFadeDuration
        fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
        imageLayer.add(fade, forKey: "glass")
    }

    override func mouseEntered(with event: NSEvent) { setHovered(true) }
    override func mouseExited(with event: NSEvent) { setHovered(false) }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { pressed = true; animatePose(Config.pressDuration) }
    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) {
            // The snapshot grows from the pressed card as it is drawn, as Apple's does.
            flightScale = currentScale
            pressed = false
            onClick?(info, self)
        } else {
            // Letting go without a click returns to the hover size on the hover's spring.
            pressed = false
            springPose()
        }
    }

    /// Press shrinks the card a touch, eased out over `pressDuration`.
    private func animatePose(_ duration: CFTimeInterval) {
        CATransaction.begin()
        CATransaction.setAnimationDuration(duration)
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
        holder.transform = pose(scale: currentScale)
        imageLayer.opacity = pictureOpacity
        CATransaction.commit()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = duration
            titleField.animator().alphaValue = hovering ? 1 : 0
        }
    }

    /// Hover growth and its undoing run on Stage Manager's hover spring, the picture turning
    /// solid and back on the same curve.
    private func springPose() {
        let to = pose(scale: currentScale)
        // A holder not laid out yet still has the identity transform (flat): it has no turned
        // pose to leave from, so it snaps to the target instead of springing from flat.
        let laidOut = holder.bounds.width > 0 && holder.bounds.height > 0
        let from = laidOut ? (holder.presentation()?.transform ?? holder.transform) : to
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        holder.removeAnimation(forKey: "hover")
        holder.transform = to
        CATransaction.commit()
        if laidOut {
            holder.add(Scene.springAnimation("transform", from: NSValue(caTransform3D: from), to: NSValue(caTransform3D: to),
                                             stiffness: Config.hoverStiffness, damping: Config.hoverDamping), forKey: "hover")
        }
        let o = pictureOpacity
        let fromO = imageLayer.presentation()?.opacity ?? imageLayer.opacity
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        imageLayer.removeAnimation(forKey: "glass")
        imageLayer.opacity = o
        CATransaction.commit()
        if abs(fromO - o) > 0.001 {
            imageLayer.add(Scene.springAnimation("opacity", from: fromO, to: o,
                                                 stiffness: Config.hoverStiffness, damping: Config.hoverDamping), forKey: "hover")
        } else {
            imageLayer.removeAnimation(forKey: "hover")
        }
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.2
            titleField.animator().alphaValue = hovering ? 1 : 0
        }
    }

    /// Turns a card flat at once while the strip is still off the screen, ready for the edge reveal.
    func snapFlat() {
        facing = true
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        holder.removeAnimation(forKey: "facing")
        holder.removeAnimation(forKey: "hide")
        holder.transform = pose(scale: currentScale)
        CATransaction.commit()
    }

    /// Turns the card to face the viewer or back in place, on the strip's slide spring (a
    /// revealed strip whose window uncovers it); hiding from the edge uses `hideTurningBack`.
    func setFacing(_ on: Bool) {
        guard on != facing else { return }
        facing = on
        let from = holder.presentation()?.transform ?? holder.transform
        let to = pose(scale: currentScale)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        holder.removeAnimation(forKey: "hide")
        holder.transform = to
        CATransaction.commit()
        holder.add(Scene.springAnimation("transform", from: NSValue(caTransform3D: from), to: NSValue(caTransform3D: to),
                                         stiffness: Config.slideStiffness, damping: Config.slideDamping), forKey: "facing")
    }

    /// Hides a revealed card: its window's pose, seen through the flight's eye, turns from the
    /// flat card to the turned card off the screen on the slide's spring, its sideways place
    /// trailing the spring (Stage Manager's measured edge hide).
    func hideTurningBack(space: ScreenSpace, fromDX: CGFloat, toDX: CGFloat, duration: CFTimeInterval) {
        guard facing else { return }
        let anchor = CGPoint(x: frame.minX + Config.cardPadding, y: frame.midY)
        let base = Plane(leftMid: anchor, size: flatSize, tilt: 0, corner: Config.cornerRadius)
        let keys = Scene.hideKeyframes(base: base, tilt: space.camera.tilt, fromDX: fromDX, toDX: toDX,
                                       strip: space.stripEye, flight: space.flightEye,
                                       stiffness: Double(Config.slideStiffness), duration: duration)
        let eyeRel = CGPoint(x: space.stripEye.at.x - anchor.x, y: space.stripEye.at.y - anchor.y)
        let values = keys.map { key -> NSValue in
            NSValue(caTransform3D: Scene.planeTransform(baseSize: flatSize, target: key.1, anchor: anchor,
                                                        eyeRel: eyeRel, perspective: space.stripEye.distance))
        }
        let times = keys.map { NSNumber(value: Double($0.0)) }
        facing = false
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        holder.removeAnimation(forKey: "facing")
        holder.removeAnimation(forKey: "hide")
        holder.removeAnimation(forKey: "hover")
        holder.transform = pose(scale: 1)
        CATransaction.commit()
        let anim = CAKeyframeAnimation(keyPath: "transform")
        anim.values = values
        anim.keyTimes = times
        anim.duration = duration
        holder.add(anim, forKey: "hide")
    }

    /// Hides the card while its window flies out of it.
    func vanish() {
        alphaValue = 0
        hovering = false
        pressed = false
    }

    /// Shows the card again after a flight that never landed (the click went elsewhere).
    func restore() {
        alphaValue = 1
        springPose()
    }
}

private extension Character {
    var isZeroWidth: Bool {
        unicodeScalars.allSatisfy { $0.properties.generalCategory == .format }
    }
}

// MARK: - Switch animation

/// A snapshot that grows from a card into its window along Stage Manager's measured path:
/// a flat plane turned about its vertical middle, seen from the flight's eye in front of the
/// display's middle, its size, turn, height and corner on the switch spring and its sideways
/// place ahead toward the window; the window takes its place behind it when it is within a
/// point, and the snapshot stays over the window until the window server lists it in front,
/// then fades out. A left click on the flying snapshot lands the window at once.
enum Flight {
    /// One running flight: its overlay, the moving plane and the landing state. Only one flies
    /// at a time: a new switch or a click that went elsewhere ends the one running.
    final class Run {
        let overlay: NSWindow
        let view: NSView
        let plane: CALayer
        let target: WinInfo
        let origin: CGPoint
        let duration: CFTimeInterval
        let path: Path
        let flightEye: Eye
        let endPose: Pose
        let landed: () -> Void
        let cancelled: () -> Void
        var started: CFTimeInterval = 0
        var unveilAt: CFTimeInterval = 0
        private(set) var landedOnce = false
        private(set) var fading = false
        private(set) var finished = false
        private var token = 0
        private var fadeAt: CFTimeInterval = 0
        private var fadeDeadline: CFTimeInterval = 0

        init(overlay: NSWindow, view: NSView, plane: CALayer, target: WinInfo, origin: CGPoint,
             duration: CFTimeInterval, path: Path, flightEye: Eye, endPose: Pose,
             landed: @escaping () -> Void, cancelled: @escaping () -> Void) {
            self.overlay = overlay
            self.view = view
            self.plane = plane
            self.target = target
            self.origin = origin
            self.duration = duration
            self.path = path
            self.flightEye = flightEye
            self.endPose = endPose
            self.landed = landed
            self.cancelled = cancelled
        }

        /// The snapshot as drawn at `now`, in global AppKit coordinates.
        func drawnRect(at now: CFTimeInterval) -> CGRect {
            let t = min(max(now - started, 0), duration)
            let pose = path.at(CGFloat(Scene.spring(t, stiffness: Config.switchStiffness)))
            return pose.drawn(flightEye).bounds.offsetBy(dx: origin.x, dy: origin.y)
        }

        /// The unveil timer: raises the window behind the snapshot, then fades once the window
        /// server lists it in front (`afterUnveil` at the least, `shownMax` at the most).
        func unveil() {
            guard !finished, !fading, !landedOnce else { return }
            raiseOnce()
            fadeAt = unveilAt + Config.afterUnveil
            fadeDeadline = unveilAt + Config.shownMax
            fadeWhenShown()
        }

        /// A left press at `point` (global AppKit coordinates): true when the press is
        /// swallowed. On the flying snapshot (or once its unveil time has come) the window
        /// lands now; anywhere else the flight ends and the press goes on. After the unveil
        /// the window was raised and takes the press itself.
        func click(at point: CGPoint) -> Bool {
            guard !finished, !fading, !landedOnce else { return false }
            let now = CACurrentMediaTime()
            if now >= unveilAt || drawnRect(at: now).insetBy(dx: -1, dy: -1).contains(point) {
                landNow()
                return true
            }
            cancel()
            return false
        }

        /// The snapshot ends where it was headed, the window is raised now, and the fade
        /// starts as soon as the window server lists the window in front.
        private func landNow() {
            guard !finished, !fading else { return }
            token += 1
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            plane.removeAllAnimations()
            plane.position = endPose.middle
            plane.bounds = CGRect(origin: .zero, size: endPose.size)
            plane.transform = CATransform3DMakeRotation(endPose.tilt, 0, 1, 0)
            plane.cornerRadius = endPose.corner
            plane.opacity = 1
            view.layer?.removeAllAnimations()
            view.layer?.opacity = 1
            CATransaction.commit()
            raiseOnce()
            let now = CACurrentMediaTime()
            fadeAt = now
            fadeDeadline = now + Config.shownMax
            fadeWhenShown()
        }

        private func raiseOnce() {
            guard !landedOnce else { return }
            landedOnce = true
            landed()
        }

        private func fadeWhenShown() {
            guard !finished, !fading else { return }
            let now = CACurrentMediaTime()
            if now >= fadeAt && (WindowSource.isFront(target.id) || now >= fadeDeadline) {
                beginFade()
                return
            }
            let wait = now < fadeAt ? fadeAt - now : Config.shownPoll
            let t = token
            DispatchQueue.main.asyncAfter(deadline: .now() + max(0.001, wait)) { [weak self] in
                guard let self, self.token == t else { return }
                self.fadeWhenShown()
            }
        }

        private func beginFade() {
            guard !finished, !fading else { return }
            fading = true
            Flight.tap.flightStopped()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            view.layer?.opacity = 0
            if let layer = view.layer {
                let fade = CABasicAnimation(keyPath: "opacity")
                fade.fromValue = Float(1)
                fade.toValue = Float(0)
                fade.duration = Config.landingFade
                layer.add(fade, forKey: "landingFade")
            }
            CATransaction.commit()
            let t = token
            DispatchQueue.main.asyncAfter(deadline: .now() + Config.landingFade + 0.01) { [weak self] in
                guard let self, self.token == t, !self.finished else { return }
                self.finish()
            }
        }

        private func finish() {
            guard !finished else { return }
            finished = true
            token += 1
            overlay.orderOut(nil)
            Flight.release(self)
        }

        /// Ends the flight without landing the window: the snapshot goes at once and the card
        /// comes back (unless the window was raised already).
        func cancel() {
            guard !finished else { return }
            finished = true
            token += 1
            overlay.orderOut(nil)
            Flight.release(self, cancelled: !landedOnce)
        }
    }

    private(set) static var active: Run?
    static let tap = FlightTap()

    private static func release(_ run: Run, cancelled: Bool = false) {
        if active === run { active = nil }
        tap.flightStopped()
        if cancelled { run.cancelled() }
    }

    static func run(image: CGImage, card: CardView, to target: WinInfo, on screen: NSScreen,
                    landed: @escaping () -> Void, cancelled: @escaping () -> Void) {
        active?.cancel()
        let window = target.frame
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

        let size = screen.frame.size
        let origin = screen.frame.origin
        let space = ScreenSpace.of(screen, origin: origin)
        let stripEye = space.stripEye, flightEye = space.flightEye

        // The card as drawn, seen through the flight's eye: the snapshot leaves the card with
        // no change on screen.
        let drawnGlobal = card.drawnTrapezoid(scale: card.flightScale)
        let drawn = DrawnTrapezoid(left: drawnGlobal.left - origin.x, leftMinY: drawnGlobal.leftMinY - origin.y,
                                   leftMaxY: drawnGlobal.leftMaxY - origin.y,
                                   right: drawnGlobal.right - origin.x, rightMinY: drawnGlobal.rightMinY - origin.y,
                                   rightMaxY: drawnGlobal.rightMaxY - origin.y)
        let startPlane = Plane.fromDrawn(drawn, eye: stripEye, corner: Config.cornerRadius)
        let startPose = startPlane.pose(stripEye, flightEye)
        let windowLocal = CGRect(x: window.minX - origin.x, y: window.minY - origin.y,
                                 width: window.width, height: window.height)
        let endPose = Pose(middle: CGPoint(x: windowLocal.midX, y: windowLocal.midY),
                           size: windowLocal.size, tilt: 0, corner: Config.snapshotCornerRadius)
        let path = Path(from: startPose, to: endPose, originX: space.originX)

        func travel(_ a: CGRect, _ b: CGRect) -> CGFloat {
            max(max(abs(a.minX - b.minX), abs(a.minY - b.minY)), max(abs(a.maxX - b.maxX), abs(a.maxY - b.maxY)))
        }
        let startRect = CGRect(x: startPlane.leftMid.x, y: startPlane.leftMid.y - startPlane.size.height / 2,
                               width: startPlane.size.width, height: startPlane.size.height)
        let duration = Scene.springDuration(travel: travel(startRect, windowLocal), stiffness: Config.switchStiffness)
        let unveil = Scene.unveilTime(travel: travel(drawn.bounds, windowLocal),
                                      stiffness: Config.switchStiffness, unparkAt: Config.landAt)

        // The flight's eye and the plane turning about its middle inside its perspective.
        let depth = CALayer()
        depth.bounds = CGRect(origin: .zero, size: size)
        depth.anchorPoint = CGPoint(x: flightEye.at.x / max(size.width, 1), y: flightEye.at.y / max(size.height, 1))
        depth.position = flightEye.at
        var perspective = CATransform3DIdentity
        perspective.m34 = -1 / max(flightEye.distance, 1)
        depth.sublayerTransform = perspective
        view.layer?.addSublayer(depth)

        let plane = CALayer()
        plane.anchorPoint = CGPoint(x: 0.5, y: 0.5)
        plane.bounds = CGRect(origin: .zero, size: endPose.size)
        plane.position = endPose.middle
        plane.transform = CATransform3DMakeRotation(endPose.tilt, 0, 1, 0)
        plane.cornerRadius = endPose.corner
        plane.masksToBounds = true
        plane.contentsGravity = .resize
        plane.contents = image
        plane.contentsScale = screen.backingScaleFactor
        depth.addSublayer(plane)

        let flight = Run(overlay: overlay, view: view, plane: plane, target: target, origin: origin,
                         duration: duration, path: path, flightEye: flightEye, endPose: endPose,
                         landed: landed, cancelled: cancelled)

        // The 640 px thumbnail fits the card and the first frames; the window's own pixels
        // replace it as soon as the capture returns (one call on another queue, so the click
        // never waits), and the snapshot is never the thumbnail enlarged over the window. Only
        // the running flight holds the full image; the thumbnail cache keeps its 640 px ones.
        Capture.switchQueue.async {
            let full = Capture.snapshot(of: target.id)
            DispatchQueue.main.async {
                guard let full, !flight.finished, !flight.fading else { return }
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                plane.contents = full
                CATransaction.commit()
            }
        }

        let n = max(1, min(2400, Int(ceil(duration * Config.flightSamplesPerSecond))))
        var positions: [NSValue] = [], bounds: [NSValue] = [], transforms: [NSValue] = [], corners: [NSNumber] = []
        var times: [NSNumber] = []
        positions.reserveCapacity(n + 1)
        bounds.reserveCapacity(n + 1)
        transforms.reserveCapacity(n + 1)
        corners.reserveCapacity(n + 1)
        times.reserveCapacity(n + 1)
        for i in 0...n {
            let f = Double(i) / Double(n)
            let pose = i == n ? endPose : path.at(CGFloat(Scene.spring(f * duration, stiffness: Config.switchStiffness)))
            positions.append(NSValue(point: pose.middle))
            bounds.append(NSValue(rect: CGRect(origin: .zero, size: pose.size)))
            transforms.append(NSValue(caTransform3D: CATransform3DMakeRotation(pose.tilt, 0, 1, 0)))
            corners.append(NSNumber(value: Double(pose.corner)))
            times.append(NSNumber(value: f))
        }
        func keyframes(_ keyPath: String, _ values: [Any]) -> CAKeyframeAnimation {
            let a = CAKeyframeAnimation(keyPath: keyPath)
            a.values = values
            a.keyTimes = times
            a.duration = duration
            return a
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        plane.position = endPose.middle
        plane.bounds = CGRect(origin: .zero, size: endPose.size)
        plane.transform = CATransform3DMakeRotation(endPose.tilt, 0, 1, 0)
        plane.cornerRadius = endPose.corner
        plane.add(keyframes("position", positions), forKey: "flightPosition")
        plane.add(keyframes("bounds", bounds), forKey: "flightBounds")
        plane.add(keyframes("transform", transforms), forKey: "flightTransform")
        plane.add(keyframes("cornerRadius", corners), forKey: "flightCorner")
        // The snapshot leaves the card with its drawn picture opacity and turns opaque with the window.
        let startOpacity = card.drawnPictureOpacity
        plane.opacity = 1
        if abs(startOpacity - 1) > 0.001 {
            let glass = Scene.springAnimation("opacity", from: startOpacity, to: Float(1),
                                             stiffness: CGFloat(Config.switchStiffness), damping: 34)
            glass.duration = duration
            plane.add(glass, forKey: "flightGlass")
        }
        CATransaction.commit()
        overlay.orderFrontRegardless()
        let started = CACurrentMediaTime()
        flight.started = started
        flight.unveilAt = started + unveil
        active = flight
        tap.flightStarted()
        DispatchQueue.main.asyncAfter(deadline: .now() + unveil) { [weak flight] in
            flight?.unveil()
        }
    }
}

/// Left-button events while a flight runs, through an active session event tap: a press on
/// the flying snapshot lands its window at once and is swallowed whole (press, drags and
/// release), so it never reaches the old window under the snapshot (the reference's minimize
/// tap holds a swallowed press the same way, src/platform/minimize_tap.rs); a press anywhere
/// else ends the flight and goes through. Installed when a flight starts and removed once
/// none runs and no swallowed press is still down.
final class FlightTap {
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var wanted = false
    private var swallow = false

    func flightStarted() {
        wanted = true
        if tap == nil { install() }
    }

    func flightStopped() {
        wanted = false
        teardownIfIdle()
    }

    private func teardownIfIdle() {
        guard !wanted, !swallow, tap != nil else { return }
        // Off the tap's own callback: the flight may end from inside it.
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.wanted, !self.swallow else { return }
            self.remove()
        }
    }

    private func remove() {
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        if let tap { CGEvent.tapEnable(tap: tap, enable: false) }
        source = nil
        tap = nil
    }

    private func install() {
        let mask: CGEventMask = (1 << CGEventType.leftMouseDown.rawValue)
            | (1 << CGEventType.leftMouseUp.rawValue)
            | (1 << CGEventType.leftMouseDragged.rawValue)
        guard let port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                           eventsOfInterest: mask, callback: flightTapCallback,
                                           userInfo: Unmanaged.passUnretained(self).toOpaque()) else { return }
        let src = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), src, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
        tap = port
        source = src
    }

    fileprivate func handle(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
        let pass = Unmanaged.passUnretained(event)
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return pass
        case .leftMouseDragged where swallow:
            return nil
        case .leftMouseUp where swallow:
            swallow = false
            teardownIfIdle()
            return nil
        case .leftMouseDown:
            if swallow { return nil }
            guard let run = Flight.active, !run.finished, !run.fading else { return pass }
            // CGEvent locations are top-left of the main display; the flight works in AppKit's
            // bottom-left global coordinates (as WindowSource.list converts them).
            let cg = event.location
            let mainHeight = NSScreen.screens.first?.frame.height ?? 0
            if run.click(at: CGPoint(x: cg.x, y: mainHeight - cg.y)) {
                swallow = true
                return nil
            }
            return pass
        default:
            return pass
        }
    }
}

private func flightTapCallback(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent,
                               userInfo: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    guard let userInfo else { return Unmanaged.passUnretained(event) }
    let tap = Unmanaged<FlightTap>.fromOpaque(userInfo).takeUnretainedValue()
    return tap.handle(type, event)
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
    private var edgeRest: CGPoint?
    private var outsideSince: Date?
    private var covered = false
    private var overWindows = false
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
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                card.animator().alphaValue = 0
            }, completionHandler: { card.removeFromSuperview() })
        }

        let pad = Config.cardPadding
        let tilt = Scene.camera(forVisibleWidth: screen.visibleFrame.width).tilt
        var top = container.bounds.midY + total / 2
        for (w, s) in chosen {
            let f = CGRect(x: Config.leftInset - pad, y: top - s.height - pad,
                           width: s.width * cos(tilt) + 2 * pad, height: s.height + 2 * pad)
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
                // Lay the new card out now: its turned rest pose (or its flat edge-reveal pose)
                // exists before the hover check below can grow it, so a card created under the
                // pointer grows from rest instead of springing up from the flat identity.
                card.layoutSubtreeIfNeeded()
                if mode == .peek { card.snapFlat() }
                card.setOverWindows(overWindows, animated: false)
                cards[w.id] = card
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = Config.fadeDuration
                    ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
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
        if covered != overlapping {
            covered = overlapping
            refreshOverWindows()
        }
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
                // The pointer has to rest: a move of more than 0.5 pt starts the dwell again.
                if let rest = edgeRest,
                   abs(mouse.x - rest.x) > Config.edgeRestTolerance || abs(mouse.y - rest.y) > Config.edgeRestTolerance {
                    edgeRest = mouse
                    edgeSince = now
                } else if edgeRest == nil {
                    edgeRest = mouse
                    edgeSince = now
                }
                if let s = edgeSince, now.timeIntervalSince(s) >= Config.edgeDwell { set(.peek) }
            } else {
                edgeSince = nil
                edgeRest = nil
            }
        }
    }

    /// True while the pointer needs the 30 ms edge poll: a revealed strip, or a hidden strip
    /// whose pointer rests at the left edge (Stage Manager's `reveal.poll_ms`).
    func wantsEdgePoll(at mouse: CGPoint) -> Bool {
        switch mode {
        case .peek: return true
        case .shown: return false
        case .hidden:
            let f = screen.frame
            return !shownIDs.isEmpty && mouse.y >= f.minY && mouse.y < f.maxY &&
                   mouse.x >= f.minX && mouse.x <= f.minX + Config.edgeWidth
        }
    }

    /// While a window covers the strip, every card is solid (as Apple's cards are over a
    /// window), easing to and from the glass on the 300 ms glass fade while the strip is in view.
    private var solidOverWindows: Bool { covered && mode != .shown }

    private func refreshOverWindows(animated: Bool? = nil) {
        let want = solidOverWindows
        guard want != overWindows else { return }
        overWindows = want
        let a = animated ?? (mode == .peek || mode == .shown)
        for card in cards.values { card.setOverWindows(want, animated: a) }
    }

    private func set(_ m: Mode) {
        guard m != mode else { return }
        let old = mode
        mode = m
        edgeSince = nil
        edgeRest = nil
        outsideSince = nil
        panel.level = m == .peek ? .floating : Strip.baseLevel
        if m != .hidden { onAppear?(self) }
        if m == .peek { panel.orderFrontRegardless() }
        if m == .peek {
            // Brought back at the edge, the cards turn flat at once while still off the screen,
            // then slide in flat on the slide's spring.
            for card in cards.values { card.snapFlat() }
        } else if old == .peek && m == .shown {
            // A revealed strip whose window uncovered it: the cards turn back in place on the slide's spring.
            for card in cards.values { card.setFacing(false) }
        }
        defer { syncMouse() }
        guard let layer = container.layer else {
            refreshOverWindows(animated: old == .peek || old == .shown)
            return
        }
        let from = layer.presentation()?.position ?? layer.position
        let fromDX = from.x - layer.bounds.width / 2
        container.setFrameOrigin(CGPoint(x: m == .hidden ? -Config.slideDistance : 0, y: 0))
        let slide = Scene.springAnimation("position", from: NSValue(point: from), to: NSValue(point: layer.position),
                                          stiffness: Config.slideStiffness, damping: Config.slideDamping)
        if old == .peek && m == .hidden {
            // Hiding from the edge: each card turns back along Apple's measured pose, seen
            // through the flight's eye, on the slide's spring.
            let space = ScreenSpace.of(screen, origin: screen.visibleFrame.origin)
            for card in cards.values {
                card.hideTurningBack(space: space, fromDX: fromDX, toDX: -Config.slideDistance, duration: slide.duration)
            }
        }
        layer.add(slide, forKey: "slide")
        refreshOverWindows(animated: old == .peek || old == .shown)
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
    private var edgeTimer: Timer?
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
            self?.wakeEdge()
            return event
        }) { mouseMonitors.append(m) }
        if let g = NSEvent.addGlobalMonitorForEvents(matching: events, handler: { [weak self] _ in
            DispatchQueue.main.async {
                self?.syncMouse()
                self?.wakeEdge()
            }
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
        for s in strips { s.tick(mouse: mouse, overlapping: overlapping(s)) }
        updateEdgePolling()
    }

    /// The 30 ms edge poll runs only while a strip is revealed or its pointer rests at the
    /// left edge (Stage Manager's `reveal.poll_ms` 30).
    private func updateEdgePolling() {
        let active = strips.contains { $0.wantsEdgePoll(at: NSEvent.mouseLocation) }
        if active {
            guard edgeTimer == nil else { return }
            let t = Timer.scheduledTimer(withTimeInterval: Config.edgePollInterval, repeats: true) { [weak self] _ in
                self?.edgeTick()
            }
            t.tolerance = 0.005
            edgeTimer = t
        } else if let t = edgeTimer {
            t.invalidate()
            edgeTimer = nil
        }
    }

    private func wakeEdge() {
        guard edgeTimer == nil, strips.contains(where: { $0.wantsEdgePoll(at: NSEvent.mouseLocation) }) else { return }
        edgeTick()
        updateEdgePolling()
    }

    private func edgeTick() {
        let mouse = NSEvent.mouseLocation
        var polled = false
        for s in strips where s.wantsEdgePoll(at: mouse) {
            s.tick(mouse: mouse, overlapping: overlapping(s))
            polled = true
        }
        if !polled { updateEdgePolling() }
    }

    private func overlapping(_ s: Strip) -> Bool {
        let band = s.bandRect
        return windows(on: s).contains { w in
            let i = w.frame.intersection(band)
            return !i.isNull && i.width > Config.overlapSlack && i.height > Config.overlapSlack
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
    /// With the switch animation turned off in the menu bar menu, the window is raised at once
    /// and the strip updates straight away, the way a Dock click switches apps.
    private func focus(_ w: WinInfo, card: CardView, strip: Strip) {
        let raise = {
            Focus.raise(w)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { self.refreshList() }
        }
        guard Preferences.animateSwitch else {
            focusImmediately(w, card: card, strip: strip)
            return
        }
        guard strip.isShowing, let image = card.image else { raise(); return }
        Flight.run(image: image, card: card, to: w, on: strip.screen, landed: raise, cancelled: { [weak self, weak card] in
            card?.restore()
            self?.syncMouse()
        })
        card.vanish()
    }

    /// No flight: the card disappears at once, the window is raised and the list refreshed in
    /// the same turn, followed by the usual refresh once the window server has settled. If the
    /// window did not reach the front, the card comes back instead of staying hidden.
    private func focusImmediately(_ w: WinInfo, card: CardView, strip: Strip) {
        Flight.active?.cancel()
        card.vanish()
        Focus.raise(w)
        syncMouse()
        refreshList()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self, weak card, weak strip] in
            guard let self else { return }
            self.refreshList()
            if let card, let strip, strip.card(for: w.id) === card,
               card.alphaValue == 0, self.windows.first?.id != w.id {
                card.restore()
                self.syncMouse()
            }
        }
    }
}

// MARK: - App

/// User-facing text. The language follows the system's preferred languages: a first language
/// starting with `zh` shows Simplified Chinese, everything else English.
enum L10n {
    enum Key {
        case appName
        case playAnimationOnSwitch
        case quit
    }

    static func usesChinese(_ preferredLanguages: [String] = Locale.preferredLanguages) -> Bool {
        preferredLanguages.first?.lowercased().hasPrefix("zh") ?? false
    }

    static func string(_ key: Key, _ preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        let chinese = usesChinese(preferredLanguages)
        switch key {
        case .appName: return "Window Strip"
        case .playAnimationOnSwitch: return chinese ? "窗口切换动画" : "Window Switch Animation"
        case .quit: return chinese ? "退出 Window Strip" : "Quit Window Strip"
        }
    }
}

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
        img.accessibilityDescription = L10n.string(.appName)
        return img
    }()
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let controller = Controller()
    private var statusItem: NSStatusItem?
    private var animateItem: NSMenuItem?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(opts)
        if !CGPreflightScreenCaptureAccess() { CGRequestScreenCaptureAccess() }

        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = MenuBarIcon.image
        let menu = NSMenu()
        menu.delegate = self
        menu.addItem(NSMenuItem.sectionHeader(title: L10n.string(.appName)))
        let animate = NSMenuItem(title: L10n.string(.playAnimationOnSwitch), action: #selector(toggleAnimateSwitch(_:)), keyEquivalent: "")
        animate.target = self
        animate.state = Preferences.animateSwitch ? .on : .off
        animateItem = animate
        menu.addItem(animate)
        menu.addItem(.separator())
        menu.addItem(withTitle: L10n.string(.quit), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        item.menu = menu
        statusItem = item

        controller.start()
    }

    /// Refreshes the check mark from the stored preference whenever the menu opens.
    func menuWillOpen(_ menu: NSMenu) {
        animateItem?.state = Preferences.animateSwitch ? .on : .off
    }

    /// Plays or skips the snapshot flight from the next card click; kept across launches.
    @objc private func toggleAnimateSwitch(_ sender: NSMenuItem) {
        Preferences.animateSwitch.toggle()
        sender.state = Preferences.animateSwitch ? .on : .off
        if !Preferences.animateSwitch { Flight.active?.cancel() }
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
