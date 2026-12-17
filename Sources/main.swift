import AppKit
import QuartzCore
import UniformTypeIdentifiers
import Carbon.HIToolbox

// MARK: - Model

enum Tool: String, Codable, CaseIterable {
    case pen, highlighter, laser, select, rect, ellipse, line, dashedLine, arrow, triangle

    var isShape: Bool {
        switch self {
        case .rect, .ellipse, .line, .dashedLine, .arrow, .triangle: return true
        default: return false
        }
    }
    var isFreehand: Bool { self == .pen || self == .highlighter }
}

struct PPoint: Codable, Equatable {
    var x: Double
    var y: Double
    init(_ p: NSPoint) { x = Double(p.x); y = Double(p.y) }
    init(x: Double, y: Double) { self.x = x; self.y = y }
    var point: NSPoint { NSPoint(x: CGFloat(x), y: CGFloat(y)) }
}

struct DrawObject: Codable, Equatable {
    var tool: Tool
    var pts: [PPoint]
    var color: String
    var width: Double
    var angle: Double
    /// True for pieces cut out of shapes: render exact straight segments, never spline-smoothed.
    var rawPolyline: Bool

    init(tool: Tool, pts: [PPoint], color: String, width: Double, angle: Double = 0, rawPolyline: Bool = false) {
        self.tool = tool
        self.pts = pts
        self.color = color
        self.width = width
        self.angle = angle
        self.rawPolyline = rawPolyline
    }

    enum CodingKeys: String, CodingKey { case tool, pts, color, width, angle, rawPolyline }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        tool = try c.decode(Tool.self, forKey: .tool)
        pts = try c.decode([PPoint].self, forKey: .pts)
        color = try c.decode(String.self, forKey: .color)
        width = try c.decode(Double.self, forKey: .width)
        angle = try c.decodeIfPresent(Double.self, forKey: .angle) ?? 0
        rawPolyline = try c.decodeIfPresent(Bool.self, forKey: .rawPolyline) ?? false
    }
}

struct HistoryEntry: Codable, Equatable {
    var date: Date
    var objects: [DrawObject]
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

let highlighterAlpha: CGFloat = 0.45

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

func drawingScale() -> CGFloat {
    let f = (NSScreen.main ?? NSScreen.screens.first)?.frame ?? NSRect(x: 0, y: 0, width: 1920, height: 1080)
    return min(f.width / 1920, f.height / 1080)
}

func screenDisplayID(of screen: NSScreen) -> CGDirectDisplayID {
    (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
}

/// Overlay covers the screen except the menu bar strip (keeps menu bar usable).
func overlayFrame(for screen: NSScreen) -> NSRect {
    let sf = screen.frame
    let menuH = sf.maxY - screen.visibleFrame.maxY
    return NSRect(x: sf.minX, y: sf.minY, width: sf.width, height: sf.height - menuH)
}

func rectNearlyEqual(_ a: NSRect, _ b: NSRect, tol: CGFloat = 0.5) -> Bool {
    abs(a.origin.x - b.origin.x) <= tol && abs(a.origin.y - b.origin.y) <= tol &&
        abs(a.size.width - b.size.width) <= tol && abs(a.size.height - b.size.height) <= tol
}

// MARK: - Geometry helpers

func rotVec(_ v: NSPoint, deg: CGFloat) -> NSPoint {
    let r = deg * .pi / 180
    let co = cos(r), si = sin(r)
    return NSPoint(x: v.x * co - v.y * si, y: v.x * si + v.y * co)
}

func rotPoint(_ p: NSPoint, around c: NSPoint, deg: CGFloat) -> NSPoint {
    let v = rotVec(NSPoint(x: p.x - c.x, y: p.y - c.y), deg: deg)
    return NSPoint(x: c.x + v.x, y: c.y + v.y)
}

func bbox(_ pts: [NSPoint]) -> NSRect {
    guard let first = pts.first else { return .zero }
    var r = NSRect(origin: first, size: .zero)
    for p in pts.dropFirst() { r = r.union(NSRect(origin: p, size: .zero)) }
    return r
}

func shapeCenter(_ obj: DrawObject) -> NSPoint {
    guard obj.pts.count >= 2 else { return obj.pts.first?.point ?? .zero }
    let a = obj.pts[0].point, b = obj.pts[1].point
    return NSPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
}

/// Unrotated geometry for any object.
func basePolylines(for obj: DrawObject) -> [[PPoint]] {
    switch obj.tool {
    case .pen, .highlighter:
        return obj.pts.count >= 2 ? [obj.pts] : []
    case .line, .dashedLine:
        guard obj.pts.count >= 2 else { return [] }
        return [[obj.pts[0], obj.pts[1]]]
    case .rect:
        guard obj.pts.count >= 2 else { return [] }
        let a = obj.pts[0].point, b = obj.pts[1].point
        let x0 = min(a.x, b.x), x1 = max(a.x, b.x), y0 = min(a.y, b.y), y1 = max(a.y, b.y)
        return [[PPoint(NSPoint(x: x0, y: y0)), PPoint(NSPoint(x: x1, y: y0)),
                 PPoint(NSPoint(x: x1, y: y1)), PPoint(NSPoint(x: x0, y: y1)),
                 PPoint(NSPoint(x: x0, y: y0))]]
    case .ellipse:
        guard obj.pts.count >= 2 else { return [] }
        let a = obj.pts[0].point, b = obj.pts[1].point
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
    case .triangle:
        guard obj.pts.count >= 2 else { return [] }
        let a = obj.pts[0].point, b = obj.pts[1].point
        let x0 = min(a.x, b.x), x1 = max(a.x, b.x), y0 = min(a.y, b.y), y1 = max(a.y, b.y)
        let apex = PPoint(NSPoint(x: (x0 + x1) / 2, y: y1))
        let bl = PPoint(NSPoint(x: x0, y: y0))
        let br = PPoint(NSPoint(x: x1, y: y0))
        return [[apex, bl, br, apex]]
    case .arrow:
        guard obj.pts.count >= 2 else { return [] }
        let a = obj.pts[0].point, b = obj.pts[1].point
        let ang = atan2(b.y - a.y, b.x - a.x)
        let len = max(12, CGFloat(obj.width) * 4)
        let p1 = NSPoint(x: b.x + cos(ang + .pi - 0.45) * len, y: b.y + sin(ang + .pi - 0.45) * len)
        let p2 = NSPoint(x: b.x + cos(ang + .pi + 0.45) * len, y: b.y + sin(ang + .pi + 0.45) * len)
        return [[obj.pts[0], obj.pts[1]], [PPoint(p1), obj.pts[1], PPoint(p2)]]
    default:
        return []
    }
}

func worldPolylines(for obj: DrawObject) -> [[PPoint]] {
    let base = basePolylines(for: obj)
    guard obj.tool.isShape, abs(obj.angle) > 0.0001 else { return base }
    let c = shapeCenter(obj)
    return base.map { poly in
        poly.map { PPoint(rotPoint($0.point, around: c, deg: CGFloat(obj.angle))) }
    }
}

func pointSegmentDistance(_ p: NSPoint, _ a: NSPoint, _ b: NSPoint) -> CGFloat {
    let dx = b.x - a.x, dy = b.y - a.y
    let len2 = dx * dx + dy * dy
    if len2 < 1e-9 { return hypot(p.x - a.x, p.y - a.y) }
    var t = ((p.x - a.x) * dx + (p.y - a.y) * dy) / len2
    t = min(max(t, 0), 1)
    return hypot(p.x - (a.x + t * dx), p.y - (a.y + t * dy))
}

func hitObject(_ obj: DrawObject, at p: NSPoint) -> Bool {
    let tol = max(CGFloat(obj.width) / 2 + 5, 9)
    for poly in worldPolylines(for: obj) {
        if poly.count == 1 {
            if hypot(p.x - poly[0].point.x, p.y - poly[0].point.y) <= tol { return true }
            continue
        }
        for i in 0..<(poly.count - 1) {
            if pointSegmentDistance(p, poly[i].point, poly[i + 1].point) <= tol { return true }
        }
    }
    return false
}

/// Endpoints / corners available for smart endpoint snapping.
func snapPoints(for obj: DrawObject) -> [NSPoint] {
    switch obj.tool {
    case .pen:
        guard obj.pts.count >= 2 else { return [] }
        return [obj.pts.first!.point, obj.pts.last!.point]
    case .line, .dashedLine, .arrow:
        guard obj.pts.count >= 2 else { return [] }
        let c = shapeCenter(obj)
        let a = abs(obj.angle) > 0.0001 ? rotPoint(obj.pts[0].point, around: c, deg: CGFloat(obj.angle)) : obj.pts[0].point
        let b = abs(obj.angle) > 0.0001 ? rotPoint(obj.pts[1].point, around: c, deg: CGFloat(obj.angle)) : obj.pts[1].point
        return [a, b]
    case .rect, .triangle:
        guard let poly = worldPolylines(for: obj).first, poly.count > 1 else { return [] }
        return poly.dropLast().map { $0.point }
    default:
        return []
    }
}

func pointLineSignedDistance(_ a: NSPoint, _ b: NSPoint, _ p: NSPoint) -> CGFloat {
    let dx = b.x - a.x, dy = b.y - a.y
    let len = hypot(dx, dy)
    if len < 1e-6 { return hypot(p.x - a.x, p.y - a.y) }
    return (dx * (p.y - a.y) - dy * (p.x - a.x)) / len
}

/// Loose "is this freehand stroke really a straight line" check (idea lifted from Inkeys).
func looksLikeLine(_ pts: [NSPoint], scale: CGFloat) -> Bool {
    guard pts.count >= 2 else { return false }
    if pts.count <= 2 { return true }
    let a = pts[0], b = pts[pts.count - 1]
    let d = hypot(b.x - a.x, b.y - a.y)
    if d < 120 * scale { return false }
    let tol = max(15.0, 0.03409 * (d / scale) + 10.9092) * scale

    var minD: CGFloat = 0, maxD: CGFloat = 0
    var minDis = d
    for i in 1..<(pts.count - 1) {
        let sd = pointLineSignedDistance(a, b, pts[i])
        if abs(sd) > tol { return false }
        minD = min(minD, sd); maxD = max(maxD, sd)
        let td = hypot(pts[i].x - b.x, pts[i].y - b.y)
        minDis = min(minDis, td)
        if td > minDis + d / 4 { return false }
    }

    let disparity = maxD - minD
    if disparity >= 5 * scale {
        var trend = 0
        var markMax = maxD, markMin = minD
        let minFluct = max(5 * scale, disparity / 3)
        var fluctuates = 0
        for i in 1..<(pts.count - 1) {
            let sd = pointLineSignedDistance(a, b, pts[i])
            if sd > markMin + minFluct && trend != 1 {
                trend = 1; markMax = sd; fluctuates += 1
            }
            if sd < markMax - minFluct && trend != 2 {
                trend = 2; markMin = sd; fluctuates += 1
            }
            if trend != 2 { markMax = max(markMax, sd) }
            if trend != 1 { markMin = min(markMin, sd) }
        }
        return fluctuates <= 4
    }
    return true
}

/// Catmull-Rom style smoothing for freehand strokes.
func smoothPath(_ pts: [NSPoint], lineWidth: CGFloat) -> NSBezierPath {
    let path = NSBezierPath()
    path.lineWidth = lineWidth
    path.lineCapStyle = .round
    path.lineJoinStyle = .round
    guard let first = pts.first else { return path }
    path.move(to: first)
    if pts.count < 3 {
        for p in pts.dropFirst() { path.line(to: p) }
        return path
    }
    let k: CGFloat = 0.14
    for i in 0..<(pts.count - 1) {
        let p0 = pts[max(i - 1, 0)]
        let p1 = pts[i]
        let p2 = pts[i + 1]
        let p3 = pts[min(i + 2, pts.count - 1)]
        let c1 = NSPoint(x: p1.x + (p2.x - p0.x) * k, y: p1.y + (p2.y - p0.y) * k)
        let c2 = NSPoint(x: p2.x - (p3.x - p1.x) * k, y: p2.y - (p3.y - p1.y) * k)
        path.curve(to: p2, controlPoint1: c1, controlPoint2: c2)
    }
    return path
}

private func rotatedIfNeeded(_ p: NSBezierPath, obj: DrawObject) -> NSBezierPath {
    guard obj.tool.isShape, abs(obj.angle) > 0.0001 else { return p }
    let c = shapeCenter(obj)
    var t = AffineTransform(translationByX: c.x, byY: c.y)
    t.rotate(byDegrees: CGFloat(obj.angle))
    t.translate(x: -c.x, y: -c.y)
    p.transform(using: t)
    return p
}

/// Full path in global screen coordinates, rotation applied.
func path(for obj: DrawObject) -> NSBezierPath {
    let path = NSBezierPath()
    path.lineWidth = CGFloat(obj.width)
    path.lineCapStyle = .round
    path.lineJoinStyle = .round
    switch obj.tool {
    case .pen, .highlighter:
        let pts = obj.pts.map { $0.point }
        if obj.rawPolyline {
            let raw = NSBezierPath()
            raw.lineWidth = CGFloat(obj.width)
            raw.lineCapStyle = .round
            raw.lineJoinStyle = .round
            guard let first = pts.first else { return raw }
            raw.move(to: first)
            for q in pts.dropFirst() { raw.line(to: q) }
            return raw
        }
        return smoothPath(pts, lineWidth: CGFloat(obj.width))
    case .rect:
        guard obj.pts.count >= 2 else { return path }
        let a = obj.pts[0].point, b = obj.pts[1].point
        let r = NSRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y))
        let p = NSBezierPath(rect: r)
        p.lineWidth = CGFloat(obj.width)
        return rotatedIfNeeded(p, obj: obj)
    case .ellipse:
        guard obj.pts.count >= 2 else { return path }
        let a = obj.pts[0].point, b = obj.pts[1].point
        let r = NSRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y))
        let p = NSBezierPath(ovalIn: r)
        p.lineWidth = CGFloat(obj.width)
        return rotatedIfNeeded(p, obj: obj)
    case .line, .dashedLine:
        guard obj.pts.count >= 2 else { return path }
        path.move(to: obj.pts[0].point)
        path.line(to: obj.pts[1].point)
        return rotatedIfNeeded(path, obj: obj)
    case .triangle:
        guard obj.pts.count >= 2 else { return path }
        let a = obj.pts[0].point, b = obj.pts[1].point
        let x0 = min(a.x, b.x), x1 = max(a.x, b.x), y0 = min(a.y, b.y), y1 = max(a.y, b.y)
        path.move(to: NSPoint(x: (x0 + x1) / 2, y: y1))
        path.line(to: NSPoint(x: x0, y: y0))
        path.line(to: NSPoint(x: x1, y: y0))
        path.close()
        return rotatedIfNeeded(path, obj: obj)
    case .arrow:
        guard obj.pts.count >= 2 else { return path }
        let a = obj.pts[0].point, b = obj.pts[1].point
        path.move(to: a); path.line(to: b)
        let ang = atan2(b.y - a.y, b.x - a.x)
        let len = max(12, CGFloat(obj.width) * 4)
        let p1 = NSPoint(x: b.x + cos(ang + .pi - 0.45) * len, y: b.y + sin(ang + .pi - 0.45) * len)
        let p2 = NSPoint(x: b.x + cos(ang + .pi + 0.45) * len, y: b.y + sin(ang + .pi + 0.45) * len)
        path.move(to: p1); path.line(to: b); path.line(to: p2)
        return rotatedIfNeeded(path, obj: obj)
    default:
        return path
    }
}

