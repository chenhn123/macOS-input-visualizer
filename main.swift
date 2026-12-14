// macOS Input Visualizer: touch (trackpad) / mouse / pen event demo.
// AppKit + Core Graphics port of Win32InputVisualizer.
import Cocoa

let appVersion = "1.0.0"   // bump on each release

enum Source: Int { case mouse = 0, touch, pen }
enum PenMode { case nib, barrel, eraser }

struct Sample {
    var x: CGFloat
    var y: CGFloat
    var pressure: CGFloat = 0.5
    var tiltX = 0
    var tiltY = 0
}

struct Stroke {
    var source: Source
    var mode: PenMode
    var button: Int
    var color: Int
    var points: [Sample]
}

struct Live {
    var source: Source
    var mode: PenMode
    var button: Int
    var color: Int
    var contact: Bool
    var point: Sample
}

func rgb(_ r: Int, _ g: Int, _ b: Int, _ a: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat(r) / 255, green: CGFloat(g) / 255, blue: CGFloat(b) / 255, alpha: a)
}

func colorOf(_ s: Source, _ m: PenMode, _ button: Int, _ index: Int) -> NSColor {
    let touch = [rgb(52, 211, 153), rgb(163, 230, 53), rgb(34, 211, 238),
                 rgb(244, 114, 182), rgb(251, 146, 60), rgb(192, 132, 252)]
    switch s {
    case .touch:
        return touch[index % touch.count]
    case .pen:
        switch m {
        case .eraser: return rgb(251, 113, 133)
        case .barrel: return rgb(167, 139, 250)
        case .nib: return rgb(251, 191, 36)
        }
    case .mouse:
        if button == 3 { return rgb(129, 140, 248) }
        if button == 2 { return rgb(45, 212, 191) }
        if button >= 4 { return rgb(96, 165, 250) }
        return rgb(56, 189, 248)
    }
}

func sourceName(_ s: Source) -> String {
    switch s {
    case .mouse: return "Mouse"
    case .touch: return "Touch"
    case .pen: return "Pen"
    }
}

func modeName(_ m: PenMode) -> String {
    switch m {
    case .nib: return "Nib"
    case .barrel: return "Barrel"
    case .eraser: return "Eraser"
    }
}

func eventName(_ t: NSEvent.EventType) -> String {
    switch t {
    case .leftMouseDown, .rightMouseDown, .otherMouseDown: return "MOUSE_DOWN"
    case .leftMouseUp, .rightMouseUp, .otherMouseUp: return "MOUSE_UP"
    case .leftMouseDragged, .rightMouseDragged, .otherMouseDragged: return "MOUSE_DRAG"
    case .mouseMoved: return "MOUSE_MOVE"
    case .scrollWheel: return "SCROLL"
    default: return "EVENT"
    }
}

final class CanvasView: NSView {
    // Contacts are keyed by touch slot (1000+), or one fixed key each for mouse and pen.
    let mouseKey = -1
    let penKey = -2

    var done: [Stroke] = []
    var active: [Int: Stroke] = [:]
    var live: [Int: Live] = [:]
    var log: [(Source, String)] = []
    var counts = [0, 0, 0]
    struct TouchSlot { let identity: NSObjectProtocol; let key: Int }
    var touchSlots: [TouchSlot] = []  // NSTouch identity -> contact key (matched with isEqual)
    var touchSeen: [Int: TimeInterval] = [:]   // contact key -> time of last touch event
    var nextTouchKey = 1000
    var touchSeq = 0

    var showPoints = true
    var showGrid = true
    var showHUD = true
    var showLabels = true

    var penEraser = false             // set from tablet proximity events

