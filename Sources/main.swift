import AppKit
import QuartzCore

// MARK: - Model

enum Tool: String, Codable, CaseIterable {
    case pen, rect, ellipse, line, arrow
}

struct PPoint: Codable {
    var x: Double
    var y: Double
    init(_ p: NSPoint) { x = Double(p.x); y = Double(p.y) }
    var point: NSPoint { NSPoint(x: CGFloat(x), y: CGFloat(y)) }
}

struct DrawObject: Codable {
    var tool: Tool
    var pts: [PPoint]
    var color: String
    var width: Double
}

enum Mode: String { case draw, pass }

let palette: [String] = [
    "#FF3B30", "#FF9500", "#FFCC00", "#34C759",
    "#00C7BE", "#007AFF", "#AF52DE", "#FFFFFF"
]

// Overlay (drawing surface) sits at screenSaver; ball & panel must be above it
// so they stay clickable in BOTH draw and pass modes.
let overlayLevel = NSWindow.Level.screenSaver
let floatLevel = NSWindow.Level(rawValue: Int(NSWindow.Level.screenSaver.rawValue) + 1)

func colorFromHex(_ hex: String) -> NSColor {
    let s = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
    var v: UInt64 = 0
    Scanner(string: s).scanHexInt64(&v)
    return NSColor(
        calibratedRed: CGFloat((v >> 16) & 0xFF) / 255,
        green: CGFloat((v >> 8) & 0xFF) / 255,
        blue: CGFloat(v & 0xFF) / 255,
        alpha: 1
    )
}

// MARK: - Drawing overlay

class OverlayWindow: NSWindow {
    let targetScreen: NSScreen
    weak var owner: AppDelegate?

    init(screen: NSScreen, owner: AppDelegate) {
        self.targetScreen = screen
        self.owner = owner
        let sf = screen.frame
        let menuH = sf.maxY - screen.visibleFrame.maxY
        let frame = NSRect(x: sf.minX, y: sf.minY, width: sf.width, height: sf.height - menuH)
        super.init(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = overlayLevel
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        ignoresMouseEvents = true
        contentView = OverlayView(owner: owner, frame: NSRect(origin: .zero, size: frame.size))
    }

    override var canBecomeKey: Bool { owner?.mode == .draw }
    override var canBecomeMain: Bool { false }
}

class OverlayView: NSView {
    weak var owner: AppDelegate?
    private var start: NSPoint?
    private var inProgress: DrawObject?
    private var erasing = false
    private var lastErase: NSPoint = .zero
    private var lastEraseTime = Date()
    private var eraserPoint: NSPoint?
    private var eraserRadius: CGFloat = 10

    init(owner: AppDelegate, frame: NSRect) { self.owner = owner; super.init(frame: frame) }
    required init?(coder: NSCoder) { fatalError() }

    /// 全局屏幕坐标 -> 本 overlay 的视图坐标
    private var screenOrigin: NSPoint { window?.frame.origin ?? .zero }
    private func toLocal(_ p: NSPoint) -> NSPoint {
        NSPoint(x: p.x - screenOrigin.x, y: p.y - screenOrigin.y)
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        if owner?.mode == .draw { addCursorRect(bounds, cursor: .crosshair) }
    }

    private func draw(_ obj: DrawObject) {
        colorFromHex(obj.color).setStroke()
        let path = NSBezierPath()
        path.lineWidth = CGFloat(obj.width)
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        let pts = obj.pts.map { toLocal($0.point) }

        switch obj.tool {
        case .pen:
            guard pts.count >= 2 else { return }
            path.move(to: pts[0])
            for p in pts.dropFirst() { path.line(to: p) }
        case .rect:
            guard pts.count >= 2 else { return }
            path.appendRect(NSRect(x: min(pts[0].x, pts[1].x), y: min(pts[0].y, pts[1].y),
                                    width: abs(pts[1].x - pts[0].x), height: abs(pts[1].y - pts[0].y)))
        case .ellipse:
            guard pts.count >= 2 else { return }
            path.appendOval(in: NSRect(x: min(pts[0].x, pts[1].x), y: min(pts[0].y, pts[1].y),
                                        width: abs(pts[1].x - pts[0].x), height: abs(pts[1].y - pts[0].y)))
        case .line:
            guard pts.count >= 2 else { return }
            path.move(to: pts[0]); path.line(to: pts[1])
        case .arrow:
            guard pts.count >= 2 else { return }
            let a = pts[0], b = pts[1]
            path.move(to: a); path.line(to: b)
            let ang = atan2(b.y - a.y, b.x - a.x)
            let len = max(12, CGFloat(obj.width) * 4)
            let p1 = NSPoint(x: b.x + cos(ang + .pi - 0.45) * len, y: b.y + sin(ang + .pi - 0.45) * len)
            let p2 = NSPoint(x: b.x + cos(ang + .pi + 0.45) * len, y: b.y + sin(ang + .pi + 0.45) * len)
            path.move(to: p1); path.line(to: b); path.line(to: p2)
        }
        path.stroke()
    }

    /// 橡皮范围指示：白色圆环 + 半透明填充
    private func drawEraserIndicator() {
        guard let c = eraserPoint else { return }
        let center = toLocal(c)
        let r = eraserRadius
        let rect = NSRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2)