/// Stroke an object in the current graphics context (global coords).
func strokeObject(_ obj: DrawObject) {
    let p = path(for: obj)
    var col = colorFromHex(obj.color)
    if obj.tool == .highlighter { col = col.withAlphaComponent(highlighterAlpha) }
    col.setStroke()
    p.lineWidth = CGFloat(obj.width)
    p.lineCapStyle = .round
    p.lineJoinStyle = .round
    if obj.tool == .dashedLine {
        p.setLineDash([max(6, CGFloat(obj.width) * 3), max(5, CGFloat(obj.width) * 2)], count: 2, phase: 0)
    }
    p.stroke()
}

let handleOffsetTable: [(CGFloat, CGFloat)] = [(-1, -1), (0, -1), (1, -1), (1, 0), (1, 1), (0, 1), (-1, 1), (-1, 0)]

func localFrame(_ obj: DrawObject) -> (center: NSPoint, hw: CGFloat, hh: CGFloat, angle: CGFloat) {
    if obj.tool.isShape, obj.pts.count >= 2 {
        let a = obj.pts[0].point, b = obj.pts[1].point
        let c = NSPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
        return (c, max(abs(b.x - a.x) / 2, 0.5), max(abs(b.y - a.y) / 2, 0.5), CGFloat(obj.angle))
    }
    let r = bbox(obj.pts.map { $0.point })
    return (NSPoint(x: r.midX, y: r.midY), max(r.width / 2, 0.5), max(r.height / 2, 0.5), 0)
}

func handlePoints(center: NSPoint, hw: CGFloat, hh: CGFloat, angle: CGFloat) -> [NSPoint] {
    handleOffsetTable.map { ox, oy in
        let v = rotVec(NSPoint(x: ox * hw, y: oy * hh), deg: angle)
        return NSPoint(x: center.x + v.x, y: center.y + v.y)
    }
}

// MARK: - Drawing overlay

class OverlayWindow: NSWindow {
    var targetScreen: NSScreen
    private(set) var displayID: CGDirectDisplayID
    weak var owner: AppDelegate?

    init(screen: NSScreen, owner: AppDelegate) {
        self.targetScreen = screen
        self.displayID = screenDisplayID(of: screen)
        self.owner = owner
        let frame = overlayFrame(for: screen)
        super.init(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = overlayLevel
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        ignoresMouseEvents = true
        contentView = OverlayView(owner: owner, frame: NSRect(origin: .zero, size: frame.size))
    }

    /// Follow monitor arrangement / resolution / scaling changes without recreating the window.
    func updateScreen(_ screen: NSScreen) {
        targetScreen = screen
        displayID = screenDisplayID(of: screen)
        let frame = overlayFrame(for: screen)
        if !rectNearlyEqual(self.frame, frame) {
            setFrame(frame, display: true)
        }
        if let v = contentView {
            let b = NSRect(origin: .zero, size: frame.size)
            if !rectNearlyEqual(v.frame, b) { v.frame = b }
            v.needsDisplay = true
            invalidateCursorRects(for: v)
        }
    }

    override var canBecomeKey: Bool { owner?.mode == .draw }
    override var canBecomeMain: Bool { false }
}

struct LaserStroke {
    var pts: [PPoint]
    var color: String
    var width: Double
    var start: Date
    var life: TimeInterval
}

class OverlayView: NSView {
    weak var owner: AppDelegate?
    private var start: NSPoint?
    private var inProgress: DrawObject?

    private var lastMoveTime = Date()
    private var holdTimer: Timer?
    private var holdStraightened = false

    private var erasing = false
    private var lastErase: NSPoint = .zero
    private var lastEraseTime = Date()
    private var eraserPoint: NSPoint?
    private var eraserDiameter: CGFloat = 26

    private var laserStrokes: [LaserStroke] = []
    private var laserTimer: Timer?

    private enum EditDrag {
        case move(origin: NSPoint, original: DrawObject)
        case resize(handle: Int, original: DrawObject, center: NSPoint, hw: CGFloat, hh: CGFloat, angle: CGFloat)
    }
    private var editDrag: EditDrag?