    override var isFlipped: Bool { true }            // origin top-left, like the other ports
    override var acceptsFirstResponder: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsRestingTouches = true
        allowedTouchTypes = [.indirect]              // trackpad touches
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for a in trackingAreas { removeTrackingArea(a) }
        addTrackingArea(NSTrackingArea(
            rect: .zero,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self, userInfo: nil))
    }

    override func viewDidMoveToWindow() {
        window?.acceptsMouseMovedEvents = true
        NotificationCenter.default.removeObserver(self)
        guard let w = window else { return }
        NotificationCenter.default.addObserver(
            self, selector: #selector(windowLostFocus),
            name: NSWindow.didResignKeyNotification, object: w)
    }

    /// Ends every contact. End events can be missed on focus loss, so do it by hand.
    func endAllContacts() {
        for key in Array(active.keys) { finish(key, canceled: false) }
        live.removeAll()
        touchSlots.removeAll()
        touchSeen.removeAll()
        needsDisplay = true
    }

    @objc func windowLostFocus() { endAllContacts() }

    // MARK: stroke bookkeeping

    func record(_ s: Source, _ name: String, _ p: Sample, _ detail: String) {
        counts[s.rawValue] += 1
        let padded = name.padding(toLength: 12, withPad: " ", startingAt: 0)
        log.insert((s, String(format: "%@ %@ (%.0f, %.0f) %@",
                              padded, sourceName(s).padding(toLength: 5, withPad: " ", startingAt: 0),
                              p.x, p.y, detail)), at: 0)
        if log.count > 8 { log.removeLast() }
    }

    func finish(_ key: Int, canceled: Bool) {
        guard let s = active.removeValue(forKey: key) else { return }
        if !canceled { done.append(s) }
    }

    func begin(_ key: Int, _ l: Live) {
        finish(key, canceled: false)
        active[key] = Stroke(source: l.source, mode: l.mode, button: l.button,
                             color: l.color, points: [l.point])
    }

    func append(_ key: Int, _ l: Live) {
        active[key]?.mode = l.mode
        active[key]?.points.append(l.point)
    }

    // MARK: mouse and pen

    func pointer(_ e: NSEvent) {
        expireStaleTouches(e.timestamp)
        let isPen = e.subtype == .tabletPoint
        let source: Source = isPen ? .pen : .mouse
        let key = isPen ? penKey : mouseKey
        // Some drivers send the pen-up without the tablet subtype; close the pen stroke then.
        if !isPen, active[penKey] != nil,
           e.type == .leftMouseUp || e.type == .rightMouseUp || e.type == .otherMouseUp {
            finish(penKey, canceled: false)
            live.removeValue(forKey: penKey)
        }
        let loc = convert(e.locationInWindow, from: nil)
        var sample = Sample(x: loc.x, y: loc.y)

        var button = 1
        var contact = false
        switch e.type {
        case .leftMouseDown, .leftMouseDragged: button = 1; contact = true
        case .rightMouseDown, .rightMouseDragged: button = 3; contact = true
        case .otherMouseDown, .otherMouseDragged:
            button = e.buttonNumber == 2 ? 2 : e.buttonNumber + 1; contact = true
        case .leftMouseUp: button = 1
        case .rightMouseUp: button = 3
        case .otherMouseUp: button = e.buttonNumber == 2 ? 2 : e.buttonNumber + 1
        default: break
        }

        var mode = PenMode.nib
        if isPen {
            sample.pressure = CGFloat(e.pressure)
            sample.tiltX = Int((e.tilt.x * 90).rounded())
            sample.tiltY = Int((e.tilt.y * 90).rounded())
            let barrel = e.buttonMask.contains(.penLowerSide) || e.buttonMask.contains(.penUpperSide)
            mode = penEraser ? .eraser : (button == 3 || barrel) ? .barrel : .nib
            button = 1
        }

        let l = Live(source: source, mode: mode, button: button, color: 0,
                     contact: contact, point: sample)
        if contact {
            if active[key] != nil { append(key, l) } else { begin(key, l) }
        } else if active[key] != nil {
            append(key, l)
            finish(key, canceled: false)
        }
        live[key] = l

        let detail: String
        if isPen {
            detail = String(format: "%@ %@ P=%.0f%% tilt=(%d,%d)", contact ? "Down" : "Hover",
                            modeName(mode), sample.pressure * 100, sample.tiltX, sample.tiltY)
        } else {
            detail = "btn=\(button)"
        }
        record(source, eventName(e.type), sample, detail)
        needsDisplay = true
    }

    override func mouseDown(with e: NSEvent) { pointer(e) }
    override func mouseDragged(with e: NSEvent) { pointer(e) }
    override func mouseUp(with e: NSEvent) { pointer(e) }
    override func rightMouseDown(with e: NSEvent) { pointer(e) }
    override func rightMouseDragged(with e: NSEvent) { pointer(e) }
    override func rightMouseUp(with e: NSEvent) { pointer(e) }
    override func otherMouseDown(with e: NSEvent) { pointer(e) }
    override func otherMouseDragged(with e: NSEvent) { pointer(e) }
    override func otherMouseUp(with e: NSEvent) { pointer(e) }
    override func mouseMoved(with e: NSEvent) { pointer(e) }

    override func mouseExited(with e: NSEvent) {
        if active[mouseKey] == nil { live.removeValue(forKey: mouseKey) }
        // A finger lifted outside the window sends its end event elsewhere,
        // so drop the touches here or their circles stay on screen.
        dropAllTouches()
        needsDisplay = true
    }

    override func tabletProximity(with e: NSEvent) {
        penEraser = e.pointingDeviceType == .eraser
        if !e.isEnteringProximity {
            finish(penKey, canceled: false)   // no-op when no stroke is active
            live.removeValue(forKey: penKey)
            needsDisplay = true
        }
    }

    override func scrollWheel(with e: NSEvent) {
        expireStaleTouches(e.timestamp)
        let loc = convert(e.locationInWindow, from: nil)
        record(.mouse, "SCROLL", Sample(x: loc.x, y: loc.y),
               String(format: "dx=%.2f dy=%.2f%@", e.scrollingDeltaX, e.scrollingDeltaY,
                      e.hasPreciseScrollingDeltas ? " precise" : ""))
        needsDisplay = true
    }

    // MARK: trackpad touches

    func slotIndex(_ identity: NSObjectProtocol) -> Int? {
        touchSlots.firstIndex { $0.identity.isEqual(identity) }
    }

    /// Ends one touch contact: closes its stroke and removes its circle.
    func dropTouch(_ key: Int, canceled: Bool = false) {
        finish(key, canceled: canceled)
        live.removeValue(forKey: key)
        touchSeen.removeValue(forKey: key)
        touchSlots.removeAll { $0.key == key }
    }

    func dropAllTouches() {
        let keys = Set(touchSlots.map { $0.key }).union(live.keys.filter { $0 >= 1000 })
        for key in keys { dropTouch(key) }
    }

    /// A finger lifted while the cursor was elsewhere never reports its end. If no touch
    /// event has mentioned a contact for a while and other input is arriving, it is gone.
    func expireStaleTouches(_ now: TimeInterval) {
        for slot in touchSlots where now - (touchSeen[slot.key] ?? 0) > 1.5 {
            dropTouch(slot.key)
        }
    }

    func handleTouches(_ e: NSEvent) {
        let now = e.timestamp
        for t in e.touches(matching: .any, in: nil) {
            let phase = t.phase
            let known = slotIndex(t.identity)
            if let i = known, phase != .ended, phase != .cancelled {
                touchSeen[touchSlots[i].key] = now      // also for stationary fingers
            }
            guard phase == .began || phase == .moved || phase == .ended || phase == .cancelled
            else { continue }
            if known == nil && (phase == .ended || phase == .cancelled) { continue }

            // An identity can be reused; a new "began" means the old contact is over.
            if phase == .began, let i = known { dropTouch(touchSlots[i].key) }

            var color = 0
            let key: Int
            if let i = slotIndex(t.identity) {
                key = touchSlots[i].key
            } else {
                key = nextTouchKey
                nextTouchKey += 1
                touchSlots.append(TouchSlot(identity: t.identity, key: key))
                color = touchSeq
                touchSeq += 1
            }
            if let old = live[key] { color = old.color }
            touchSeen[key] = now

            // The trackpad is mapped onto the whole window.
            let sample = Sample(x: t.normalizedPosition.x * bounds.width,
                                y: (1 - t.normalizedPosition.y) * bounds.height)
            let l = Live(source: .touch, mode: .nib, button: 1, color: color,
                         contact: phase == .began || phase == .moved, point: sample)
            var name = "TOUCH_MOVE"
            switch phase {
            case .began:
                begin(key, l); live[key] = l; name = "TOUCH_BEGIN"
            case .moved:
                if active[key] == nil { begin(key, l) } else { append(key, l) }
                live[key] = l
            default:
                if phase == .ended { append(key, l) }
                dropTouch(key, canceled: phase == .cancelled)
                name = phase == .ended ? "TOUCH_END" : "TOUCH_CANCEL"
            }
            record(.touch, name, sample, "slot=\(color)")
        }

        // Drop touches the trackpad no longer reports, in case an end event was missed.
        let present = e.touches(matching: .touching, in: nil)
        for slot in touchSlots where !present.contains(where: { $0.identity.isEqual(slot.identity) }) {
            dropTouch(slot.key)
        }
        needsDisplay = true
    }

    override func touchesBegan(with e: NSEvent) { handleTouches(e) }
    override func touchesMoved(with e: NSEvent) { handleTouches(e) }
    override func touchesEnded(with e: NSEvent) { handleTouches(e) }
    override func touchesCancelled(with e: NSEvent) { handleTouches(e) }

    // MARK: keys and menu actions

    @objc func undoStroke() {
        if !done.isEmpty { done.removeLast() }
        needsDisplay = true
    }

    override func keyDown(with e: NSEvent) {
        switch e.charactersIgnoringModifiers?.lowercased() ?? "" {
        case "h", "\t": showHUD.toggle()
        case "p": showPoints.toggle()
        case "g": showGrid.toggle()
        case "t": showLabels.toggle()
        case "c", "\u{7f}": done.removeAll(); active.removeAll()
        case "f": window?.toggleFullScreen(nil)
        default: super.keyDown(with: e); return
        }
        needsDisplay = true
    }

    // MARK: drawing

    func line(_ ctx: CGContext, _ x1: CGFloat, _ y1: CGFloat, _ x2: CGFloat, _ y2: CGFloat) {
        ctx.move(to: CGPoint(x: x1, y: y1))
        ctx.addLine(to: CGPoint(x: x2, y: y2))
        ctx.strokePath()
    }

    func text(_ s: String, _ x: CGFloat, _ y: CGFloat, _ c: NSColor,
              size: CGFloat = 11.5, mono: Bool = false) {
        let font = mono ? NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
                        : NSFont.systemFont(ofSize: size)
        (s as NSString).draw(at: NSPoint(x: x, y: y),
                             withAttributes: [.font: font, .foregroundColor: c])
    }

    func panel(_ ctx: CGContext, _ r: CGRect) {
        ctx.setFillColor(rgb(15, 23, 42, 0.85).cgColor)
        ctx.fill(r)
        ctx.setStrokeColor(rgb(71, 85, 105).cgColor)
        ctx.setLineWidth(1)
        ctx.stroke(r)
    }

    func drawGrid(_ ctx: CGContext, _ w: CGFloat, _ h: CGFloat) {
        ctx.setLineWidth(1)
        var x = 40
        while CGFloat(x) < w {
            ctx.setStrokeColor(rgb(148, 163, 184, x % 200 == 0 ? 0.18 : 0.09).cgColor)
            line(ctx, CGFloat(x) + 0.5, 0, CGFloat(x) + 0.5, h)
            x += 40
        }
        var y = 40
        while CGFloat(y) < h {
            ctx.setStrokeColor(rgb(148, 163, 184, y % 200 == 0 ? 0.18 : 0.09).cgColor)
            line(ctx, 0, CGFloat(y) + 0.5, w, CGFloat(y) + 0.5)
            y += 40
        }
        ctx.setStrokeColor(rgb(56, 189, 248, 0.3).cgColor)
        line(ctx, w / 2, 0, w / 2, h)
        line(ctx, 0, h / 2, w, h / 2)
        ctx.stroke(bounds.insetBy(dx: 0.5, dy: 0.5))
    }

    func drawStroke(_ ctx: CGContext, _ s: Stroke) {
        guard let first = s.points.first else { return }
        let c = colorOf(s.source, s.mode, s.button, s.color)
        ctx.setStrokeColor(c.cgColor)
        ctx.setFillColor(c.cgColor)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        if s.points.count == 1 {
            ctx.fillEllipse(in: CGRect(x: first.x - 2.5, y: first.y - 2.5, width: 5, height: 5))
        } else if s.source == .pen {
            for i in 1..<s.points.count {
                let a = s.points[i - 1], b = s.points[i]
                let p = (a.pressure + b.pressure) / 2
                ctx.setLineWidth(s.mode == .eraser ? 4 + p * 14 : 1.5 + p * 10)
                line(ctx, a.x, a.y, b.x, b.y)
            }
        } else {
            ctx.setLineWidth(3)
            ctx.move(to: CGPoint(x: first.x, y: first.y))
            for p in s.points.dropFirst() { ctx.addLine(to: CGPoint(x: p.x, y: p.y)) }
            ctx.strokePath()
        }
        if showPoints {
            ctx.setFillColor(NSColor(white: 1, alpha: 0.9).cgColor)
            for p in s.points {
                ctx.fillEllipse(in: CGRect(x: p.x - 2.4, y: p.y - 2.4, width: 4.8, height: 4.8))
            }
        }
    }

    func drawLive(_ ctx: CGContext, _ l: Live, _ width: CGFloat) {
        let p = l.point
        let c = colorOf(l.source, l.mode, l.button, l.color)
        ctx.setStrokeColor(c.cgColor)
        ctx.setLineWidth(l.contact ? 2 : 1.3)
        func ring(_ r: CGFloat) {
            ctx.strokeEllipse(in: CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2))
        }
        switch l.source {
        case .touch:
            ring(28)
            line(ctx, p.x - 8, p.y, p.x + 8, p.y)
            line(ctx, p.x, p.y - 8, p.x, p.y + 8)
        case .pen:
            if !l.contact { ctx.setLineDash(phase: 0, lengths: [5, 4]) }
            ring(l.contact ? 10 + p.pressure * 22 : 14)
            ctx.setLineDash(phase: 0, lengths: [])
            line(ctx, p.x - 6, p.y, p.x + 6, p.y)
            line(ctx, p.x, p.y - 6, p.x, p.y + 6)
            if p.tiltX != 0 || p.tiltY != 0 {
                ctx.setStrokeColor(NSColor.white.cgColor)
                line(ctx, p.x, p.y, p.x + CGFloat(p.tiltX) * 0.65, p.y + CGFloat(p.tiltY) * 0.65)
            }
        case .mouse:
            ring(l.contact ? 11 : 8)
        }
        guard showLabels else { return }
        let label = l.source == .pen
            ? String(format: "Pen %@ P=%.0f%% (%.0f,%.0f)", l.contact ? modeName(l.mode) : "Hover",
                     p.pressure * 100, p.x, p.y)
            : String(format: "%@ (%.0f,%.0f)", sourceName(l.source), p.x, p.y)
        let tw = (label as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 11)]).width
        let x = p.x + 16 + tw > width ? p.x - tw - 20 : p.x + 16
        let y = p.y < 40 ? p.y + 18 : p.y - 28
        panel(ctx, CGRect(x: x - 4, y: y - 2, width: tw + 10, height: 18))
        text(label, x, y, c, size: 11)
    }

    func drawHUD(_ ctx: CGContext, _ w: CGFloat, _ h: CGFloat) {
        let white = rgb(248, 250, 252), muted = rgb(148, 163, 184)
        panel(ctx, CGRect(x: 12, y: 12, width: min(600, w - 24),
                          height: 82 + 16 * CGFloat(log.count)))
        text("macOS Input Visualizer v\(appVersion)  \(Int(w))x\(Int(h))", 24, 20, white, size: 13)
        text("Strokes: \(done.count + active.count)   Events  Mouse: \(counts[0])  Touch: \(counts[1])  Pen: \(counts[2])",
             24, 42, white)
        text("F full screen | H/Tab HUD | P points | G grid | T labels | Cmd+Z undo | C clear",
             24, 62, muted)
        var y: CGFloat = 84
        for (src, line) in log {
            text(line, 24, y, colorOf(src, .nib, 1, 0), size: 10.5, mono: true)
            y += 16
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        rgb(11, 17, 32).setFill()
        bounds.fill()
        if showGrid { drawGrid(ctx, bounds.width, bounds.height) }
        for s in done { drawStroke(ctx, s) }
        for (_, s) in active { drawStroke(ctx, s) }
        for (_, l) in live { drawLive(ctx, l, bounds.width) }
        if showHUD { drawHUD(ctx, bounds.width, bounds.height) }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

// MARK: launch

if CommandLine.arguments.contains("--version") {
    print("macOS Input Visualizer \(appVersion)")
    exit(0)
}

let app = NSApplication.shared
app.setActivationPolicy(.regular)
NSEvent.isMouseCoalescingEnabled = false   // deliver every drag sample

let delegate = AppDelegate()
app.delegate = delegate

let view = CanvasView(frame: NSRect(x: 0, y: 0, width: 1280, height: 800))
let args = CommandLine.arguments
if args.contains("--no-hud") || args.contains("--pure") { view.showHUD = false }

let mainMenu = NSMenu()
func addMenu(_ title: String, _ items: [NSMenuItem]) {
    let top = NSMenuItem()
    let menu = NSMenu(title: title)
    items.forEach { menu.addItem($0) }
    top.submenu = menu
    mainMenu.addItem(top)
}
addMenu("App", [NSMenuItem(title: "Quit", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")])
addMenu("Edit", [NSMenuItem(title: "Undo Stroke", action: #selector(CanvasView.undoStroke), keyEquivalent: "z")])
let fullItem = NSMenuItem(title: "Toggle Full Screen", action: #selector(NSWindow.toggleFullScreen(_:)), keyEquivalent: "f")
fullItem.keyEquivalentModifierMask = [.command, .control]
addMenu("View", [fullItem])
app.mainMenu = mainMenu

let window = NSWindow(contentRect: view.frame,
                      styleMask: [.titled, .closable, .miniaturizable, .resizable],
                      backing: .buffered, defer: false)
window.title = "macOS Input Visualizer v\(appVersion) (Touch/Mouse/Pen)"
window.contentView = view
window.collectionBehavior = [.fullScreenPrimary]
window.acceptsMouseMovedEvents = true
window.center()
window.makeKeyAndOrderFront(nil)
window.makeFirstResponder(view)
app.activate(ignoringOtherApps: true)
if args.contains("--fullscreen") {
    DispatchQueue.main.async { window.toggleFullScreen(nil) }
}
app.run()