        NSColor(calibratedWhite: 1, alpha: 0.10).setFill()
        NSBezierPath(ovalIn: rect).fill()

        NSColor(calibratedWhite: 0, alpha: 0.80).setStroke()
        let outer = NSBezierPath(ovalIn: rect); outer.lineWidth = 3.5; outer.stroke()

        NSColor(calibratedWhite: 1, alpha: 0.95).setStroke()
        let inner = NSBezierPath(ovalIn: rect); inner.lineWidth = 1.8; inner.stroke()

        NSColor.white.setFill()
        NSBezierPath(ovalIn: NSRect(x: center.x - 1.5, y: center.y - 1.5, width: 3, height: 3)).fill()
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let owner = owner else { return }
        NSColor.clear.setFill(); bounds.fill()
        for obj in owner.objects { draw(obj) }
        if let ip = inProgress { draw(ip) }
        drawEraserIndicator()
    }

    private func commit(_ obj: DrawObject) {
        owner?.addObject(obj)
        inProgress = nil
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        guard owner?.mode == .draw, let o = owner else { return }
        owner?.collapsePanel()
        start = NSEvent.mouseLocation
        if o.tool == .pen {
            inProgress = DrawObject(tool: .pen, pts: [PPoint(start!)], color: o.color, width: o.width)
        } else {
            inProgress = DrawObject(tool: o.tool, pts: [PPoint(start!), PPoint(start!)], color: o.color, width: o.width)
        }
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard owner?.mode == .draw, let o = owner else { return }
        let p = NSEvent.mouseLocation
        if o.tool == .pen {
            if var ip = inProgress, let last = ip.pts.last,
               hypot(p.x - last.point.x, p.y - last.point.y) >= 2 {
                ip.pts.append(PPoint(p))
                inProgress = ip
            }
        } else if var ip = inProgress, ip.pts.count >= 2 {
            ip.pts[1] = PPoint(p)
            inProgress = ip
        }
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard owner?.mode == .draw, let o = owner, let a = start else { return }
        let b = NSEvent.mouseLocation
        start = nil
        if o.tool == .pen {
            if var ip = inProgress { ip.pts.append(PPoint(b)); commit(ip) }
        } else if var ip = inProgress {
            ip.pts[1] = PPoint(b)
            if hypot(b.x - a.x, b.y - a.y) >= 4 { commit(ip) }
            else { inProgress = nil; needsDisplay = true }
        } else if hypot(b.x - a.x, b.y - a.y) >= 4 {
            commit(DrawObject(tool: o.tool, pts: [PPoint(a), PPoint(b)], color: o.color, width: o.width))
        } else { needsDisplay = true }
    }

    // Right-drag = speed-sensitive eraser
    override func rightMouseDown(with event: NSEvent) {
        guard owner?.mode == .draw else { return }
        owner?.collapsePanel()
        erasing = true
        let p = NSEvent.mouseLocation
        lastErase = p
        lastEraseTime = Date()
        eraserPoint = p
        eraserRadius = 10
        owner?.erase(at: p, radius: 10)
        needsDisplay = true
    }

    override func rightMouseDragged(with event: NSEvent) {
        guard erasing else { return }
        let p = NSEvent.mouseLocation
        let now = Date()
        let dt = max(now.timeIntervalSince(lastEraseTime), 0.001)
        let d = hypot(p.x - lastErase.x, p.y - lastErase.y)
        let radius = min(10 + d / CGFloat(dt) * 0.012, 85)
        lastErase = p
        lastEraseTime = now
        eraserPoint = p
        eraserRadius = radius
        owner?.erase(at: p, radius: radius)
        needsDisplay = true
    }

    override func rightMouseUp(with event: NSEvent) {
        erasing = false
        eraserPoint = nil
        needsDisplay = true
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { return } // Esc: no-op, avoid beep
        if event.keyCode == 51 || event.keyCode == 117 { owner?.undo() }
        else { super.keyDown(with: event) }
    }
}

// MARK: - Floating windows (never steal key focus)

class FloatWindow: NSWindow {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

// MARK: - Floating ball

class BallView: NSView {
    weak var owner: AppDelegate?
    private var downPoint: NSPoint = .zero
    private var originAtDown: NSPoint = .zero
    private var moved = false

    init(owner: AppDelegate, frame: NSRect) { self.owner = owner; super.init(frame: frame) }
    required init?(coder: NSCoder) { fatalError() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        let r = bounds.insetBy(dx: 3, dy: 3)
        NSColor(calibratedWhite: 0.12, alpha: 0.9).setFill()
        NSBezierPath(ovalIn: r).fill()
        colorFromHex(owner?.color ?? palette[0]).setStroke()
        let ring = NSBezierPath(ovalIn: r); ring.lineWidth = 2.5; ring.stroke()

        // Icon reflects current tool
        switch owner?.tool ?? .pen {
        case .pen: drawPencilIcon()
        case .rect: drawRectIcon()
        case .ellipse: drawEllipseIcon()
        case .line: drawLineIcon()
        case .arrow: drawArrowIcon()
        }
    }