    init(owner: AppDelegate, frame: NSRect) { self.owner = owner; super.init(frame: frame) }
    required init?(coder: NSCoder) { fatalError() }

    /// 非 key 的 overlay 窗口（另一块屏）上第一次点击也要直接落到视图，而不是被吞掉去激活窗口。
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// 全局屏幕坐标 -> 本 overlay 的视图坐标
    private var screenOrigin: NSPoint { window?.frame.origin ?? .zero }
    private func toLocal(_ p: NSPoint) -> NSPoint {
        NSPoint(x: p.x - screenOrigin.x, y: p.y - screenOrigin.y)
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        guard owner?.mode == .draw else { return }
        let cursor: NSCursor
        switch owner?.tool ?? .pen {
        case .select: cursor = .arrow
        case .laser: cursor = laserCursor()
        default: cursor = .crosshair
        }
        addCursorRect(bounds, cursor: cursor)
    }

    private func laserCursor() -> NSCursor {
        let size: CGFloat = 24
        let img = NSImage(size: NSSize(width: size, height: size))
        let col = colorFromHex(owner?.color ?? palette[0])
        img.lockFocus()
        let c = NSPoint(x: size / 2, y: size / 2)
        col.withAlphaComponent(0.22).setFill()
        NSBezierPath(ovalIn: NSRect(x: c.x - 10, y: c.y - 10, width: 20, height: 20)).fill()
        NSColor.white.withAlphaComponent(0.95).setStroke()
        let ring = NSBezierPath(ovalIn: NSRect(x: c.x - 5.5, y: c.y - 5.5, width: 11, height: 11))
        ring.lineWidth = 1.6
        ring.stroke()
        col.setFill()
        NSBezierPath(ovalIn: NSRect(x: c.x - 4, y: c.y - 4, width: 8, height: 8)).fill()
        img.unlockFocus()
        return NSCursor(image: img, hotSpot: c)
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let owner = owner else { return }
        NSColor.clear.setFill(); bounds.fill()
        for obj in owner.objects { drawObject(obj) }
        if let ip = inProgress { drawObject(ip) }
        drawLaser()
        drawEraserIndicator()
        drawSelection()
    }

    private func drawObject(_ obj: DrawObject) {
        let origin = screenOrigin
        let p = path(for: obj)
        if origin != .zero {
            p.transform(using: AffineTransform(translationByX: -origin.x, byY: -origin.y))
        }
        var col = colorFromHex(obj.color)
        if obj.tool == .highlighter { col = col.withAlphaComponent(highlighterAlpha) }
        col.setStroke()
        p.lineWidth = CGFloat(obj.width)
        p.lineCapStyle = .round
        p.lineJoinStyle = .round
        if obj.tool == .dashedLine {
            p.setLineDash([max(6, CGFloat(obj.width) * 3), max(5, CGFloat(obj.width) * 2)], count: 2, phase: 0)
        }
        p.stroke()
    }

    /// 橡皮范围指示：双层圆环 + 半透明填充
    private func drawEraserIndicator() {
        guard let c = eraserPoint else { return }
        let center = toLocal(c)
        let r = max(eraserDiameter / 2, 2)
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

    private func drawLaser() {
        let now = Date()
        for s in laserStrokes {
            let age = now.timeIntervalSince(s.start)
            let k = max(0, 1 - age / s.life)
            if k <= 0 { continue }
            let a = CGFloat(k)
            let local = s.pts.map { toLocal($0.point) }
            if local.count < 2 {
                if let p = local.first {
                    let r = CGFloat(s.width) * 0.9
                    let rect = NSRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2)
                    colorFromHex(s.color).withAlphaComponent(0.35 * a).setFill()
                    NSBezierPath(ovalIn: rect.insetBy(dx: -r * 0.8, dy: -r * 0.8)).fill()
                    colorFromHex(s.color).withAlphaComponent(0.95 * a).setFill()
                    NSBezierPath(ovalIn: rect).fill()
                    NSColor.white.withAlphaComponent(0.8 * a).setFill()
                    NSBezierPath(ovalIn: rect.insetBy(dx: r * 0.55, dy: r * 0.55)).fill()
                }
                continue
            }
            let p = smoothPath(local, lineWidth: CGFloat(s.width))
            colorFromHex(s.color).withAlphaComponent(0.22 * a).setStroke()
            p.lineWidth = CGFloat(s.width) * 2.8
            p.stroke()
            colorFromHex(s.color).withAlphaComponent(0.95 * a).setStroke()
            p.lineWidth = CGFloat(s.width)
            p.stroke()
            NSColor.white.withAlphaComponent(0.75 * a).setStroke()
            p.lineWidth = max(1, CGFloat(s.width) * 0.38)
            p.stroke()
        }
    }

    private func drawSelection() {
        guard let o = owner, o.tool == .select, let idx = o.selectedIndex, idx < o.objects.count else { return }
        let obj = o.objects[idx]
        guard o.overlayForCenter(of: obj) === (window as? OverlayWindow) else { return }
        let fr = localFrame(obj)
        let hs = handlePoints(center: fr.center, hw: fr.hw, hh: fr.hh, angle: fr.angle).map { toLocal($0) }
        guard hs.count == 8 else { return }
        let box = NSBezierPath()
        box.move(to: hs[0]); box.line(to: hs[2]); box.line(to: hs[4]); box.line(to: hs[6]); box.close()
        NSColor.systemBlue.withAlphaComponent(0.95).setStroke()
        box.lineWidth = 1.5
        box.setLineDash([5, 4], count: 2, phase: 0)
        box.stroke()
        for h in hs {
            let r = NSRect(x: h.x - 4.5, y: h.y - 4.5, width: 9, height: 9)
            NSColor.white.setFill(); NSBezierPath(rect: r).fill()
            NSColor.systemBlue.setStroke(); let s = NSBezierPath(rect: r); s.lineWidth = 1.5; s.stroke()
        }
    }

    private func commit(_ obj: DrawObject) {
        owner?.addObject(obj)
        inProgress = nil
        needsDisplay = true
    }

    // MARK: Mouse

    override func mouseDown(with event: NSEvent) {
        guard let o = owner, o.mode == .draw else { return }
        window?.makeKey()
        o.collapsePanel()
        let p = NSEvent.mouseLocation

        if o.tool == .select {
            if let idx = o.selectedIndex, idx < o.objects.count {
                let obj = o.objects[idx]
                let fr = localFrame(obj)
                let hs = handlePoints(center: fr.center, hw: fr.hw, hh: fr.hh, angle: fr.angle)
                if let h = hs.firstIndex(where: { hypot($0.x - p.x, $0.y - p.y) <= 11 }) {
                    o.pushUndo()
                    editDrag = .resize(handle: h, original: obj, center: fr.center, hw: fr.hw, hh: fr.hh, angle: fr.angle)
                    return
                }
                let lv = rotVec(NSPoint(x: p.x - fr.center.x, y: p.y - fr.center.y), deg: -fr.angle)
                if abs(lv.x) <= fr.hw + 6 && abs(lv.y) <= fr.hh + 6 {
                    o.pushUndo()
                    editDrag = .move(origin: p, original: obj)
                    return
                }
            }
            if let idx = o.objects.lastIndex(where: { hitObject($0, at: p) }) {
                o.selectedIndex = idx
            } else {
                o.selectedIndex = nil
            }
            needsDisplay = true
            return
        }

        if o.tool == .laser {
            let stroke = LaserStroke(pts: [PPoint(p)], color: o.color, width: max(2, o.width), start: Date(), life: o.laserLife)
            laserStrokes.append(stroke)
            startLaserTimer()
            needsDisplay = true
            return
        }

        start = p
        if o.tool == .pen || o.tool == .highlighter {
            inProgress = DrawObject(tool: o.tool, pts: [PPoint(p)], color: o.color, width: o.width)
            if o.tool == .pen { startHoldTimer() }
        } else {
            inProgress = DrawObject(tool: o.tool, pts: [PPoint(p), PPoint(p)], color: o.color, width: o.width)
        }
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard let o = owner, o.mode == .draw else { return }
        let p = NSEvent.mouseLocation

        if o.tool == .select {
            handleEditDrag()
            return
        }

        if o.tool == .laser {
            if let i = laserStrokes.indices.last {
                if let last = laserStrokes[i].pts.last,
                   hypot(p.x - last.point.x, p.y - last.point.y) >= 2 {
                    laserStrokes[i].pts.append(PPoint(p))
                }
            }
            needsDisplay = true
            return
        }

        if o.tool == .pen || o.tool == .highlighter {
            guard var ip = inProgress else { return }
            if o.tool == .pen && holdStraightened {
                ip.pts = [ip.pts[0], PPoint(o.snapped(p))]
                inProgress = ip
            } else if let last = ip.pts.last,
                      hypot(p.x - last.point.x, p.y - last.point.y) >= 2 {
                ip.pts.append(PPoint(p))
                inProgress = ip
                lastMoveTime = Date()
            }
        } else if var ip = inProgress, ip.pts.count >= 2 {
            if o.tool == .line || o.tool == .arrow || o.tool == .dashedLine {
                ip.pts[1] = PPoint(o.snapped(p))
            } else {
                ip.pts[1] = PPoint(p)
            }
            inProgress = ip
        }
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard let o = owner else { return }
        if o.tool == .select {
            editDrag = nil
            o.scheduleSave()
            needsDisplay = true
            return
        }
        guard o.mode == .draw, let a = start else { return }
        let b = NSEvent.mouseLocation
        start = nil

        switch o.tool {
        case .pen:
            stopHoldTimer()
            if holdStraightened, var ip = inProgress {
                ip.pts[1] = PPoint(o.snapped(b))
                inProgress = nil
                holdStraightened = false
                commit(ip)
            } else {
                var pts = (inProgress?.pts ?? []).map { $0.point }
                if pts.isEmpty { pts = [a] }
                if let last = pts.last, hypot(b.x - last.x, b.y - last.y) > 0.5 { pts.append(b) }
                inProgress = nil
                let obj = o.finalizePen(pts: pts)
                if obj.pts.count >= 2 { commit(obj) } else { needsDisplay = true }
            }
        case .highlighter:
            var pts = (inProgress?.pts ?? []).map { $0.point }
            if pts.isEmpty { pts = [a] }
            if let last = pts.last, hypot(b.x - last.x, b.y - last.y) > 0.5 { pts.append(b) }
            inProgress = nil
            if pts.count >= 2 {
                commit(DrawObject(tool: .highlighter, pts: pts.map { PPoint($0) }, color: o.color, width: o.width))
            } else { needsDisplay = true }
        case .rect, .ellipse, .line, .dashedLine, .arrow, .triangle:
            guard var ip = inProgress else { return }
            var end = b
            if o.tool == .line || o.tool == .arrow || o.tool == .dashedLine {
                end = o.snapped(b)
                ip.pts[0] = PPoint(o.snapped(ip.pts[0].point))
            }
            ip.pts[1] = PPoint(end)
            inProgress = nil
            let s = ip.pts[0].point
            if hypot(end.x - s.x, end.y - s.y) >= 4 { commit(ip) } else { needsDisplay = true }
        case .laser:
            needsDisplay = true
        case .select:
            break
        }
    }