    private func drawPencilIcon() {
        let c = NSPoint(x: bounds.midX, y: bounds.midY)
        let d: CGFloat = 0.70710678
        func P(_ s: CGFloat, _ off: CGFloat) -> NSPoint {
            NSPoint(x: c.x + d * s - d * off, y: c.y + d * s + d * off)
        }
        let w: CGFloat = 6.2
        let body = NSBezierPath()
        body.move(to: P(-12, 0))
        body.line(to: P(-6.5, w / 2))
        body.line(to: P(9, w / 2))
        body.line(to: P(9, -w / 2))
        body.line(to: P(-6.5, -w / 2))
        body.close()
        NSColor.white.setFill()
        body.fill()

        let band = NSBezierPath()
        band.move(to: P(4, w / 2))
        band.line(to: P(4, -w / 2))
        NSColor(calibratedWhite: 0.12, alpha: 0.95).setStroke()
        band.lineWidth = 1.3
        band.stroke()
    }

    private func drawRectIcon() {
        NSColor.white.setStroke()
        let p = NSBezierPath(roundedRect: NSRect(x: 14, y: 15, width: 18, height: 16), xRadius: 2, yRadius: 2)
        p.lineWidth = 2.2
        p.stroke()
    }

    private func drawEllipseIcon() {
        NSColor.white.setStroke()
        let p = NSBezierPath(ovalIn: NSRect(x: 13, y: 15, width: 20, height: 16))
        p.lineWidth = 2.2
        p.stroke()
    }

    private func drawLineIcon() {
        NSColor.white.setStroke()
        let p = NSBezierPath()
        p.move(to: NSPoint(x: 14, y: 16))
        p.line(to: NSPoint(x: 32, y: 30))
        p.lineWidth = 2.4
        p.lineCapStyle = .round
        p.stroke()
    }

    private func drawArrowIcon() {
        NSColor.white.setStroke()
        let a = NSPoint(x: 13, y: 15)
        let b = NSPoint(x: 32, y: 31)
        let p = NSBezierPath()
        p.move(to: a)
        p.line(to: b)
        let ang = atan2(b.y - a.y, b.x - a.x)
        let len: CGFloat = 9
        let p1 = NSPoint(x: b.x + cos(ang + .pi - 0.5) * len, y: b.y + sin(ang + .pi - 0.5) * len)
        let p2 = NSPoint(x: b.x + cos(ang + .pi + 0.5) * len, y: b.y + sin(ang + .pi + 0.5) * len)
        p.move(to: p1)
        p.line(to: b)
        p.line(to: p2)
        p.lineWidth = 2.2
        p.lineCapStyle = .round
        p.lineJoinStyle = .round
        p.stroke()
    }

    override func mouseDown(with event: NSEvent) {
        downPoint = NSEvent.mouseLocation
        originAtDown = window?.frame.origin ?? .zero
        moved = false
    }

    override func mouseDragged(with event: NSEvent) {
        let p = NSEvent.mouseLocation
        let dx = p.x - downPoint.x, dy = p.y - downPoint.y
        if abs(dx) + abs(dy) > 3 { moved = true }
        window?.setFrameOrigin(NSPoint(x: originAtDown.x + dx, y: originAtDown.y + dy))
        owner?.alignPanel()
    }

    override func mouseUp(with event: NSEvent) {
        if !moved { owner?.togglePanelFromBall() }
    }
}

// MARK: - Color dot

class ColorDot: NSView {
    let index: Int
    weak var owner: AppDelegate?
    init(index: Int, owner: AppDelegate, frame: NSRect) {
        self.index = index; self.owner = owner
        super.init(frame: frame)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        let r = bounds.insetBy(dx: 3, dy: 3)
        colorFromHex(palette[index]).setFill()
        NSBezierPath(ovalIn: r).fill()
        if owner?.color == palette[index] {
            NSColor.white.setStroke()
            let s = NSBezierPath(ovalIn: r.insetBy(dx: -2, dy: -2)); s.lineWidth = 1.6; s.stroke()
        }
    }
    override func mouseDown(with event: NSEvent) { owner?.selectColor(index) }
}

// MARK: - Color swatch & popover palette

class ColorSwatch: NSView {
    weak var owner: AppDelegate?
    init(owner: AppDelegate, frame: NSRect) { self.owner = owner; super.init(frame: frame) }
    required init?(coder: NSCoder) { fatalError() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        let r = bounds.insetBy(dx: 2, dy: 2)
        let p = NSBezierPath(roundedRect: r, xRadius: 5, yRadius: 5)
        colorFromHex(owner?.color ?? palette[0]).setFill()
        p.fill()
        NSColor.white.withAlphaComponent(0.85).setStroke()
        p.lineWidth = 1.6
        p.stroke()
    }

    override func mouseDown(with event: NSEvent) { owner?.toggleColorPopover() }
}

class PaletteView: NSView {
    weak var owner: AppDelegate?
    private let dotSize: CGFloat = 22
    private let spacing: CGFloat = 28
    private let pad: CGFloat = 12

    init(owner: AppDelegate, frame: NSRect) {
        self.owner = owner
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor(calibratedWhite: 0.13, alpha: 0.97).cgColor
        layer?.cornerRadius = 12
        layer?.shadowColor = NSColor.black.cgColor
        layer?.shadowOpacity = 0.35
        layer?.shadowRadius = 10
        layer?.shadowOffset = CGSize(width: 0, height: -3)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private func dotRect(_ i: Int) -> NSRect {
        NSRect(x: pad + CGFloat(i) * spacing, y: (bounds.height - dotSize) / 2, width: dotSize, height: dotSize)
    }

    override func draw(_ dirtyRect: NSRect) {
        for i in 0..<palette.count {
            let r = dotRect(i)
            colorFromHex(palette[i]).setFill()
            NSBezierPath(ovalIn: r).fill()
            if owner?.color == palette[i] {
                NSColor.white.setStroke()
                let s = NSBezierPath(ovalIn: r.insetBy(dx: -2, dy: -2)); s.lineWidth = 1.7; s.stroke()
            }
        }
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        for i in 0..<palette.count {
            if dotRect(i).contains(p) {
                owner?.selectColor(i)
                owner?.hideColorPopover()
                return
            }
        }
    }
}

// MARK: - Toolbar panel

class FirstMouseButton: NSButton {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

class PanelView: NSView {
    weak var owner: AppDelegate?
    private var toolButtons: [NSButton] = []
    private var modeButtons: [NSButton] = []
    private var widthLabel: NSTextField!
    private var ballToggleButton: NSButton!
    var swatch: ColorSwatch?

    private let unselectedColor = NSColor(calibratedWhite: 0.30, alpha: 1)

    init(owner: AppDelegate, frame: NSRect) { self.owner = owner; super.init(frame: frame) }
    required init?(coder: NSCoder) { fatalError() }