    // Right-drag = eraser
    override func rightMouseDown(with event: NSEvent) {
        guard let o = owner, o.mode == .draw else { return }
        window?.makeKey()
        o.collapsePanel()
        erasing = true
        o.beginEraseSession()
        let p = NSEvent.mouseLocation
        lastErase = p
        lastEraseTime = Date()
        eraserPoint = p
        eraserDiameter = o.eraserFixedMode ? o.eraserFixedSize : max(25, 2.33) * drawingScale()
        o.erase(at: p, radius: eraserDiameter / 2)
        needsDisplay = true
    }

    override func rightMouseDragged(with event: NSEvent) {
        guard erasing, let o = owner else { return }
        let p = NSEvent.mouseLocation
        let now = Date()
        let dt = max(now.timeIntervalSince(lastEraseTime), 0.001)
        let speed = hypot(p.x - lastErase.x, p.y - lastErase.y) / CGFloat(dt)

        let scale = drawingScale()
        var target: CGFloat
        if o.eraserFixedMode {
            target = o.eraserFixedSize
        } else {
            // speed-based diameter (points), modelled after Inkeys' mouse formula
            var d: CGFloat
            if speed <= 30 { d = max(25, speed * 2.33 + 2.33) }
            else { d = min(200, speed + 30) }
            target = d * scale
        }
        // ease the diameter toward the target instead of jumping
        let delta = (target - eraserDiameter) / 50
        if eraserDiameter < target {
            eraserDiameter += max(0.1, delta)
        } else if eraserDiameter > target {
            eraserDiameter += min(-0.1, delta)
        }

        lastErase = p
        lastEraseTime = now
        eraserPoint = p
        o.erase(at: p, radius: eraserDiameter / 2)
        needsDisplay = true
    }

    override func rightMouseUp(with event: NSEvent) {
        erasing = false
        eraserPoint = nil
        owner?.endEraseSession()
        needsDisplay = true
    }

    // MARK: Selection editing

    private func handleEditDrag() {
        guard let o = owner, let drag = editDrag, let idx = o.selectedIndex, idx < o.objects.count else { return }
        let p = NSEvent.mouseLocation
        switch drag {
        case .move(let origin, let original):
            let dx = p.x - origin.x, dy = p.y - origin.y
            if abs(dx) < 0.2 && abs(dy) < 0.2 { return }
            var obj = original
            obj.pts = original.pts.map { PPoint(NSPoint(x: $0.point.x + dx, y: $0.point.y + dy)) }
            o.objects[idx] = obj
            o.redraw()
        case .resize(let handle, let original, let center, let hw, let hh, let angle):
            let v = rotVec(NSPoint(x: p.x - center.x, y: p.y - center.y), deg: -angle)
            let ox = handleOffsetTable[handle].0, oy = handleOffsetTable[handle].1
            var x0 = -hw, x1 = hw, y0 = -hh, y1 = hh
            if ox < 0 { x0 = min(v.x, x1 - 4) } else if ox > 0 { x1 = max(v.x, x0 + 4) }
            if oy < 0 { y0 = min(v.y, y1 - 4) } else if oy > 0 { y1 = max(v.y, y0 + 4) }
            let cl = NSPoint(x: (x0 + x1) / 2, y: (y0 + y1) / 2)
            let nw = (x1 - x0) / 2, nh = (y1 - y0) / 2
            let rc = rotVec(cl, deg: angle)
            let nc = NSPoint(x: center.x + rc.x, y: center.y + rc.y)
            var obj = original
            if original.tool.isShape {
                obj.pts = [PPoint(NSPoint(x: nc.x - nw, y: nc.y - nh)),
                           PPoint(NSPoint(x: nc.x + nw, y: nc.y + nh))]
            } else {
                let sx = nw / max(hw, 0.5), sy = nh / max(hh, 0.5)
                obj.pts = original.pts.map { pt in
                    let lv = rotVec(NSPoint(x: pt.point.x - center.x, y: pt.point.y - center.y), deg: -angle)
                    let sc = NSPoint(x: lv.x * sx, y: lv.y * sy)
                    let wv = rotVec(sc, deg: angle)
                    return PPoint(NSPoint(x: nc.x + wv.x, y: nc.y + wv.y))
                }
            }
            o.objects[idx] = obj
            o.redraw()
        }
    }

    // MARK: Hold-to-straighten

    private func startHoldTimer() {
        holdTimer?.invalidate()
        lastMoveTime = Date()
        holdStraightened = false
        let t = Timer(timeInterval: 0.08, repeats: true) { [weak self] _ in
            self?.checkHoldStraighten()
        }
        RunLoop.main.add(t, forMode: .common)
        holdTimer = t
    }

    private func stopHoldTimer() {
        holdTimer?.invalidate()
        holdTimer = nil
    }

    private func checkHoldStraighten() {
        guard let o = owner, o.mode == .draw, o.tool == .pen, o.smartStraighten,
              !holdStraightened, var ip = inProgress, ip.tool == .pen else { return }
        if Date().timeIntervalSince(lastMoveTime) < 0.6 { return }
        let pts = ip.pts.map { $0.point }
        guard pts.count >= 2, looksLikeLine(pts, scale: drawingScale()) else { return }
        let a = o.snapped(pts[0])
        let b = pts[pts.count - 1]
        holdStraightened = true
        ip.tool = .line
        ip.pts = [PPoint(a), PPoint(b)]
        inProgress = ip
        needsDisplay = true
    }

    // MARK: Laser timer

    private func startLaserTimer() {
        guard laserTimer == nil else { return }
        let t = Timer(timeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
            self?.tickLaser()
        }
        RunLoop.main.add(t, forMode: .common)
        laserTimer = t
    }

    private func tickLaser() {
        let now = Date()
        laserStrokes.removeAll { now.timeIntervalSince($0.start) > $0.life }
        needsDisplay = true
        if laserStrokes.isEmpty {
            laserTimer?.invalidate()
            laserTimer = nil
        }
    }