    func build() {
        wantsLayer = true
        layer?.backgroundColor = NSColor(calibratedWhite: 0.13, alpha: 0.96).cgColor
        layer?.cornerRadius = 12
        layer?.masksToBounds = false
        layer?.shadowColor = NSColor.black.cgColor
        layer?.shadowOpacity = 0.35
        layer?.shadowRadius = 12
        layer?.shadowOffset = CGSize(width: 0, height: -4)

        func button(_ title: String, _ action: Selector, _ tag: Int, _ x: CGFloat, _ w: CGFloat, _ y: CGFloat) -> NSButton {
            let b = FirstMouseButton(title: title, target: owner, action: action)
            b.tag = tag
            b.frame = NSRect(x: x, y: y, width: w, height: 30)
            b.isBordered = false
            b.wantsLayer = true
            b.layer?.cornerRadius = 7
            b.layer?.backgroundColor = unselectedColor.cgColor
            b.attributedTitle = NSAttributedString(string: title, attributes: [
                .foregroundColor: NSColor.white,
                .font: NSFont.systemFont(ofSize: 12, weight: .medium)
            ])
            b.contentTintColor = .white
            addSubview(b)
            return b
        }

        // Row 1: clear (leftmost), draw / pass
        _ = button("清空", #selector(AppDelegate.clearAll), 0, 12, 64, 56)
        modeButtons.append(button("绘制模式", #selector(AppDelegate.setDraw), 0, 86, 84, 56))
        modeButtons.append(button("穿透模式", #selector(AppDelegate.setPass), 1, 176, 84, 56))

        let tip = NSTextField(labelWithString: "左键画 · 右键擦")
        tip.frame = NSRect(x: 270, y: 60, width: 160, height: 22)
        tip.font = .systemFont(ofSize: 11)
        tip.textColor = NSColor(calibratedWhite: 0.78, alpha: 1)
        addSubview(tip)

        ballToggleButton = button("隐藏球", #selector(AppDelegate.toggleBall), 0, 442, 74, 56)
        _ = button("退出", #selector(AppDelegate.quitApp), 0, 524, 44, 56)

        // Row 2: tools (order matches Tool.allCases)
        let names = ["自由", "矩形", "圆形", "直线", "箭头"]
        for (i, name) in names.enumerated() {
            toolButtons.append(button(name, #selector(AppDelegate.selectTool(_:)), i, 12 + CGFloat(i) * 68, 62, 12))
        }

        // 单一颜色块，点击弹出调色板
        let sw = ColorSwatch(owner: owner!, frame: NSRect(x: 364, y: 14, width: 26, height: 26))
        swatch = sw
        addSubview(sw)

        _ = button("−", #selector(AppDelegate.widthDown), 0, 430, 26, 12)
        widthLabel = NSTextField(labelWithString: "")
        widthLabel.frame = NSRect(x: 458, y: 12, width: 30, height: 28)
        widthLabel.alignment = .center
        widthLabel.font = .systemFont(ofSize: 12, weight: .bold)
        widthLabel.textColor = .white
        addSubview(widthLabel)
        _ = button("+", #selector(AppDelegate.widthUp), 0, 490, 26, 12)

        refresh()
    }

    private func setButtonBackground(_ b: NSButton, selected: Bool, selectedColor: NSColor) {
        b.layer?.backgroundColor = (selected ? selectedColor : unselectedColor).cgColor
    }

    private func setButtonTitle(_ b: NSButton, _ title: String) {
        b.attributedTitle = NSAttributedString(string: title, attributes: [
            .foregroundColor: NSColor.white,
            .font: NSFont.systemFont(ofSize: 12, weight: .medium)
        ])
    }

    func refresh() {
        guard let o = owner else { return }
        for (i, b) in toolButtons.enumerated() {
            setButtonBackground(b, selected: Tool.allCases[i] == o.tool, selectedColor: .systemRed)
        }
        for (i, b) in modeButtons.enumerated() {
            let selected = (i == 0 && o.mode == .draw) || (i == 1 && o.mode == .pass)
            setButtonBackground(b, selected: selected, selectedColor: .systemBlue)
        }
        swatch?.needsDisplay = true
        widthLabel.stringValue = String(Int(o.width))
        setButtonTitle(ballToggleButton, o.isBallVisible ? "隐藏球" : "显示球")
    }
}

// MARK: - Controller

class AppDelegate: NSObject, NSApplicationDelegate {
    var objects: [DrawObject] = [] { didSet { save() } }
    var mode: Mode = .draw {
        didSet { applyMode() }
    }
    var tool: Tool = .pen {
        didSet {
            panel?.refresh()
            ballWindow?.contentView?.needsDisplay = true
        }
    }
    var color: String = palette[0] {
        didSet {
            panel?.refresh()
            colorPopView?.needsDisplay = true
            ballWindow?.contentView?.needsDisplay = true
        }
    }
    var width: Double = 3 { didSet { panel?.refresh() } }

    private var overlays: [OverlayWindow] = []
    private var ballWindow: FloatWindow!
    private var panelWindow: FloatWindow!
    private var panel: PanelView?
    private var panelVisible = false
    private var colorPopWindow: FloatWindow!
    private var colorPopView: PaletteView?
    private var colorPopVisible = false
    private var statusItem: NSStatusItem!
    private var globalClickMonitor: Any?
    private var localClickMonitor: Any?
    private var anchorFromStatusBar = false

    var isBallVisible: Bool { ballWindow?.isVisible ?? false }

    private let key = "redframe.objects.v1"

    func applicationDidFinishLaunching(_ n: Notification) {
        load()
        buildStatusBar()
        buildOverlays()
        buildBall()
        buildPanel()
        buildColorPopover()
        installClickMonitors()
        mode = .pass
    }

    private func buildStatusBar() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let btn = statusItem.button {
            btn.image = statusPencilIcon()
            btn.imagePosition = .imageOnly
            btn.toolTip = "红框标注工具"
            btn.target = self
            btn.action = #selector(statusItemClicked(_:))
            btn.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
    }

    private func statusPencilIcon() -> NSImage {
        if let sym = NSImage(systemSymbolName: "pencil", accessibilityDescription: "红框标注工具") {
            let cfg = NSImage.SymbolConfiguration(pointSize: 15, weight: .regular)
            if let img = sym.withSymbolConfiguration(cfg) {
                img.isTemplate = true
                return img
            }
        }
        // Fallback: simple diagonal pencil
        let img = NSImage(size: NSSize(width: 18, height: 18))
        img.lockFocus()
        NSColor.black.setFill()
        let c = NSPoint(x: 9, y: 9)
        let d: CGFloat = 0.70710678
        func P(_ s: CGFloat, _ off: CGFloat) -> NSPoint {
            NSPoint(x: c.x + d * s - d * off, y: c.y + d * s + d * off)
        }
        let w: CGFloat = 5
        let p = NSBezierPath()
        p.move(to: P(-8, 0))
        p.line(to: P(-4.5, w / 2))
        p.line(to: P(6.5, w / 2))
        p.line(to: P(6.5, -w / 2))
        p.line(to: P(-4.5, -w / 2))
        p.close()
        p.fill()
        img.unlockFocus()
        img.isTemplate = true
        return img
    }

    private func statusButtonScreenRect() -> NSRect? {
        guard let btn = statusItem?.button, let win = btn.window else { return nil }
        return win.convertToScreen(btn.convert(btn.bounds, to: nil))
    }

    @objc private func statusItemClicked(_ sender: Any?) {
        if panelVisible && anchorFromStatusBar {
            togglePanel()
            return
        }
        anchorFromStatusBar = true
        if panelVisible {
            // 从悬浮球展开的面板：立即收起并从状态栏重新展开
            panelVisible = false
            panel?.layer?.removeAllAnimations()
            panel?.layer?.transform = CATransform3DIdentity
            panelWindow.orderOut(nil)
        }
        togglePanel()
    }

    func togglePanelFromBall() {
        anchorFromStatusBar = false
        togglePanel()
    }

    private func buildOverlays() {
        overlays = NSScreen.screens.map { OverlayWindow(screen: $0, owner: self) }
    }

    private func buildBall() {
        let size: CGFloat = 46
        let primary = NSScreen.screens.first { $0.frame.origin.x == 0 && $0.frame.origin.y == 0 } ?? NSScreen.screens.first
        let vf = primary?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let origin = NSPoint(x: vf.maxX - size - 16, y: vf.maxY - size - 16)
        ballWindow = FloatWindow(contentRect: NSRect(origin: origin, size: NSSize(width: size, height: size)),
                                 styleMask: [.borderless], backing: .buffered, defer: false)
        ballWindow.isOpaque = false
        ballWindow.backgroundColor = .clear
        ballWindow.hasShadow = true
        ballWindow.level = floatLevel
        ballWindow.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        ballWindow.contentView = BallView(owner: self, frame: NSRect(origin: .zero, size: NSSize(width: size, height: size)))
        ballWindow.orderFrontRegardless()
    }

    private func buildPanel() {
        let w: CGFloat = 580, h: CGFloat = 100
        panelWindow = FloatWindow(contentRect: NSRect(x: 0, y: 0, width: w, height: h),
                                  styleMask: [.borderless], backing: .buffered, defer: false)
        panelWindow.isOpaque = false
        panelWindow.backgroundColor = .clear
        panelWindow.hasShadow = false
        panelWindow.level = floatLevel
        panelWindow.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        let pv = PanelView(owner: self, frame: NSRect(origin: .zero, size: NSSize(width: w, height: h)))
        pv.build()
        panel = pv
        panelWindow.contentView = pv
        alignPanel()
    }

    private func buildColorPopover() {
        let dot: CGFloat = 22, spacing: CGFloat = 28, pad: CGFloat = 12
        let w = pad * 2 + CGFloat(palette.count - 1) * spacing + dot
        let h: CGFloat = 44
        colorPopWindow = FloatWindow(contentRect: NSRect(x: 0, y: 0, width: w, height: h),
                                     styleMask: [.borderless], backing: .buffered, defer: false)
        colorPopWindow.isOpaque = false
        colorPopWindow.backgroundColor = .clear
        colorPopWindow.hasShadow = false
        colorPopWindow.level = floatLevel
        colorPopWindow.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        let pv = PaletteView(owner: self, frame: NSRect(origin: .zero, size: NSSize(width: w, height: h)))
        colorPopView = pv
        colorPopWindow.contentView = pv
    }

    private func alignColorPopover() {
        guard let pop = colorPopWindow, let sw = panel?.swatch,
              let swWindow = sw.window else { return }
        let sr = swWindow.convertToScreen(sw.convert(sw.bounds, to: nil))
        let screen = swWindow.screen ?? NSScreen.main
        let vf = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let x = min(max(vf.minX + 8, sr.midX - pop.frame.width / 2), vf.maxX - pop.frame.width - 8)
        var y = panelWindow.frame.minY - pop.frame.height - 8
        if y < vf.minY + 8 { y = panelWindow.frame.maxY + 8 }
        pop.setFrameOrigin(NSPoint(x: x, y: y))
    }

    func toggleColorPopover() {
        if colorPopVisible { hideColorPopover(); return }
        alignColorPopover()
        colorPopView?.needsDisplay = true
        colorPopWindow.orderFrontRegardless()
        colorPopVisible = true
    }

    func hideColorPopover() {
        guard colorPopVisible else { return }
        colorPopWindow.orderOut(nil)
        colorPopVisible = false
    }

    func alignPanel() {
        guard let ball = ballWindow, let pw = panelWindow else { return }
        let screen = ball.screen ?? NSScreen.main
        let vf = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        if anchorFromStatusBar, let sr = statusButtonScreenRect() {
            let x = min(max(vf.minX + 8, sr.midX - pw.frame.width / 2), vf.maxX - pw.frame.width - 8)
            let y = max(vf.minY + 8, sr.minY - pw.frame.height - 10)
            pw.setFrameOrigin(NSPoint(x: x, y: y))
            return
        }
        // 面板展开在球左侧，不与球重叠；靠边时夹回可见区域
        var x = ball.frame.minX - pw.frame.width - 10
        if x < vf.minX + 8 { x = vf.maxX - pw.frame.width - 8 }
        let y = min(max(vf.minY + 8, ball.frame.midY - pw.frame.height / 2), vf.maxY - pw.frame.height - 8)
        pw.setFrameOrigin(NSPoint(x: x, y: y))
    }

    /// Anchor the panel layer at a point just right of its right edge (≈ ball center),
    /// so scale animations pop out of the ball and shrink back into it.
    private func setBubbleAnchor() {
        guard let v = panel, let layer = v.layer else { return }
        let w = v.bounds.width, h = v.bounds.height
        let anchorX = w + 30
        layer.anchorPoint = CGPoint(x: anchorX / w, y: 0.5)
        layer.position = CGPoint(x: anchorX, y: h / 2)
    }

    func togglePanel() {
        panelVisible.toggle()
        guard let layer = panel?.layer else {
            if panelVisible { alignPanel(); panelWindow.orderFrontRegardless() }
            else { panelWindow.orderOut(nil) }
            return
        }
        if panelVisible {
            alignPanel()
            panelWindow.orderFrontRegardless()
            panel?.refresh()
            setBubbleAnchor()
            layer.removeAllAnimations()
            layer.transform = CATransform3DIdentity

            // Bubble-pop: plain ease-out scale from ball, no bounce
            let pop = CABasicAnimation(keyPath: "transform.scale")
            pop.fromValue = 0.02
            pop.toValue = 1.0
            pop.duration = 0.16
            pop.timingFunction = CAMediaTimingFunction(name: .easeOut)
            layer.add(pop, forKey: "bubblePop")
        } else {
            hideColorPopover()
            setBubbleAnchor()
            layer.removeAllAnimations()
            layer.transform = CATransform3DIdentity

            // Shrink back into the ball
            let shrink = CABasicAnimation(keyPath: "transform.scale")
            shrink.fromValue = 1.0
            shrink.toValue = 0.02
            shrink.duration = 0.17
            shrink.timingFunction = CAMediaTimingFunction(name: .easeIn)
            shrink.fillMode = .forwards
            shrink.isRemovedOnCompletion = false
            CATransaction.begin()
            CATransaction.setCompletionBlock { [weak self] in
                guard let self = self else { return }
                if !self.panelVisible {
                    self.panelWindow.orderOut(nil)
                    self.panel?.layer?.removeAllAnimations()
                    self.panel?.layer?.transform = CATransform3DIdentity
                }
            }
            layer.add(shrink, forKey: "bubbleShrink")
            CATransaction.commit()
        }
    }

    /// 开始绘制/擦除时自动收起面板
    func collapsePanel() {
        if panelVisible { togglePanel() }
    }

    // MARK: Outside-click monitor (收起面板)

    private func installClickMonitors() {
        let mask: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] _ in
            self?.handleOutsideClick()
        }
        localClickMonitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            self?.handleOutsideClick()
            return event
        }
    }

    private func handleOutsideClick() {
        let p = NSEvent.mouseLocation
        if let sr = statusButtonScreenRect(), sr.contains(p) { return }
        if colorPopVisible {
            let inPop = colorPopWindow.frame.contains(p)
            var inSwatch = false
            if let sw = panel?.swatch, let win = sw.window {
                inSwatch = win.convertToScreen(sw.convert(sw.bounds, to: nil)).contains(p)
            }
            if inPop || inSwatch {
                return
            }
            hideColorPopover()
        }
        guard panelVisible else { return }
        if panelWindow.frame.contains(p) { return }
        if ballWindow.frame.contains(p) { return }
        collapsePanel()
    }

    @objc func toggleBall() {
        if ballWindow.isVisible {
            hideColorPopover()
            ballWindow.orderOut(nil); panelWindow.orderOut(nil); panelVisible = false
        } else {
            ballWindow.orderFrontRegardless()
            if panelVisible { panelWindow.orderFrontRegardless() }
        }
        panel?.refresh()
    }

    private func applyMode() {
        let drawing = mode == .draw
        for o in overlays {
            o.ignoresMouseEvents = !drawing
            if drawing {
                o.makeKeyAndOrderFront(nil)
                if let v = o.contentView { o.makeFirstResponder(v) }
            } else {
                o.orderFrontRegardless()
            }
            if let v = o.contentView { o.invalidateCursorRects(for: v) }
        }
        if drawing {
            NSApp.activate(ignoringOtherApps: true)
        } else {
            NSApp.deactivate()
        }
        // 悬浮球/面板始终在最上层、可点击
        ballWindow.orderFrontRegardless()
        if panelVisible { panelWindow.orderFrontRegardless() }
        panel?.refresh()
        redraw()
    }

    @objc func setDraw() { mode = .draw; if !panelVisible { togglePanel() } }
    @objc func setPass() { mode = .pass }

    @objc func selectTool(_ sender: NSButton) { tool = Tool.allCases[sender.tag] }
    func selectColor(_ i: Int) { color = palette[i] }
    @objc func widthDown() { width = max(1, width - 1) }
    @objc func widthUp() { width = min(20, width + 1) }

    @objc func clearAll() {
        objects.removeAll()
        mode = .pass
        panel?.refresh()
        redraw()
    }

    @objc func undo() {
        guard !objects.isEmpty else { return }
        objects.removeLast()
        redraw()
    }

    func addObject(_ o: DrawObject) { objects.append(o); redraw() }

    // MARK: Geometry helpers for partial erasing

    /// Convert any object into one or more polylines (screen coords) for clipping.
    private func polylines(for obj: DrawObject) -> [[PPoint]] {
        let pts = obj.pts
        switch obj.tool {
        case .pen:
            return pts.count >= 2 ? [pts] : []
        case .line:
            return pts.count >= 2 ? [[pts[0], pts[1]]] : []
        case .rect:
            guard pts.count >= 2 else { return [] }
            let a = pts[0].point, b = pts[1].point
            let x0 = min(a.x, b.x), x1 = max(a.x, b.x)
            let y0 = min(a.y, b.y), y1 = max(a.y, b.y)
            let p1 = PPoint(NSPoint(x: x0, y: y0))
            let p2 = PPoint(NSPoint(x: x1, y: y0))
            let p3 = PPoint(NSPoint(x: x1, y: y1))
            let p4 = PPoint(NSPoint(x: x0, y: y1))
            return [[p1, p2, p3, p4, p1]]
        case .ellipse:
            guard pts.count >= 2 else { return [] }
            let a = pts[0].point, b = pts[1].point
            let cx = (a.x + b.x) / 2, cy = (a.y + b.y) / 2
            let rx = abs(b.x - a.x) / 2, ry = abs(b.y - a.y) / 2
            let perim = CGFloat.pi * (rx + ry) * 1.5
            let n = min(720, max(72, Int(perim / 3)))
            var arr: [PPoint] = []
            arr.reserveCapacity(n + 1)
            for i in 0...n {
                let t = CGFloat(i) / CGFloat(n) * 2 * .pi
                arr.append(PPoint(NSPoint(x: cx + cos(t) * rx, y: cy + sin(t) * ry)))
            }
            return [arr]
        case .arrow:
            guard pts.count >= 2 else { return [] }
            let a = pts[0].point, b = pts[1].point
            let ang = atan2(b.y - a.y, b.x - a.x)
            let len = max(12, CGFloat(obj.width) * 4)
            let p1 = NSPoint(x: b.x + cos(ang + .pi - 0.45) * len, y: b.y + sin(ang + .pi - 0.45) * len)
            let p2 = NSPoint(x: b.x + cos(ang + .pi + 0.45) * len, y: b.y + sin(ang + .pi + 0.45) * len)
            return [[pts[0], pts[1]], [PPoint(p1), pts[1], PPoint(p2)]]
        }
    }

    /// Parameter intervals of segment a->b that lie OUTSIDE the circle (center c, radius r).
    private func segmentOutside(_ a: NSPoint, _ b: NSPoint, _ c: NSPoint, _ r: CGFloat) -> [(CGFloat, CGFloat)] {
        let dx = b.x - a.x, dy = b.y - a.y
        let fx = a.x - c.x, fy = a.y - c.y
        let qa = dx * dx + dy * dy
        if qa < 1e-9 {
            return (fx * fx + fy * fy >= r * r) ? [(0, 1)] : []
        }
        let qb = 2 * (fx * dx + fy * dy)
        let qc = fx * fx + fy * fy - r * r
        let disc = qb * qb - 4 * qa * qc
        if disc <= 0 { return [(0, 1)] } // entire segment outside (or tangent)
        let sq = sqrt(disc)
        let r1 = (-qb - sq) / (2 * qa)
        let r2 = (-qb + sq) / (2 * qa)
        var res: [(CGFloat, CGFloat)] = []
        let e1 = min(max(r1, 0), 1)
        if e1 > 0.0001 { res.append((0, e1)) }
        let s2 = min(max(r2, 0), 1)
        if s2 < 0.9999 { res.append((s2, 1)) }
        return res
    }

    /// Remove the parts of a polyline inside the circle; return remaining sub-polylines.
    private func subtractCircle(from pts: [PPoint], center: NSPoint, radius: CGFloat) -> [[PPoint]] {
        guard pts.count >= 2 else { return [] }
        var pieces: [[PPoint]] = []
        var current: [NSPoint] = []
        let eps: CGFloat = 0.05

        func flush() {
            if current.count >= 2 { pieces.append(current.map { PPoint($0) }) }
            current = []
        }

        for i in 0..<(pts.count - 1) {
            let a = pts[i].point, b = pts[i + 1].point
            let intervals = segmentOutside(a, b, center, radius)
            if intervals.isEmpty {
                flush()
                continue
            }
            for (idx, iv) in intervals.enumerated() {
                let p0 = NSPoint(x: a.x + (b.x - a.x) * iv.0, y: a.y + (b.y - a.y) * iv.0)
                let p1 = NSPoint(x: a.x + (b.x - a.x) * iv.1, y: a.y + (b.y - a.y) * iv.1)
                if let last = current.last, hypot(last.x - p0.x, last.y - p0.y) <= eps {
                    if hypot(last.x - p1.x, last.y - p1.y) > 0.0001 { current.append(p1) }
                } else {
                    flush()
                    current = [p0]
                    if hypot(p0.x - p1.x, p0.y - p1.y) > 0.0001 { current.append(p1) }
                }
                if idx < intervals.count - 1 { flush() }
            }
        }
        flush()
        return pieces
    }

    func erase(at center: NSPoint, radius: CGFloat) {
        var kept: [DrawObject] = []
        for obj in objects {
            let polys = polylines(for: obj)
            if polys.isEmpty { continue }
            var pieces: [[PPoint]] = []
            for poly in polys {
                pieces.append(contentsOf: subtractCircle(from: poly, center: center, radius: radius))
            }
            // Untouched object: keep original type/points
            var untouched = pieces.count == polys.count
            if untouched {
                for (pa, pb) in zip(pieces, polys) {
                    if pa.count != pb.count { untouched = false; break }
                    for (p1, p2) in zip(pa, pb) {
                        if abs(p1.x - p2.x) > 1e-6 || abs(p1.y - p2.y) > 1e-6 { untouched = false; break }
                    }
                    if !untouched { break }
                }
            }
            if untouched {
                kept.append(obj)
            } else {
                for piece in pieces where piece.count >= 2 {
                    kept.append(DrawObject(tool: .pen, pts: piece, color: obj.color, width: obj.width))
                }
            }
        }
        objects = kept
        redraw()
    }

    private func redraw() { for o in overlays { o.contentView?.needsDisplay = true } }

    @objc func quitApp() { NSApp.terminate(nil) }

    private func save() {
        do { UserDefaults.standard.set(try JSONEncoder().encode(objects), forKey: key) }
        catch { NSLog("save: \(error)") }
    }
    private func load() {
        guard let d = UserDefaults.standard.data(forKey: key) else { return }
        do { objects = try JSONDecoder().decode([DrawObject].self, from: d) }
        catch { NSLog("load: \(error)") }
    }
}


// MARK: - Entry point (manual setup: reliable across launch contexts)
let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