    override func keyDown(with event: NSEvent) {
        guard let o = owner else { return }
        if event.keyCode == 53 { return } // Esc: no-op, avoid beep
        if event.modifierFlags.contains(.command), event.charactersIgnoringModifiers?.lowercased() == "z" {
            if event.modifierFlags.contains(.shift) { o.redo() } else { o.undo() }
            return
        }
        if event.keyCode == 51 || event.keyCode == 117 {
            if o.tool == .select, o.selectedIndex != nil { o.deleteSelected() } else { o.undo() }
            return
        }
        super.keyDown(with: event)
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
        case .highlighter: drawHighlighterIcon()
        case .laser: drawLaserIcon()
        case .select: drawSelectIcon()
        case .rect: drawRectIcon()
        case .ellipse: drawEllipseIcon()
        case .line: drawLineIcon()
        case .dashedLine: drawDashedIcon()
        case .arrow: drawArrowIcon()
        case .triangle: drawTriangleIcon()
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

    private func drawHighlighterIcon() {
        NSColor.white.setStroke()
        let p = NSBezierPath()
        p.move(to: NSPoint(x: 17, y: 15))
        p.line(to: NSPoint(x: 30, y: 29))
        p.lineWidth = 7
        p.lineCapStyle = .round
        p.stroke()
        let tip = NSBezierPath()
        tip.move(to: NSPoint(x: 12, y: 12))
        tip.line(to: NSPoint(x: 19, y: 18))
        tip.lineWidth = 4
        tip.lineCapStyle = .square
        tip.stroke()
    }

    private func drawLaserIcon() {
        NSColor.white.setFill()
        NSBezierPath(ovalIn: NSRect(x: 19, y: 19, width: 8, height: 8)).fill()
        NSColor.white.setStroke()
        let p = NSBezierPath()
        let dirs: [(CGFloat, CGFloat)] = [(0, -1), (0, 1), (-1, 0), (1, 0)]
        for (dx, dy) in dirs {
            p.move(to: NSPoint(x: 23 + dx * 11, y: 23 + dy * 11))
            p.line(to: NSPoint(x: 23 + dx * 16, y: 23 + dy * 16))
        }
        p.lineWidth = 2.2
        p.lineCapStyle = .round
        p.stroke()
    }

    private func drawSelectIcon() {
        let p = NSBezierPath()
        p.move(to: NSPoint(x: 16, y: 32))
        p.line(to: NSPoint(x: 16, y: 12))
        p.line(to: NSPoint(x: 21, y: 17))
        p.line(to: NSPoint(x: 25, y: 9))
        p.line(to: NSPoint(x: 29, y: 11))
        p.line(to: NSPoint(x: 25, y: 19))
        p.line(to: NSPoint(x: 32, y: 19))
        p.close()
        NSColor.white.setFill()
        p.fill()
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

    private func drawDashedIcon() {
        NSColor.white.setStroke()
        let p = NSBezierPath()
        p.move(to: NSPoint(x: 14, y: 16))
        p.line(to: NSPoint(x: 32, y: 30))
        p.lineWidth = 2.4
        p.lineCapStyle = .round
        p.setLineDash([4, 4], count: 2, phase: 0)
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

    private func drawTriangleIcon() {
        NSColor.white.setStroke()
        let p = NSBezierPath()
        p.move(to: NSPoint(x: 23, y: 32))
        p.line(to: NSPoint(x: 13, y: 14))
        p.line(to: NSPoint(x: 33, y: 14))
        p.close()
        p.lineWidth = 2.2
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

// MARK: - History popover

class HistoryView: NSView {
    weak var owner: AppDelegate?
    struct Row { let index: Int; let date: Date; let count: Int }
    private var rows: [Row] = []
    private let headerH: CGFloat = 30
    private let rowH: CGFloat = 34
    private let footerH: CGFloat = 34
    private let emptyH: CGFloat = 40
    private let dateFormatter: DateFormatter

    init(owner: AppDelegate, frame: NSRect) {
        self.owner = owner
        let df = DateFormatter()
        df.dateFormat = "MM-dd HH:mm"
        self.dateFormatter = df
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

    func update(rows: [Row]) -> NSSize {
        self.rows = rows
        let contentH = rows.isEmpty ? emptyH : CGFloat(rows.count) * rowH
        let size = NSSize(width: 300, height: headerH + contentH + footerH)
        setFrameSize(size)
        needsDisplay = true
        return size
    }

    private func drawText(_ s: String, at p: NSPoint, font: NSFont, color: NSColor) {
        (s as NSString).draw(at: p, withAttributes: [.font: font, .foregroundColor: color])
    }

    override func draw(_ dirtyRect: NSRect) {
        let h = bounds.height
        drawText("历史画板 · 点一行恢复", at: NSPoint(x: 14, y: h - headerH + 8), font: .systemFont(ofSize: 11, weight: .semibold),
                 color: NSColor(calibratedWhite: 0.68, alpha: 1))

        let yTop = h - headerH
        if rows.isEmpty {
            drawText("暂无历史记录", at: NSPoint(x: 14, y: yTop - 27), font: .systemFont(ofSize: 12),
                     color: NSColor(calibratedWhite: 0.6, alpha: 1))
        } else {
            for (i, r) in rows.enumerated() {
                let rowY = yTop - CGFloat(i + 1) * rowH
                if i > 0 {
                    NSColor(calibratedWhite: 1, alpha: 0.08).setFill()
                    NSRect(x: 14, y: rowY + rowH - 0.5, width: bounds.width - 28, height: 1).fill()
                }
                drawText("\(dateFormatter.string(from: r.date))   ·   \(r.count) 个对象", at: NSPoint(x: 14, y: rowY + 9),
                         font: .systemFont(ofSize: 12, weight: .medium), color: .white)
            }
        }

        NSColor(calibratedWhite: 1, alpha: 0.10).setFill()
        NSRect(x: 0, y: footerH - 0.5, width: bounds.width, height: 1).fill()
        let keep = owner?.historyRetentionLabel ?? "保留 5 天"
        drawText("\(keep) ▾", at: NSPoint(x: 14, y: 10), font: .systemFont(ofSize: 11, weight: .medium),
                 color: NSColor(calibratedWhite: 0.78, alpha: 1))
        drawText("清空历史", at: NSPoint(x: bounds.width - 74, y: 10), font: .systemFont(ofSize: 11, weight: .medium),
                 color: NSColor.systemRed.withAlphaComponent(0.95))
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if p.y <= footerH {
            if p.x < bounds.width * 0.55 { owner?.cycleHistoryRetention() } else { owner?.clearHistory() }
            return
        }
        let yTop = bounds.height - headerH
        if p.y > yTop { return }
        let idx = Int((yTop - p.y) / rowH)
        if idx >= 0 && idx < rows.count { owner?.restoreHistory(rows[idx].index) }
    }
}

// MARK: - Toolbar panel

class FirstMouseButton: NSButton {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

class FirstMouseSlider: NSSlider {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

class PanelView: NSView {
    weak var owner: AppDelegate?
    private var toolButtons: [NSButton] = []
    private var modeButtons: [NSButton] = []
    private var selectionButtons: [NSButton] = []
    private var widthLabel: NSTextField!
    private var ballToggleButton: NSButton!
    private var undoButton: NSButton!
    private var redoButton: NSButton!
    private var smartButton: NSButton!
    private var eraserButton: NSButton!
    private var opacitySlider: FirstMouseSlider!
    private var laserButton: NSButton!
    private var selHint: NSTextField!
    var swatch: ColorSwatch?
    var historyButton: NSButton!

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

        func button(_ title: String, _ action: Selector, _ tag: Int, _ x: CGFloat, _ w: CGFloat, _ y: CGFloat, _ h: CGFloat = 30) -> NSButton {
            let b = FirstMouseButton(title: title, target: owner, action: action)
            b.tag = tag
            b.frame = NSRect(x: x, y: y, width: w, height: h)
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

        // Row A (y=126): mode + window controls
        modeButtons.append(button("绘制模式", #selector(AppDelegate.setDraw), 0, 12, 84, 126, 28))
        modeButtons.append(button("穿透模式", #selector(AppDelegate.setPass), 1, 100, 84, 126, 28))
        let tip = NSTextField(labelWithString: "左键画 · 右键拖擦 · ⌥D 切换绘制/穿透")
        tip.frame = NSRect(x: 196, y: 131, width: 430, height: 18)
        tip.font = .systemFont(ofSize: 11)
        tip.textColor = NSColor(calibratedWhite: 0.72, alpha: 1)
        addSubview(tip)
        ballToggleButton = button("隐藏球", #selector(AppDelegate.toggleBall), 0, 650, 74, 126, 28)
        _ = button("退出", #selector(AppDelegate.quitApp), 0, 730, 82, 126, 28)

        // Row B (y=86): tools + color + width
        let names = ["自由", "荧光", "激光", "选择", "矩形", "圆", "直线", "虚线", "箭头", "三角"]
        for (i, name) in names.enumerated() {
            toolButtons.append(button(name, #selector(AppDelegate.selectTool(_:)), i, 12 + CGFloat(i) * 59, 54, 86, 30))
        }
        let sw = ColorSwatch(owner: owner!, frame: NSRect(x: 610, y: 88, width: 28, height: 26))
        swatch = sw
        addSubview(sw)
        _ = button("−", #selector(AppDelegate.widthDown), 0, 648, 26, 86)
        widthLabel = NSTextField(labelWithString: "")
        widthLabel.frame = NSRect(x: 676, y: 86, width: 34, height: 30)
        widthLabel.alignment = .center
        widthLabel.font = .systemFont(ofSize: 12, weight: .bold)
        widthLabel.textColor = .white
        addSubview(widthLabel)
        _ = button("+", #selector(AppDelegate.widthUp), 0, 710, 26, 86)

        // Row C (y=46): undo/redo/clear/history/export + toggles + opacity
        undoButton = button("撤销", #selector(AppDelegate.undo), 0, 12, 54, 46)
        redoButton = button("重做", #selector(AppDelegate.redo), 0, 70, 54, 46)
        _ = button("清空", #selector(AppDelegate.clearAll), 0, 128, 54, 46)
        historyButton = button("历史", #selector(AppDelegate.toggleHistoryPopover), 0, 186, 54, 46)
        _ = button("导出", #selector(AppDelegate.exportPNG), 0, 244, 54, 46)
        smartButton = button("智能线", #selector(AppDelegate.toggleSmart), 0, 310, 78, 46)
        eraserButton = button("橡皮·速度", #selector(AppDelegate.toggleEraserMode), 0, 394, 92, 46)

        let opLabel = NSTextField(labelWithString: "面板透明度")
        opLabel.frame = NSRect(x: 496, y: 52, width: 68, height: 18)
        opLabel.font = .systemFont(ofSize: 11)
        opLabel.textColor = NSColor(calibratedWhite: 0.72, alpha: 1)
        addSubview(opLabel)
        opacitySlider = FirstMouseSlider(frame: NSRect(x: 566, y: 49, width: 110, height: 24))
        opacitySlider.minValue = 0.4
        opacitySlider.maxValue = 1.0
        opacitySlider.isContinuous = true
        opacitySlider.controlSize = .small
        opacitySlider.target = owner
        opacitySlider.action = #selector(AppDelegate.opacityChanged(_:))
        addSubview(opacitySlider)

        laserButton = button("激光 0.9s", #selector(AppDelegate.cycleLaserLife), 0, 690, 86, 46)

        // Row D (y=8): contextual selection editing
        selectionButtons.append(button("取消", #selector(AppDelegate.cancelSelection), 0, 12, 50, 8))
        selectionButtons.append(button("−45°", #selector(AppDelegate.rotateLeft45), 0, 66, 54, 8))
        selectionButtons.append(button("+45°", #selector(AppDelegate.rotateRight45), 0, 124, 54, 8))
        selectionButtons.append(button("90°", #selector(AppDelegate.rotate90), 0, 182, 54, 8))
        selectionButtons.append(button("左右翻", #selector(AppDelegate.flipH), 0, 240, 60, 8))
        selectionButtons.append(button("上下翻", #selector(AppDelegate.flipV), 0, 304, 60, 8))
        selectionButtons.append(button("删除", #selector(AppDelegate.deleteSelected), 0, 368, 54, 8))
        selHint = NSTextField(labelWithString: "")
        selHint.frame = NSRect(x: 432, y: 13, width: 380, height: 18)
        selHint.font = .systemFont(ofSize: 11)
        selHint.textColor = NSColor(calibratedWhite: 0.72, alpha: 1)
        addSubview(selHint)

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

    private func setButtonEnabled(_ b: NSButton, _ enabled: Bool) {
        b.isEnabled = enabled
        b.alphaValue = enabled ? 1.0 : 0.4
    }

    func refresh() {
        guard let o = owner else { return }
        for (i, b) in toolButtons.enumerated() where i < Tool.allCases.count {
            setButtonBackground(b, selected: Tool.allCases[i] == o.tool, selectedColor: .systemRed)
        }
        for (i, b) in modeButtons.enumerated() {
            let selected = (i == 0 && o.mode == .draw) || (i == 1 && o.mode == .pass)
            setButtonBackground(b, selected: selected, selectedColor: .systemBlue)
        }
        swatch?.needsDisplay = true
        widthLabel.stringValue = String(Int(o.width.rounded()))
        setButtonTitle(ballToggleButton, o.isBallVisible ? "隐藏球" : "显示球")
        setButtonEnabled(undoButton, o.canUndo)
        setButtonEnabled(redoButton, o.canRedo)
        setButtonBackground(smartButton, selected: o.smartStraighten, selectedColor: NSColor(calibratedRed: 0.02, green: 0.52, blue: 0.34, alpha: 1))
        setButtonBackground(eraserButton, selected: o.eraserFixedMode, selectedColor: .systemBlue)
        setButtonTitle(eraserButton, o.eraserFixedMode ? "橡皮·固定" : "橡皮·速度")
        opacitySlider.doubleValue = o.panelOpacity
        setButtonTitle(laserButton, String(format: "激光 %.1fs", o.laserLife))

        let editing = o.tool == .select
        let hasSel = editing && o.selectedIndex != nil
        for b in selectionButtons {
            b.isHidden = !editing
            setButtonEnabled(b, hasSel)
        }
        if !editing {
            selHint.stringValue = "选「选择」后可点图形：拖控制点缩放、拖内部移动"
        } else if hasSel {
            selHint.stringValue = "已选中：可缩放 / 旋转 / 翻转 / 删除"
        } else {
            selHint.stringValue = "点击一个图形选中它"
        }
    }
}

// MARK: - Controller

class AppDelegate: NSObject, NSApplicationDelegate {
    var objects: [DrawObject] = [] { didSet { scheduleSave() } }
    var mode: Mode = .draw {
        didSet { applyMode() }
    }
    var tool: Tool = .pen {
        didSet {
            if tool != .select { selectedIndex = nil }
            panel?.refresh()
            ballWindow?.contentView?.needsDisplay = true
            refreshCursors()
        }
    }
    var selectedIndex: Int? {
        didSet {
            if oldValue != selectedIndex {
                panel?.refresh()
                redraw()
            }
        }
    }
    var smartStraighten: Bool = true {
        didSet {
            UserDefaults.standard.set(smartStraighten, forKey: "rf.smartStraighten")
            panel?.refresh()
        }
    }
    var eraserFixedMode: Bool = false {
        didSet {
            UserDefaults.standard.set(eraserFixedMode, forKey: "rf.eraserFixedMode")
            panel?.refresh()
        }
    }
    var eraserFixedSize: CGFloat = 32
    var laserLife: Double = 0.9 {
        didSet {
            UserDefaults.standard.set(laserLife, forKey: "rf.laserLife")
            panel?.refresh()
        }
    }
    var panelOpacity: Double = 1.0 {
        didSet {
            panelWindow?.alphaValue = CGFloat(panelOpacity)
            UserDefaults.standard.set(panelOpacity, forKey: "rf.panelOpacity")
            panel?.refresh()
        }
    }
    var historyDaysIndex: Int = 2 {
        didSet {
            UserDefaults.standard.set(historyDaysIndex, forKey: "rf.historyDaysIndex")
            pruneHistory()
            historyView?.needsDisplay = true
        }
    }

    var styleColors: [String: String] = [:]
    var styleWidths: [String: Double] = [:]

    var history: [HistoryEntry] = []

    private var undoStack: [[DrawObject]] = []
    private var redoStack: [[DrawObject]] = []
    private var eraseSession = false
    private var saveWork: DispatchWorkItem?

    private var overlays: [OverlayWindow] = []
    private var ballWindow: FloatWindow!
    private var panelWindow: FloatWindow!
    private var panel: PanelView?
    private var panelVisible = false
    private var colorPopWindow: FloatWindow!
    private var colorPopView: PaletteView?
    private var colorPopVisible = false
    private var historyWindow: FloatWindow!
    private var historyView: HistoryView?
    private var historyVisible = false
    private var statusItem: NSStatusItem!
    private var globalClickMonitor: Any?
    private var localClickMonitor: Any?
    private var cursorTimer: Timer?
    private var laserCursorCache: (color: String, cursor: NSCursor)?
    private var hotKeyRef: EventHotKeyRef?
    private var hotKeyHandler: EventHandlerRef?
    private var anchorFromStatusBar = false
    private var screenObserver: NSObjectProtocol?
    private var screenTimer: Timer?
    private var syncingScreens = false

    var isBallVisible: Bool { ballWindow?.isVisible ?? false }
    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }

    private let key = "redframe.objects.v1"

    private var styleKey: String {
        switch tool {
        case .highlighter: return "highlighter"
        case .pen: return "pen"
        case .laser: return "laser"
        default: return "shape"
        }
    }

    private func defaultColor(_ k: String) -> String { k == "highlighter" ? "#FFCC00" : palette[0] }
    private func defaultWidth(_ k: String) -> Double { k == "highlighter" ? 24 : 3 }

    var color: String {
        get { styleColors[styleKey] ?? defaultColor(styleKey) }
        set {
            styleColors[styleKey] = newValue
            persistStyles()
            panel?.refresh()
            colorPopView?.needsDisplay = true
            ballWindow?.contentView?.needsDisplay = true
            refreshCursors()
        }
    }

    var width: Double {
        get { styleWidths[styleKey] ?? defaultWidth(styleKey) }
        set {
            styleWidths[styleKey] = newValue
            persistStyles()
            panel?.refresh()
        }
    }

    private func widthLimits() -> (Double, Double) { styleKey == "highlighter" ? (6, 60) : (1, 20) }

    private var historyRetentionDays: Int? {
        let arr: [Int?] = [1, 3, 5, 10, 30, nil]
        return arr[min(max(historyDaysIndex, 0), arr.count - 1)]
    }

    var historyRetentionLabel: String {
        if let d = historyRetentionDays { return "保留 \(d) 天" }
        return "保留 永久"
    }

    func applicationDidFinishLaunching(_ n: Notification) {
        loadPrefs()
        load()
        loadHistory()
        buildStatusBar()
        buildOverlays()
        buildBall()
        buildPanel()
        buildColorPopover()
        buildHistoryPopover()
        installClickMonitors()
        installGlobalHotKey()
        installScreenTracking()
        mode = .pass
        panel?.refresh()
    }

    func applicationWillTerminate(_ notification: Notification) {
        recordHistory(force: false)
        saveNow()
        if let ref = hotKeyRef { UnregisterEventHotKey(ref) }
        if let h = hotKeyHandler { RemoveEventHandler(h) }
        if let ob = screenObserver { NotificationCenter.default.removeObserver(ob) }
        screenTimer?.invalidate()
    }

    // MARK: Global hotkey (Option+D toggles draw / pass)

    private func installGlobalHotKey() {
        var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let handler: EventHandlerUPP = { (_, _, userData) -> OSStatus in
            guard let userData = userData else { return noErr }
            let app = Unmanaged<AppDelegate>.fromOpaque(userData).takeUnretainedValue()
            DispatchQueue.main.async { app.toggleDrawPass() }
            return noErr
        }
        InstallEventHandler(GetApplicationEventTarget(), handler, 1, &type, Unmanaged.passUnretained(self).toOpaque(), &hotKeyHandler)
        let id = EventHotKeyID(signature: OSType(0x53435244), id: 1) // 'SCRD'
        let status = RegisterEventHotKey(UInt32(kVK_ANSI_D), UInt32(optionKey), id, GetApplicationEventTarget(), 0, &hotKeyRef)
        if status != noErr { NSLog("hotkey register failed: \(status)") }
    }

    @objc func toggleDrawPass() {
        if mode == .draw {
            setPass()
        } else {
            mode = .draw
        }
        panel?.refresh()
    }

    private func loadPrefs() {
        let d = UserDefaults.standard
        if let data = d.data(forKey: "rf.styleColors"), let v = try? JSONDecoder().decode([String: String].self, from: data) {
            styleColors = v
        }
        if let data = d.data(forKey: "rf.styleWidths"), let v = try? JSONDecoder().decode([String: Double].self, from: data) {
            styleWidths = v
        }
        smartStraighten = d.object(forKey: "rf.smartStraighten") as? Bool ?? true
        eraserFixedMode = d.object(forKey: "rf.eraserFixedMode") as? Bool ?? false
        panelOpacity = d.object(forKey: "rf.panelOpacity") as? Double ?? 1.0
        historyDaysIndex = d.object(forKey: "rf.historyDaysIndex") as? Int ?? 2
        eraserFixedSize = CGFloat(d.object(forKey: "rf.eraserFixedSize") as? Double ?? 32)
        laserLife = d.object(forKey: "rf.laserLife") as? Double ?? 0.9
    }

    private func persistStyles() {
        let d = UserDefaults.standard
        if let data = try? JSONEncoder().encode(styleColors) { d.set(data, forKey: "rf.styleColors") }
        if let data = try? JSONEncoder().encode(styleWidths) { d.set(data, forKey: "rf.styleWidths") }
    }

    // MARK: Status bar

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

    // MARK: Windows

    private func buildOverlays() {
        overlays = NSScreen.screens.map { OverlayWindow(screen: $0, owner: self) }
    }

    // MARK: Monitor layout tracking

    private func installScreenTracking() {
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil, queue: .main
        ) { [weak self] _ in self?.syncOverlays() }
        let t = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in self?.syncOverlays() }
        RunLoop.main.add(t, forMode: .common)
        screenTimer = t
    }

    /// Keep one overlay bound to every connected display after arrangement / scaling / hot-plug changes.
    private func syncOverlays() {
        guard !syncingScreens, ballWindow != nil else { return }
        let screens = NSScreen.screens
        guard !screens.isEmpty else { return }
        syncingScreens = true
        defer { syncingScreens = false }

        var existing: [CGDirectDisplayID: OverlayWindow] = [:]
        for o in overlays { existing[o.displayID] = o }
        var used = Set<CGDirectDisplayID>()
        var newOverlays: [OverlayWindow] = []
        var changed = false
        for s in screens {
            let id = screenDisplayID(of: s)
            if id != 0, let o = existing[id], !used.contains(id) {
                used.insert(id)
                let frame = overlayFrame(for: s)
                if !rectNearlyEqual(o.frame, frame)
                    || !rectNearlyEqual(o.targetScreen.frame, s.frame)
                    || !rectNearlyEqual(o.targetScreen.visibleFrame, s.visibleFrame)
                    || abs(o.targetScreen.backingScaleFactor - s.backingScaleFactor) > 0.001 {
                    o.updateScreen(s)
                    changed = true
                } else {
                    o.targetScreen = s
                }
                newOverlays.append(o)
            } else {
                let o = OverlayWindow(screen: s, owner: self)
                o.ignoresMouseEvents = mode != .draw
                if mode == .draw { o.makeKeyAndOrderFront(nil) } else { o.orderFrontRegardless() }
                newOverlays.append(o)
                if id != 0 { used.insert(id) }
                changed = true
            }
        }
        if overlays.count != newOverlays.count || zip(overlays, newOverlays).contains(where: { $0 !== $1 }) {
            changed = true
        }
        if changed {
            let removed = overlays.filter { old in !newOverlays.contains(where: { $0 === old }) }
            for o in removed {
                o.orderOut(nil)
                o.close()
            }
            overlays = newOverlays
            hideColorPopover()
            hideHistoryPopover()
            ensureBallOnScreen()
            applyMode()
            if panelVisible {
                alignPanel()
                panelWindow.orderFrontRegardless()
            }
            updateCursorNow()
        }
    }

    private func ensureBallOnScreen() {
        guard let ball = ballWindow else { return }
        let f = ball.frame
        let screens = NSScreen.screens
        let center = NSPoint(x: f.midX, y: f.midY)
        if screens.contains(where: { $0.frame.contains(center) }) { return }
        let primary = screens.first { $0.frame.origin.x == 0 && $0.frame.origin.y == 0 } ?? screens[0]
        let vf = primary.visibleFrame
        let x = max(vf.minX + 8, min(vf.maxX - f.width - 16, vf.maxX - f.width - 8))
        let y = max(vf.minY + 8, min(vf.maxY - f.height - 16, vf.maxY - f.height - 8))
        ball.setFrameOrigin(NSPoint(x: x, y: y))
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
        let w: CGFloat = 824, h: CGFloat = 164
        panelWindow = FloatWindow(contentRect: NSRect(x: 0, y: 0, width: w, height: h),
                                  styleMask: [.borderless], backing: .buffered, defer: false)
        panelWindow.isOpaque = false
        panelWindow.backgroundColor = .clear
        panelWindow.hasShadow = false
        panelWindow.level = floatLevel
        panelWindow.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panelWindow.alphaValue = CGFloat(panelOpacity)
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

    private func buildHistoryPopover() {
        historyWindow = FloatWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 200),
                                    styleMask: [.borderless], backing: .buffered, defer: false)
        historyWindow.isOpaque = false
        historyWindow.backgroundColor = .clear
        historyWindow.hasShadow = false
        historyWindow.level = floatLevel
        historyWindow.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        let hv = HistoryView(owner: self, frame: NSRect(x: 0, y: 0, width: 300, height: 200))
        historyView = hv
        historyWindow.contentView = hv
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
        hideHistoryPopover()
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

    // MARK: History popover

    @objc func toggleHistoryPopover() {
        if historyVisible { hideHistoryPopover(); return }
        showHistoryPopover()
    }

    private func showHistoryPopover() {
        hideColorPopover()
        guard let hv = historyView else { return }
        let rows = history.enumerated().reversed().prefix(8).map {
            HistoryView.Row(index: $0.offset, date: $0.element.date, count: $0.element.objects.count)
        }
        let size = hv.update(rows: Array(rows))
        historyWindow.setFrame(NSRect(origin: historyWindow.frame.origin, size: size), display: false)
        let screen = panelWindow.screen ?? NSScreen.main
        let vf = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let pf = panelWindow.frame
        let x = min(max(vf.minX + 8, pf.minX + 120), vf.maxX - size.width - 8)
        var y = pf.minY - size.height - 8
        if y < vf.minY + 8 { y = pf.maxY + 8 }
        historyWindow.setFrameOrigin(NSPoint(x: x, y: y))
        historyWindow.orderFrontRegardless()
        historyVisible = true
    }

    private func hideHistoryPopover() {
        guard historyVisible else { return }
        historyWindow.orderOut(nil)
        historyVisible = false
    }

    func restoreHistory(_ index: Int) {
        guard index >= 0, index < history.count else { return }
        let entry = history[index]
        pushUndo()
        objects = entry.objects
        selectedIndex = nil
        hideHistoryPopover()
        redraw()
        panel?.refresh()
    }

    func clearHistory() {
        history.removeAll()
        saveHistory()
        historyView?.needsDisplay = true
    }

    func cycleHistoryRetention() {
        historyDaysIndex = (historyDaysIndex + 1) % 6
        historyView?.needsDisplay = true
    }

    private func historyFileURL() -> URL? {
        guard let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return nil }
        let dir = base.appendingPathComponent("ScreenDraw", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("history.json")
    }

    private func loadHistory() {
        guard let url = historyFileURL(), let data = try? Data(contentsOf: url) else { return }
        if let h = try? JSONDecoder().decode([HistoryEntry].self, from: data) {
            history = h
            pruneHistory()
        }
    }

    private func saveHistory() {
        guard let url = historyFileURL() else { return }
        if let data = try? JSONEncoder().encode(history) {
            try? data.write(to: url, options: .atomic)
        }
    }

    private func pruneHistory() {
        if let days = historyRetentionDays {
            let cutoff = Date().addingTimeInterval(-Double(days) * 86400)
            history.removeAll { $0.date < cutoff }
        }
        if history.count > 100 { history.removeFirst(history.count - 100) }
    }

    func recordHistory(force: Bool = false) {
        guard !objects.isEmpty else { return }
        if let last = history.last, last.objects == objects { return }
        let now = Date()
        if !force, let last = history.last, now.timeIntervalSince(last.date) < 5 { return }
        history.append(HistoryEntry(date: now, objects: objects))
        pruneHistory()
        saveHistory()
        if historyVisible { historyView?.needsDisplay = true }
    }

    // MARK: Panel placement & animation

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
        var x = ball.frame.minX - pw.frame.width - 10
        if x < vf.minX + 8 { x = vf.maxX - pw.frame.width - 8 }
        let y = min(max(vf.minY + 8, ball.frame.midY - pw.frame.height / 2), vf.maxY - pw.frame.height - 8)
        pw.setFrameOrigin(NSPoint(x: x, y: y))
    }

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

            let pop = CABasicAnimation(keyPath: "transform.scale")
            pop.fromValue = 0.02
            pop.toValue = 1.0
            pop.duration = 0.16
            pop.timingFunction = CAMediaTimingFunction(name: .easeOut)
            layer.add(pop, forKey: "bubblePop")
        } else {
            hideColorPopover()
            hideHistoryPopover()
            setBubbleAnchor()
            layer.removeAllAnimations()
            layer.transform = CATransform3DIdentity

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

    // MARK: Outside-click monitor (收起面板/弹层)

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

        if historyVisible {
            if historyWindow.frame.contains(p) { return }
            if let hb = panel?.historyButton, let win = hb.window {
                let r = win.convertToScreen(hb.convert(hb.bounds, to: nil))
                if r.contains(p) { return }
            }
            hideHistoryPopover()
        }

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
            hideHistoryPopover()
            ballWindow.orderOut(nil); panelWindow.orderOut(nil); panelVisible = false
        } else {
            ballWindow.orderFrontRegardless()
            if panelVisible { panelWindow.orderFrontRegardless() }
        }
        panel?.refresh()
    }

    // MARK: Mode & tools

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
            startCursorTimer()
            updateCursorNow()
        } else {
            stopCursorTimer()
            NSCursor.arrow.set()
            NSApp.deactivate()
        }
        ballWindow.orderFrontRegardless()
        if panelVisible { panelWindow.orderFrontRegardless() }
        panel?.refresh()
        redraw()
    }

    @objc func setDraw() { mode = .draw; if !panelVisible { togglePanel() } }
    @objc func setPass() {
        recordHistory(force: false)
        mode = .pass
    }

    @objc func selectTool(_ sender: NSButton) {
        let all = Tool.allCases
        guard sender.tag >= 0 && sender.tag < all.count else { return }
        tool = all[sender.tag]
        // 选了工具就是准备画：自动进入绘制模式
        if mode != .draw { mode = .draw }
        panel?.refresh()
    }

    func selectColor(_ i: Int) { color = palette[i] }

    @objc func widthDown() {
        let (lo, _) = widthLimits()
        width = max(lo, width - 1)
    }

    @objc func widthUp() {
        let (_, hi) = widthLimits()
        width = min(hi, width + 1)
    }

    @objc func toggleSmart() { smartStraighten.toggle() }
    @objc func toggleEraserMode() { eraserFixedMode.toggle() }

    private let laserLifeOptions: [Double] = [0.3, 0.6, 0.9, 1.3, 2.0, 3.0, 5.0]
    @objc func cycleLaserLife() {
        if let next = laserLifeOptions.first(where: { $0 > laserLife + 0.01 }) {
            laserLife = next
        } else {
            laserLife = laserLifeOptions.first ?? 0.9
        }
    }

    func refreshCursors() {
        for o in overlays {
            if let v = o.contentView { o.invalidateCursorRects(for: v) }
        }
        updateCursorNow()
    }

    private func makeLaserCursor(colorHex: String) -> NSCursor {
        let size: CGFloat = 24
        let img = NSImage(size: NSSize(width: size, height: size))
        let col = colorFromHex(colorHex)
        img.lockFocus()
        let c = NSPoint(x: size / 2, y: size / 2)
        col.withAlphaComponent(0.22).setFill()
        NSBezierPath(ovalIn: NSRect(x: c.x - 10, y: c.y - 10, width: 20, height: 20)).fill()
        NSColor.white.withAlphaComponent(0.95).setStroke()
        let ring = NSBezierPath(ovalIn: NSRect(x: c.x - 5.5, y: c.y - 5.5, width: 11, height: 11))
        ring.lineWidth = 1.6
        ring.stroke()
        col.setFill()
        NSBezierPath(ovalIn: NSRect(x: c.x - 4, y: c.y - 4, width: 8, height: 8)).fill()
        img.unlockFocus()
        return NSCursor(image: img, hotSpot: c)
    }

    private func desiredCursor() -> NSCursor {
        switch tool {
        case .select:
            return .arrow
        case .laser:
            let c = color
            if let cache = laserCursorCache, cache.color == c { return cache.cursor }
            let cur = makeLaserCursor(colorHex: c)
            laserCursorCache = (c, cur)
            return cur
        default:
            return .crosshair
        }
    }

    /// Set cursor directly instead of relying on cursor rects (which only work on the key window,
    /// so with multiple overlay windows other displays never received the cursor).
    private func updateCursorNow() {
        guard mode == .draw else { return }
        let p = NSEvent.mouseLocation
        guard overlays.contains(where: { $0.frame.contains(p) }) else { return }
        if ballWindow.frame.contains(p) { return }
        if panelVisible && panelWindow.frame.contains(p) { return }
        if colorPopVisible && colorPopWindow.frame.contains(p) { return }
        if historyVisible && historyWindow.frame.contains(p) { return }
        desiredCursor().set()
    }

    private func startCursorTimer() {
        guard cursorTimer == nil else { return }
        let t = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in
            self?.updateCursorNow()
        }
        RunLoop.main.add(t, forMode: .common)
        cursorTimer = t
    }

    private func stopCursorTimer() {
        cursorTimer?.invalidate()
        cursorTimer = nil
    }

    @objc func opacityChanged(_ sender: NSSlider) {
        panelOpacity = sender.doubleValue
    }

    // MARK: Undo / redo

    func pushUndo() {
        undoStack.append(objects)
        if undoStack.count > 30 { undoStack.removeFirst(undoStack.count - 30) }
        redoStack.removeAll()
        panel?.refresh()
    }

    @objc func undo() {
        guard let prev = undoStack.popLast() else { return }
        redoStack.append(objects)
        if redoStack.count > 30 { redoStack.removeFirst(redoStack.count - 30) }
        selectedIndex = nil
        objects = prev
        redraw()
        panel?.refresh()
    }

    @objc func redo() {
        guard let next = redoStack.popLast() else { return }
        undoStack.append(objects)
        if undoStack.count > 30 { undoStack.removeFirst(undoStack.count - 30) }
        selectedIndex = nil
        objects = next
        redraw()
        panel?.refresh()
    }

    func addObject(_ o: DrawObject) {
        pushUndo()
        objects.append(o)
        redraw()
    }

    @objc func clearAll() {
        recordHistory(force: true)
        pushUndo()
        objects.removeAll()
        selectedIndex = nil
        mode = .pass
        panel?.refresh()
        redraw()
    }

    // MARK: Selection editing

    func overlayForCenter(of obj: DrawObject) -> OverlayWindow? {
        let c = localFrame(obj).center
        return overlays.first { $0.frame.contains(c) }
    }

    @objc func cancelSelection() { selectedIndex = nil }

    @objc func deleteSelected() {
        guard tool == .select, let idx = selectedIndex, idx < objects.count else { return }
        pushUndo()
        selectedIndex = nil
        objects.remove(at: idx)
        redraw()
        panel?.refresh()
    }

    @objc func rotateLeft45() { rotateSelected(-45) }
    @objc func rotateRight45() { rotateSelected(45) }
    @objc func rotate90() { rotateSelected(90) }

    private func rotateSelected(_ delta: Double) {
        guard let idx = selectedIndex, idx < objects.count else { return }
        pushUndo()
        var o = objects[idx]
        if o.tool.isShape {
            o.angle = (o.angle + delta).truncatingRemainder(dividingBy: 360)
            if o.angle < 0 { o.angle += 360 }
        } else {
            let c = localFrame(o).center
            o.pts = o.pts.map { PPoint(rotPoint($0.point, around: c, deg: CGFloat(delta))) }
        }
        objects[idx] = o
        redraw()
    }

    @objc func flipH() { flipSelected(horizontal: true) }
    @objc func flipV() { flipSelected(horizontal: false) }

    private func flipSelected(horizontal: Bool) {
        guard let idx = selectedIndex, idx < objects.count else { return }
        pushUndo()
        var o = objects[idx]
        let c = localFrame(o).center
        if o.tool.isShape {
            o.pts = o.pts.map {
                let p = $0.point
                return PPoint(NSPoint(x: horizontal ? 2 * c.x - p.x : p.x,
                                      y: horizontal ? p.y : 2 * c.y - p.y))
            }
            o.angle = -o.angle
            if o.angle < 0 { o.angle += 360 }
        } else {
            o.pts = o.pts.map {
                let p = $0.point
                return PPoint(NSPoint(x: horizontal ? 2 * c.x - p.x : p.x,
                                      y: horizontal ? p.y : 2 * c.y - p.y))
            }
        }
        objects[idx] = o
        redraw()
    }

    // MARK: Smart pen finalize

    func snapped(_ p: NSPoint) -> NSPoint {
        guard smartStraighten else { return p }
        let maxD = 10 * drawingScale()
        var best = p
        var bestD = maxD
        for obj in objects {
            for q in snapPoints(for: obj) {
                let d = hypot(q.x - p.x, q.y - p.y)
                if d < bestD { bestD = d; best = q }
            }
        }
        return best
    }

    func finalizePen(pts: [NSPoint]) -> DrawObject {
        if smartStraighten, pts.count >= 2, looksLikeLine(pts, scale: drawingScale()) {
            let a = snapped(pts[0])
            let b = snapped(pts[pts.count - 1])
            return DrawObject(tool: .line, pts: [PPoint(a), PPoint(b)], color: color, width: width)
        }
        return DrawObject(tool: .pen, pts: pts.map { PPoint($0) }, color: color, width: width)
    }

    // MARK: Erasing

    func beginEraseSession() {
        if eraseSession { return }
        eraseSession = true
        selectedIndex = nil
        if !objects.isEmpty { pushUndo() }
    }

    func endEraseSession() {
        eraseSession = false
        scheduleSave()
        panel?.refresh()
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
        if disc <= 0 { return [(0, 1)] }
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
            let polys = worldPolylines(for: obj)
            if polys.isEmpty { continue }
            var pieces: [[PPoint]] = []
            for poly in polys {
                pieces.append(contentsOf: subtractCircle(from: poly, center: center, radius: radius))
            }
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
                let pieceTool: Tool = obj.tool == .highlighter ? .highlighter : .pen
                let rawPiece = obj.tool.isShape || obj.rawPolyline
                for piece in pieces where piece.count >= 2 {
                    kept.append(DrawObject(tool: pieceTool, pts: piece, color: obj.color, width: obj.width, rawPolyline: rawPiece))
                }
            }
        }
        objects = kept
        redraw()
    }

    // MARK: Export PNG

    @objc func exportPNG() {
        recordHistory(force: false)
        let screens = NSScreen.screens
        guard let first = screens.first else { return }
        var union = first.frame
        for s in screens.dropFirst() { union = union.union(s.frame) }
        let scale = first.backingScaleFactor
        let pxW = Int(union.width * scale), pxH = Int(union.height * scale)
        guard pxW > 0, pxH > 0,
              let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pxW, pixelsHigh: pxH,
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let ctx = NSGraphicsContext(bitmapImageRep: rep) else { return }

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = ctx
        let cg = ctx.cgContext
        cg.clear(CGRect(x: 0, y: 0, width: pxW, height: pxH))
        cg.scaleBy(x: scale, y: scale)
        cg.translateBy(x: -union.minX, y: -union.minY)
        for obj in objects { strokeObject(obj) }
        NSGraphicsContext.restoreGraphicsState()

        let df = DateFormatter()
        df.dateFormat = "yyyyMMdd-HHmmss"
        let name = "屏幕绘制-\(df.string(from: Date())).png"
        let sp = NSSavePanel()
        sp.allowedContentTypes = [.png]
        sp.nameFieldStringValue = name
        sp.directoryURL = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first
        NSApp.activate(ignoringOtherApps: true)
        if sp.runModal() == .OK, let url = sp.url, let data = rep.representation(using: .png, properties: [:]) {
            try? data.write(to: url)
        }
    }

    // MARK: Misc

    func redraw() {
        for o in overlays { o.contentView?.needsDisplay = true }
    }

    @objc func quitApp() { NSApp.terminate(nil) }

    func scheduleSave() {
        saveWork?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.saveNow() }
        saveWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: w)
    }

    func saveNow() {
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
