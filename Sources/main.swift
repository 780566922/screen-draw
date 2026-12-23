import AppKit
import CoreText
import CryptoKit
import QuartzCore
import UniformTypeIdentifiers
import Carbon.HIToolbox

// MARK: - Model

enum Tool: String, Codable, CaseIterable {
    case pen, highlighter, laser, select, music, rect, ellipse, line, dashedLine, arrow, triangle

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
    /// Objects sharing the same non-nil id are one group (selected/moved/edited together).
    var groupID: Int?
    /// Music symbol key for tool == .music (e.g. "quarter", "treble", "staff", "ts44").
    var musicKey: String?

    init(tool: Tool, pts: [PPoint], color: String, width: Double, angle: Double = 0,
         rawPolyline: Bool = false, groupID: Int? = nil, musicKey: String? = nil) {
        self.tool = tool
        self.pts = pts
        self.color = color
        self.width = width
        self.angle = angle
        self.rawPolyline = rawPolyline
        self.groupID = groupID
        self.musicKey = musicKey
    }

    enum CodingKeys: String, CodingKey { case tool, pts, color, width, angle, rawPolyline, groupID = "group", musicKey = "music" }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        tool = try c.decode(Tool.self, forKey: .tool)
        pts = try c.decode([PPoint].self, forKey: .pts)
        color = try c.decode(String.self, forKey: .color)
        width = try c.decode(Double.self, forKey: .width)
        angle = try c.decodeIfPresent(Double.self, forKey: .angle) ?? 0
        rawPolyline = try c.decodeIfPresent(Bool.self, forKey: .rawPolyline) ?? false
        groupID = try c.decodeIfPresent(Int.self, forKey: .groupID)
        musicKey = try c.decodeIfPresent(String.self, forKey: .musicKey)
    }
}

struct HistoryEntry: Codable, Equatable {
    var date: Date
    var objects: [DrawObject]
}

enum Mode: String { case draw, pass }

// MARK: - Achievement stats & definitions

/// Cumulative stats. Only ever grows (undo/redo/clear/history restore do not roll it back);
/// raw totals are stored so future achievements can be evaluated against old data.
struct AchievementStats: Codable {
    var version: Int = 1
    var lengthMM: Double = 0
    var areaMM2: Double = 0
    var strokeCount: Int = 0
    var exportCount: Int = 0
    var longestStrokeMM: Double = 0
    var tools: [String] = []
    var lateNight: Bool = false
    var unlocked: [String] = []
}

struct AchievementDef {
    let id: String
    let name: String
    let detail: String
    let icon: String
    let equivalent: String
    let tier: Int
    let test: (AchievementStats) -> Bool
}

let achievementTierTitles = ["入门", "常用", "离谱"]

/// 18 achievements: 6 starter, 6 regular-use, 6 absurdly far.
let achievementDefs: [AchievementDef] = [
    AchievementDef(id: "first_stroke", name: "第一笔", detail: "画下第一笔", icon: "pencil", equivalent: "", tier: 0,
                   test: { $0.strokeCount >= 1 }),
    AchievementDef(id: "one_meter", name: "一米", detail: "累计长度 1 米", icon: "ruler", equivalent: "一把直尺", tier: 0,
                   test: { $0.lengthMM >= 1_000 }),
    AchievementDef(id: "long_stroke", name: "一笔 20 厘米", detail: "单笔长度 20 厘米", icon: "scribble", equivalent: "一支铅笔那么长", tier: 0,
                   test: { $0.longestStrokeMM >= 200 }),
    AchievementDef(id: "all_tools", name: "十种笔都摸过", detail: "用过全部 10 种绘制工具", icon: "square.grid.2x2", equivalent: "", tier: 0,
                   test: { $0.tools.count >= 10 }),
    AchievementDef(id: "first_png", name: "第一张 PNG", detail: "导出第一张 PNG", icon: "photo", equivalent: "", tier: 0,
                   test: { $0.exportCount >= 1 }),
    AchievementDef(id: "tenth_a4", name: "十分之一张 A4", detail: "累计涂抹面积 62.4 cm²", icon: "doc", equivalent: "十分之一张 A4", tier: 0,
                   test: { $0.areaMM2 >= 62_400 * 0.1 }),
    AchievementDef(id: "ten_meters", name: "十米", detail: "累计长度 10 米", icon: "ruler", equivalent: "三层楼高", tier: 1,
                   test: { $0.lengthMM >= 10_000 }),
    AchievementDef(id: "hundred_meters", name: "百米", detail: "累计长度 100 米", icon: "ruler", equivalent: "一个标准跑道直道", tier: 1,
                   test: { $0.lengthMM >= 100_000 }),
    AchievementDef(id: "one_km", name: "一公里", detail: "累计长度 1 公里", icon: "map", equivalent: "400 米操场两圈半", tier: 1,
                   test: { $0.lengthMM >= 1_000_000 }),
    AchievementDef(id: "one_a4", name: "一整张 A4", detail: "累计涂抹面积 624 cm²", icon: "doc.text", equivalent: "一张 A4 纸", tier: 1,
                   test: { $0.areaMM2 >= 62_400 }),
    AchievementDef(id: "hundred_notes", name: "一百条笔记", detail: "累计画下 100 条", icon: "text.alignleft", equivalent: "", tier: 1,
                   test: { $0.strokeCount >= 100 }),
    AchievementDef(id: "late_night", name: "凌晨还在画", detail: "在 0:00–5:00 之间画过", icon: "moon.stars", equivalent: "", tier: 1,
                   test: { $0.lateNight }),
    AchievementDef(id: "marathon", name: "一个马拉松", detail: "累计长度 42.195 公里", icon: "figure.run", equivalent: "400 米操场 105 圈半", tier: 2,
                   test: { $0.lengthMM >= 42_195_000 }),
    AchievementDef(id: "around_earth", name: "绕地球一圈", detail: "累计长度 40,075 公里", icon: "globe", equivalent: "京沪之间往返 15 趟", tier: 2,
                   test: { $0.lengthMM >= 40_075_000_000 }),
    AchievementDef(id: "to_moon", name: "画到月球", detail: "累计长度 384,400 公里", icon: "moon", equivalent: "绕地球 9.6 圈", tier: 2,
                   test: { $0.lengthMM >= 384_400_000_000 }),
    AchievementDef(id: "ping_pong", name: "一张乒乓球台", detail: "累计涂抹面积 4.18 m²", icon: "tablecells", equivalent: "67 张 A4", tier: 2,
                   test: { $0.areaMM2 >= 4_180_000 }),
    AchievementDef(id: "basketball", name: "一个篮球场", detail: "累计涂抹面积 420 m²", icon: "sportscourt", equivalent: "6,700 张 A4", tier: 2,
                   test: { $0.areaMM2 >= 420_000_000 }),
    AchievementDef(id: "west_lake", name: "涂满西湖", detail: "累计涂抹面积 6.4 km²", icon: "drop.fill", equivalent: "1 亿张 A4", tier: 2,
                   test: { $0.areaMM2 >= 6_400_000_000_000 }),
]

let achievementTierSubtitles = ["刚上手就能拿", "多用一阵子陆续解锁", "数字大得离谱"]

/// Tier look used by the achievement page, unlock card and welcome card:
/// 铜（入门）/ 银（常用）/ 金（离谱），each with a light→dark medallion gradient and a dark ink for the glyph.
struct AchievementTierStyle {
    let light: NSColor
    let dark: NSColor
    let ink: NSColor
    let accent: NSColor
}

let achievementTierStyles: [AchievementTierStyle] = [
    AchievementTierStyle(light: NSColor(srgbRed: 0.93, green: 0.68, blue: 0.48, alpha: 1),
                         dark: NSColor(srgbRed: 0.68, green: 0.41, blue: 0.24, alpha: 1),
                         ink: NSColor(srgbRed: 0.20, green: 0.10, blue: 0.04, alpha: 1),
                         accent: NSColor(srgbRed: 0.94, green: 0.70, blue: 0.51, alpha: 1)),
    AchievementTierStyle(light: NSColor(srgbRed: 0.86, green: 0.91, blue: 0.96, alpha: 1),
                         dark: NSColor(srgbRed: 0.57, green: 0.64, blue: 0.73, alpha: 1),
                         ink: NSColor(srgbRed: 0.08, green: 0.11, blue: 0.16, alpha: 1),
                         accent: NSColor(srgbRed: 0.82, green: 0.87, blue: 0.94, alpha: 1)),
    AchievementTierStyle(light: NSColor(srgbRed: 1.0, green: 0.88, blue: 0.52, alpha: 1),
                         dark: NSColor(srgbRed: 0.93, green: 0.62, blue: 0.16, alpha: 1),
                         ink: NSColor(srgbRed: 0.26, green: 0.16, blue: 0.02, alpha: 1),
                         accent: NSColor(srgbRed: 1.0, green: 0.82, blue: 0.38, alpha: 1)),
]

/// Compact area text for tile progress lines (always cm² / m² / km² so 62.4 cm² stays readable).
func formatAreaCompact(_ mm2: Double) -> String {
    if mm2 < 1_000_000 {
        let cm = mm2 / 100
        return cm < 100 ? String(format: "%.1f cm²", cm) : String(format: "%.0f cm²", cm)
    }
    if mm2 < 1_000_000_000 { return String(format: "%.2f m²", mm2 / 1_000_000) }
    return String(format: "%.2f km²", mm2 / 1_000_000_000_000)
}

/// Compact unit strings without spaces, used by tile progress captions ("12.35m/1km").
func compactLengthText(_ mm: Double) -> String {
    if mm < 0.05 { return "0mm" }
    if mm < 10 { return String(format: "%.1fmm", mm) }
    if mm < 1000 { return String(format: "%.0fcm", mm / 10) }
    if mm < 1_000_000 { return String(format: "%.2fm", mm / 1000) }
    if mm < 1_000_000_000 { return String(format: "%.1fkm", mm / 1_000_000) }
    return String(format: "%.0fkm", mm / 1_000_000)
}
func compactAreaText(_ mm2: Double) -> String {
    if mm2 < 50 { return "0cm²" }
    if mm2 < 1_000_000 {
        let cm = mm2 / 100
        return cm < 100 ? String(format: "%.1fcm²", cm) : String(format: "%.0fcm²", cm)
    }
    if mm2 < 1_000_000_000 { return String(format: "%.2fm²", mm2 / 1_000_000) }
    return String(format: "%.2fkm²", mm2 / 1_000_000_000_000)
}

func achievementProgress(for def: AchievementDef, stats s: AchievementStats) -> (fraction: Double, text: String) {
    func frac(_ cur: Double, _ target: Double) -> Double {
        target <= 0 ? 0 : max(0, min(1, cur / target))
    }
    let len = s.lengthMM, area = s.areaMM2
    switch def.id {
    case "first_stroke":
        return (frac(Double(s.strokeCount), 1), s.strokeCount > 0 ? "已经落笔" : "还没落笔")
    case "one_meter":
        return (frac(len, 1_000), "\(compactLengthText(min(len, 1_000)))/1m")
    case "long_stroke":
        return (frac(s.longestStrokeMM, 200), "最长\(compactLengthText(min(s.longestStrokeMM, 200)))/20cm")
    case "all_tools":
        return (frac(Double(s.tools.count), 10), "\(min(s.tools.count, 10))/10 种笔")
    case "first_png":
        return (frac(Double(s.exportCount), 1), s.exportCount > 0 ? "已经导出" : "还没导出")
    case "tenth_a4":
        let t = 6_240.0
        return (frac(area, t), "\(compactAreaText(min(area, t)))/62.4cm²")
    case "ten_meters":
        return (frac(len, 10_000), "\(compactLengthText(min(len, 10_000)))/10m")
    case "hundred_meters":
        return (frac(len, 100_000), "\(compactLengthText(min(len, 100_000)))/100m")
    case "one_km":
        return (frac(len, 1_000_000), "\(compactLengthText(min(len, 1_000_000)))/1km")
    case "one_a4":
        let t = 62_400.0
        return (frac(area, t), "\(compactAreaText(min(area, t)))/624cm²")
    case "hundred_notes":
        return (frac(Double(s.strokeCount), 100), "\(min(s.strokeCount, 100))/100 条")
    case "late_night":
        return (s.lateNight ? 1 : 0, s.lateNight ? "已经有了" : "凌晨还没画过")
    case "marathon":
        return (frac(len, 42_195_000), "\(compactLengthText(min(len, 42_195_000)))/42.2km")
    case "around_earth":
        return (frac(len, 40_075_000_000), "\(compactLengthText(min(len, 40_075_000_000)))/40075km")
    case "to_moon":
        return (frac(len, 384_400_000_000), "\(compactLengthText(min(len, 384_400_000_000)))/38.4万km")
    case "ping_pong":
        let t = 4_180_000.0
        return (frac(area, t), "\(compactAreaText(min(area, t)))/4.18m²")
    case "basketball":
        let t = 420_000_000.0
        return (frac(area, t), "\(compactAreaText(min(area, t)))/420m²")
    case "west_lake":
        let t = 6_400_000_000_000.0
        return (frac(area, t), "\(compactAreaText(min(area, t)))/6.4km²")
    default:
        return (def.test(s) ? 1 : 0, def.test(s) ? "已达成" : "未达成")
    }
}

/// Percent text for detail / fallbacks.
func achievementPercentText(_ frac: Double) -> String {
    let p = frac >= 1 ? 100 : Int((frac * 100).rounded(.down))
    return "\(p)%"
}

/// Shorter length text for tile progress lines: 420 mm → "42 cm", 1.2 m stays "1.2 m"/"1.20 m".
func formatLengthShort(_ mm: Double) -> String {
    if mm < 10 { return String(format: "%.1f mm", mm) }
    if mm < 1000 { return String(format: "%.0f cm", mm / 10) }
    if mm < 1_000_000 { return String(format: "%.2f m", mm / 1000) }
    if mm < 1_000_000_000 { return String(format: "%.1f km", mm / 1_000_000) }
    return String(format: "%.0f km", mm / 1_000_000)
}

/// Round tier medallion. Locked medals are a desaturated disc with a dim glyph; unlocked ones get the
/// tier's light→dark gradient, a bright inner rim and a dark glyph so they read like a real medal.
func drawAchievementMedal(tier: Int, icon: String, in rect: NSRect, unlocked: Bool) {
    let style = achievementTierStyles[max(0, min(2, tier))]
    let d = min(rect.width, rect.height)
    let circle = NSRect(x: rect.midX - d / 2, y: rect.midY - d / 2, width: d, height: d)
    if unlocked {
        let path = NSBezierPath(ovalIn: circle)
        NSGraphicsContext.saveGraphicsState()
        path.addClip()
        if let g = NSGradient(starting: style.light, ending: style.dark) {
            g.draw(in: circle, angle: 80)
        }
        // Soft top highlight
        NSColor.white.withAlphaComponent(0.18).setFill()
        NSBezierPath(ovalIn: NSRect(x: circle.minX + d * 0.14, y: circle.minY + d * 0.04,
                                    width: d * 0.72, height: d * 0.40)).fill()
        NSGraphicsContext.restoreGraphicsState()
        // Inner rim
        NSColor.white.withAlphaComponent(0.42).setStroke()
        let rim = NSBezierPath(ovalIn: circle.insetBy(dx: max(1.0, d * 0.05), dy: max(1.0, d * 0.05)))
        rim.lineWidth = max(1.0, d * 0.035)
        rim.stroke()
        NSColor.black.withAlphaComponent(0.16).setStroke()
        let outer = NSBezierPath(ovalIn: circle.insetBy(dx: 0.5, dy: 0.5))
        outer.lineWidth = 1
        outer.stroke()
        let glyphRect = circle.insetBy(dx: d * 0.25, dy: d * 0.25)
        if !drawTintedSymbol(icon, in: glyphRect, color: style.ink, weight: .semibold) {
            NSColor.black.withAlphaComponent(0.5).setFill()
            NSBezierPath(ovalIn: glyphRect.insetBy(dx: d * 0.1, dy: d * 0.1)).fill()
        }
    } else {
        NSColor(calibratedWhite: 1, alpha: 0.065).setFill()
        NSBezierPath(ovalIn: circle).fill()
        NSColor(calibratedWhite: 1, alpha: 0.10).setStroke()
        let rim = NSBezierPath(ovalIn: circle.insetBy(dx: 0.5, dy: 0.5))
        rim.lineWidth = 1
        rim.stroke()
        let glyphRect = circle.insetBy(dx: d * 0.25, dy: d * 0.25)
        if !drawTintedSymbol(icon, in: glyphRect, color: NSColor(calibratedWhite: 1, alpha: 0.30), weight: .semibold) {
            NSColor(calibratedWhite: 1, alpha: 0.22).setFill()
            NSBezierPath(ovalIn: glyphRect.insetBy(dx: d * 0.1, dy: d * 0.1)).fill()
        }
    }
}

/// Small round lock badge pinned to the lower-right of a locked medal.
func drawAchievementLockBadge(circleFor medal: NSRect, hostSolid: NSColor) {
    let lr = NSRect(x: medal.maxX - 11, y: medal.maxY - 11, width: 13, height: 13)
    hostSolid.setFill()
    NSBezierPath(ovalIn: lr).fill()
    NSColor(calibratedWhite: 1, alpha: 0.24).setStroke()
    let edge = NSBezierPath(ovalIn: lr.insetBy(dx: 0.5, dy: 0.5))
    edge.lineWidth = 1
    edge.stroke()
    _ = drawTintedSymbol("lock.fill", in: lr.insetBy(dx: 3.6, dy: 3.6), color: NSColor(calibratedWhite: 0.82, alpha: 1))
}

/// Ink length (mm) and estimated covered area (length × stroke width, mm²) of one object.
/// Music notes count as a fixed ~20 mm; laser is never committed so it contributes nothing.
func statsContribution(for obj: DrawObject) -> (lengthMM: Double, areaMM2: Double, tool: String) {
    let mmPerPoint = 25.4 / 72.0
    let toolKey = obj.tool.rawValue
    if obj.tool == .music {
        let len = 20.0
        let wmm = max(1.0, obj.width) * mmPerPoint
        return (len, len * wmm, toolKey)
    }
    var totalPoints = 0.0
    for poly in worldPolylines(for: obj) where poly.count >= 2 {
        for i in 1..<poly.count {
            totalPoints += hypot(poly[i].x - poly[i - 1].x, poly[i].y - poly[i - 1].y)
        }
    }
    let lenMM = totalPoints * mmPerPoint
    let widthMM = max(1.0, obj.width) * mmPerPoint
    return (lenMM, lenMM * widthMM, toolKey)
}

/// Tint an SF Symbol with the given color; returns false when the symbol is unavailable.
@discardableResult
func drawTintedSymbol(_ name: String, in rect: NSRect, color: NSColor, weight: NSFont.Weight = .medium) -> Bool {
    guard let base = NSImage(systemSymbolName: name, accessibilityDescription: nil) else { return false }
    let cfg = NSImage.SymbolConfiguration(pointSize: max(8, rect.height * 0.86), weight: weight)
    guard let sym = base.withSymbolConfiguration(cfg) else { return false }
    let img = NSImage(size: sym.size)
    img.lockFocus()
    sym.draw(at: .zero, from: .zero, operation: .sourceOver, fraction: 1)
    color.set()
    NSRect(origin: .zero, size: sym.size).fill(using: .sourceAtop)
    img.unlockFocus()
    let scale = min(rect.width / max(sym.size.width, 1), rect.height / max(sym.size.height, 1))
    let w = sym.size.width * scale, h = sym.size.height * scale
    img.draw(in: NSRect(x: rect.midX - w / 2, y: rect.midY - h / 2, width: w, height: h))
    return true
}

let palette: [String] = [
    "#FF3B30", "#FF9500", "#FFCC00", "#34C759",
    "#00C7BE", "#007AFF", "#AF52DE", "#FFFFFF", "#111111"
]

// Overlay (drawing surface) sits at screenSaver; ball & panel must be above it
// so they stay clickable in BOTH draw and pass modes.
let overlayLevel = NSWindow.Level.screenSaver
let floatLevel = NSWindow.Level(rawValue: Int(NSWindow.Level.screenSaver.rawValue) + 1)

let highlighterAlpha: CGFloat = 0.45

private var colorCache: [String: NSColor] = [:]

func colorFromHex(_ hex: String) -> NSColor {
    if let cached = colorCache[hex] { return cached }
    let s = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
    var v: UInt64 = 0
    Scanner(string: s).scanHexInt64(&v)
    let col = NSColor(
        calibratedRed: CGFloat((v >> 16) & 0xFF) / 255,
        green: CGFloat((v >> 8) & 0xFF) / 255,
        blue: CGFloat(v & 0xFF) / 255,
        alpha: 1
    )
    if colorCache.count > 256 { colorCache.removeAll() }
    colorCache[hex] = col
    return col
}

/// 橡皮所在的那块屏幕（按鼠标位置判断；双屏各用各的分辨率）。
func screenContaining(_ p: NSPoint) -> NSScreen? {
    NSScreen.screens.first { $0.frame.contains(p) } ?? NSScreen.main
}

/// 用户可调橡皮大小的范围（逻辑点）：速度模式的基础大小与固定模式的固定大小共用这个区间。
let eraserSizeRange: ClosedRange<CGFloat> = 8...320

/// 速度橡皮按真实的物理手速（mm/s）分级，不依赖屏幕分辨率、宽高比、竖屏或 DPI 缩放：
/// 600 mm/s（0.6 m/s）开始放大，5400 mm/s（5.4 m/s）到达该屏短边上限。
let eraserSpeedStartMMps: CGFloat = 600
let eraserSpeedFullMMps: CGFloat = 5400

/// 该屏的速度模式橡皮参数：设计缩放（相对 1920×1080）、最大直径（点）与每个逻辑点对应的
/// 物理毫米数（用屏幕对角线的物理毫米 ÷ 逻辑点数，旋转/竖屏不变）。
/// 最大直径 = 该屏短边（Retina 已折算成点）：最大时占满整屏短边，快速横划一下即可清掉整屏。
func eraserSpeedLimits(for screen: NSScreen?) -> (scale: CGFloat, maxDiameter: CGFloat, mmPerPoint: CGFloat) {
    let scr = screen ?? NSScreen.main
    let f = scr?.frame ?? NSRect(x: 0, y: 0, width: 1920, height: 1080)
    let diagPts = hypot(f.width, f.height)
    var mmPerPoint = 25.4 / 72.0   // fallback: nominal 72 pt/in if the display reports no EDID size
    if let s = scr, diagPts > 10 {
        let mm = CGDisplayScreenSize(screenDisplayID(of: s))
        let diagMM = hypot(mm.width, mm.height)
        if diagMM > 20 { mmPerPoint = diagMM / diagPts }
    }
    return (max(0.05, min(f.width / 1920, f.height / 1080)), min(f.width, f.height), mmPerPoint)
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

/// Axis-aligned bounds of an object in world (screen) coordinates.
func worldBounds(of obj: DrawObject) -> NSRect {
    if obj.tool == .music { return musicWorldBounds(obj) }
    var pts: [NSPoint] = []
    for poly in worldPolylines(for: obj) { pts.append(contentsOf: poly.map { $0.point }) }
    if pts.isEmpty { pts = obj.pts.map { $0.point } }
    return bbox(pts)
}

func mapScaledPoint(_ p: NSPoint, from center: NSPoint, angle: CGFloat,
                    sx: CGFloat, sy: CGFloat, to nc: NSPoint) -> NSPoint {
    let v = rotVec(NSPoint(x: p.x - center.x, y: p.y - center.y), deg: -angle)
    let sc = NSPoint(x: v.x * sx, y: v.y * sy)
    let w = rotVec(sc, deg: angle)
    return NSPoint(x: nc.x + w.x, y: nc.y + w.y)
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
    if obj.tool == .music {
        return musicWorldBounds(obj).insetBy(dx: -4, dy: -4).contains(p)
    }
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
    if obj.tool == .music {
        drawMusicObject(obj, offset: .zero)
        return
    }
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
    if obj.tool == .music {
        let key = obj.musicKey ?? "quarter"
        if key == "staff" {
            let b = musicWorldBounds(obj)
            return (NSPoint(x: b.midX, y: b.midY), max(b.width / 2, 0.5), max(b.height / 2, 0.5), 0)
        }
        // Measure the unrotated symbol, then rotate its frame with the object.
        var un = obj
        un.angle = 0
        let b = musicWorldBounds(un)
        let anchor = obj.pts.first?.point ?? .zero
        let c0 = NSPoint(x: b.midX, y: b.midY)
        let c = abs(obj.angle) > 0.0001 ? rotPoint(c0, around: anchor, deg: CGFloat(obj.angle)) : c0
        return (c, max(b.width / 2, 0.5), max(b.height / 2, 0.5), CGFloat(obj.angle))
    }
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

/// The drag-to-rotate handle sits above the top-centre resize handle (world coords).
func rotationHandlePoint(center: NSPoint, hh: CGFloat, angle: CGFloat) -> NSPoint {
    let v = rotVec(NSPoint(x: 0, y: hh + 30), deg: angle)
    return NSPoint(x: center.x + v.x, y: center.y + v.y)
}

// MARK: - Music symbols (BravuraText / SMuFL)

struct MusicSymbolDef {
    let key: String
    let title: String
}

let musicSymbolDefs: [MusicSymbolDef] = [
    MusicSymbolDef(key: "staff", title: "五线谱"),
    MusicSymbolDef(key: "treble", title: "高音谱号"),
    MusicSymbolDef(key: "bass", title: "低音谱号"),
    MusicSymbolDef(key: "alto", title: "中音谱号"),
    MusicSymbolDef(key: "barline", title: "小节线"),
    MusicSymbolDef(key: "ts44", title: "拍号 4/4"),
    MusicSymbolDef(key: "ts34", title: "拍号 3/4"),
    MusicSymbolDef(key: "ts24", title: "拍号 2/4"),
    MusicSymbolDef(key: "ts68", title: "拍号 6/8"),
    MusicSymbolDef(key: "finalBar", title: "终止线"),
    MusicSymbolDef(key: "whole", title: "全音符"),
    MusicSymbolDef(key: "half", title: "二分音符"),
    MusicSymbolDef(key: "quarter", title: "四分音符"),
    MusicSymbolDef(key: "eighth", title: "八分音符"),
    MusicSymbolDef(key: "sixteenth", title: "十六分音符"),
    MusicSymbolDef(key: "rWhole", title: "全休止符"),
    MusicSymbolDef(key: "rHalf", title: "二分休止符"),
    MusicSymbolDef(key: "rQuarter", title: "四分休止符"),
    MusicSymbolDef(key: "rEighth", title: "八分休止符"),
    MusicSymbolDef(key: "rSixteenth", title: "十六分休止符"),
    MusicSymbolDef(key: "accent", title: "重音 >"),
    MusicSymbolDef(key: "forte", title: "强 f"),
    MusicSymbolDef(key: "pat_8_16_16", title: "前八后十六"),
    MusicSymbolDef(key: "pat_16_16_8", title: "前十六后八"),
    MusicSymbolDef(key: "pat_sync", title: "切分音"),
    MusicSymbolDef(key: "pat_pre_dot", title: "前附点"),
    MusicSymbolDef(key: "pat_post_dot", title: "后附点"),
    MusicSymbolDef(key: "pat_16_16", title: "双十六分"),
    MusicSymbolDef(key: "rpat_8_16_16", title: "休止·前八后十六"),
    MusicSymbolDef(key: "rpat_16_16_8", title: "休止·前十六后八"),
    MusicSymbolDef(key: "rpat_sync", title: "休止·切分音"),
    MusicSymbolDef(key: "rpat_pre_dot", title: "休止·前附点"),
    MusicSymbolDef(key: "rpat_post_dot", title: "休止·后附点"),
    MusicSymbolDef(key: "rpat_16_16", title: "休止·双十六分"),
]

/// One element of a rhythm pattern. `dur` is in sixteenth-note units:
/// 1 = sixteenth, 2 = eighth, 3 = dotted eighth, 4 = quarter, 6 = dotted quarter.
struct RhythmElement {
    let isRest: Bool
    let dur: Int
}

/// Built-in rhythm patterns keyed by musicKey. Every pattern fills one quarter-note beat in 4/4
/// (except the half-beat "two sixteenths"), and rest variants replace the first note with a rest.
let rhythmPatterns: [String: [RhythmElement]] = [
    "pat_8_16_16": [RhythmElement(isRest: false, dur: 2), RhythmElement(isRest: false, dur: 1), RhythmElement(isRest: false, dur: 1)],
    "pat_16_16_8": [RhythmElement(isRest: false, dur: 1), RhythmElement(isRest: false, dur: 1), RhythmElement(isRest: false, dur: 2)],
    "pat_sync": [RhythmElement(isRest: false, dur: 1), RhythmElement(isRest: false, dur: 2), RhythmElement(isRest: false, dur: 1)],
    "pat_pre_dot": [RhythmElement(isRest: false, dur: 3), RhythmElement(isRest: false, dur: 1)],
    "pat_post_dot": [RhythmElement(isRest: false, dur: 1), RhythmElement(isRest: false, dur: 3)],
    "pat_16_16": [RhythmElement(isRest: false, dur: 1), RhythmElement(isRest: false, dur: 1)],
    "rpat_8_16_16": [RhythmElement(isRest: true, dur: 2), RhythmElement(isRest: false, dur: 1), RhythmElement(isRest: false, dur: 1)],
    "rpat_16_16_8": [RhythmElement(isRest: true, dur: 1), RhythmElement(isRest: false, dur: 1), RhythmElement(isRest: false, dur: 2)],
    "rpat_sync": [RhythmElement(isRest: true, dur: 1), RhythmElement(isRest: false, dur: 2), RhythmElement(isRest: false, dur: 1)],
    "rpat_pre_dot": [RhythmElement(isRest: true, dur: 3), RhythmElement(isRest: false, dur: 1)],
    "rpat_post_dot": [RhythmElement(isRest: true, dur: 1), RhythmElement(isRest: false, dur: 3)],
    "rpat_16_16": [RhythmElement(isRest: true, dur: 1), RhythmElement(isRest: false, dur: 1)],
]

func musicTitle(for key: String) -> String {
    musicSymbolDefs.first { $0.key == key }?.title ?? "音符"
}

private let musicFontDescriptor: CTFontDescriptor? = {
    guard let url = Bundle.main.url(forResource: "BravuraText", withExtension: "otf") else { return nil }
    guard let descs = CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor] else { return nil }
    return descs.first
}()

private struct MusicGlyphKey: Hashable {
    let cp: UniChar
    let size: CGFloat
}
private var musicFontCache: [CGFloat: CTFont] = [:]
private var musicGlyphCache: [MusicGlyphKey: (path: NSBezierPath, bounds: NSRect)] = [:]

private func musicRawGlyph(_ cp: UniChar, size: CGFloat) -> (path: NSBezierPath, bounds: NSRect)? {
    let key = MusicGlyphKey(cp: cp, size: size)
    if let hit = musicGlyphCache[key] {
        // Callers transform the returned path, so hand out a fresh copy.
        return ((hit.path.copy() as? NSBezierPath) ?? hit.path, hit.bounds)
    }
    guard let desc = musicFontDescriptor else { return nil }
    let font: CTFont
    if let cached = musicFontCache[size] {
        font = cached
    } else {
        font = CTFontCreateWithFontDescriptor(desc, size, nil)
        if musicFontCache.count > 96 { musicFontCache.removeAll() }
        musicFontCache[size] = font
    }
    var ch = cp
    var glyph = CGGlyph(0)
    guard CTFontGetGlyphsForCharacters(font, &ch, &glyph, 1), glyph != 0,
          let cg = CTFontCreatePathForGlyph(font, glyph, nil) else { return nil }
    let p = NSBezierPath(cgPath: cg)
    let bounds = p.bounds
    if musicGlyphCache.count > 1600 { musicGlyphCache.removeAll() }
    musicGlyphCache[key] = ((p.copy() as? NSBezierPath) ?? p, bounds)
    return (p, bounds)
}

private func musicLine(_ a: NSPoint, _ b: NSPoint, _ width: CGFloat) -> NSBezierPath {
    let p = NSBezierPath()
    p.move(to: a)
    p.line(to: b)
    p.lineWidth = width
    p.lineCapStyle = .butt
    return p
}

/// Drag distance -> music symbol size (em width). Larger drag = larger symbol.
func musicSizeForDrag(_ dist: CGFloat) -> CGFloat {
    min(240, max(16, (dist * 1.8).rounded()))
}

/// Hidden sixteenth-note grid: one beat = four equal cells (invisible collision boxes).
/// Each rhythm element occupies `dur` cells starting at its onset column, and its symbol
/// is drawn at the centre of its onset cell — so relative positions follow the grid
/// (e.g. 前八后十六 = cells 1, 3, 4; 前附点 = cell 1 spanning 1–3, then cell 4).
private let musicGridCell: CGFloat = 1.32

private func musicPatternWidth(_ elems: [RhythmElement], u: CGFloat) -> CGFloat {
    CGFloat(elems.reduce(0) { $0 + $1.dur }) * musicGridCell * u
}

/// Bravura flag glyphs already contain the top segment of the stem. For each up-flag:
/// `top` = glyph top above its origin, `stemBottom` = bottom of the glyph's built-in stem (in staff-space units u).
private let musicFlagMetrics: [UniChar: (top: CGFloat, stemBottom: CGFloat)] = [
    0xE240: (1.628, 0.816), // eighth flag up
    0xE242: (1.608, 0.332), // sixteenth flag up
]

/// Places a flag glyph so its built-in stem is a direct continuation of the drawn stem
/// (same left edge, glyph top flush with the stem top). Returns the y where the drawn stem
/// should stop: inside the flag's stem with a small overlap, so the flag replaces the top of the stem.
private func appendMusicFlag(_ flag: UniChar, size: CGFloat, stemX: CGFloat, stemW: CGFloat,
                             stemTop: CGFloat, u: CGFloat, fills: inout [NSBezierPath]) -> CGFloat {
    guard let (p, b) = musicRawGlyph(flag, size: size) else { return stemTop }
    let tx = stemX - stemW / 2 - b.minX
    let ty = stemTop - b.maxY
    p.transform(using: AffineTransform(translationByX: tx, byY: ty))
    fills.append(p)
    let bottom = musicFlagMetrics[flag]?.stemBottom ?? 0.5
    return ty + bottom * u + 0.12 * u
}

/// Render a rhythm pattern (notes + rests + beams) centred on the anchor.
private func rhythmShape(_ elems: [RhythmElement], size: CGFloat) -> (fills: [NSBezierPath], strokes: [(NSBezierPath, CGFloat)]) {
    var fills: [NSBezierPath] = []
    var strokes: [(NSBezierPath, CGFloat)] = []
    let u = max(size / 4, 1)
    let stemW = max(0.9, size * 0.032)
    guard let (_, headB) = musicRawGlyph(0xE0A4, size: size) else { return ([], []) }
    let hw = headB.width / 2

    let cw = musicGridCell * u
    var onset = 0
    var onsets: [Int] = []
    for e in elems { onsets.append(onset); onset += e.dur }
    let totalW = CGFloat(onset) * cw
    let xs: [CGFloat] = onsets.map { -totalW / 2 + (CGFloat($0) + 0.5) * cw }

    let beamTop = 3.5 * u
    let beamT = max(1.8, 0.5 * u)
    let beamCenterY = beamTop - beamT / 2
    let subCenterY = beamCenterY - 1.25 * u

    func placeGlyph(_ cp: UniChar, centeredAt c: NSPoint) -> NSRect? {
        guard let (p, b) = musicRawGlyph(cp, size: size) else { return nil }
        p.transform(using: AffineTransform(translationByX: c.x - b.midX, byY: c.y - b.midY))
        fills.append(p)
        return NSRect(x: c.x - b.width / 2, y: c.y - b.height / 2, width: b.width, height: b.height)
    }
    func fillRect(x: CGFloat, width: CGFloat, centerY: CGFloat, thickness: CGFloat) {
        let r = NSRect(x: x, y: centerY - thickness / 2, width: max(width, 0.5), height: thickness)
        fills.append(NSBezierPath(rect: r))
    }
    func dot(at c: NSPoint, radius: CGFloat) {
        fills.append(NSBezierPath(ovalIn: NSRect(x: c.x - radius, y: c.y - radius,
                                                 width: radius * 2, height: radius * 2)))
    }
    func stem(atX x: CGFloat, top: CGFloat) {
        strokes.append((musicLine(NSPoint(x: x, y: -0.1 * u), NSPoint(x: x, y: top), stemW), stemW))
    }
    func drawRest(cx: CGFloat, dur: Int) {
        let cp: UniChar
        switch dur {
        case 1: cp = 0xE4E7
        case 2, 3: cp = 0xE4E6
        default: cp = 0xE4E5
        }
        _ = placeGlyph(cp, centeredAt: NSPoint(x: cx, y: 0))
        if dur == 3 || dur == 6 {
            dot(at: NSPoint(x: cx + 0.62 * u, y: 0), radius: 0.22 * u)
        }
    }
    func drawPlainNote(cx: CGFloat, dur: Int) {
        _ = placeGlyph(0xE0A4, centeredAt: NSPoint(x: cx, y: 0))
        let sx = cx + hw - 0.08 * u
        let stemTop = 3.5 * u
        var drawnTop = stemTop
        if dur == 1 || dur == 2 || dur == 3 {
            drawnTop = appendMusicFlag(dur == 1 ? 0xE242 : 0xE240, size: size, stemX: sx, stemW: stemW,
                                       stemTop: stemTop, u: u, fills: &fills)
        }
        stem(atX: sx, top: drawnTop)
        if dur == 3 || dur == 6 {
            dot(at: NSPoint(x: cx + hw + 0.52 * u, y: 0), radius: 0.22 * u)
        }
    }

    var i = 0
    while i < elems.count {
        let e = elems[i]
        if e.isRest {
            drawRest(cx: xs[i], dur: e.dur)
            i += 1
            continue
        }
        if e.dur >= 4 {
            drawPlainNote(cx: xs[i], dur: e.dur)
            i += 1
            continue
        }
        var j = i + 1
        while j < elems.count && !elems[j].isRest && elems[j].dur <= 3 { j += 1 }
        if j - i == 1 {
            drawPlainNote(cx: xs[i], dur: e.dur)
        } else {
            var stemX: [CGFloat] = []
            for k in i..<j {
                _ = placeGlyph(0xE0A4, centeredAt: NSPoint(x: xs[k], y: 0))
                let sx = xs[k] + hw - 0.08 * u
                stemX.append(sx)
                stem(atX: sx, top: beamCenterY)
                if elems[k].dur == 3 {
                    dot(at: NSPoint(x: xs[k] + hw + 0.52 * u, y: 0), radius: 0.22 * u)
                }
            }
            // primary beam across the whole group (flush with the outer edges of the first/last stem)
            let halfStem = stemW / 2
            fillRect(x: stemX[0] - halfStem, width: stemX[stemX.count - 1] + halfStem - (stemX[0] - halfStem),
                     centerY: beamCenterY, thickness: beamT)
            // secondary beams for sixteenths
            for k in i..<j where elems[k].dur == 1 {
                let pos = k - i
                let prev16 = pos > 0 && elems[k - 1].dur == 1
                let next16 = pos + 1 < j - i && elems[k + 1].dur == 1
                if prev16 {
                    fillRect(x: stemX[pos - 1] - halfStem, width: stemX[pos] + halfStem - (stemX[pos - 1] - halfStem),
                             centerY: subCenterY, thickness: beamT)
                } else if !next16 {
                    if pos > 0 {
                        fillRect(x: stemX[pos] - halfStem - 0.85 * u, width: 0.85 * u + stemW,
                                 centerY: subCenterY, thickness: beamT)
                    } else {
                        fillRect(x: stemX[pos] - halfStem, width: 0.85 * u + stemW,
                                 centerY: subCenterY, thickness: beamT)
                    }
                }
            }
        }
        i = j
    }
    return (fills, strokes)
}

private struct MusicShapeKey: Hashable {
    let key: String
    let size: CGFloat
}
private var musicShapeCache: [MusicShapeKey: (fills: [NSBezierPath], strokes: [(NSBezierPath, CGFloat)])] = [:]

/// Local geometry in coordinates centred on the symbol anchor.
/// Callers copy before transforming, so cached paths can be shared safely.
func musicLocalShape(key: String, size: CGFloat) -> (fills: [NSBezierPath], strokes: [(NSBezierPath, CGFloat)]) {
    let cacheKey = MusicShapeKey(key: key, size: size)
    if let hit = musicShapeCache[cacheKey] { return hit }
    let built = buildMusicLocalShape(key: key, size: size)
    if musicShapeCache.count > 300 { musicShapeCache.removeAll() }
    musicShapeCache[cacheKey] = built
    return built
}

private func buildMusicLocalShape(key: String, size: CGFloat) -> (fills: [NSBezierPath], strokes: [(NSBezierPath, CGFloat)]) {
    if let elems = rhythmPatterns[key] {
        return rhythmShape(elems, size: size)
    }
    var fills: [NSBezierPath] = []
    var strokes: [(NSBezierPath, CGFloat)] = []
    let u = max(size / 4, 1)

    func centeredGlyph(_ cp: UniChar, at c: NSPoint = .zero) -> NSRect? {
        guard let (p, b) = musicRawGlyph(cp, size: size) else { return nil }
        p.transform(using: AffineTransform(translationByX: c.x - b.midX, byY: c.y - b.midY))
        fills.append(p)
        return NSRect(x: c.x - b.width / 2, y: c.y - b.height / 2, width: b.width, height: b.height)
    }

    func rawGlyph(_ cp: UniChar, at c: NSPoint) {
        guard let (p, _) = musicRawGlyph(cp, size: size) else { return }
        p.transform(using: AffineTransform(translationByX: c.x, byY: c.y))
        fills.append(p)
    }

    func stemNote(head cp: UniChar, flag: UniChar?) {
        guard let (p, b) = musicRawGlyph(cp, size: size) else { return }
        p.transform(using: AffineTransform(translationByX: -b.midX, byY: -b.midY))
        fills.append(p)
        let stemX = b.width / 2 - u * 0.08
        let stemW = max(0.9, size * 0.032)
        let stemTop = 3.5 * u
        var drawnTop = stemTop
        if let f = flag {
            drawnTop = appendMusicFlag(f, size: size, stemX: stemX, stemW: stemW,
                                       stemTop: stemTop, u: u, fills: &fills)
        }
        strokes.append((musicLine(NSPoint(x: stemX, y: -0.1 * u), NSPoint(x: stemX, y: drawnTop), stemW), stemW))
    }

    switch key {
    case "whole":
        _ = centeredGlyph(0xE0A2)
    case "half":
        stemNote(head: 0xE0A3, flag: nil)
    case "quarter":
        stemNote(head: 0xE0A4, flag: nil)
    case "eighth":
        stemNote(head: 0xE0A4, flag: 0xE240)
    case "sixteenth":
        stemNote(head: 0xE0A4, flag: 0xE242)
    case "treble":
        _ = centeredGlyph(0xE050)
    case "bass":
        _ = centeredGlyph(0xE062)
    case "alto":
        _ = centeredGlyph(0xE05C)
    case "ts44", "ts34", "ts24", "ts68":
        let digits = Array(key.dropFirst(2))
        if digits.count == 2, let n1 = digits[0].wholeNumberValue, let n2 = digits[1].wholeNumberValue {
            _ = centeredGlyph(UniChar(0xE080 + n1), at: NSPoint(x: 0, y: 0.95 * u))
            _ = centeredGlyph(UniChar(0xE080 + n2), at: NSPoint(x: 0, y: -0.95 * u))
        }
    case "rWhole": _ = centeredGlyph(0xE4E3)
    case "rHalf": _ = centeredGlyph(0xE4E4)
    case "rQuarter": _ = centeredGlyph(0xE4E5)
    case "rEighth": _ = centeredGlyph(0xE4E6)
    case "rSixteenth": _ = centeredGlyph(0xE4E7)
    case "accent": _ = centeredGlyph(0xE4A0)
    case "forte": _ = centeredGlyph(0xE522)
    case "barline":
        strokes.append((musicLine(NSPoint(x: 0, y: -2 * u), NSPoint(x: 0, y: 2 * u), max(1.4, size * 0.04)), max(1.4, size * 0.04)))
    case "finalBar":
        let thin = max(1.2, size * 0.032)
        let thick = max(3.0, size * 0.13)
        strokes.append((musicLine(NSPoint(x: -0.28 * u, y: -2 * u), NSPoint(x: -0.28 * u, y: 2 * u), thin), thin))
        strokes.append((musicLine(NSPoint(x: 0.12 * u, y: -2 * u), NSPoint(x: 0.12 * u, y: 2 * u), thick), thick))
    default:
        _ = centeredGlyph(0xE0A4)
    }
    return (fills, strokes)
}

func musicWorldBounds(_ obj: DrawObject) -> NSRect {
    let size = CGFloat(max(obj.width, 1))
    let key = obj.musicKey ?? "quarter"
    let u = size / 4
    let ang = CGFloat(obj.angle)
    if key == "staff", obj.pts.count >= 2 {
        var a = obj.pts[0].point, b = obj.pts[1].point
        if abs(ang) > 0.0001 {
            let c = NSPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
            a = rotPoint(a, around: c, deg: ang)
            b = rotPoint(b, around: c, deg: ang)
        }
        let dx = b.x - a.x, dy = b.y - a.y
        let len = hypot(dx, dy)
        let nx = len > 1e-6 ? -dy / len : 0
        let ny = len > 1e-6 ? dx / len : 1
        var pts: [NSPoint] = []
        for k in [-2.0, -1.0, 0.0, 1.0, 2.0] {
            let ox = nx * CGFloat(k) * u, oy = ny * CGFloat(k) * u
            pts.append(NSPoint(x: a.x + ox, y: a.y + oy))
            pts.append(NSPoint(x: b.x + ox, y: b.y + oy))
        }
        return bbox(pts).insetBy(dx: -2, dy: -2)
    }
    guard let p = obj.pts.first?.point else { return .zero }
    let rect: NSRect
    if let elems = rhythmPatterns[key] {
        let halfW = musicPatternWidth(elems, u: u) / 2 + 0.9 * u
        rect = NSRect(x: -halfW, y: -0.7 * u, width: halfW * 2, height: 4.5 * u)
    } else {
        switch key {
        case "whole":
            rect = NSRect(x: -0.75 * u, y: -0.45 * u, width: 1.5 * u, height: 0.9 * u)
        case "half", "quarter", "eighth", "sixteenth":
            rect = NSRect(x: -0.55 * u, y: -0.5 * u, width: 1.8 * u, height: 4.3 * u)
        case "treble", "bass", "alto":
            rect = NSRect(x: -0.55 * size, y: -0.78 * size, width: 1.1 * size, height: 1.56 * size)
        case "ts44", "ts34", "ts24", "ts68":
            rect = NSRect(x: -0.35 * size, y: -0.55 * size, width: 0.7 * size, height: 1.1 * size)
        case "barline", "finalBar":
            rect = NSRect(x: -0.35 * size, y: -0.5 * size, width: 0.7 * size, height: size)
        case "rWhole", "rHalf", "rQuarter", "rEighth", "rSixteenth":
            rect = NSRect(x: -0.3 * size, y: -0.45 * size, width: 0.6 * size, height: 0.9 * size)
        default:
            rect = NSRect(x: -0.32 * size, y: -0.32 * size, width: 0.64 * size, height: 0.64 * size)
        }
    }
    if abs(ang) <= 0.0001 { return rect.offsetBy(dx: p.x, dy: p.y) }
    let corners = [
        NSPoint(x: rect.minX, y: rect.minY), NSPoint(x: rect.maxX, y: rect.minY),
        NSPoint(x: rect.maxX, y: rect.maxY), NSPoint(x: rect.minX, y: rect.maxY)
    ].map { rotPoint(NSPoint(x: p.x + $0.x, y: p.y + $0.y), around: p, deg: ang) }
    return bbox(corners)
}

func drawMusicObject(_ obj: DrawObject, offset: NSPoint) {
    let key = obj.musicKey ?? "quarter"
    let size = CGFloat(max(obj.width, 1))
    let color = colorFromHex(obj.color)
    color.setFill()
    color.setStroke()
    if key == "staff" {
        guard obj.pts.count >= 2 else { return }
        var a = obj.pts[0].point, b = obj.pts[1].point
        let ang = CGFloat(obj.angle)
        if abs(ang) > 0.0001 {
            let c = NSPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
            a = rotPoint(a, around: c, deg: ang)
            b = rotPoint(b, around: c, deg: ang)
        }
        let u = size / 4
        let dx = b.x - a.x, dy = b.y - a.y
        let len = hypot(dx, dy)
        let nx = len > 1e-6 ? -dy / len : 0
        let ny = len > 1e-6 ? dx / len : 1
        for k in [-2.0, -1.0, 0.0, 1.0, 2.0] {
            let ox = nx * CGFloat(k) * u, oy = ny * CGFloat(k) * u
            let p = NSBezierPath()
            p.move(to: NSPoint(x: a.x + ox - offset.x, y: a.y + oy - offset.y))
            p.line(to: NSPoint(x: b.x + ox - offset.x, y: b.y + oy - offset.y))
            p.lineWidth = max(1.0, size * 0.035)
            p.lineCapStyle = .butt
            color.setStroke()
            p.stroke()
        }
        return
    }
    guard let anchor = obj.pts.first?.point else { return }
    let shape = musicLocalShape(key: key, size: size)
    var tr = AffineTransform(translationByX: anchor.x - offset.x, byY: anchor.y - offset.y)
    if abs(obj.angle) > 0.0001 { tr.rotate(byDegrees: CGFloat(obj.angle)) }
    for p in shape.fills {
        guard let c = p.copy() as? NSBezierPath else { continue }
        c.transform(using: tr)
        color.setFill()
        c.fill()
    }
    for (p, w) in shape.strokes {
        guard let c = p.copy() as? NSBezierPath else { continue }
        c.transform(using: tr)
        c.lineWidth = w
        color.setStroke()
        c.stroke()
    }
}

private func drawMusicPreview(_ key: String, in rect: NSRect, color: NSColor) {
    color.setStroke()
    color.setFill()
    if key == "staff" {
        let gap = rect.height * 0.13
        let midY = rect.midY
        let x0 = rect.minX + rect.width * 0.10
        let x1 = rect.maxX - rect.width * 0.10
        for k in [-2.0, -1.0, 0.0, 1.0, 2.0] {
            let p = NSBezierPath()
            p.move(to: NSPoint(x: x0, y: midY + CGFloat(k) * gap))
            p.line(to: NSPoint(x: x1, y: midY + CGFloat(k) * gap))
            p.lineWidth = max(1.0, gap * 0.14)
            p.stroke()
        }
        return
    }
    let baseSize: CGFloat = 44
    let shape = musicLocalShape(key: key, size: baseSize)
    var bounds = NSRect.null
    for p in shape.fills { bounds = bounds.union(p.bounds) }
    for (p, w) in shape.strokes { bounds = bounds.union(p.bounds.insetBy(dx: -w / 2, dy: -w / 2)) }
    guard !bounds.isNull, bounds.width > 0.01, bounds.height > 0.01 else { return }
    let sc = min(rect.width * 0.82 / bounds.width, rect.height * 0.86 / bounds.height, 1.35)
    let tx = rect.midX - bounds.midX * sc
    let ty = rect.midY - bounds.midY * sc
    var tr = AffineTransform()
    tr.translate(x: tx, y: ty)
    tr.scale(x: sc, y: sc)
    for p in shape.fills {
        guard let c = p.copy() as? NSBezierPath else { continue }
        c.transform(using: tr)
        color.setFill()
        c.fill()
    }
    for (p, w) in shape.strokes {
        guard let c = p.copy() as? NSBezierPath else { continue }
        c.transform(using: tr)
        c.lineWidth = w * sc
        color.setStroke()
        c.stroke()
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
        acceptsMouseMovedEvents = true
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
    /// Set when the mouse is released; fade-out counts from here, not from press.
    var released: Date?
    var life: TimeInterval
}

/// 1 while the stroke is still being drawn, then linear 1→0 over `life` counted from mouse-up.
func laserFadeFactor(_ s: LaserStroke, at now: Date) -> Double {
    guard let rel = s.released else { return 1 }
    return max(0, 1 - now.timeIntervalSince(rel) / s.life)
}

class OverlayView: NSView {
    weak var owner: AppDelegate?
    private var start: NSPoint?
    /// Live draft is shared through the owner so the other screen can draw the same stroke
    /// while the mouse is still down (cross-screen strokes previously only appeared on release).
    private var inProgress: DrawObject? {
        didSet {
            owner?.liveDraft = inProgress
            owner?.redraw()
        }
    }

    private var lastMoveTime = Date()
    private var holdTimer: Timer?
    private var holdStraightened = false

    private var erasing = false
    private var lastErase: NSPoint = .zero
    private var lastEraseTime = Date()
    private var smoothedEraseSpeed: CGFloat = 0
    private var eraserPoint: NSPoint?
    private var eraserDiameter: CGFloat = 26

    private var laserStrokes: [LaserStroke] = []
    private var laserTimer: Timer?

    private enum EditDrag {
        case move(origin: NSPoint, originals: [(index: Int, object: DrawObject)])
        case resize(handle: Int, originals: [(index: Int, object: DrawObject)], center: NSPoint, hw: CGFloat, hh: CGFloat, angle: CGFloat)
        case rotate(center: NSPoint, originals: [(index: Int, object: DrawObject)], startAngle: CGFloat)
    }
    private var editDrag: EditDrag?
    private var dragStartPoint: NSPoint = .zero
    private var dragUndoPushed = false
    private var marqueeStart: NSPoint?
    private var marqueeRect: NSRect?
    private var marqueeAdditive = false

    init(owner: AppDelegate, frame: NSRect) { self.owner = owner; super.init(frame: frame) }
    required init?(coder: NSCoder) { fatalError() }

    /// 非 key 的 overlay 窗口（另一块屏）上第一次点击也要直接落到视图，而不是被吞掉去激活窗口。
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// 全局屏幕坐标 -> 本 overlay 的视图坐标
    private var screenOrigin: NSPoint { window?.frame.origin ?? .zero }
    private func toLocal(_ p: NSPoint) -> NSPoint {
        NSPoint(x: p.x - screenOrigin.x, y: p.y - screenOrigin.y)
    }

    /// Cursor is driven explicitly (mouse tracking area + AppDelegate.updateCursorNow) instead of
    /// through resetCursorRects: cursor rects only apply to the key window, so on other displays /
    /// after the panel took key status AppKit kept snapping the cursor back to the arrow between
    /// our timer ticks, which made the brush cursor flicker on every mouse move.
    private var cursorTrackingArea: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let a = cursorTrackingArea { removeTrackingArea(a) }
        let a = NSTrackingArea(rect: bounds,
                               options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
                               owner: self, userInfo: nil)
        addTrackingArea(a)
        cursorTrackingArea = a
    }

    override func mouseEntered(with event: NSEvent) {
        owner?.updateCursorNow()
    }

    override func mouseMoved(with event: NSEvent) {
        owner?.updateCursorNow()
    }

    override func cursorUpdate(with event: NSEvent) {
        owner?.updateCursorNow()
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let owner = owner else { return }
        // 透明色以 copy 方式整块擦除：source-over 叠透明什么也擦不掉，副屏窗口
        // 不会像主屏那样被系统顺带清一遍，旧笔迹就会一直留在上面。
        NSGraphicsContext.current?.cgContext.clear(bounds)
        for obj in owner.objects { drawObject(obj) }
        if let ip = inProgress { drawObject(ip) }
        else if let ip = owner.liveDraft { drawObject(ip) }
        drawLaser()
        drawEraserIndicator()
        drawSelection()
        drawMarquee()
    }

    private func drawObject(_ obj: DrawObject) {
        let origin = screenOrigin
        if obj.tool == .music {
            drawMusicObject(obj, offset: origin)
            return
        }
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

    /// 橡皮范围指示：双层圆环 + 半透明填充（位置/直径来自 owner，跨屏时在光标所在屏绘制）
    private func drawEraserIndicator() {
        guard let owner = owner, let c = owner.liveEraserPoint else { return }
        let center = toLocal(c)
        let r = max(owner.liveEraserDiameter / 2, 2)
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
            let k = laserFadeFactor(s, at: now)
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
        guard let o = owner, o.mode == .draw, o.tool == .select, !o.selectedIndices.isEmpty,
              let fr = o.selectionFrame() else { return }
        if o.selectedIndices.count == 1, let idx = o.selectedIndices.first, idx < o.objects.count {
            guard o.overlayForCenter(of: o.objects[idx]) === (window as? OverlayWindow) else { return }
        } else {
            guard let win = window as? OverlayWindow, win.frame.contains(fr.center) else { return }
        }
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
        // Rotation handle above the top-centre handle (index 5 = (0, 1))
        if o.selectionCanRotate() {
            let topH = hs[5]
            let rp = toLocal(rotationHandlePoint(center: fr.center, hh: fr.hh, angle: fr.angle))
            let stem = NSBezierPath()
            stem.move(to: topH); stem.line(to: rp)
            NSColor.systemBlue.setStroke()
            stem.lineWidth = 1.8
            stem.stroke()
            let rr: CGFloat = 10
            let disc = NSBezierPath(ovalIn: NSRect(x: rp.x - rr, y: rp.y - rr, width: rr * 2, height: rr * 2))
            NSColor.white.setFill(); disc.fill()
            NSColor.systemBlue.setFill()
            NSBezierPath(ovalIn: NSRect(x: rp.x - rr + 1.8, y: rp.y - rr + 1.8,
                                        width: (rr - 1.8) * 2, height: (rr - 1.8) * 2)).fill()
            NSColor.white.setStroke()
            disc.lineWidth = 1.8
            disc.stroke()
            let glyph = NSAttributedString(string: "↻", attributes: [
                .font: NSFont.systemFont(ofSize: 14, weight: .heavy),
                .foregroundColor: NSColor.white
            ])
            let gs = glyph.size()
            glyph.draw(at: NSPoint(x: rp.x - gs.width / 2, y: rp.y - gs.height / 2))
        }
    }

    private func drawMarquee() {
        guard let r = marqueeRect else { return }
        let origin = screenOrigin
        let lr = NSRect(x: r.minX - origin.x, y: r.minY - origin.y, width: r.width, height: r.height)
        NSColor.systemBlue.withAlphaComponent(0.10).setFill()
        lr.fill()
        NSColor.systemBlue.withAlphaComponent(0.9).setStroke()
        let p = NSBezierPath(rect: lr)
        p.lineWidth = 1.3
        p.setLineDash([6, 4], count: 2, phase: 0)
        p.stroke()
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
        // In select mode the panel stays open: its bottom row is the quick adjust bar.
        if o.tool != .select { o.collapsePanel() }
        let p = NSEvent.mouseLocation

        if o.tool == .select {
            let shift = event.modifierFlags.contains(.shift)
            if !shift, let fr = o.selectionFrame() {
                // Rotation handle (circle above the top-centre handle)
                if o.selectionCanRotate() {
                    let rp = rotationHandlePoint(center: fr.center, hh: fr.hh, angle: fr.angle)
                    if hypot(rp.x - p.x, rp.y - p.y) <= 16 {
                        editDrag = .rotate(center: fr.center, originals: o.selectionOriginals(),
                                           startAngle: atan2(p.y - fr.center.y, p.x - fr.center.x))
                        dragStartPoint = p
                        dragUndoPushed = false
                        marqueeStart = nil
                        return
                    }
                }
                let hs = handlePoints(center: fr.center, hw: fr.hw, hh: fr.hh, angle: fr.angle)
                if let h = hs.firstIndex(where: { hypot($0.x - p.x, $0.y - p.y) <= 11 }) {
                    editDrag = .resize(handle: h, originals: o.selectionOriginals(), center: fr.center, hw: fr.hw, hh: fr.hh, angle: fr.angle)
                    dragStartPoint = p
                    dragUndoPushed = false
                    marqueeStart = nil
                    return
                }
                let lv = rotVec(NSPoint(x: p.x - fr.center.x, y: p.y - fr.center.y), deg: -fr.angle)
                if abs(lv.x) <= fr.hw + 6 && abs(lv.y) <= fr.hh + 6 {
                    editDrag = .move(origin: p, originals: o.selectionOriginals())
                    dragStartPoint = p
                    dragUndoPushed = false
                    marqueeStart = nil
                    return
                }
            }
            if let idx = o.objects.lastIndex(where: { hitObject($0, at: p) }) {
                let target = o.expandedSelection([idx])
                if shift {
                    if target.isSubset(of: o.selectedIndices) {
                        o.selectedIndices.subtract(target)
                    } else {
                        o.selectedIndices.formUnion(target)
                    }
                    editDrag = nil
                    marqueeStart = nil
                } else {
                    o.selectedIndices = target
                    editDrag = .move(origin: p, originals: o.selectionOriginals())
                    dragStartPoint = p
                    dragUndoPushed = false
                    marqueeStart = nil
                }
            } else {
                if !shift { o.selectedIndices = [] }
                editDrag = nil
                marqueeStart = p
                marqueeRect = nil
                marqueeAdditive = shift
            }
            needsDisplay = true
            return
        }

        if o.tool == .music {
            start = p
            if o.musicSymbol == "staff" {
                inProgress = DrawObject(tool: .music, pts: [PPoint(p), PPoint(p)], color: o.color, width: o.width, musicKey: "staff")
            } else {
                inProgress = DrawObject(tool: .music, pts: [PPoint(p), PPoint(p)], color: o.color, width: o.width, musicKey: o.musicSymbol)
            }
            needsDisplay = true
            return
        }

        if o.tool == .laser {
            let stroke = LaserStroke(pts: [PPoint(p)], color: o.color, width: max(2, o.width), start: Date(), released: nil, life: o.laserLife)
            laserStrokes.append(stroke)
            o.recordLaserToolUse()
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
            if let a = marqueeStart {
                marqueeRect = NSRect(x: min(a.x, p.x), y: min(a.y, p.y),
                                     width: abs(p.x - a.x), height: abs(p.y - a.y))
                needsDisplay = true
                return
            }
            handleEditDrag()
            return
        }

        if o.tool == .laser {
            if let i = laserStrokes.indices.last, laserStrokes[i].released == nil {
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
        } else if let ip = inProgress, ip.pts.count >= 2, ip.tool == .music {
            var updated = ip
            updated.pts[1] = PPoint(p)
            if o.musicSymbol != "staff" {
                let d = hypot(p.x - ip.pts[0].point.x, p.y - ip.pts[0].point.y)
                updated.width = Double(musicSizeForDrag(d))
            }
            inProgress = updated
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
            if let a = marqueeStart {
                let p = NSEvent.mouseLocation
                let r = NSRect(x: min(a.x, p.x), y: min(a.y, p.y),
                               width: abs(p.x - a.x), height: abs(p.y - a.y))
                if r.width >= 3 || r.height >= 3 {
                    var picked = Set<Int>()
                    for (i, obj) in o.objects.enumerated() where worldBounds(of: obj).intersects(r) {
                        picked.insert(i)
                    }
                    picked = o.expandedSelection(picked)
                    if marqueeAdditive {
                        o.selectedIndices.formUnion(picked)
                    } else {
                        o.selectedIndices = picked
                    }
                }
                marqueeStart = nil
                marqueeRect = nil
            }
            editDrag = nil
            dragUndoPushed = false
            o.scheduleSave()
            needsDisplay = true
            return
        }
        if o.tool == .laser {
            releaseLaserStrokes(at: NSEvent.mouseLocation)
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
        case .music:
            guard var ip = inProgress else { break }
            ip.pts[1] = PPoint(b)
            inProgress = nil
            let dist = hypot(b.x - ip.pts[0].point.x, b.y - ip.pts[0].point.y)
            if (ip.musicKey ?? "") == "staff" {
                if dist >= 30 { commit(ip) } else { needsDisplay = true }
            } else {
                // Drag sets the symbol size; a plain click keeps the current width.
                if dist >= 6 { ip.width = Double(musicSizeForDrag(dist)) }
                ip.pts = [ip.pts[0]]
                commit(ip)
            }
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
        if o.tool != .select { o.collapsePanel() }
        if o.tool == .select {
            showSelectionMenu(with: event)
            return
        }
        erasing = true
        o.beginEraseSession()
        let p = NSEvent.mouseLocation
        lastErase = p
        lastEraseTime = Date()
        smoothedEraseSpeed = 0
        eraserPoint = p
        let startLimits = eraserSpeedLimits(for: screenContaining(p))
        eraserDiameter = min(o.eraserFixedMode ? o.eraserFixedSize : o.eraserBaseSize,
                             startLimits.maxDiameter)
        o.liveEraserPoint = p
        o.liveEraserDiameter = eraserDiameter
        o.erase(at: p, radius: eraserDiameter / 2)
        o.redraw()
    }

    override func rightMouseDragged(with event: NSEvent) {
        guard erasing, let o = owner else { return }
        let p = NSEvent.mouseLocation
        let now = Date()
        let dt = min(max(now.timeIntervalSince(lastEraseTime), 0.002), 0.1)
        let dist = hypot(p.x - lastErase.x, p.y - lastErase.y)
        let instant = dist / CGFloat(dt)
        // Light smoothing on both sides: enough to reject single-event jitter, short enough that
        // the size reacts promptly when slowing down (previous 0.12 s release felt sluggish).
        let speedTau: TimeInterval = instant > smoothedEraseSpeed ? 0.04 : 0.06
        smoothedEraseSpeed += (instant - smoothedEraseSpeed) * CGFloat(1 - exp(-dt / speedTau))

        // per-screen limits: resolution + point scale of the screen under the eraser
        let limits = eraserSpeedLimits(for: screenContaining(p))
        var target: CGFloat
        if o.eraserFixedMode {
            target = min(o.eraserFixedSize, limits.maxDiameter)
        } else {
            // Pointer speed is converted to real physical hand speed (mm/s) using the actual
            // display size reported by the OS; the same hand speed therefore gives the same
            // growth fraction on any resolution, aspect ratio, orientation, DPI scaling or
            // monitor size. Only the cap (this screen's short side) varies per screen.
            // SDAZ-style mapping: below 0.6 m/s stays at base size; 0.6–5.4 m/s uses Perlin's
            // smootherstep (6t^5-15t^4+10t^3) for a gentle onset and soft landing.
            let v = smoothedEraseSpeed * limits.mmPerPoint
            let v0 = eraserSpeedStartMMps, v1 = eraserSpeedFullMMps
            let t = min(1, max(0, (v - v0) / (v1 - v0)))
            let eased = t * t * t * (t * (t * 6 - 15) + 10)
            let base = min(o.eraserBaseSize, limits.maxDiameter)
            target = base + (limits.maxDiameter - base) * eased
        }
        // Grow eases in quickly so fast flicks still build up; shrink is quicker than before
        // (0.09 s vs 0.25 s) so the eraser does not linger large when the pointer slows down.
        let tau: TimeInterval = target > eraserDiameter ? 0.075 : 0.09
        eraserDiameter += (target - eraserDiameter) * CGFloat(1 - exp(-dt / tau))

        lastErase = p
        lastEraseTime = now
        eraserPoint = p
        o.liveEraserPoint = p
        o.liveEraserDiameter = eraserDiameter
        o.erase(at: p, radius: eraserDiameter / 2)
        // Redraw every overlay so the circle follows the pointer across screen boundaries
        // (previously only the screen where the erase began drew it, so it vanished on the other).
        o.redraw()
    }

    override func rightMouseUp(with event: NSEvent) {
        erasing = false
        eraserPoint = nil
        owner?.liveEraserPoint = nil
        owner?.endEraseSession()
        owner?.redraw()
    }

    // MARK: Selection editing

    private func showSelectionMenu(with event: NSEvent) {
        guard let o = owner else { return }
        let p = NSEvent.mouseLocation
        if let idx = o.objects.lastIndex(where: { hitObject($0, at: p) }) {
            if !o.selectedIndices.contains(idx) {
                o.selectedIndices = o.expandedSelection([idx])
            }
        }
        let menu = NSMenu()
        menu.autoenablesItems = false
        func addItem(_ title: String, _ action: Selector, _ key: String = "",
                     shift: Bool = false, enabled: Bool = true) {
            let it = NSMenuItem(title: title, action: action, keyEquivalent: key)
            it.target = o
            if !key.isEmpty {
                it.keyEquivalentModifierMask = shift ? [.command, .shift] : [.command]
            }
            it.isEnabled = enabled
            menu.addItem(it)
        }
        let hasSel = !o.selectedIndices.isEmpty
        if hasSel {
            addItem("复制", #selector(AppDelegate.copySelection), "c")
            addItem("剪切", #selector(AppDelegate.cutSelection), "x")
            addItem("删除", #selector(AppDelegate.deleteSelected))
            menu.addItem(.separator())
            addItem("组合", #selector(AppDelegate.groupSelection), "g", enabled: o.selectedIndices.count >= 2)
            addItem("拆分组合", #selector(AppDelegate.ungroupSelection), "g", shift: true, enabled: o.hasGroupedSelection)
            menu.addItem(.separator())
            addItem("左转 45°", #selector(AppDelegate.rotateLeft45))
            addItem("右转 45°", #selector(AppDelegate.rotateRight45))
            addItem("旋转 90°", #selector(AppDelegate.rotate90))
            addItem("左右翻转", #selector(AppDelegate.flipH))
            addItem("上下翻转", #selector(AppDelegate.flipV))
            menu.addItem(.separator())
        }
        addItem("粘贴", #selector(AppDelegate.pasteClipboard), "v", enabled: o.hasClipboard)
        addItem("全选", #selector(AppDelegate.selectAllObjects), "a", enabled: !o.objects.isEmpty)
        if hasSel { addItem("取消选择", #selector(AppDelegate.cancelSelection)) }
        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }

    private func handleEditDrag() {
        guard let o = owner, let drag = editDrag else { return }
        let p = NSEvent.mouseLocation
        if hypot(p.x - dragStartPoint.x, p.y - dragStartPoint.y) < 1.5 { return }
        func pushUndoOnce() {
            guard !dragUndoPushed else { return }
            dragUndoPushed = true
            o.pushUndo()
        }
        switch drag {
        case .move(let origin, let originals):
            let dx = p.x - origin.x, dy = p.y - origin.y
            if abs(dx) < 0.2 && abs(dy) < 0.2 { return }
            pushUndoOnce()
            for (idx, original) in originals where idx < o.objects.count {
                var obj = original
                obj.pts = original.pts.map { PPoint(NSPoint(x: $0.point.x + dx, y: $0.point.y + dy)) }
                o.objects[idx] = obj
            }
            o.redraw()
        case .resize(let handle, let originals, let center, let hw, let hh, let angle):
            let v = rotVec(NSPoint(x: p.x - center.x, y: p.y - center.y), deg: -angle)
            let ox = handleOffsetTable[handle].0, oy = handleOffsetTable[handle].1
            var x0 = -hw, x1 = hw, y0 = -hh, y1 = hh
            if ox < 0 { x0 = min(v.x, x1 - 4) } else if ox > 0 { x1 = max(v.x, x0 + 4) }
            if oy < 0 { y0 = min(v.y, y1 - 4) } else if oy > 0 { y1 = max(v.y, y0 + 4) }
            let cl = NSPoint(x: (x0 + x1) / 2, y: (y0 + y1) / 2)
            let nw = (x1 - x0) / 2, nh = (y1 - y0) / 2
            let rc = rotVec(cl, deg: angle)
            let nc = NSPoint(x: center.x + rc.x, y: center.y + rc.y)
            pushUndoOnce()
            o.applyResize(originals: originals, center: center, hw: hw, hh: hh, angle: angle,
                          nc: nc, nw: nw, nh: nh)
            o.redraw()
        case .rotate(let center, let originals, let startAngle):
            let cur = atan2(p.y - center.y, p.x - center.x)
            var delta = Double((cur - startAngle) * 180 / .pi)
            while delta > 180 { delta -= 360 }
            while delta < -180 { delta += 360 }
            if abs(delta) < 0.3 { return }
            pushUndoOnce()
            o.applyRotation(originals: originals, center: center, delta: delta)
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

    /// Stop the fade clock for the active stroke. Optionally append the mouse-up point
    /// so a fast flick that produced no drag events still reaches where the button came up.
    private func releaseLaserStrokes(at p: NSPoint? = nil) {
        let now = Date()
        for i in laserStrokes.indices where laserStrokes[i].released == nil {
            if let p = p, i == laserStrokes.indices.last,
               let last = laserStrokes[i].pts.last,
               hypot(p.x - last.point.x, p.y - last.point.y) >= 2 {
                laserStrokes[i].pts.append(PPoint(p))
            }
            laserStrokes[i].released = now
        }
    }

    /// If the right mouse-up never arrived (e.g. lost focus mid-erase), end the session once the button is up.
    func reconcileHeldButtons(_ buttons: Int) {
        if erasing && (buttons & 0x2) == 0 {
            erasing = false
            eraserPoint = nil
            owner?.liveEraserPoint = nil
            owner?.endEraseSession()
            owner?.redraw()
        }
    }

    private func tickLaser() {
        let now = Date()
        // Fallback when mouse-up never reached this view (mode switched mid-stroke, etc.).
        if NSEvent.pressedMouseButtons & 0x1 == 0 {
            releaseLaserStrokes()
        }
        let before = laserStrokes.count
        laserStrokes.removeAll { laserFadeFactor($0, at: now) <= 0 }
        let anyFading = laserStrokes.contains { $0.released != nil }
        if anyFading || laserStrokes.count != before { needsDisplay = true }
        if laserStrokes.isEmpty {
            laserTimer?.invalidate()
            laserTimer = nil
        }
    }

    /// Discard any gesture that was in flight. Called when leaving draw mode or when the
    /// view goes away, because mouse-up will never be delivered to this view anymore.
    func abortInteraction(closing: Bool = false) {
        if dragUndoPushed { owner?.scheduleSave() }
        stopHoldTimer()
        holdStraightened = false
        start = nil
        inProgress = nil
        let wasErasing = erasing
        erasing = false
        eraserPoint = nil
        owner?.liveEraserPoint = nil
        editDrag = nil
        dragUndoPushed = false
        marqueeStart = nil
        marqueeRect = nil
        marqueeAdditive = false
        if closing {
            laserTimer?.invalidate()
            laserTimer = nil
            laserStrokes.removeAll()
        } else {
            releaseLaserStrokes()
        }
        if wasErasing { owner?.endEraseSession() }
        needsDisplay = true
    }

    deinit {
        holdTimer?.invalidate()
        laserTimer?.invalidate()
    }

    override func keyDown(with event: NSEvent) {
        guard let o = owner else { return }
        let mods = event.modifierFlags.intersection([.command, .shift, .option, .control])
        if mods.contains(.command), let ch = event.charactersIgnoringModifiers?.lowercased() {
            if ch == "z" {
                if mods.contains(.shift) { o.redo() } else { o.undo() }
                return
            }
            if o.tool == .select {
                switch ch {
                case "c": o.copySelection(); return
                case "x": o.cutSelection(); return
                case "v": o.pasteClipboard(); return
                case "a": o.selectAllObjects(); return
                case "g":
                    if mods.contains(.shift) { o.ungroupSelection() } else { o.groupSelection() }
                    return
                default: break
                }
            }
        }
        if event.keyCode == 53 {
            if o.tool == .select { o.cancelSelection() }
            return
        }
        if event.keyCode == 51 || event.keyCode == 117 {
            if o.tool == .select, !o.selectedIndices.isEmpty { o.deleteSelected() } else { o.undo() }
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
    private var hoverArea: NSTrackingArea?
    private let tipText = "点击展开面板 · 拖动移动"

    init(owner: AppDelegate, frame: NSRect) { self.owner = owner; super.init(frame: frame) }
    required init?(coder: NSCoder) { fatalError() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let a = hoverArea { removeTrackingArea(a) }
        let a = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                               owner: self, userInfo: nil)
        addTrackingArea(a)
        hoverArea = a
    }

    override func mouseEntered(with event: NSEvent) {
        guard let w = window else { return }
        let anchor = w.convertToScreen(convert(bounds, to: nil))
        PanelTooltip.shared.schedule(tipText, owner: self, anchor: anchor, container: w.frame, screen: w.screen)
    }

    override func mouseExited(with event: NSEvent) {
        PanelTooltip.shared.cancel(owner: self)
    }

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
        case .music: drawMusicIcon()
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

    private func drawMusicIcon() {
        NSColor.white.setFill()
        // two beamed eighth notes
        for (cx, cy) in [(17.0, 17.0), (29.0, 15.0)] {
            let r = NSRect(x: cx - 4.2, y: cy - 3.0, width: 8.4, height: 6.0)
            let head = NSBezierPath(ovalIn: r)
            var t = AffineTransform(translationByX: cx, byY: cy)
            t.rotate(byDegrees: -20)
            t.translate(x: -cx, y: -cy)
            head.transform(using: t)
            head.fill()
        }
        NSColor.white.setStroke()
        let stem = NSBezierPath()
        stem.move(to: NSPoint(x: 20.5, y: 18))
        stem.line(to: NSPoint(x: 20.5, y: 35))
        stem.move(to: NSPoint(x: 32.5, y: 16))
        stem.line(to: NSPoint(x: 32.5, y: 33))
        stem.move(to: NSPoint(x: 20.5, y: 35))
        stem.line(to: NSPoint(x: 32.5, y: 33))
        stem.lineWidth = 2.4
        stem.lineCapStyle = .round
        stem.stroke()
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
        PanelTooltip.shared.hide()
        downPoint = NSEvent.mouseLocation
        originAtDown = window?.frame.origin ?? .zero
        moved = false
    }

    override func mouseDragged(with event: NSEvent) {
        PanelTooltip.shared.hide()
        let p = NSEvent.mouseLocation
        let dx = p.x - downPoint.x, dy = p.y - downPoint.y
        if abs(dx) + abs(dy) > 3 { moved = true }
        window?.setFrameOrigin(NSPoint(x: originAtDown.x + dx, y: originAtDown.y + dy))
        owner?.alignPanel()
        owner?.alignMusicPalette()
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

// MARK: - Music palette

class MusicPaletteView: NSView {
    weak var owner: AppDelegate?
    static let cols = 5
    static let rows = 7
    static let maxCellW: CGFloat = 62
    static let maxCellH: CGFloat = 50
    static let minCellW: CGFloat = 24
    static let minCellH: CGFloat = 20
    static let pad: CGFloat = 9
    static let header: CGFloat = 28

    static func size(cellW: CGFloat, cellH: CGFloat) -> NSSize {
        NSSize(width: pad * 2 + CGFloat(cols) * cellW, height: header + CGFloat(rows) * cellH + pad)
    }
    static var baseSize: NSSize { size(cellW: maxCellW, cellH: maxCellH) }

    private(set) var cellW: CGFloat = MusicPaletteView.maxCellW
    private(set) var cellH: CGFloat = MusicPaletteView.maxCellH

    /// Shrink (never grow) the palette cells to fit the space left on screen.
    func applyMetrics(cellW: CGFloat, cellH: CGFloat) {
        self.cellW = cellW
        self.cellH = cellH
        needsDisplay = true
    }

    init(owner: AppDelegate, frame: NSRect) { self.owner = owner; super.init(frame: frame) }
    required init?(coder: NSCoder) { fatalError() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private func cellRect(_ i: Int) -> NSRect {
        let col = i % MusicPaletteView.cols
        let row = i / MusicPaletteView.cols
        let x = MusicPaletteView.pad + CGFloat(col) * cellW
        let y = bounds.height - MusicPaletteView.header - CGFloat(row + 1) * cellH + 2
        return NSRect(x: x, y: y, width: cellW - 5, height: cellH - 5)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let o = owner else { return }
        let bg = NSBezierPath(roundedRect: bounds, xRadius: 12, yRadius: 12)
        NSColor(calibratedWhite: 0.13, alpha: 0.96).setFill()
        bg.fill()
        let title = "音符 · \(musicTitle(for: o.musicSymbol)) · \(Int(o.width.rounded()))px"
        let attrs: [NSAttributedString.Key: Any] = [
            .foregroundColor: NSColor(calibratedWhite: 0.82, alpha: 1),
            .font: NSFont.systemFont(ofSize: 11, weight: .medium)
        ]
        (title as NSString).draw(at: NSPoint(x: 12, y: bounds.height - 20), withAttributes: attrs)
        for (i, def) in musicSymbolDefs.enumerated() {
            let r = cellRect(i)
            let selected = o.musicSymbol == def.key
            (selected ? NSColor.systemBlue : NSColor(calibratedWhite: 0.28, alpha: 1)).setFill()
            NSBezierPath(roundedRect: r, xRadius: min(7, cellW * 0.12), yRadius: min(7, cellW * 0.12)).fill()
            let inset = min(5, r.width * 0.1)
            let insetY = min(4, r.height * 0.1)
            drawMusicPreview(def.key, in: r.insetBy(dx: inset, dy: insetY),
                             color: selected ? .white : NSColor(calibratedWhite: 0.88, alpha: 1))
        }
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        for (i, def) in musicSymbolDefs.enumerated() where cellRect(i).contains(p) {
            owner?.musicSymbol = def.key
            needsDisplay = true
            return
        }
    }
}

// MARK: - Toolbar panel

// MARK: - Responsive panel metrics

/// Design sizes for the toolbar panel. 660pt is the full three-row design;
/// it folds controls (never shrinks glyphs) at 620 / 560, down to 490pt.
enum PanelMetrics {
    static let fullW: CGFloat = 660
    static let compactW: CGFloat = 620
    static let midW: CGFloat = 560
    static let minW: CGFloat = 490
    static let height: CGFloat = 160
    /// Palette height at cellH=34: below this a centred panel is parked on a screen edge.
    static let paletteComfortH: CGFloat = 275
}

/// Width the toolbar panel should use on a logical screen of the given width.
func panelFitWidth(screenWidth: CGFloat) -> CGFloat {
    max(PanelMetrics.minW, min(PanelMetrics.fullW, screenWidth - 16))
}

/// Origin for the toolbar panel: left of the ball, or right-aligned to the
/// screen edge when it would leave the visible frame; vertically centred on
/// the ball and clamped.
func panelOrigin(vf: NSRect, width: CGFloat, height: CGFloat, ball: NSRect, paletteActive: Bool = false) -> NSPoint {
    var x = ball.minX - width - 10
    if x < vf.minX + 8 { x = vf.maxX - width - 8 }
    x = max(vf.minX + 8, x)
    var y = max(vf.minY + 8, min(ball.midY - height / 2, vf.maxY - height - 8))
    if paletteActive {
        // When a centred panel leaves too little room above/below it, park the
        // panel on the screen edge opposite the ball's half so the palette gets
        // one tall free band.
        let topSpace = (vf.maxY - 8) - (y + height)
        let bottomSpace = y - (vf.minY + 8)
        if max(topSpace, bottomSpace) < PanelMetrics.paletteComfortH {
            if ball.midY > vf.midY {
                y = vf.minY + 8            // ball in upper half -> panel at bottom
            } else {
                y = vf.maxY - height - 8   // ball in lower half -> panel at top
            }
        }
    }
    return NSPoint(x: x, y: y)
}

struct PalettePlacement {
    var origin: NSPoint
    var cellW: CGFloat
    var cellH: CGFloat
}

/// Pure placement for the symbol palette inside `area` (visible frame inset by
/// 8pt): prefers the base 328×387 size anchored to the ball, never overlaps the
/// ball or the toolbar panel, and shrinks cells only when the remaining space
/// cannot hold the base size.
func palettePlacement(area: NSRect, ball bf: NSRect, panel pf: NSRect?) -> PalettePlacement? {
    guard area.width > 40, area.height > 40 else { return nil }
    let base = MusicPaletteView.baseSize
    let gap: CGFloat = 14

    func inside(_ r: NSRect) -> Bool {
        r.minX >= area.minX - 0.5 && r.minY >= area.minY - 0.5 &&
        r.maxX <= area.maxX + 0.5 && r.maxY <= area.maxY + 0.5
    }
    func free(_ r: NSRect) -> Bool {
        if !inside(r) { return false }
        if r.intersects(bf) { return false }
        if let p = pf, r.intersects(p) { return false }
        return true
    }

    // 1. Base size anchored next to the ball, as long as it overlaps nothing.
    if area.width >= base.width && area.height >= base.height {
        let cx = max(area.minX, min(bf.maxX - base.width, area.maxX - base.width))
        let spots = [
            NSRect(x: cx, y: bf.minY - base.height - gap, width: base.width, height: base.height), // under the ball
            NSRect(x: cx, y: bf.maxY + gap, width: base.width, height: base.height),               // above the ball
            NSRect(x: bf.minX - base.width - gap, y: bf.midY - base.height / 2, width: base.width, height: base.height),
            NSRect(x: bf.maxX + gap, y: bf.midY - base.height / 2, width: base.width, height: base.height),
        ]
        for spot in spots where free(spot) {
            return PalettePlacement(origin: spot.origin, cellW: MusicPaletteView.maxCellW, cellH: MusicPaletteView.maxCellH)
        }
    }

    // 2. Free band: whole area when the panel is closed, otherwise the taller of
    //    the strips above/below the panel.
    var band = area
    var belowPanel = false
    if let p = pf {
        let belowH = p.minY - area.minY - 6
        let aboveH = area.maxY - p.maxY - 6
        if belowH >= aboveH {
            band = NSRect(x: area.minX, y: area.minY, width: area.width, height: max(belowH, 1))
            belowPanel = true
        } else {
            band = NSRect(x: area.minX, y: p.maxY + 6, width: area.width, height: max(aboveH, 1))
        }
    }

    // If the ball sits inside that band, keep the palette on the wider side of it.
    let ballInBand = bf.maxY > band.minY && bf.minY < band.maxY
    var side = 0
    var availW = band.width
    if ballInBand {
        let leftW = bf.minX - band.minX - 8
        let rightW = band.maxX - bf.maxX - 8
        if leftW >= rightW {
            side = -1
            availW = leftW
        } else {
            side = 1
            availW = rightW
        }
    }
    let cellW = max(24, min(MusicPaletteView.maxCellW, (availW - 18) / 5))
    let cellH = max(MusicPaletteView.minCellH, min(MusicPaletteView.maxCellH, (band.height - 37) / 7))
    let sz = MusicPaletteView.size(cellW: cellW, cellH: cellH)
    var x: CGFloat
    if side < 0 {
        x = bf.minX - 8 - sz.width
    } else if side > 0 {
        x = bf.maxX + 8
    } else {
        x = bf.maxX - sz.width
    }
    x = max(band.minX, min(x, band.maxX - sz.width))
    var y: CGFloat
    if pf == nil {
        y = bf.minY - sz.height - gap
        if y < area.minY { y = bf.maxY + gap }
        y = max(area.minY, min(y, area.maxY - sz.height))
    } else if belowPanel {
        y = band.maxY - sz.height   // just below the panel
    } else {
        y = band.minY               // just above the panel
    }
    return PalettePlacement(origin: NSPoint(x: x, y: y), cellW: cellW, cellH: cellH)
}

// MARK: - Panel visual tokens & drawing helpers

enum PanelUI {
    static let bg = NSColor(srgbRed: 0x11 / 255.0, green: 0x12 / 255.0, blue: 0x14 / 255.0, alpha: 0.96)
    static let bgSolid = NSColor(srgbRed: 0x11 / 255.0, green: 0x12 / 255.0, blue: 0x14 / 255.0, alpha: 1)
    static let raised = NSColor(srgbRed: 0x1E / 255.0, green: 0x21 / 255.0, blue: 0x26 / 255.0, alpha: 1)
    static let hover = NSColor(srgbRed: 0x2A / 255.0, green: 0x2E / 255.0, blue: 0x35 / 255.0, alpha: 1)
    static let stroke = NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.14)
    static let text = NSColor(srgbRed: 0xF5 / 255.0, green: 0xF6 / 255.0, blue: 0xF8 / 255.0, alpha: 1)
    static let subtext = NSColor(srgbRed: 0xA0 / 255.0, green: 0xA6 / 255.0, blue: 0xB1 / 255.0, alpha: 1)
    static let red = NSColor(srgbRed: 1, green: 0x3B / 255.0, blue: 0x30 / 255.0, alpha: 1)
    static let blue = NSColor(srgbRed: 0x0A / 255.0, green: 0x84 / 255.0, blue: 1, alpha: 1)
    static let danger = NSColor(srgbRed: 1, green: 0x69 / 255.0, blue: 0x61 / 255.0, alpha: 1)
    static let radiusPanel: CGFloat = 14
    static let radiusTile: CGFloat = 10
    static let radiusControl: CGFloat = 8
}

func panelFont(_ px: CGFloat, _ weight: NSFont.Weight = .regular) -> NSFont {
    .systemFont(ofSize: px, weight: weight)
}

func panelAttributed(_ s: String, font: NSFont, color: NSColor,
                     alignment: NSTextAlignment = .center, lineBreak: NSLineBreakMode = .byTruncatingTail) -> NSAttributedString {
    let ps = NSMutableParagraphStyle()
    ps.alignment = alignment
    ps.lineBreakMode = lineBreak
    return NSAttributedString(string: s, attributes: [.font: font, .foregroundColor: color, .paragraphStyle: ps])
}

func panelTextWidth(_ s: String, font: NSFont) -> CGFloat {
    (s as NSString).size(withAttributes: [.font: font]).width
}

func panelTextHeight(_ s: String, font: NSFont) -> CGFloat {
    ceil((s as NSString).size(withAttributes: [.font: font]).height)
}

/// Draw a single line vertically centred inside `rect`.
func drawPanelText(_ s: String, in rect: NSRect, font: NSFont, color: NSColor,
                   alignment: NSTextAlignment = .center) {
    let attr = panelAttributed(s, font: font, color: color, alignment: alignment)
    let h = ceil(attr.size().height)
    let r = NSRect(x: rect.minX, y: rect.midY - h / 2, width: rect.width, height: h)
    attr.draw(in: r)
}

func panelSymbolImage(_ name: String, pointSize: CGFloat, weight: NSFont.Weight = .medium,
                      color: NSColor) -> NSImage? {
    guard let base = NSImage(systemSymbolName: name, accessibilityDescription: nil) else { return nil }
    let cfg = NSImage.SymbolConfiguration(pointSize: pointSize, weight: weight)
        .applying(NSImage.SymbolConfiguration(paletteColors: [color]))
    return base.withSymbolConfiguration(cfg) ?? base
}

@discardableResult
func drawPanelSymbol(_ name: String, in rect: NSRect, pointSize: CGFloat, weight: NSFont.Weight = .medium,
                     color: NSColor) -> Bool {
    guard let img = panelSymbolImage(name, pointSize: pointSize, weight: weight, color: color) else { return false }
    let sz = img.size
    let r = NSRect(x: rect.midX - sz.width / 2, y: rect.midY - sz.height / 2, width: sz.width, height: sz.height)
    img.draw(in: r)
    return true
}

func mixColor(_ a: NSColor, _ b: NSColor, _ t: CGFloat) -> NSColor {
    let k = max(0, min(1, t))
    let x = a.usingColorSpace(.sRGB) ?? a
    let y = b.usingColorSpace(.sRGB) ?? b
    return NSColor(srgbRed: x.redComponent + (y.redComponent - x.redComponent) * k,
                   green: x.greenComponent + (y.greenComponent - x.greenComponent) * k,
                   blue: x.blueComponent + (y.blueComponent - x.blueComponent) * k,
                   alpha: x.alphaComponent + (y.alphaComponent - x.alphaComponent) * k)
}

// MARK: - Micro-interaction helpers

/// 系统开启「减弱动态效果」时，所有装饰性过渡改为直接到位。
func reduceMotionOn() -> Bool {
    NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
}
func easeOutCubic(_ t: Double) -> Double { 1 - pow(1 - max(0, min(1, t)), 3) }
func easeInCubic(_ t: Double) -> Double { let x = max(0, min(1, t)); return x * x * x }
func easeOutBack(_ t: Double, _ s: Double = 1.70158) -> Double {
    let x = max(0, min(1, t)) - 1
    return 1 + (s + 1) * x * x * x + s * x * x
}

/// 60fps 帧驱动：给面板里的小控件做 150–250ms 的过渡，不改模型状态。
final class FrameAnim {
    private var timer: Timer?
    private var start: CFTimeInterval = 0
    private var dur: Double = 0.2
    private var body: ((Double) -> Void)?
    private(set) var running = false

    /// body 收到的是线性进度 0…1；缓动由调用方决定。
    func run(duration: Double, _ body: @escaping (Double) -> Void) {
        cancel()
        if reduceMotionOn() { body(1); return }
        self.dur = max(0.016, duration)
        self.body = body
        start = CACurrentMediaTime()
        running = true
        let t = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(t, forMode: .common)
        timer = t
        tick()
    }

    private func tick() {
        guard let body = body else { return }
        let p = min(1.0, (CACurrentMediaTime() - start) / dur)
        body(p)
        if p >= 1 {
            running = false
            timer?.invalidate()
            timer = nil
            self.body = nil
        }
    }

    func cancel() {
        timer?.invalidate()
        timer = nil
        running = false
        body = nil
    }

    deinit { timer?.invalidate() }
}

// MARK: - Lightweight panel controls

/// Shared hover / click behaviour for custom-drawn panel controls.
// MARK: - Hover tooltip bubble

/// 悬浮提示气泡。面板与全屏覆盖层都在 screenSaver 级别，系统自带的
/// NSView.toolTip 窗口级别只有 ~103，会被面板窗口整块盖住：按钮在顶栏时
/// 气泡完全不可见，在下栏时只在面板下沿露出一点边。这里改用独立小窗口
/// 压在面板之上，位置按「容器窗口下方优先、放不下改上方」计算并夹进屏幕。
let panelTooltipLevel = NSWindow.Level(rawValue: Int(NSWindow.Level.screenSaver.rawValue) + 2)

final class PanelTooltipView: NSView {
    var text: String = "" { didSet { if text != oldValue { needsDisplay = true } } }
    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        let r = bounds.insetBy(dx: 0.25, dy: 0.25)
        let path = NSBezierPath(roundedRect: r, xRadius: 8, yRadius: 8)
        PanelUI.raised.setFill()
        path.fill()
        PanelUI.stroke.setStroke()
        let edge = NSBezierPath(roundedRect: r, xRadius: 8, yRadius: 8)
        edge.lineWidth = 0.75
        edge.stroke()
        drawPanelText(text, in: bounds, font: panelFont(12, .regular), color: PanelUI.text)
    }
}

final class PanelTooltip {
    static let shared = PanelTooltip()
    private let win: NSWindow
    private let view = PanelTooltipView()
    private var pending: DispatchWorkItem?
    private weak var ownerView: NSView?
    private var shown = false
    private(set) var text: String = ""
    private(set) var anchorRect: NSRect = .zero
    private(set) var containerRect: NSRect = .zero

    private init() {
        win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 60, height: 26),
                       styleMask: [.borderless], backing: .buffered, defer: false)
        win.isOpaque = false
        win.backgroundColor = .clear
        win.hasShadow = false
        win.level = panelTooltipLevel
        win.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        win.ignoresMouseEvents = true
        win.contentView = view
    }

    var isShowing: Bool { shown }
    var windowFrame: NSRect { win.frame }
    var windowLevel: NSWindow.Level { win.level }

    func schedule(_ text: String, owner: NSView, anchor: NSRect, container: NSRect, screen: NSScreen?) {
        guard !text.isEmpty else { return }
        if shown && self.text == text && ownerView === owner {
            place(text: text, anchor: anchor, container: container, screen: screen)
            return
        }
        pending?.cancel()
        pending = nil
        if shown { hideWindow() }
        ownerView = owner
        self.text = text
        anchorRect = anchor
        containerRect = container
        let item = DispatchWorkItem { [weak self, weak owner] in
            guard let self = self, let owner = owner, let w = owner.window,
                  w.isVisible, !owner.isHiddenOrHasHiddenAncestor else { return }
            self.pending = nil
            self.place(text: text, anchor: anchor, container: container, screen: screen)
        }
        pending = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45, execute: item)
    }

    /// 只由当前所有者取消：离开 A 的 exit 事件不能误关刚进入的 B 的提示。
    func cancel(owner: NSView) {
        guard ownerView === owner else { return }
        pending?.cancel()
        pending = nil
        ownerView = nil
        hideWindow()
    }

    func hide() {
        pending?.cancel()
        pending = nil
        ownerView = nil
        hideWindow()
    }

    private func hideWindow() {
        guard shown else { return }
        win.orderOut(nil)
        shown = false
    }

    private func place(text: String, anchor: NSRect, container: NSRect, screen: NSScreen?) {
        let font = panelFont(12, .regular)
        let tw = ceil(panelTextWidth(text, font: font))
        let w = tw + 20, h: CGFloat = 26
        let scr = screen ?? NSScreen.main
        let visible = (scr?.visibleFrame ?? container).insetBy(dx: 8, dy: 8)
        var x = anchor.midX - w / 2
        x = max(visible.minX, min(x, visible.maxX - w))
        // 优先放在容器窗口（面板）下方，不挡面板里的其他控件；下方放不下再放上方。
        var y = container.minY - h - 8
        if y < visible.minY { y = container.maxY + 8 }
        if y + h > visible.maxY { y = visible.maxY - h }
        y = max(visible.minY, y)
        let frame = NSRect(x: x.rounded(), y: y.rounded(), width: w, height: h)
        self.text = text
        anchorRect = anchor
        containerRect = container
        view.text = text
        view.frame = NSRect(x: 0, y: 0, width: w, height: h)
        win.setFrame(frame, display: true)
        win.orderFrontRegardless()
        shown = true
        view.needsDisplay = true
    }
}

class PanelHoverView: NSView {
    var onClick: (() -> Void)?
    /// 自定义悬浮提示文字（不用系统 toolTip，避免被面板窗口盖住）。
    var tipText: String?
    var isEnabled: Bool = true {
        didSet {
            if !isEnabled {
                hovered = false
                PanelTooltip.shared.cancel(owner: self)
            }
            needsDisplay = true
        }
    }
    private(set) var hovered = false
    private var hoverArea: NSTrackingArea?
    /// Optional long-press repeat (width +/- steppers): hold 0.3 s, then step every 60 ms,
    /// speeding up to 45 ms and finally 30 ms the longer it is held.
    var holdRepeat: (() -> Void)?
    private var holdDelayWork: DispatchWorkItem?
    private var holdTickWork: DispatchWorkItem?
    private var holdStep = 0

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let a = hoverArea { removeTrackingArea(a) }
        let a = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                               owner: self, userInfo: nil)
        addTrackingArea(a)
        hoverArea = a
    }

    override func mouseEntered(with event: NSEvent) {
        // 提示文字对置灰按钮同样有意义（如撤销/删除为何不可用），先排期再判断可用态。
        if let t = tipText, !t.isEmpty, let w = window {
            let anchor = w.convertToScreen(convert(bounds, to: nil))
            PanelTooltip.shared.schedule(t, owner: self, anchor: anchor, container: w.frame, screen: w.screen)
        }
        guard isEnabled else { return }
        hovered = true
        needsDisplay = true
        NSCursor.pointingHand.set()
    }

    override func mouseExited(with event: NSEvent) {
        hovered = false
        needsDisplay = true
        NSCursor.arrow.set()
        PanelTooltip.shared.cancel(owner: self)
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        let p = convert(event.locationInWindow, from: nil)
        guard bounds.contains(p) else { return }
        PanelTooltip.shared.hide()
        onClick?()
        if holdRepeat != nil {
            holdStep = 0
            let w = DispatchWorkItem { [weak self] in
                guard let self = self, self.isEnabled else { return }
                self.holdStep = 0
                self.scheduleHoldTick()
            }
            holdDelayWork = w
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: w)
        }
    }

    private func scheduleHoldTick() {
        guard isEnabled, holdRepeat != nil else { return }
        let interval: Double = holdStep < 2 ? 0.060 : (holdStep < 6 ? 0.045 : 0.030)
        let w = DispatchWorkItem { [weak self] in
            guard let self = self, self.isEnabled, self.holdRepeat != nil else { return }
            self.holdStep += 1
            self.holdRepeat?()
            // The callback may refresh and disable this button; check again.
            if self.isEnabled { self.scheduleHoldTick() }
        }
        holdTickWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + interval, execute: w)
    }

    override func mouseUp(with event: NSEvent) {
        stopHoldRepeat()
    }

    private func stopHoldRepeat() {
        holdDelayWork?.cancel()
        holdDelayWork = nil
        holdTickWork?.cancel()
        holdTickWork = nil
    }

    deinit {
        holdDelayWork?.cancel()
        holdTickWork?.cancel()
    }
}

/// Mode switch (绘制 / 穿透) and laser fade-time segment.
final class SegmentedControlView: PanelHoverView {
    private(set) var titles: [String]
    var itemWidth: CGFloat
    var fontSize: CGFloat
    var padding: CGFloat
    var gap: CGFloat
    var selectedIndex: Int = -1
    var onSelect: ((Int) -> Void)?
    private var hoverItem: Int = -1
    private var hoverArea2: NSTrackingArea?
    /// Animated x-position (in item units) of the white thumb; slides between items in ~180 ms.
    private var thumbPos: CGFloat = -1
    private let thumbAnim = FrameAnim()

    init(titles: [String], itemWidth: CGFloat, fontSize: CGFloat = 13, padding: CGFloat = 3, gap: CGFloat = 2) {
        self.titles = titles
        self.itemWidth = itemWidth
        self.fontSize = fontSize
        self.padding = padding
        self.gap = gap
        super.init(frame: .zero)
    }
    required init?(coder: NSCoder) { fatalError() }

    var totalWidth: CGFloat {
        CGFloat(titles.count) * itemWidth + CGFloat(titles.count - 1) * gap + padding * 2
    }

    func setSelected(_ idx: Int) {
        if idx == selectedIndex && (idx < 0 || abs(thumbPos - CGFloat(idx)) < 0.001) { return }
        let target = CGFloat(idx)
        let from = thumbPos
        selectedIndex = idx
        if idx < 0 {
            thumbAnim.cancel()
            thumbPos = -1
            needsDisplay = true
            return
        }
        if from < 0 || abs(from - target) < 0.001 {
            thumbAnim.cancel()
            thumbPos = target
            needsDisplay = true
            return
        }
        // Keep the thumb's current in-between position when re-targeted mid-slide.
        thumbAnim.run(duration: 0.18) { [weak self] p in
            self?.thumbPos = from + (target - from) * CGFloat(easeOutCubic(p))
            self?.needsDisplay = true
        }
    }

    private func itemRect(_ i: Int) -> NSRect {
        NSRect(x: padding + CGFloat(i) * (itemWidth + gap), y: padding,
               width: itemWidth, height: max(1, bounds.height - padding * 2))
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let a = hoverArea2 { removeTrackingArea(a) }
        let a = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
                               owner: self, userInfo: nil)
        addTrackingArea(a)
        hoverArea2 = a
    }

    private func item(at p: NSPoint) -> Int? {
        for i in 0..<titles.count where itemRect(i).contains(p) { return i }
        return nil
    }

    override func mouseMoved(with event: NSEvent) {
        let idx = item(at: convert(event.locationInWindow, from: nil)) ?? -1
        if idx != hoverItem { hoverItem = idx; needsDisplay = true }
        if idx >= 0 { NSCursor.pointingHand.set() } else { NSCursor.arrow.set() }
    }

    override func mouseExited(with event: NSEvent) {
        hoverItem = -1
        needsDisplay = true
        PanelTooltip.shared.cancel(owner: self)
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        PanelTooltip.shared.hide()
        let p = convert(event.locationInWindow, from: nil)
        guard let idx = item(at: p), idx < titles.count else { return }
        setSelected(idx)
        onSelect?(idx)
    }

    override func draw(_ dirtyRect: NSRect) {
        let track = NSBezierPath(roundedRect: bounds, xRadius: PanelUI.radiusControl, yRadius: PanelUI.radiusControl)
        PanelUI.raised.setFill()
        track.fill()
        // Sliding thumb underneath the labels.
        if selectedIndex >= 0, thumbPos >= 0 {
            let x = padding + thumbPos * (itemWidth + gap)
            let tr = NSRect(x: x, y: padding, width: itemWidth, height: max(1, bounds.height - padding * 2))
            PanelUI.text.setFill()
            NSBezierPath(roundedRect: tr, xRadius: 6, yRadius: 6).fill()
        }
        for i in 0..<titles.count {
            let r = itemRect(i)
            let on = i == selectedIndex
            if on {
                // Thumb already drawn above.
            } else if hoverItem == i && isEnabled {
                PanelUI.hover.withAlphaComponent(0.7).setFill()
                NSBezierPath(roundedRect: r, xRadius: 6, yRadius: 6).fill()
            }
            // Labels cross-fade with the sliding thumb so text never sits low-contrast on the wrong background.
            let cov: CGFloat = thumbPos >= 0 ? max(0, 1 - abs(CGFloat(i) - thumbPos)) : (on ? 1 : 0)
            let col = mixColor(PanelUI.subtext, PanelUI.bgSolid, cov)
            drawPanelText(titles[i], in: r, font: panelFont(fontSize, cov > 0.5 ? .medium : .regular), color: col)
        }
    }
}

/// 32×32 icon action (about / hide ball / quit / undo / redo / history / clear / options).
final class PanelIconButton: PanelHoverView {
    var symbolName: String
    let fallbackText: String
    var symbolSize: CGFloat = 15
    var badge: Bool = false { didSet { if badge != oldValue { needsDisplay = true } } }
    var isArmed: Bool = false {
        didSet {
            guard isArmed != oldValue else { return }
            animateArmed(to: isArmed)
        }
    }
    private var armedGlow: CGFloat = 0
    private let armedAnim = FrameAnim()
    private func animateArmed(to on: Bool) {
        let from = armedGlow, to: CGFloat = on ? 1 : 0
        armedAnim.run(duration: 0.16) { [weak self] p in
            self?.armedGlow = from + (to - from) * CGFloat(easeOutCubic(p))
            self?.needsDisplay = true
        }
    }
    var iconColorOverride: NSColor?
    private var bgColorOverride: NSColor?

    init(symbol: String, fallback: String, tooltip: String) {
        self.symbolName = symbol
        self.fallbackText = fallback
        super.init(frame: .zero)
        self.tipText = tooltip
    }
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        let r = bounds.insetBy(dx: 1, dy: 1)
        if isArmed || armedGlow > 0.001 {
            PanelUI.danger.withAlphaComponent(0.2 * armedGlow).setFill()
            NSBezierPath(roundedRect: r, xRadius: PanelUI.radiusControl, yRadius: PanelUI.radiusControl).fill()
        } else if hovered && isEnabled {
            PanelUI.hover.setFill()
            NSBezierPath(roundedRect: r, xRadius: PanelUI.radiusControl, yRadius: PanelUI.radiusControl).fill()
        }
        let base: NSColor = isArmed ? PanelUI.danger : (isEnabled ? (hovered ? PanelUI.text : PanelUI.subtext) : PanelUI.subtext.withAlphaComponent(0.38))
        let col = iconColorOverride ?? base
        if !drawPanelSymbol(symbolName, in: bounds.insetBy(dx: 7, dy: 7), pointSize: symbolSize, weight: .medium, color: col) {
            drawPanelText(fallbackText, in: bounds, font: panelFont(13, .medium), color: col)
        }
        if badge {
            let ring = NSRect(x: bounds.maxX - 12, y: 4, width: 9, height: 9)
            PanelUI.bgSolid.setFill()
            NSBezierPath(ovalIn: ring).fill()
            PanelUI.red.setFill()
            NSBezierPath(ovalIn: ring.insetBy(dx: 1.5, dy: 1.5)).fill()
        }
    }
}

/// Text + mini switch for "开机自启" (on: blue track, knob right, bright label).
final class AutostartSwitchView: PanelHoverView {
    var isOn: Bool = false { didSet { if isOn != oldValue { needsDisplay = true } } }
    static let preferredWidth: CGFloat = 93

    override func draw(_ dirtyRect: NSRect) {
        if hovered && isEnabled {
            PanelUI.hover.setFill()
            NSBezierPath(roundedRect: bounds.insetBy(dx: 0, dy: 0), xRadius: PanelUI.radiusControl, yRadius: PanelUI.radiusControl).fill()
        }
        let trackRect = NSRect(x: 7, y: (bounds.height - 14) / 2, width: 24, height: 14)
        let track = NSBezierPath(roundedRect: trackRect, xRadius: 7, yRadius: 7)
        if isOn {
            PanelUI.blue.setFill()
        } else {
            PanelUI.stroke.setFill()
        }
        track.fill()
        let knobX = trackRect.minX + (isOn ? 12 : 2)
        PanelUI.text.setFill()
        NSBezierPath(ovalIn: NSRect(x: knobX, y: trackRect.minY + 2, width: 10, height: 10)).fill()
        let textRect = NSRect(x: trackRect.maxX + 6, y: 0, width: bounds.width - trackRect.maxX - 6 - 6, height: bounds.height)
        drawPanelText("开机自启", in: textRect, font: panelFont(12, .regular),
                      color: isOn ? PanelUI.text : PanelUI.subtext, alignment: .left)
    }
}

/// 46×46 (or 42×44 at the narrowest width) tool tile.
final class ToolTileButton: PanelHoverView {
    let tool: Tool
    let titleText: String
    let symbolName: String
    var selected: Bool = false {
        didSet {
            if selected != oldValue {
                if selected { playBounce() }
                needsDisplay = true
            }
        }
    }
    private let bounceAnim = FrameAnim()
    private var bounceScale: CGFloat = 1

    /// Brief scale-up to 1.035 then settle (new selection or click on the current tool).
    private func playBounce() {
        bounceAnim.run(duration: 0.24) { [weak self] p in
            let s: Double
            if p < 0.32 { s = easeOutCubic(p / 0.32) }
            else { s = 1 - easeOutCubic((p - 0.32) / 0.68) }
            self?.bounceScale = 1 + 0.035 * CGFloat(s)
            self?.needsDisplay = true
        }
    }

    override func mouseDown(with event: NSEvent) {
        if isEnabled && !reduceMotionOn() { playBounce() }
        super.mouseDown(with: event)
    }

    init(tool: Tool, title: String, symbol: String) {
        self.tool = tool
        self.titleText = title
        self.symbolName = symbol
        super.init(frame: .zero)
        self.tipText = title
    }
    required init?(coder: NSCoder) { fatalError() }

    private func drawDashedGlyph(in rect: NSRect, color: NSColor) {
        let p = NSBezierPath()
        let s = min(rect.width, rect.height)
        let a = NSPoint(x: rect.minX + s * 0.18, y: rect.minY + s * 0.80)
        let b = NSPoint(x: rect.minX + s * 0.82, y: rect.minY + s * 0.20)
        p.move(to: a); p.line(to: b)
        p.lineWidth = 1.9
        p.lineCapStyle = .round
        p.setLineDash([2.6, 2.4], count: 2, phase: 0)
        color.setStroke()
        p.stroke()
    }

    override func draw(_ dirtyRect: NSRect) {
        let r = bounds
        let ctx = NSGraphicsContext.current?.cgContext
        ctx?.saveGState()
        if abs(bounceScale - 1) > 0.0005 {
            ctx?.translateBy(x: r.midX, y: r.midY)
            ctx?.scaleBy(x: bounceScale, y: bounceScale)
            ctx?.translateBy(x: -r.midX, y: -r.midY)
        }
        defer { ctx?.restoreGState() }
        let rr = NSBezierPath(roundedRect: r, xRadius: PanelUI.radiusTile, yRadius: PanelUI.radiusTile)
        if selected {
            PanelUI.red.withAlphaComponent(0.16).setFill()
            rr.fill()
            PanelUI.red.setStroke()
            let strokePath = NSBezierPath(roundedRect: r.insetBy(dx: 0.5, dy: 0.5),
                                          xRadius: PanelUI.radiusTile, yRadius: PanelUI.radiusTile)
            strokePath.lineWidth = 1
            strokePath.stroke()
        } else if hovered && isEnabled {
            PanelUI.hover.setFill()
            rr.fill()
        }
        let fg: NSColor = selected ? PanelUI.text : (hovered && isEnabled ? PanelUI.text : (isEnabled ? PanelUI.subtext : PanelUI.subtext.withAlphaComponent(0.38)))
        let iconSide: CGFloat = 18
        let labelFont = panelFont(11, selected ? .medium : .regular)
        let total: CGFloat = iconSide + 2 + 13
        let top = max(2, (r.height - total) / 2)
        let iconRect = NSRect(x: r.midX - iconSide / 2, y: top, width: iconSide, height: iconSide)
        if tool == .dashedLine {
            drawDashedGlyph(in: iconRect, color: fg)
        } else if !drawPanelSymbol(symbolName, in: iconRect, pointSize: 15, weight: .medium, color: fg) {
            drawPanelText(String(titleText.prefix(1)), in: iconRect, font: panelFont(12, .medium), color: fg)
        }
        let labelRect = NSRect(x: r.minX + 1, y: top + iconSide + 1, width: r.width - 2, height: 14)
        drawPanelText(titleText, in: labelRect, font: labelFont, color: fg)
        if selected {
            PanelUI.red.setFill()
            NSBezierPath(roundedRect: NSRect(x: r.midX - 7, y: r.height - 5, width: 14, height: 2),
                         xRadius: 1, yRadius: 1).fill()
        }
    }
}

/// Bordered chip / primary button / danger text button / ghost stepper.
final class PanelChipButton: PanelHoverView {
    enum Style { case ghost, normal, primary, danger }
    var titleText: String
    var symbolName: String?
    var style: Style
    var fontSize: CGFloat
    var isArmed: Bool = false {
        didSet {
            guard isArmed != oldValue else { return }
            animateArmed(to: isArmed)
        }
    }
    private var armedGlow: CGFloat = 0
    private let armedAnim = FrameAnim()
    private func animateArmed(to on: Bool) {
        let from = armedGlow, to: CGFloat = on ? 1 : 0
        armedAnim.run(duration: 0.16) { [weak self] p in
            self?.armedGlow = from + (to - from) * CGFloat(easeOutCubic(p))
            self?.needsDisplay = true
        }
    }
    var selected: Bool = false { didSet { if selected != oldValue { needsDisplay = true } } }

    init(title: String, symbol: String? = nil, style: Style = .normal, fontSize: CGFloat = 12) {
        self.titleText = title
        self.symbolName = symbol
        self.style = style
        self.fontSize = fontSize
        super.init(frame: .zero)
    }
    required init?(coder: NSCoder) { fatalError() }

    static func width(for title: String, symbol: String? = nil, fontSize: CGFloat = 12, style: Style = .normal) -> CGFloat {
        let f = panelFont(fontSize, style == .primary ? .medium : .regular)
        let tw = ceil(panelTextWidth(title, font: f))
        let icon: CGFloat = symbol == nil ? 0 : 14 + 4
        let pad: CGFloat = style == .ghost ? 0 : (style == .primary ? 11 : 10)
        return max(style == .ghost ? 24 : 0, tw + icon + pad * 2)
    }

    func setTitle(_ s: String) { if titleText != s { titleText = s; needsDisplay = true } }

    override func draw(_ dirtyRect: NSRect) {
        let r = bounds.insetBy(dx: 0.25, dy: 0.25)
        let radius: CGFloat = style == .ghost ? 7 : PanelUI.radiusControl
        let rr = NSBezierPath(roundedRect: r, xRadius: radius, yRadius: radius)
        let f = panelFont(fontSize, style == .primary ? .medium : .regular)
        let fg: NSColor
        var drawBorder = false
        switch style {
        case .ghost:
            if hovered && isEnabled {
                PanelUI.hover.setFill(); rr.fill()
            }
            fg = isEnabled ? PanelUI.text : PanelUI.subtext.withAlphaComponent(0.38)
        case .normal, .primary:
            if style == .primary {
                PanelUI.text.withAlphaComponent(isEnabled ? (hovered ? 0.86 : 1.0) : 0.4).setFill()
                rr.fill()
                fg = PanelUI.bgSolid.withAlphaComponent(isEnabled ? 1 : 0.45)
            } else {
                if hovered && isEnabled { PanelUI.hover.setFill(); rr.fill() }
                drawBorder = true
                fg = isEnabled ? PanelUI.text : PanelUI.subtext.withAlphaComponent(0.38)
            }
        case .danger:
            if isArmed || armedGlow > 0.001 {
                PanelUI.danger.withAlphaComponent(0.22 * armedGlow).setFill(); rr.fill()
            } else if hovered && isEnabled {
                PanelUI.danger.withAlphaComponent(0.14).setFill(); rr.fill()
            }
            drawBorder = true
            fg = isEnabled ? PanelUI.danger : PanelUI.danger.withAlphaComponent(0.38)
        }
        if drawBorder {
            let bc: NSColor = style == .danger ? PanelUI.danger.withAlphaComponent(isEnabled ? 1 : 0.38) : PanelUI.stroke
            bc.setStroke()
            let b = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: radius, yRadius: radius)
            b.lineWidth = 0.75
            b.stroke()
        }
        let tw = ceil(panelTextWidth(titleText, font: f))
        let iconW: CGFloat = symbolName == nil ? 0 : 14 + 4
        let total = tw + iconW
        let left = bounds.midX - total / 2
        if let sym = symbolName {
            let iconRect = NSRect(x: left, y: bounds.midY - 7, width: 14, height: 14)
            if !drawPanelSymbol(sym, in: iconRect, pointSize: 11, weight: .medium, color: fg) {
                // symbol missing: ignore, text still centred on remaining space
            }
        }
        let textRect = NSRect(x: left + iconW, y: 0, width: max(1, tw + 2), height: bounds.height)
        drawPanelText(titleText, in: textRect, font: f, color: fg, alignment: .left)
    }
}

/// Non-interactive count pill ("已选 2 项").
final class PillLabelView: PanelHoverView {
    var text: String = "已选 0 项" { didSet { if text != oldValue { needsDisplay = true } } }
    var fontSize: CGFloat = 12

    static func width(for text: String, fontSize: CGFloat = 12) -> CGFloat {
        ceil(panelTextWidth(text, font: panelFont(fontSize, .regular))) + 18
    }

    override func draw(_ dirtyRect: NSRect) {
        let r = bounds
        PanelUI.raised.setFill()
        NSBezierPath(roundedRect: r, xRadius: min(13, r.height / 2), yRadius: min(13, r.height / 2)).fill()
        drawPanelText(text, in: r, font: panelFont(fontSize, .regular), color: PanelUI.subtext)
    }

    override func mouseDown(with event: NSEvent) {}
}

/// 9 fixed color dots (order unchanged) with a 2pt red ring on the active color.
final class SwatchRowView: PanelHoverView {
    var selectedIndex: Int? { didSet { if selectedIndex != oldValue { needsDisplay = true } } }
    var onPick: ((Int) -> Void)?
    static let cell: CGFloat = 20
    static let count = 9
    private let ringAnim = FrameAnim()
    private var ringBump: Double = 0

    /// The red ring around the active dot swells briefly when a color is picked.
    private func popRing() {
        ringAnim.run(duration: 0.26) { [weak self] p in
            self?.ringBump = sin(.pi * p) * (1 - 0.25 * p)
            self?.needsDisplay = true
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let d: CGFloat = 15
        for i in 0..<SwatchRowView.count {
            let c = NSRect(x: CGFloat(i) * SwatchRowView.cell + (SwatchRowView.cell - d) / 2,
                           y: (bounds.height - d) / 2, width: d, height: d)
            let dot = NSBezierPath(ovalIn: c)
            colorFromHex(palette[i]).setFill()
            dot.fill()
            if i == 8 {
                NSColor(white: 1, alpha: 0.24).setStroke()
                let edge = NSBezierPath(ovalIn: c.insetBy(dx: 0.5, dy: 0.5))
                edge.lineWidth = 1
                edge.stroke()
            }
            if selectedIndex == i {
                let bump = CGFloat(ringBump)
                PanelUI.red.withAlphaComponent(1 - 0.25 * bump).setStroke()
                let ring = NSBezierPath(ovalIn: c.insetBy(dx: -2.2 - bump * 1.6, dy: -2.2 - bump * 1.6))
                ring.lineWidth = 2 + bump * 0.9
                ring.stroke()
            }
        }
    }

    override func mouseDown(with event: NSEvent) {
        PanelTooltip.shared.hide()
        let p = convert(event.locationInWindow, from: nil)
        let i = Int(p.x / SwatchRowView.cell)
        if i >= 0 && i < SwatchRowView.count {
            popRing()
            onPick?(i)
        }
    }

    override func mouseEntered(with event: NSEvent) { NSCursor.pointingHand.set() }
}

/// Live stroke preview for the current color and width.
final class StrokePreviewView: PanelHoverView {
    var colorHex: String = "#FF3B30"
    var strokeWidth: Double = 3
    var isHighlighter: Bool = false
    private let widthAnim = FrameAnim()
    private var shownWidth: Double = 3
    private let pulseAnim = FrameAnim()
    private var pulseScaleX: CGFloat = 1

    func update(colorHex: String, width: Double, isHighlighter: Bool) {
        let widthChanged = abs(self.strokeWidth - width) > 0.001
        let modeChanged = self.isHighlighter != isHighlighter
        if self.colorHex != colorHex || widthChanged || modeChanged {
            let from = modeChanged ? width : shownWidth
            self.colorHex = colorHex
            self.strokeWidth = width
            self.isHighlighter = isHighlighter
            if widthChanged || modeChanged {
                // Slight overshoot so the stroke visibly "stretches" toward the new thickness.
                widthAnim.run(duration: 0.2) { [weak self] p in
                    self?.shownWidth = from + (width - from) * easeOutBack(p, 0.9)
                    self?.needsDisplay = true
                }
                pulseAnim.run(duration: 0.2) { [weak self] p in
                    self?.pulseScaleX = 1 + 0.10 * CGFloat(sin(.pi * p))
                    self?.needsDisplay = true
                }
            }
            needsDisplay = true
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let w0: CGFloat = isHighlighter ? 26 : 32
        let w = w0 * pulseScaleX
        let maxH: CGFloat = 8
        let sw = CGFloat(shownWidth)
        let h: CGFloat
        if isHighlighter {
            h = min(maxH, max(2.5, 2.5 + (sw - 6) / 54 * (maxH - 2.5)))
        } else {
            h = min(maxH, max(2, 1.5 + sw * 0.45))
        }
        let r = NSRect(x: (bounds.width - w) / 2, y: (bounds.height - h) / 2, width: w, height: h)
        let path = NSBezierPath(roundedRect: r, xRadius: min(3, h / 2), yRadius: min(3, h / 2))
        colorFromHex(colorHex).withAlphaComponent(isHighlighter ? 0.55 : 1).setFill()
        path.fill()
    }

    override func mouseDown(with event: NSEvent) { PanelTooltip.shared.hide() }
}

/// Cross-fading hint line: the new line rises 4 px while fading in, the old one slides up and fades out.
final class HintLabelView: NSView {
    private var current: String = ""
    private var previous: String = ""
    private let anim = FrameAnim()
    private var progress: Double = 1

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func setText(_ s: String) {
        guard s != current else { return }
        previous = current
        current = s
        if previous.isEmpty || reduceMotionOn() {
            anim.cancel()
            progress = 1
            needsDisplay = true
            return
        }
        anim.run(duration: 0.18) { [weak self] p in
            self?.progress = p
            self?.needsDisplay = true
        }
        progress = 0
        needsDisplay = true
    }

    private func drawLine(_ s: String, alpha: CGFloat, dy: CGFloat) {
        guard !s.isEmpty, alpha > 0.001 else { return }
        let font = panelFont(12)
        let ps = NSMutableParagraphStyle()
        ps.alignment = .center
        ps.lineBreakMode = .byTruncatingTail
        let attr = NSAttributedString(string: s, attributes: [
            .font: font, .foregroundColor: PanelUI.subtext.withAlphaComponent(alpha), .paragraphStyle: ps
        ])
        let h = ceil(attr.size().height)
        attr.draw(with: NSRect(x: 0, y: (bounds.height - h) / 2 + dy, width: bounds.width, height: h),
                  options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }

    override func draw(_ dirtyRect: NSRect) {
        if progress >= 1 || previous.isEmpty {
            drawLine(current, alpha: 1, dy: 0)
            return
        }
        let out = easeOutCubic(progress)
        let inn = easeOutCubic(progress)
        drawLine(previous, alpha: CGFloat(1 - out), dy: CGFloat(-4 * out))
        drawLine(current, alpha: CGFloat(inn), dy: CGFloat(4 * (1 - inn)))
    }
}

/// Current thickness number; briefly pops to 1.14× when the value changes.
final class WidthValueView: PanelHoverView {
    private var text: String = "3"
    private let anim = FrameAnim()
    private var scale: CGFloat = 1

    func setText(_ s: String) {
        guard s != text else { return }
        text = s
        anim.run(duration: 0.2) { [weak self] p in
            // 1 → 1.14 → 1
            let bump = p < 0.35 ? easeOutCubic(p / 0.35) : 1 - easeOutCubic((p - 0.35) / 0.65)
            self?.scale = 1 + 0.14 * CGFloat(bump)
            self?.needsDisplay = true
        }
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let ctx = NSGraphicsContext.current?.cgContext
        ctx?.saveGState()
        if abs(scale - 1) > 0.0005 {
            ctx?.translateBy(x: bounds.midX, y: bounds.midY)
            ctx?.scaleBy(x: scale, y: scale)
            ctx?.translateBy(x: -bounds.midX, y: -bounds.midY)
        }
        drawPanelText(text, in: bounds, font: panelFont(12, .medium), color: PanelUI.text)
        ctx?.restoreGState()
    }

    override func mouseDown(with event: NSEvent) { PanelTooltip.shared.hide() }
}

/// Destructive-action confirm bubble, hosted as the topmost transparent child of PanelView so
/// tiles and buttons can never paint over it. Coordinates are top-down (flipped).
final class ConfirmBubbleView: NSView {
    var text: String = ""
    /// Target button rect in the panel's top-down coordinates.
    var targetInTop: NSRect = .zero
    /// Linear 0…1 over the 3 s confirm window.
    var progress: Double = 0
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard !text.isEmpty else { return }
        let font = panelFont(12, .regular)
        let tw = ceil(panelTextWidth(text, font: font))
        let bw = tw + 20
        let bh: CGFloat = 28
        var bx = targetInTop.midX - bw / 2
        bx = max(6, min(bx, bounds.width - 6 - bw))
        var by = targetInTop.maxY + 8
        if by + bh > bounds.height - 4 { by = targetInTop.minY - 8 - bh }
        by = max(4, min(by, bounds.height - bh - 4))
        let br = NSRect(x: bx, y: by, width: bw, height: bh)

        let calm = reduceMotionOn()
        let elapsed = progress * 3.0
        let appear = calm ? 1 : min(1.0, elapsed / 0.12)
        let pop = calm ? 1 : 0.88 + 0.12 * easeOutBack(min(1.0, elapsed / 0.16), 2.2)
        let ctx = NSGraphicsContext.current?.cgContext
        ctx?.saveGState()
        if appear < 0.999 { ctx?.setAlpha(CGFloat(max(0.0, appear))) }
        if abs(pop - 1) > 0.001 {
            // Pop from the edge facing the button; the anchor stays put while scaling.
            let anchorX = max(br.minX + 12, min(targetInTop.midX, br.maxX - 12))
            let anchorY: CGFloat = br.midY > targetInTop.midY ? br.minY : br.maxY
            ctx?.translateBy(x: anchorX, y: anchorY)
            ctx?.scaleBy(x: CGFloat(pop), y: CGFloat(pop))
            ctx?.translateBy(x: -anchorX, y: -anchorY)
        }
        // Soft shadow so the bubble reads as floating above the controls it covers.
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.45)
        shadow.shadowBlurRadius = 10
        shadow.shadowOffset = CGSize(width: 0, height: 2)
        NSGraphicsContext.saveGraphicsState()
        shadow.set()
        NSColor(srgbRed: 0x24 / 255.0, green: 0x27 / 255.0, blue: 0x2D / 255.0, alpha: 1).setFill()
        NSBezierPath(roundedRect: br, xRadius: 9, yRadius: 9).fill()
        NSGraphicsContext.restoreGraphicsState()
        let path = NSBezierPath(roundedRect: br, xRadius: 9, yRadius: 9)
        NSColor(srgbRed: 0x22 / 255.0, green: 0x25 / 255.0, blue: 0x2B / 255.0, alpha: 1).setFill()
        path.fill()
        PanelUI.stroke.setStroke()
        let edge = NSBezierPath(roundedRect: br.insetBy(dx: 0.25, dy: 0.25), xRadius: 9, yRadius: 9)
        edge.lineWidth = 0.75
        edge.stroke()
        drawPanelText(text, in: NSRect(x: br.minX, y: br.minY, width: br.width, height: br.height - 4),
                      font: font, color: PanelUI.danger)
        // Countdown bar along the bottom edge: shrinks left → right as the 3 s window runs out.
        let track = NSRect(x: br.minX + 10, y: br.maxY - 5.5, width: br.width - 20, height: 2)
        PanelUI.danger.withAlphaComponent(0.22).setFill()
        NSBezierPath(roundedRect: track, xRadius: 1, yRadius: 1).fill()
        let remain = max(0, 1 - progress)
        if remain > 0.002 {
            PanelUI.danger.withAlphaComponent(0.95).setFill()
            NSBezierPath(roundedRect: NSRect(x: track.minX, y: track.minY, width: max(1.5, track.width * CGFloat(remain)), height: 2),
                         xRadius: 1, yRadius: 1).fill()
        }
        ctx?.restoreGState()
    }
}

// MARK: - Options popover (智能线 / 橡皮模式 / 面板透明度 + narrow 历史/清空)

final class PanelOptionsView: NSView {
    var onSmart: (() -> Void)?
    var onEraserMode: ((Bool) -> Void)?
    var onEraserSize: ((CGFloat, Bool) -> Void)?
    var onToggleSpacePass: (() -> Void)?
    var onToggleEsc: (() -> Void)?
    var onOpacity: ((Double) -> Void)?
    var onHistory: (() -> Void)?
    var onClear: (() -> Void)?

    private(set) var smartOn = true
    private(set) var eraserFixed = false
    private(set) var eraserSpeedSize: CGFloat = 25
    private(set) var eraserFixedSize: CGFloat = 32
    private(set) var spacePassOn = true
    private(set) var escOn = true
    private(set) var opacity: Double = 1.0
    private(set) var showHistoryClear = false
    private var clearArmed = false
    private var armTimer: Timer?
    private enum SliderDrag { case opacity, eraserSize }
    private var draggingSlider: SliderDrag?
    let width: CGFloat = 252

    static let pad: CGFloat = 12
    static let rowH: CGFloat = 36
    static let eraserSizeH: CGFloat = 52
    static let opacityH: CGFloat = 52
    static let quickTitleH: CGFloat = 22
    static let quickRowH: CGFloat = 32
    static let menuRowH: CGFloat = 34
    static let eraserSizeMin = eraserSizeRange.lowerBound
    static let eraserSizeMax = eraserSizeRange.upperBound

    private var activeEraserSize: CGFloat { eraserFixed ? eraserFixedSize : eraserSpeedSize }

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    var preferredHeight: CGFloat {
        var h = escRow.maxY + 8
        if showHistoryClear { h += 8 + PanelOptionsView.menuRowH * 2 }
        return h + 10
    }

    func configure(smartOn: Bool, eraserFixed: Bool, eraserSpeedSize: CGFloat,
                   eraserFixedSize: CGFloat, spacePassOn: Bool, escOn: Bool,
                   opacity: Double, showHistoryClear: Bool) {
        self.smartOn = smartOn
        self.eraserFixed = eraserFixed
        self.eraserSpeedSize = eraserSpeedSize
        self.eraserFixedSize = eraserFixedSize
        self.spacePassOn = spacePassOn
        self.escOn = escOn
        self.opacity = opacity
        self.showHistoryClear = showHistoryClear
        if !showHistoryClear { clearArmed = false }
        needsDisplay = true
    }

    private var smartRow: NSRect { NSRect(x: 0, y: PanelOptionsView.pad, width: width, height: PanelOptionsView.rowH) }
    private var eraserRow: NSRect { NSRect(x: 0, y: PanelOptionsView.pad + PanelOptionsView.rowH, width: width, height: PanelOptionsView.rowH) }
    private var eraserSwitchRect: NSRect {
        NSRect(x: width - PanelOptionsView.pad - 84, y: eraserRow.minY + 6, width: 84, height: 24)
    }
    private var eraserSizeTitleY: CGFloat { PanelOptionsView.pad + PanelOptionsView.rowH * 2 }
    private var sizeSliderHit: NSRect {
        NSRect(x: PanelOptionsView.pad - 4, y: eraserSizeTitleY + 24, width: width - PanelOptionsView.pad * 2 + 8, height: 22)
    }
    private var sizeSliderTrack: NSRect {
        NSRect(x: PanelOptionsView.pad, y: eraserSizeTitleY + 33, width: width - PanelOptionsView.pad * 2, height: 4)
    }
    private var opacityTitleY: CGFloat { PanelOptionsView.pad + PanelOptionsView.rowH * 2 + PanelOptionsView.eraserSizeH }
    private var sliderHit: NSRect {
        NSRect(x: PanelOptionsView.pad - 4, y: opacityTitleY + 24, width: width - PanelOptionsView.pad * 2 + 8, height: 22)
    }
    private var sliderTrack: NSRect {
        NSRect(x: PanelOptionsView.pad, y: opacityTitleY + 33, width: width - PanelOptionsView.pad * 2, height: 4)
    }
    private var quickTitleY: CGFloat { opacityTitleY + PanelOptionsView.opacityH + 4 }
    private var spaceRow: NSRect {
        NSRect(x: 0, y: quickTitleY + PanelOptionsView.quickTitleH, width: width, height: PanelOptionsView.quickRowH)
    }
    private var escRow: NSRect {
        NSRect(x: 0, y: spaceRow.maxY, width: width, height: PanelOptionsView.quickRowH)
    }
    private var historyRow: NSRect {
        NSRect(x: 0, y: escRow.maxY + 8, width: width, height: PanelOptionsView.menuRowH)
    }
    private var clearRow: NSRect {
        NSRect(x: 0, y: historyRow.maxY, width: width, height: PanelOptionsView.menuRowH)
    }

    private func setClearArmed(_ v: Bool) {
        clearArmed = v
        armTimer?.invalidate()
        armTimer = nil
        if v {
            armTimer = Timer.scheduledTimer(withTimeInterval: 3.0, repeats: false) { [weak self] _ in
                self?.clearArmed = false
                self?.needsDisplay = true
            }
            if let t = armTimer { RunLoop.main.add(t, forMode: .common) }
        }
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if smartRow.contains(p) {
            onSmart?()
            return
        }
        if eraserRow.contains(p) {
            let mid = eraserSwitchRect.midX
            onEraserMode?(p.x >= mid)
            return
        }
        if sizeSliderHit.contains(p) {
            draggingSlider = .eraserSize
            updateEraserSize(at: p.x)
            return
        }
        if sliderHit.contains(p) {
            draggingSlider = .opacity
            updateOpacity(at: p.x)
            return
        }
        if spaceRow.contains(p) {
            onToggleSpacePass?()
            return
        }
        if escRow.contains(p) {
            onToggleEsc?()
            return
        }
        if showHistoryClear && historyRow.contains(p) {
            onHistory?()
            return
        }
        if showHistoryClear && clearRow.contains(p) {
            if !clearArmed {
                setClearArmed(true)
            } else {
                setClearArmed(false)
                onClear?()
            }
            return
        }
    }

    override func mouseDragged(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        switch draggingSlider {
        case .opacity: updateOpacity(at: p.x)
        case .eraserSize: updateEraserSize(at: p.x)
        case .none: break
        }
    }

    override func mouseUp(with event: NSEvent) {
        draggingSlider = nil
    }

    private func updateEraserSize(at x: CGFloat) {
        let track = sizeSliderTrack
        let t = max(0, min(1, (x - track.minX) / track.width))
        let lo = PanelOptionsView.eraserSizeMin, hi = PanelOptionsView.eraserSizeMax
        let v = (lo + (hi - lo) * t).rounded()
        if abs(v - activeEraserSize) > 0.001 {
            if eraserFixed { eraserFixedSize = v } else { eraserSpeedSize = v }
            needsDisplay = true
            onEraserSize?(v, eraserFixed)
        }
    }

    private func updateOpacity(at x: CGFloat) {
        let t = max(0, min(1, (x - sliderTrack.minX) / sliderTrack.width))
        let v = ((0.4 + 0.6 * Double(t)) * 100).rounded() / 100
        if abs(v - opacity) > 0.0001 {
            opacity = v
            needsDisplay = true
            onOpacity?(v)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let card = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 12, yRadius: 12)
        PanelUI.raised.setFill()
        card.fill()
        PanelUI.stroke.setStroke()
        let edge = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 12, yRadius: 12)
        edge.lineWidth = 0.75
        edge.stroke()

        let pad = PanelOptionsView.pad
        let labelFont = panelFont(12, .regular)
        // 智能线
        let smartOnRect = NSRect(x: pad, y: smartRow.minY, width: 80, height: smartRow.height)
        drawPanelText("智能线", in: smartOnRect, font: labelFont, color: PanelUI.text, alignment: .left)
        let sw = NSRect(x: width - pad - 24, y: smartRow.midY - 7, width: 24, height: 14)
        (smartOn ? PanelUI.blue : PanelUI.stroke).setFill()
        NSBezierPath(roundedRect: sw, xRadius: 7, yRadius: 7).fill()
        PanelUI.text.setFill()
        NSBezierPath(ovalIn: NSRect(x: sw.minX + (smartOn ? 12 : 2), y: sw.minY + 2, width: 10, height: 10)).fill()

        // 橡皮模式
        drawPanelText("橡皮模式", in: NSRect(x: pad, y: eraserRow.minY, width: 80, height: eraserRow.height),
                      font: labelFont, color: PanelUI.text, alignment: .left)
        let seg = eraserSwitchRect
        PanelUI.bgSolid.setFill()
        NSBezierPath(roundedRect: seg, xRadius: 7, yRadius: 7).fill()
        let half = (seg.width - 4) / 2
        let speedRect = NSRect(x: seg.minX + 2, y: seg.minY + 2, width: half, height: seg.height - 4)
        let fixedRect = NSRect(x: speedRect.maxX + 0, y: seg.minY + 2, width: half, height: seg.height - 4)
        let active = eraserFixed ? fixedRect : speedRect
        PanelUI.text.setFill()
        NSBezierPath(roundedRect: active, xRadius: 5, yRadius: 5).fill()
        drawPanelText("速度", in: speedRect, font: panelFont(11, eraserFixed ? .regular : .medium),
                      color: eraserFixed ? PanelUI.subtext : PanelUI.bgSolid)
        drawPanelText("固定", in: fixedRect, font: panelFont(11, eraserFixed ? .medium : .regular),
                      color: eraserFixed ? PanelUI.bgSolid : PanelUI.subtext)

        // 橡皮大小（速度模式：基础小圆；固定模式：固定直径）
        drawPanelText("橡皮大小", in: NSRect(x: pad, y: eraserSizeTitleY + 4, width: 120, height: 18),
                      font: labelFont, color: PanelUI.text, alignment: .left)
        drawPanelText("\(Int(activeEraserSize.rounded()))",
                      in: NSRect(x: width - pad - 52, y: eraserSizeTitleY + 4, width: 52, height: 18),
                      font: panelFont(12, .medium), color: PanelUI.subtext, alignment: .right)
        let szTrack = sizeSliderTrack
        PanelUI.stroke.setFill()
        NSBezierPath(roundedRect: szTrack, xRadius: 2, yRadius: 2).fill()
        let szT = max(0, min(1, (activeEraserSize - PanelOptionsView.eraserSizeMin) /
            (PanelOptionsView.eraserSizeMax - PanelOptionsView.eraserSizeMin)))
        let szFillW = szTrack.width * szT
        PanelUI.blue.setFill()
        NSBezierPath(roundedRect: NSRect(x: szTrack.minX, y: szTrack.minY, width: max(4, szFillW), height: szTrack.height),
                     xRadius: 2, yRadius: 2).fill()
        PanelUI.text.setFill()
        NSBezierPath(ovalIn: NSRect(x: szTrack.minX + szFillW - 6, y: szTrack.midY - 6, width: 12, height: 12)).fill()

        // 面板透明度
        let titleRect = NSRect(x: pad, y: opacityTitleY + 4, width: 120, height: 18)
        drawPanelText("面板透明度", in: titleRect, font: labelFont, color: PanelUI.text, alignment: .left)
        let pct = "\(Int((opacity * 100).rounded()))%"
        drawPanelText(pct, in: NSRect(x: width - pad - 48, y: opacityTitleY + 4, width: 48, height: 18),
                      font: panelFont(12, .medium), color: PanelUI.subtext, alignment: .right)
        let track = sliderTrack
        PanelUI.stroke.setFill()
        NSBezierPath(roundedRect: track, xRadius: 2, yRadius: 2).fill()
        let t = max(0, min(1, (opacity - 0.4) / 0.6))
        let fillW = track.width * CGFloat(t)
        PanelUI.blue.setFill()
        NSBezierPath(roundedRect: NSRect(x: track.minX, y: track.minY, width: max(4, fillW), height: track.height),
                     xRadius: 2, yRadius: 2).fill()
        let knob = NSRect(x: track.minX + fillW - 6, y: track.midY - 6, width: 12, height: 12)
        PanelUI.text.setFill()
        NSBezierPath(ovalIn: knob).fill()

        // 快捷操作（按住空格临时穿透 / Esc 关闭弹层与取消）
        PanelUI.stroke.setFill()
        NSBezierPath(rect: NSRect(x: pad, y: quickTitleY - 1, width: width - pad * 2, height: 0.5)).fill()
        drawPanelText("快捷操作", in: NSRect(x: pad, y: quickTitleY + 3, width: 140, height: 16),
                      font: panelFont(10.5, .semibold), color: PanelUI.subtext, alignment: .left)
        for (row, label, on) in [(spaceRow, "按住空格 临时穿透", spacePassOn),
                                 (escRow, "按 Esc 关闭弹层与取消", escOn)] {
            drawPanelText(label, in: NSRect(x: pad, y: row.minY, width: width - pad * 2 - 32, height: row.height),
                          font: panelFont(11.5, .regular), color: PanelUI.text, alignment: .left)
            let swr = NSRect(x: width - pad - 24, y: row.midY - 7, width: 24, height: 14)
            (on ? PanelUI.blue : PanelUI.stroke).setFill()
            NSBezierPath(roundedRect: swr, xRadius: 7, yRadius: 7).fill()
            PanelUI.text.setFill()
            NSBezierPath(ovalIn: NSRect(x: swr.minX + (on ? 12 : 2), y: swr.minY + 2, width: 10, height: 10)).fill()
        }

        if showHistoryClear {
            let sepY = escRow.maxY + 4
            PanelUI.stroke.setFill()
            NSBezierPath(rect: NSRect(x: pad, y: sepY, width: width - pad * 2, height: 0.5)).fill()
            // 历史画板
            let clockRect = NSRect(x: pad, y: historyRow.minY + 8, width: 18, height: 18)
            drawPanelSymbol("clock", in: clockRect, pointSize: 12, weight: .medium, color: PanelUI.subtext)
            drawPanelText("历史画板", in: NSRect(x: pad + 24, y: historyRow.minY, width: 140, height: historyRow.height),
                          font: labelFont, color: PanelUI.text, alignment: .left)
            // 清空标注
            if clearArmed {
                PanelUI.danger.withAlphaComponent(0.2).setFill()
                NSBezierPath(roundedRect: clearRow.insetBy(dx: 6, dy: 3), xRadius: 7, yRadius: 7).fill()
                drawPanelText("再点一次清空全部标注", in: clearRow, font: panelFont(12, .medium),
                              color: PanelUI.danger)
            } else {
                drawPanelText("清空标注", in: NSRect(x: pad, y: clearRow.minY, width: 200, height: clearRow.height),
                              font: labelFont, color: PanelUI.danger, alignment: .left)
            }
        }
    }
}

// MARK: - Toolbar panel view

class PanelView: NSView {
    weak var owner: AppDelegate?
    private var toolButtons: [Tool: ToolTileButton] = [:]
    private let toolOrder: [Tool] = [.pen, .highlighter, .laser, .music, .rect, .ellipse, .line, .dashedLine, .arrow, .triangle, .select]
    private var segmented: SegmentedControlView!
    private var hintLabel: HintLabelView!
    private var autostartSwitch: AutostartSwitchView!
    var aboutButton: PanelIconButton!
    private var hideBallButton: PanelIconButton!
    private var quitButton: PanelIconButton!
    private var brandLabel: NSTextField!

    private var swatchRow: SwatchRowView!
    /// Compatibility for callers that anchor the color popover on the swatch area.
    var swatch: NSView? { swatchRow }
    private var widthTitleLabel: NSTextField!
    private var widthDownButton: PanelChipButton!
    private var widthValueLabel: WidthValueView!
    private var widthUpButton: PanelChipButton!
    private var previewView: StrokePreviewView!
    private var laserTitleLabel: NSTextField!
    private var laserSegment: SegmentedControlView!
    private var musicLibraryButton: PanelChipButton!
    private var selPill: PillLabelView!
    private var selCopy: PanelChipButton!
    private var selCut: PanelChipButton!
    private var selGroup: PanelChipButton!
    private var selUngroup: PanelChipButton!
    private var selMore: PanelChipButton!
    private var selDelete: PanelChipButton!

    private var undoButton: PanelIconButton!
    private var redoButton: PanelIconButton!
    var historyButton: PanelIconButton!
    private var clearButton: PanelIconButton!
    private var exportButton: PanelChipButton!
    private var optionsButton: PanelIconButton!

    private var optionsWindow: FloatWindow?
    private var optionsView: PanelOptionsView?
    private var confirmBubble: ConfirmBubbleView!

    enum ArmedAction { case clear, deleteSelected, quit }
    var armedAction: ArmedAction?
    private let armAnim = FrameAnim()
    /// Linear 0…1 over the 3 s confirm window (drives the progress bar and pop-in).
    var armProgress: Double = 0

    private static let laserChoices: [Double] = [0.5, 0.9, 1.5]
    private let toolDefs: [(Tool, String, String)] = [
        (.pen, "自由", "pencil"),
        (.highlighter, "荧光", "highlighter"),
        (.laser, "激光", "smallcircle.filled.circle"),
        (.music, "音符", "music.note"),
        (.rect, "矩形", "rectangle"),
        (.ellipse, "圆", "circle"),
        (.line, "直线", "line.diagonal"),
        (.dashedLine, "虚线", ""),
        (.arrow, "箭头", "arrow.up.right"),
        (.triangle, "三角", "triangle"),
        (.select, "选择", "cursorarrow"),
    ]

    /// Top-down layout coordinates are used while building; frames are flipped
    /// into this view's bottom-up coordinate space by `setTop`.
    private(set) var designWidth: CGFloat = PanelMetrics.fullW
    private var tier: Int = 2
    private var railSepRects: [NSRect] = []
    private var contextDividerRects: [NSRect] = []
    private var rowDividerRects: [NSRect] = []
    private var brandDotRect: NSRect = .zero

    init(owner: AppDelegate, frame: NSRect) { self.owner = owner; super.init(frame: frame) }
    required init?(coder: NSCoder) { fatalError() }

    private func makeLabel(_ s: String, font: NSFont, color: NSColor, alignment: NSTextAlignment = .left) -> NSTextField {
        let l = NSTextField(labelWithString: s)
        l.font = font
        l.textColor = color
        l.alignment = alignment
        l.lineBreakMode = .byTruncatingTail
        l.isSelectable = false
        l.isEditable = false
        l.isBordered = false
        l.drawsBackground = false
        addSubview(l)
        return l
    }

    private func setTop(_ v: NSView, x: CGFloat, y: CGFloat, w: CGFloat, h: CGFloat) {
        v.frame = NSRect(x: x, y: bounds.height - y - h, width: max(1, w), height: max(1, h))
    }

    private func topRect(x: CGFloat, y: CGFloat, w: CGFloat, h: CGFloat) -> NSRect {
        NSRect(x: x, y: bounds.height - y - h, width: w, height: h)
    }

    func build() {
        wantsLayer = true
        layer?.backgroundColor = PanelUI.bg.cgColor
        layer?.cornerRadius = PanelUI.radiusPanel
        layer?.masksToBounds = false
        layer?.shadowColor = NSColor.black.cgColor
        layer?.shadowOpacity = 0.30
        layer?.shadowRadius = 12
        layer?.shadowOffset = CGSize(width: 0, height: -4)

        // Top bar
        brandLabel = makeLabel("屏幕绘制", font: panelFont(13, .medium), color: PanelUI.text)
        addSubview(brandLabel)

        segmented = SegmentedControlView(titles: ["绘制", "穿透"], itemWidth: 50, fontSize: 13)
        segmented.onSelect = { [weak self] i in
            guard let o = self?.owner else { return }
            if i == 0 { o.setDraw() } else { o.setPass() }
        }
        addSubview(segmented)

        hintLabel = HintLabelView()
        addSubview(hintLabel)

        autostartSwitch = AutostartSwitchView()
        autostartSwitch.onClick = { [weak self] in self?.owner?.toggleAutostart() }
        addSubview(autostartSwitch)

        aboutButton = PanelIconButton(symbol: "info.circle", fallback: "i", tooltip: "版本信息、关于作者、检查更新")
        aboutButton.onClick = { [weak self] in self?.owner?.toggleAbout() }
        addSubview(aboutButton)

        hideBallButton = PanelIconButton(symbol: "eye", fallback: "◉", tooltip: "隐藏悬浮球")
        hideBallButton.onClick = { [weak self] in self?.owner?.toggleBall() }
        addSubview(hideBallButton)

        quitButton = PanelIconButton(symbol: "rectangle.portrait.and.arrow.right", fallback: "×", tooltip: "退出屏幕绘制")
        quitButton.symbolSize = 14
        quitButton.onClick = { [weak self] in self?.quitTapped() }
        addSubview(quitButton)

        // Tool rail
        for (tool, title, symbol) in toolDefs {
            let b = ToolTileButton(tool: tool, title: title, symbol: symbol)
            b.onClick = { [weak self] in
                guard let self = self, let owner = self.owner else { return }
                self.disarm()
                owner.chooseTool(tool)
            }
            addSubview(b)
            toolButtons[tool] = b
        }

        // Context bar: swatches + per-tool properties
        swatchRow = SwatchRowView()
        swatchRow.onPick = { [weak self] i in
            self?.disarm()
            self?.owner?.selectColor(i)
        }
        addSubview(swatchRow)

        widthTitleLabel = makeLabel("粗细", font: panelFont(12), color: PanelUI.subtext, alignment: .left)

        widthDownButton = PanelChipButton(title: "−", style: .ghost, fontSize: 15)
        widthDownButton.tipText = "减小粗细"
        widthDownButton.onClick = { [weak self] in
            self?.disarm()
            self?.owner?.widthDown()
        }
        widthDownButton.holdRepeat = { [weak self] in self?.owner?.widthDown() }
        addSubview(widthDownButton)

        widthValueLabel = WidthValueView()
        widthValueLabel.isEnabled = false
        addSubview(widthValueLabel)

        widthUpButton = PanelChipButton(title: "+", style: .ghost, fontSize: 15)
        widthUpButton.tipText = "增大粗细"
        widthUpButton.onClick = { [weak self] in
            self?.disarm()
            self?.owner?.widthUp()
        }
        widthUpButton.holdRepeat = { [weak self] in self?.owner?.widthUp() }
        addSubview(widthUpButton)

        previewView = StrokePreviewView()
        previewView.tipText = "当前笔触预览"
        addSubview(previewView)

        laserTitleLabel = makeLabel("淡出", font: panelFont(12), color: PanelUI.subtext, alignment: .left)
        laserSegment = SegmentedControlView(titles: ["0.5s", "0.9s", "1.5s"], itemWidth: 36, fontSize: 12, padding: 2, gap: 2)
        laserSegment.tipText = "激光笔淡出时长"
        laserSegment.onSelect = { [weak self] i in
            guard let self = self, let o = self.owner else { return }
            self.disarm()
            o.setLaserLife(PanelView.laserChoices[max(0, min(PanelView.laserChoices.count - 1, i))])
        }
        addSubview(laserSegment)

        musicLibraryButton = PanelChipButton(title: "音符库 · \(musicSymbolDefs.count)", symbol: "clock", style: .normal, fontSize: 12)
        musicLibraryButton.tipText = "显示 / 置顶音符库（34 个符号）"
        musicLibraryButton.onClick = { [weak self] in
            self?.disarm()
            self?.owner?.bringMusicPaletteToFront()
        }
        addSubview(musicLibraryButton)

        selPill = PillLabelView()
        addSubview(selPill)

        selCopy = makeChip("复制") { [weak self] in self?.owner?.copySelection() }
        selCut = makeChip("剪切") { [weak self] in self?.owner?.cutSelection() }
        selGroup = makeChip("组合") { [weak self] in self?.owner?.groupSelection() }
        selUngroup = makeChip("拆分") { [weak self] in self?.owner?.ungroupSelection() }
        selMore = makeChip("更多 ▾") { [weak self] in self?.showSelectionMenu() }
        selDelete = PanelChipButton(title: "删除", style: .danger, fontSize: 12)
        selDelete.tipText = "删除所选"
        selDelete.onClick = { [weak self] in self?.deleteTapped() }
        addSubview(selDelete)

        // Global actions
        undoButton = makeIconAction(symbol: "arrow.uturn.backward", fallback: "↶", tooltip: "撤销 (⌘Z)") { [weak self] in self?.owner?.undo() }
        redoButton = makeIconAction(symbol: "arrow.uturn.forward", fallback: "↷", tooltip: "重做 (⇧⌘Z)") { [weak self] in self?.owner?.redo() }
        historyButton = makeIconAction(symbol: "clock", fallback: "◷", tooltip: "历史画板") { [weak self] in self?.owner?.toggleHistoryPopover() }
        // 清空走二次确认，不能在点击前被通用包装的 disarm() 清掉待确认状态，
        // 否则每次点击都只是重新进入待确认，clearAll() 永远不执行。
        clearButton = PanelIconButton(symbol: "trash", fallback: "⌫", tooltip: "清空全部标注")
        clearButton.onClick = { [weak self] in self?.clearTapped() }
        addSubview(clearButton)
        exportButton = PanelChipButton(title: "导出", symbol: "arrow.down.to.line.compact", style: .primary, fontSize: 12)
        exportButton.tipText = "导出透明背景 PNG"
        exportButton.onClick = { [weak self] in
            self?.disarm()
            self?.owner?.exportPNG()
        }
        addSubview(exportButton)
        optionsButton = makeIconAction(symbol: "ellipsis", fallback: "⋯", tooltip: "面板设置：智能线 / 橡皮模式 / 橡皮大小 / 面板透明度") { [weak self] in self?.toggleOptions() }

        // Topmost transparent overlay for the destructive-action confirm bubble.
        confirmBubble = ConfirmBubbleView(frame: bounds)
        confirmBubble.autoresizingMask = [.width, .height]
        confirmBubble.isHidden = true
        addSubview(confirmBubble)

        relayout(width: PanelMetrics.fullW)
        refresh()
    }

    private func makeChip(_ title: String, _ action: @escaping () -> Void) -> PanelChipButton {
        let b = PanelChipButton(title: title, style: .normal, fontSize: 12)
        b.tipText = title
        b.onClick = { [weak self] in
            self?.disarm()
            action()
        }
        addSubview(b)
        return b
    }

    private func makeIconAction(symbol: String, fallback: String, tooltip: String, _ action: @escaping () -> Void) -> PanelIconButton {
        let b = PanelIconButton(symbol: symbol, fallback: fallback, tooltip: tooltip)
        b.onClick = { [weak self] in
            self?.disarm()
            action()
        }
        addSubview(b)
        return b
    }

    // MARK: Confirm (secondary click) for destructive actions

    private func targetView(for a: ArmedAction) -> PanelHoverView? {
        switch a {
        case .clear: return clearButton
        case .deleteSelected: return selDelete
        case .quit: return quitButton
        }
    }

    private func bubbleText(for a: ArmedAction) -> String {
        switch a {
        case .clear: return "再点一次清空全部标注"
        case .deleteSelected: return "再点一次删除所选"
        case .quit: return "再点一次退出屏幕绘制"
        }
    }

    private func arm(_ a: ArmedAction) {
        armedAction = a
        armProgress = 0
        if reduceMotionOn() {
            armAnim.cancel()
            DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) { [weak self] in
                guard let self = self, self.armedAction == a else { return }
                self.disarm()
            }
        } else {
            armAnim.run(duration: 3.0) { [weak self] p in
                guard let self = self else { return }
                if p >= 1 {
                    self.armedAction = nil
                    self.armProgress = 0
                    self.updateArmedVisuals()
                } else {
                    self.armProgress = p
                }
                self.needsDisplay = true
                self.syncConfirmBubble()
            }
        }
        updateArmedVisuals()
        needsDisplay = true
        syncConfirmBubble()
    }

    private func disarm() {
        guard armedAction != nil || armAnim.running else { return }
        armedAction = nil
        armProgress = 0
        armAnim.cancel()
        updateArmedVisuals()
        needsDisplay = true
        syncConfirmBubble()
    }

    func updateArmedVisuals() {
        clearButton?.isArmed = armedAction == .clear
        selDelete?.isArmed = armedAction == .deleteSelected
        quitButton?.isArmed = armedAction == .quit
    }

    /// Keep the topmost confirm bubble in sync with the armed action, target frame and countdown.
    func syncConfirmBubble() {
        guard let b = confirmBubble else { return }
        if let a = armedAction, let target = targetView(for: a), !target.isHidden, target.superview != nil {
            let tf = target.frame
            b.targetInTop = NSRect(x: tf.minX, y: bounds.height - tf.maxY, width: tf.width, height: tf.height)
            b.text = bubbleText(for: a)
            b.progress = armProgress
            b.isHidden = false
        } else {
            b.isHidden = true
        }
        b.needsDisplay = true
    }

    private func clearTapped() {
        if armedAction == .clear {
            disarm()
            owner?.clearAll()
        } else {
            arm(.clear)
        }
    }

    private func deleteTapped() {
        guard let o = owner, o.tool == .select, !o.selectedIndices.isEmpty else { return }
        if armedAction == .deleteSelected {
            disarm()
            o.deleteSelected()
        } else {
            arm(.deleteSelected)
        }
    }

    private func quitTapped() {
        if armedAction == .quit {
            disarm()
            owner?.quitApp()
        } else {
            arm(.quit)
        }
    }

    // MARK: Selection "更多" menu

    private func showSelectionMenu() {
        guard let o = owner else { return }
        let menu = NSMenu()
        menu.autoenablesItems = false
        let sel = o.selectedIndices
        let hasSel = !sel.isEmpty
        let canGroup = sel.count >= 2
        let canUngroup = hasSel && o.hasGroupedSelection
        func add(_ title: String, _ action: Selector, enabled: Bool) {
            let it = NSMenuItem(title: title, action: action, keyEquivalent: "")
            it.target = o
            it.isEnabled = enabled
            menu.addItem(it)
        }
        let editable = o.mode == .draw
        add("取消选择", #selector(AppDelegate.cancelSelection), enabled: hasSel)
        menu.addItem(.separator())
        add("剪切", #selector(AppDelegate.cutSelection), enabled: editable && hasSel)
        add("组合", #selector(AppDelegate.groupSelection), enabled: editable && canGroup)
        add("拆分", #selector(AppDelegate.ungroupSelection), enabled: editable && canUngroup)
        menu.addItem(.separator())
        add("旋转 −45°", #selector(AppDelegate.rotateLeft45), enabled: editable && hasSel)
        add("旋转 +45°", #selector(AppDelegate.rotateRight45), enabled: editable && hasSel)
        add("旋转 90°", #selector(AppDelegate.rotate90), enabled: editable && hasSel)
        add("左右翻转", #selector(AppDelegate.flipH), enabled: editable && hasSel)
        add("上下翻转", #selector(AppDelegate.flipV), enabled: editable && hasSel)
        disarm()
        menu.popUp(positioning: nil, at: NSPoint(x: selMore.bounds.minX, y: selMore.bounds.maxY + 4), in: selMore)
    }

    // MARK: Options popover

    private func ensureOptionsWindow() -> (FloatWindow, PanelOptionsView) {
        if let w = optionsWindow, let v = optionsView { return (w, v) }
        let v = PanelOptionsView(frame: NSRect(x: 0, y: 0, width: 252, height: 160))
        v.onSmart = { [weak self] in self?.owner?.toggleSmart() }
        v.onEraserMode = { [weak self] fixed in
            guard let o = self?.owner else { return }
            if o.eraserFixedMode != fixed { o.toggleEraserMode() }
        }
        v.onEraserSize = { [weak self] value, fixed in
            self?.owner?.setEraserSize(value, fixed: fixed)
        }
        v.onToggleSpacePass = { [weak self] in self?.owner?.toggleSpacePassShortcut() }
        v.onToggleEsc = { [weak self] in self?.owner?.toggleEscShortcut() }
        v.onOpacity = { [weak self] val in
            guard let o = self?.owner else { return }
            if abs(o.panelOpacity - val) > 0.001 {
                o.panelOpacity = val
                self?.syncOptionsFromOwner()
            }
        }
        v.onHistory = { [weak self] in
            self?.hideOptions()
            self?.owner?.toggleHistoryPopover()
        }
        v.onClear = { [weak self] in
            self?.hideOptions()
            self?.owner?.clearAll()
        }
        let w = FloatWindow(contentRect: NSRect(x: 0, y: 0, width: 252, height: 160),
                            styleMask: [.borderless], backing: .buffered, defer: false)
        w.isOpaque = false
        w.backgroundColor = .clear
        w.hasShadow = false
        w.level = floatLevel
        w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        w.contentView = v
        optionsWindow = w
        optionsView = v
        return (w, v)
    }

    private func syncOptionsFromOwner() {
        guard let o = owner, let v = optionsView else { return }
        v.configure(smartOn: o.smartStraighten, eraserFixed: o.eraserFixedMode,
                    eraserSpeedSize: o.eraserBaseSize, eraserFixedSize: o.eraserFixedSize,
                    spacePassOn: o.spacePassShortcut, escOn: o.escShortcut,
                    opacity: o.panelOpacity, showHistoryClear: tier == 0)
    }

    var optionsVisible: Bool { optionsWindow?.isVisible == true }

    func toggleOptions() {
        if optionsVisible { hideOptions() } else { showOptions() }
    }

    private func showOptions() {
        guard let o = owner, let win = window else { return }
        let (w, v) = ensureOptionsWindow()
        v.configure(smartOn: o.smartStraighten, eraserFixed: o.eraserFixedMode,
                    eraserSpeedSize: o.eraserBaseSize, eraserFixedSize: o.eraserFixedSize,
                    spacePassOn: o.spacePassShortcut, escOn: o.escShortcut,
                    opacity: o.panelOpacity, showHistoryClear: tier == 0)
        let h = v.preferredHeight
        let panelFrame = win.frame
        let screen = win.screen ?? NSScreen.main
        let vf = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        var x = panelFrame.maxX - 252 - 10
        x = max(vf.minX + 8, min(x, vf.maxX - 252 - 8))
        var y = panelFrame.maxY + 8
        if y + h > vf.maxY - 8 { y = panelFrame.minY - h - 8 }
        if y < vf.minY + 8 { y = min(vf.maxY - h - 8, panelFrame.maxY + 8) }
        w.setFrame(NSRect(x: x, y: y, width: 252, height: h), display: true)
        w.alphaValue = CGFloat(max(0.82, min(1.0, o.panelOpacity)))
        w.orderFrontRegardless()
        v.needsDisplay = true
    }

    func hideOptions() {
        guard optionsVisible else { return }
        optionsWindow?.orderOut(nil)
    }

    /// Esc：取消正在等待二次确认的清空/删除/退出，返回是否确实取消了什么。
    func cancelArmedAction() -> Bool {
        guard armedAction != nil else { return false }
        disarm()
        return true
    }

    func optionsContains(screenPoint p: NSPoint) -> Bool {
        guard optionsVisible, let w = optionsWindow else { return false }
        if w.frame.contains(p) { return true }
        if let ov = optionsView, let win = ov.window {
            let r = win.convertToScreen(ov.convert(ov.bounds, to: nil))
            if r.contains(p) { return true }
        }
        return false
    }

    func optionsTriggerContains(screenPoint p: NSPoint) -> Bool {
        guard let w = window, let b = optionsButton else { return false }
        return w.convertToScreen(b.convert(b.bounds, to: nil)).contains(p)
    }

    // MARK: Refresh

    private func hintText(for o: AppDelegate) -> String {
        if o.tempPassing { return "松开空格回到绘制" }
        if o.mode == .pass { return "穿透中 · 点击直达下层" }
        switch o.tool {
        case .pen: return "左键画 · 右键拖擦 · ⌥D 切穿透"
        case .highlighter: return "半透明宽笔迹 · 右键拖擦"
        case .laser: return "松手后开始淡出 · 右键拖擦"
        case .music: return "点一下放音符 · \(musicSymbolDefs.count) 个符号可选"
        case .select:
            let sel = o.selectedIndices
            if sel.isEmpty { return "拖动框选 · 拖手柄缩放与旋转" }
            if sel.count > 1 { return "已选 \(sel.count) 项 · 拖动整体移动/缩放" }
            return "拖角点缩放 · 上方圆点旋转"
        default: return "按住拖拽绘制 · 右键拖擦"
        }
    }

    func refresh() {
        guard let o = owner else { return }
        PanelTooltip.shared.hide()
        disarm()
        segmented.setSelected(o.mode == .draw ? 0 : 1)
        hintLabel.setText(hintText(for: o))
        let autoOn = isAutostartEnabled()
        autostartSwitch.isOn = autoOn
        autostartSwitch.tipText = autoOn ? "开机自启：已开启（点击关闭）" : "开机自启：未开启（点击开启）"
        aboutButton.badge = o.updateBadge != nil
        hideBallButton.symbolName = o.isBallVisible ? "eye.slash" : "eye"
        hideBallButton.tipText = o.isBallVisible ? "隐藏悬浮球" : "显示悬浮球"
        for (t, b) in toolButtons { b.selected = (t == o.tool) }
        let currentColor = o.color.uppercased()
        swatchRow.selectedIndex = palette.firstIndex(where: { $0.uppercased() == currentColor })
        widthValueLabel.setText(String(Int(o.width.rounded())))
        previewView.update(colorHex: o.color, width: o.width, isHighlighter: o.tool == .highlighter)
        let li = PanelView.laserChoices.firstIndex(where: { abs($0 - o.laserLife) < 0.005 })
        laserSegment.setSelected(li ?? -1)

        let editing = o.tool == .select
        let sel = o.selectedIndices
        let hasSel = editing && !sel.isEmpty
        selPill.text = "已选 \(sel.count) 项"
        selPill.isEnabled = editing
        selCopy.isEnabled = hasSel
        selCut.isEnabled = hasSel
        selGroup.isEnabled = hasSel && sel.count >= 2
        selUngroup.isEnabled = hasSel && o.hasGroupedSelection
        selMore.isEnabled = hasSel
        selDelete.isEnabled = hasSel

        undoButton.isEnabled = o.canUndo
        redoButton.isEnabled = o.canRedo
        historyButton.isEnabled = true
        clearButton.isEnabled = true
        exportButton.isEnabled = true

        applyToolVisibility()
        relayoutSubviews()
        syncOptionsFromOwner()
    }

    private func applyToolVisibility() {
        guard let o = owner else { return }
        let t = o.tool
        let isSelect = t == .select
        let isLaser = t == .laser
        let isMusic = t == .music
        let colorProps = !isSelect && !isLaser && !isMusic
        swatchRow.isHidden = isSelect
        widthTitleLabel.isHidden = !colorProps
        widthDownButton.isHidden = !colorProps
        widthValueLabel.isHidden = !colorProps
        widthUpButton.isHidden = !colorProps
        previewView.isHidden = !colorProps
        laserTitleLabel.isHidden = !isLaser
        laserSegment.isHidden = !isLaser
        musicLibraryButton.isHidden = !isMusic
        selPill.isHidden = !isSelect
        selCopy.isHidden = !isSelect
        selCut.isHidden = !isSelect || hiddenSelectChips.contains(.cut)
        selGroup.isHidden = !isSelect || hiddenSelectChips.contains(.group)
        selUngroup.isHidden = !isSelect || hiddenSelectChips.contains(.ungroup)
        selMore.isHidden = !isSelect
        selDelete.isHidden = !isSelect
    }

    private enum SelChipKind { case cut, group, ungroup }
    private var hiddenSelectChips: Set<SelChipKind> = []

    // MARK: Layout

    func relayout(width rawWidth: CGFloat) {
        let W = max(PanelMetrics.minW, min(rawWidth, PanelMetrics.fullW))
        designWidth = W
        tier = W >= PanelMetrics.compactW ? 2 : (W >= PanelMetrics.midW ? 1 : 0)
        layerAnchorUpdate(W)
        applyToolVisibility()
        relayoutSubviews()
        needsDisplay = true
    }

    private func layerAnchorUpdate(_ W: CGFloat) {
        if let layer = self.layer {
            let w = max(bounds.width, 1), h = max(bounds.height, 1)
            let anchorX = w + 30
            layer.anchorPoint = CGPoint(x: anchorX / w, y: 0.5)
            layer.position = CGPoint(x: anchorX, y: h / 2)
        }
    }

    private func relayoutSubviews() {
        guard let o = owner, brandLabel != nil else { return }
        let W = designWidth
        let H = bounds.height
        confirmBubble?.frame = bounds
        if let b = confirmBubble, b.superview === self {
            // Keep the bubble above every other child after any subview add/relayout.
            addSubview(b, positioned: .above, relativeTo: nil)
        }
        let leftPad: CGFloat = 10
        let rightPad: CGFloat = 10

        // Top row (top-down y 8..42, centre 25)
        let centerY: CGFloat = 25
        let brandW = ceil(panelTextWidth("屏幕绘制", font: panelFont(13, .medium))) + 16
        setTop(brandLabel, x: leftPad + 14, y: centerY - 9, w: brandW, h: 18)
        brandDotRect = NSRect(x: leftPad, y: H - centerY - 4, width: 8, height: 8)

        let segW = segmented.totalWidth
        setTop(segmented, x: leftPad + 14 + brandW + 10, y: centerY - 15, w: segW, h: 30)

        // Right-hand group: auto-start switch + 3 icon buttons.
        var rx = W - rightPad
        setTop(quitButton, x: rx - 32, y: centerY - 16, w: 32, h: 32); rx -= 32 + 2
        setTop(hideBallButton, x: rx - 32, y: centerY - 16, w: 32, h: 32); rx -= 32 + 2
        setTop(aboutButton, x: rx - 32, y: centerY - 16, w: 32, h: 32); rx -= 32 + 2
        let swW = AutostartSwitchView.preferredWidth
        setTop(autostartSwitch, x: rx - swW, y: centerY - 16, w: swW, h: 32); rx -= swW

        // Hint sits between the mode switch and the right-hand group.
        let hintX = leftPad + 14 + brandW + 10 + segW + 8
        let hintRight = rx - 8
        let hintW = max(0, hintRight - hintX)
        hintLabel.isHidden = !(tier == 2 && hintW >= 40)
        setTop(hintLabel, x: hintX, y: centerY - 9, w: max(1, hintW), h: 18)

        // Tool rail (top-down y 56..102)
        rowDividerRects = [
            topRect(x: leftPad, y: 49, w: W - leftPad - rightPad, h: 0.5),
            topRect(x: leftPad, y: 109, w: W - leftPad - rightPad, h: 0.5),
        ]
        let railTop: CGFloat = 56
        let tileH: CGFloat = tier == 0 ? 44 : 46
        let tileY = railTop + (46 - tileH) / 2
        let gap: CGFloat = tier == 0 ? 2 : 4
        let sepMargin: CGFloat = tier == 0 ? 1.5 : 3
        let sepTotal: CGFloat = 2 * (0.5 + sepMargin * 2)
        let availW = W - leftPad - rightPad
        let tileW = max(40, min(46, floor((availW - gap * 10 - sepTotal) / 11)))
        railSepRects = []
        var cx = leftPad
        for (i, tool) in toolOrder.enumerated() {
            if i == 4 || i == 10 {
                let sx = cx + sepMargin
                railSepRects.append(topRect(x: sx, y: 67, w: 0.5, h: 24))
                cx = sx + 0.5 + sepMargin
            }
            if let b = toolButtons[tool] {
                setTop(b, x: cx, y: tileY, w: tileW, h: tileH)
            }
            cx += tileW + (i == toolOrder.count - 1 ? 0 : gap)
        }
        // Centre the rail when rounding left a little slack, keeping left alignment near the edge.
        let railW = cx - leftPad
        let slack = max(0, availW - railW)
        if slack > 0 {
            let shift = min(slack / 2, 6)
            for b in toolButtons.values { b.frame.origin.x += shift }
            for i in railSepRects.indices { railSepRects[i].origin.x += shift }
        }

        // Actions (fixed on the right of the context bar; top-down 30-tall chips at y=118)
        let chipY: CGFloat = 118
        let iconY: CGFloat = 117
        var ar = W - rightPad
        setTop(optionsButton, x: ar - 32, y: iconY, w: 32, h: 32); ar -= 32 + 2
        let exportW = PanelChipButton.width(for: "导出", symbol: "arrow.down.to.line.compact", fontSize: 12, style: .primary)
        setTop(exportButton, x: ar - exportW, y: chipY, w: exportW, h: 30); ar -= exportW
        contextDividerRects = []
        let showHistoryClear = tier >= 1
        historyButton.isHidden = !showHistoryClear
        clearButton.isHidden = !showHistoryClear
        ar -= 2
        contextDividerRects.append(topRect(x: ar - 0.5, y: 124, w: 0.5, h: 18)); ar -= 0.5 + 2
        if showHistoryClear {
            setTop(clearButton, x: ar - 32, y: iconY, w: 32, h: 32); ar -= 32
            setTop(historyButton, x: ar - 32, y: iconY, w: 32, h: 32); ar -= 32
            ar -= 2
            contextDividerRects.append(topRect(x: ar - 0.5, y: 124, w: 0.5, h: 18)); ar -= 0.5 + 2
        }
        setTop(redoButton, x: ar - 32, y: iconY, w: 32, h: 32); ar -= 32
        setTop(undoButton, x: ar - 32, y: iconY, w: 32, h: 32); ar -= 32
        let leftLimit = ar - 6   // rightmost allowed x for context properties

        // Context properties (left side) for the active tool
        let t = o.tool
        if t == .select {
            layoutSelection(maxX: leftLimit)
        } else if t == .laser {
            layoutLaser(maxX: leftLimit)
        } else if t == .music {
            layoutMusic(maxX: leftLimit)
        } else {
            layoutPaint(maxX: leftLimit)
        }
        syncConfirmBubble()
    }

    private func addContextDivider(at x: CGFloat) {
        contextDividerRects.append(topRect(x: x, y: 124, w: 0.5, h: 18))
    }

    private func layoutPaint(maxX: CGFloat) {
        var x = 10.0
        let swW = CGFloat(SwatchRowView.count) * SwatchRowView.cell
        setTop(swatchRow, x: x, y: 118, w: swW, h: 30)
        x += swW
        // divider (3 + 0.5 + 3)
        addContextDivider(at: x + 3)
        x += 3 + 0.5 + 3

        let valueW: CGFloat = 26
        let titleW: CGFloat = 34
        let stepperW: CGFloat = 24 + valueW + 24
        let previewW: CGFloat = 34
        func propsWidth(showTitle: Bool) -> CGFloat {
            (showTitle ? titleW : 0) + stepperW + previewW
        }
        var showTitle = tier == 2
        var showPreview = true
        if x + propsWidth(showTitle: showTitle) > maxX { showTitle = false }
        if x + propsWidth(showTitle: showTitle) > maxX { showPreview = false }
        widthTitleLabel.isHidden = !showTitle
        previewView.isHidden = !showPreview
        if showTitle {
            setTop(widthTitleLabel, x: x, y: 124, w: titleW, h: 18)
            x += titleW
        }
        setTop(widthDownButton, x: x, y: 119, w: 24, h: 28); x += 24
        setTop(widthValueLabel, x: x, y: 124, w: valueW, h: 18); x += valueW
        setTop(widthUpButton, x: x, y: 119, w: 24, h: 28); x += 24
        if showPreview {
            setTop(previewView, x: x, y: 118, w: previewW, h: 30); x += previewW
        }
    }

    private func layoutLaser(maxX: CGFloat) {
        var x = 10.0
        let swW = CGFloat(SwatchRowView.count) * SwatchRowView.cell
        setTop(swatchRow, x: x, y: 118, w: swW, h: 30)
        x += swW
        addContextDivider(at: x + 3)
        x += 3 + 0.5 + 3
        let itemW: CGFloat = tier == 2 ? 36 : (tier == 1 ? 34 : 32)
        laserSegment.itemWidth = itemW
        let segW = laserSegment.totalWidth
        let laserTitleW: CGFloat = 34
        let showTitle = tier == 2 && x + laserTitleW + 4 + segW <= maxX
        laserTitleLabel.isHidden = !showTitle
        if showTitle {
            setTop(laserTitleLabel, x: x, y: 124, w: laserTitleW, h: 18)
            x += laserTitleW + 4
        }
        let finalSegW = max(segW, laserSegment.totalWidth)
        setTop(laserSegment, x: x, y: 120, w: finalSegW, h: 26)
    }

    private func layoutMusic(maxX: CGFloat) {
        var x = 10.0
        let swW = CGFloat(SwatchRowView.count) * SwatchRowView.cell
        setTop(swatchRow, x: x, y: 118, w: swW, h: 30)
        x += swW
        addContextDivider(at: x + 3)
        x += 3 + 0.5 + 3
        let title = "音符库 · \(musicSymbolDefs.count)"
        let w = PanelChipButton.width(for: title, symbol: "clock", fontSize: 12, style: .normal)
        let avail = max(60, maxX - x)
        setTop(musicLibraryButton, x: x, y: 118, w: min(w, avail), h: 30)
    }

    private func layoutSelection(maxX: CGFloat) {
        guard let o = owner else { return }
        let pillText = selPill.text
        let pillW = PillLabelView.width(for: pillText, fontSize: 12)
        let gap: CGFloat = 6
        let copyW = PanelChipButton.width(for: "复制", fontSize: 12)
        let cutW = PanelChipButton.width(for: "剪切", fontSize: 12)
        let groupW = PanelChipButton.width(for: "组合", fontSize: 12)
        let ungroupW = PanelChipButton.width(for: "拆分", fontSize: 12)
        let moreW = PanelChipButton.width(for: "更多 ▾", fontSize: 12)
        let deleteW = PanelChipButton.width(for: "删除", fontSize: 12)

        var hidden = Set<SelChipKind>()
        if tier <= 1 {
            hidden.insert(.cut)
            hidden.insert(.ungroup)
            if tier == 0 { hidden.insert(.group) }
        }
        func total(_ h: Set<SelChipKind>) -> CGFloat {
            var w = pillW + gap + copyW + gap
            if !h.contains(.cut) { w += cutW + gap }
            if !h.contains(.group) { w += groupW + gap }
            if !h.contains(.ungroup) { w += ungroupW + gap }
            w += moreW + gap + deleteW
            return w
        }
        let avail = max(0, maxX - 10)
        if total(hidden) > avail { hidden.insert(.cut) }
        if total(hidden) > avail { hidden.insert(.ungroup) }
        if total(hidden) > avail { hidden.insert(.group) }
        hiddenSelectChips = hidden
        selCut.isHidden = hidden.contains(.cut) || o.tool != .select
        selUngroup.isHidden = hidden.contains(.ungroup) || o.tool != .select
        selGroup.isHidden = hidden.contains(.group) || o.tool != .select
        if !o.hasGroupedSelection { selUngroup.isEnabled = false }

        var x: CGFloat = 10
        setTop(selPill, x: x, y: 120, w: pillW, h: 26); x += pillW + gap
        setTop(selCopy, x: x, y: 118, w: copyW, h: 30); x += copyW + gap
        if !hidden.contains(.cut) { setTop(selCut, x: x, y: 118, w: cutW, h: 30); x += cutW + gap }
        if !hidden.contains(.group) { setTop(selGroup, x: x, y: 118, w: groupW, h: 30); x += groupW + gap }
        if !hidden.contains(.ungroup) { setTop(selUngroup, x: x, y: 118, w: ungroupW, h: 30); x += ungroupW + gap }
        setTop(selMore, x: x, y: 118, w: moreW, h: 30); x += moreW + gap
        setTop(selDelete, x: x, y: 118, w: deleteW, h: 30)
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        // Brand dot
        PanelUI.red.setFill()
        NSBezierPath(ovalIn: brandDotRect).fill()
        // Row dividers
        PanelUI.stroke.setFill()
        for r in rowDividerRects { NSBezierPath(rect: r).fill() }
        // Tool group separators
        for r in railSepRects { NSBezierPath(rect: r).fill() }
        // Context bar dividers
        for r in contextDividerRects { NSBezierPath(rect: r).fill() }
        // The destructive-action confirm bubble lives in `confirmBubble`, a topmost child
        // overlay, so it is not painted here (tiles would otherwise cover it).
    }
}

// MARK: - About & updates

let appRepoSlug = "780566922/screen-draw"
let appReleasesPageURL = "https://github.com/780566922/screen-draw/releases"
let appBilibiliURL = "https://space.bilibili.com/65320474"
let appRepoURL = "https://github.com/780566922/screen-draw"
let appDrumscoreURL = "https://github.com/780566922/dawei-drumscore"

var appVersionString: String {
    (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "1.2.5"
}
var appBuildString: String {
    (Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String) ?? "19"
}

// MARK: - Launch at login (LaunchAgent)

let autostartAgentLabel = "com.youwei.screendraw.autostart"

func autostartPlistURL(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
    home.appendingPathComponent("Library/LaunchAgents/\(autostartAgentLabel).plist")
}

func autostartPlistObject(bundlePath: String) -> [String: Any] {
    ["Label": autostartAgentLabel,
     "ProgramArguments": ["/usr/bin/open", "-g", bundlePath],
     "RunAtLoad": true]
}

func isAutostartEnabled(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> Bool {
    FileManager.default.fileExists(atPath: autostartPlistURL(home: home).path)
}

@discardableResult
func setAutostart(_ enabled: Bool, bundlePath: String = Bundle.main.bundlePath,
                  home: URL = FileManager.default.homeDirectoryForCurrentUser,
                  fileManager: FileManager = .default) -> Bool {
    let url = autostartPlistURL(home: home)
    do {
        if enabled {
            try fileManager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = try PropertyListSerialization.data(fromPropertyList: autostartPlistObject(bundlePath: bundlePath),
                                                          format: .xml, options: 0)
            try data.write(to: url, options: .atomic)
        } else if fileManager.fileExists(atPath: url.path) {
            try fileManager.removeItem(at: url)
        }
        return true
    } catch {
        return false
    }
}

/// Keep the LaunchAgent pointing at the current app location (after moving or updating the bundle).
func syncAutostartPathIfEnabled(bundlePath: String = Bundle.main.bundlePath,
                                home: URL = FileManager.default.homeDirectoryForCurrentUser) {
    guard isAutostartEnabled(home: home) else { return }
    let url = autostartPlistURL(home: home)
    if let data = try? Data(contentsOf: url),
       let obj = (try? PropertyListSerialization.propertyList(from: data, options: [], format: nil)) as? [String: Any],
       let args = obj["ProgramArguments"] as? [String], args.count >= 3, args[2] == bundlePath {
        return
    }
    setAutostart(true, bundlePath: bundlePath, home: home)
}

struct UpdateAsset {
    let name: String
    let url: URL
    let size: Int64
    let sha256: String?
}

struct ReleaseInfo {
    let tag: String
    let version: String
    let htmlURL: URL
    let assets: [UpdateAsset]
}

enum UpdateStatus {
    case idle
    case checking
    case latest(String)
    case available(ReleaseInfo)
    case failed
    case downloading(ReleaseInfo, Double, Int64, Int64)
    case downloadFailed(ReleaseInfo, String)
    case installing(ReleaseInfo, String)
    case installFailed(ReleaseInfo, String, URL?)
}

enum AboutAction { case check, download, openRelease, openAsset, cancelDownload, reveal, copyAsset, install }
enum AboutHit { case link(Int); case button(AboutAction); case trophy; case back; case clearStats; case ach(String) }

enum DownloadFailure: LocalizedError {
    case cancelled
    case failed
    case incomplete
    case checksum
    var errorDescription: String? {
        switch self {
        case .cancelled: return "已取消"
        case .failed: return "网络中断"
        case .incomplete: return "下载不完整"
        case .checksum: return "文件校验失败"
        }
    }
}

func normalizeVersionTag(_ tag: String) -> String {
    var v = tag.trimmingCharacters(in: .whitespacesAndNewlines)
    while let f = v.first, f == "v" || f == "V" { v.removeFirst() }
    return v
}

func versionParts(_ raw: String) -> [Int] {
    let s = normalizeVersionTag(raw)
    var parts: [Int] = []
    var cur = ""
    for ch in s {
        if ch.isNumber {
            cur.append(ch)
        } else if ch == "." {
            guard let v = Int(cur) else { break }
            parts.append(v)
            cur = ""
        } else {
            break
        }
    }
    if let v = Int(cur) { parts.append(v) }
    return parts.isEmpty ? [0] : parts
}

func isNewerVersion(_ latest: String, than current: String) -> Bool {
    let a = versionParts(latest), b = versionParts(current)
    let n = max(a.count, b.count)
    for i in 0..<n {
        let x = i < a.count ? a[i] : 0
        let y = i < b.count ? b[i] : 0
        if x != y { return x > y }
    }
    return false
}

func parseLatestRelease(_ data: Data) -> ReleaseInfo? {
    guard let obj = (try? JSONSerialization.jsonObject(with: data, options: [])) as? [String: Any],
          let rawTag = obj["tag_name"] as? String else { return nil }
    let tag = rawTag.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !tag.isEmpty else { return nil }
    let version = normalizeVersionTag(tag)
    let htmlStr = (obj["html_url"] as? String) ?? "\(appReleasesPageURL)/tag/\(tag)"
    let html = URL(string: htmlStr) ?? URL(string: appReleasesPageURL)!
    var assets: [UpdateAsset] = []
    if let arr = obj["assets"] as? [[String: Any]] {
        for a in arr {
            guard let name = a["name"] as? String, !name.isEmpty,
                  let u = a["browser_download_url"] as? String, let url = URL(string: u) else { continue }
            let size = (a["size"] as? NSNumber)?.int64Value ?? 0
            let digest = (a["digest"] as? String)?.lowercased() ?? ""
            let sha = digest.hasPrefix("sha256:") ? String(digest.dropFirst("sha256:".count)) : nil
            assets.append(UpdateAsset(name: name, url: url, size: size, sha256: sha))
        }
    }
    return ReleaseInfo(tag: tag, version: version, htmlURL: html, assets: assets)
}

func expectedUpdateAssetNames(tag: String, forMac: Bool, isArm64: Bool) -> [String] {
    if forMac { return ["screen-draw-\(tag).zip"] }
    if isArm64 { return ["ScreenDraw-Windows-\(tag)-arm64.exe", "ScreenDraw-Windows-\(tag)-arm64.zip"] }
    return ["ScreenDraw-Windows-\(tag).zip"]
}

func pickUpdateAsset(_ assets: [UpdateAsset], tag: String, forMac: Bool, isArm64: Bool) -> UpdateAsset? {
    let expected = expectedUpdateAssetNames(tag: tag, forMac: forMac, isArm64: isArm64)
    for name in expected {
        if let hit = assets.first(where: { $0.name == name }) { return hit }
    }
    for a in assets {
        let n = a.name.lowercased()
        if forMac {
            if n.hasPrefix("screen-draw") && n.hasSuffix(".zip") { return a }
        } else if isArm64 {
            if n.hasPrefix("screendraw") && n.hasSuffix("-arm64.exe") { return a }
        } else {
            if n.hasPrefix("screendraw-windows") && n.hasSuffix(".zip") && !n.contains("arm64") { return a }
        }
    }
    // Fall back to the conventional download URL when the API list is unavailable.
    if let name = expected.first,
       let encoded = name.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
       let url = URL(string: "https://github.com/\(appRepoSlug)/releases/download/\(tag)/\(encoded)") {
        return UpdateAsset(name: name, url: url, size: 0, sha256: nil)
    }
    return nil
}

func releaseInfoFromTag(_ tag: String, forMac: Bool = true, isArm64: Bool = true) -> ReleaseInfo {
    let version = normalizeVersionTag(tag)
    let html = URL(string: "\(appReleasesPageURL)/tag/\(tag)") ?? URL(string: appReleasesPageURL)!
    let names = expectedUpdateAssetNames(tag: tag, forMac: forMac, isArm64: isArm64)
    let assets = names.compactMap { name -> UpdateAsset? in
        let enc = name.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? name
        guard let url = URL(string: "https://github.com/\(appRepoSlug)/releases/download/\(tag)/\(enc)") else { return nil }
        return UpdateAsset(name: name, url: url, size: 0, sha256: nil)
    }
    return ReleaseInfo(tag: tag, version: version, htmlURL: html, assets: assets)
}

/// Public GitHub acceleration prefixes tried before the direct download URL.
let updateMirrorPrefixes: [String] = [
    "https://gh-proxy.com/",
    "https://gh-proxy.org/",
    "https://ghfast.top/",
    "https://ghproxy.net/",
]

/// Mirror URLs (prefix + original GitHub URL) first, direct GitHub URL last.
func updateDownloadCandidateURLs(for original: URL) -> [URL] {
    let host = (original.host ?? "").lowercased()
    guard host == "github.com" || host.hasSuffix(".github.com") else { return [original] }
    var out: [URL] = []
    let raw = original.absoluteString
    for prefix in updateMirrorPrefixes {
        if let u = URL(string: prefix + raw), !out.contains(u) { out.append(u) }
    }
    out.append(original)
    return out
}

func updateWorkRoot() -> URL {
    let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
    return base.appendingPathComponent("ScreenDraw/update", isDirectory: true)
}

func downloadsDirectory() -> URL {
    FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Downloads")
}

func sha256Hex(ofFileAt url: URL) -> String? {
    guard let h = try? FileHandle(forReadingFrom: url) else { return nil }
    defer { try? h.close() }
    var hasher = SHA256()
    while true {
        let d = h.readData(ofLength: 1 << 20)
        if d.isEmpty { break }
        hasher.update(data: d)
    }
    return hasher.finalize().map { String(format: "%02x", $0) }.joined()
}

/// Reads CFBundleShortVersionString / CFBundleVersion from an .app bundle.
func bundleVersionInfo(at appURL: URL) -> (version: String, build: String)? {
    let plist = appURL.appendingPathComponent("Contents/Info.plist")
    guard let data = try? Data(contentsOf: plist),
          let obj = (try? PropertyListSerialization.propertyList(from: data, options: [], format: nil)) as? [String: Any],
          let v = obj["CFBundleShortVersionString"] as? String,
          let b = obj["CFBundleVersion"] as? String else { return nil }
    return (v, b)
}

func formatMegabytes(_ bytes: Int64) -> String {
    String(format: "%.1f MB", Double(max(bytes, 0)) / 1_048_576.0)
}

final class UpdateDownloader: NSObject, URLSessionDownloadDelegate {
    private let asset: UpdateAsset
    private let candidates: [URL]
    private let destDir: URL
    var onProgress: ((Double, Int64, Int64) -> Void)?
    var onFinish: ((Result<URL, Error>) -> Void)?
    private var session: URLSession?
    private var task: URLSessionDownloadTask?
    private var candidateIndex = 0
    private var finished = false
    private var lastEmit: TimeInterval = 0
    private var savedURL: URL?
    private var lastError: Error?
    private(set) var wasCancelled = false

    init(asset: UpdateAsset, candidates: [URL], destDir: URL) {
        self.asset = asset
        self.candidates = candidates.isEmpty ? [asset.url] : candidates
        self.destDir = destDir
        super.init()
    }

    func start() {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 10
        cfg.timeoutIntervalForResource = 1800
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        let q = OperationQueue()
        q.maxConcurrentOperationCount = 1
        let s = URLSession(configuration: cfg, delegate: self, delegateQueue: q)
        session = s
        startCurrent()
    }

    private func startCurrent() {
        guard !finished, candidateIndex < candidates.count else { return }
        savedURL = nil
        var req = URLRequest(url: candidates[candidateIndex])
        req.setValue("ScreenDraw-Updater", forHTTPHeaderField: "User-Agent")
        let t = session?.downloadTask(with: req)
        task = t
        t?.resume()
    }

    func cancel() {
        wasCancelled = true
        task?.cancel()
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        let total = totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : asset.size
        let prog = total > 0 ? min(1.0, Double(totalBytesWritten) / Double(total)) : 0
        let now = Date().timeIntervalSinceReferenceDate
        if now - lastEmit < 0.08 && prog < 1 { return }
        lastEmit = now
        DispatchQueue.main.async { [weak self] in
            guard let self = self, !self.finished else { return }
            self.onProgress?(prog, totalBytesWritten, total)
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        // Validate the finished file before accepting this mirror / direct URL.
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: location.path),
              let size = (attrs[.size] as? NSNumber)?.int64Value else {
            lastError = DownloadFailure.failed
            return
        }
        if asset.size > 0 && size != asset.size {
            lastError = DownloadFailure.incomplete
            return
        }
        if let want = asset.sha256, !want.isEmpty {
            guard sha256Hex(ofFileAt: location) == want else {
                lastError = DownloadFailure.checksum
                return
            }
        }
        do {
            try FileManager.default.createDirectory(at: destDir, withIntermediateDirectories: true)
            let dest = destDir.appendingPathComponent(asset.name)
            try? FileManager.default.removeItem(at: dest)
            try FileManager.default.moveItem(at: location, to: dest)
            savedURL = dest
        } catch {
            lastError = error
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if finished { return }
        if wasCancelled {
            finished = true
            self.session?.finishTasksAndInvalidate()
            self.session = nil
            DispatchQueue.main.async { [weak self] in self?.onFinish?(.failure(DownloadFailure.cancelled)) }
            return
        }
        if savedURL == nil {
            // This candidate failed (network error, wrong size or checksum): move on to the next one.
            if let error = error { lastError = error }
            candidateIndex += 1
            if candidateIndex < candidates.count {
                let size = asset.size
                DispatchQueue.main.async { [weak self] in self?.onProgress?(0, 0, size) }
                startCurrent()
                return
            }
        }
        finished = true
        let dest = savedURL
        let err = error ?? lastError
        self.session?.finishTasksAndInvalidate()
        self.session = nil
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            if let dest = dest, error == nil {
                self.onFinish?(.success(dest))
            } else {
                self.onFinish?(.failure(err ?? DownloadFailure.failed))
            }
        }
    }
}

// MARK: - In-place app update (macOS)

struct UpdateInstallOutcome {
    let installedApp: URL?
    let message: String
    let fallbackArchive: URL?
}

func bundleExecutableName(at appURL: URL) -> String? {
    let plist = appURL.appendingPathComponent("Contents/Info.plist")
    guard let data = try? Data(contentsOf: plist),
          let obj = (try? PropertyListSerialization.propertyList(from: data, options: [], format: nil)) as? [String: Any] else { return nil }
    return obj["CFBundleExecutable"] as? String
}

struct UpdateInstaller {
    let bundleURL: URL
    let downloadsDir: URL
    let workRoot: URL
    let fileManager: FileManager
    let verifySignature: Bool

    init(bundleURL: URL, downloadsDir: URL, workRoot: URL,
         fileManager: FileManager = .default, verifySignature: Bool = true) {
        self.bundleURL = bundleURL
        self.downloadsDir = downloadsDir
        self.workRoot = workRoot
        self.fileManager = fileManager
        self.verifySignature = verifySignature
    }

    static func cleanupWorkRoot(_ root: URL = updateWorkRoot()) {
        try? FileManager.default.removeItem(at: root)
    }

    private var extractDir: URL { workRoot.appendingPathComponent("extract", isDirectory: true) }
    private var backupDir: URL { workRoot.appendingPathComponent("backup", isDirectory: true) }
    private var backupURL: URL { backupDir.appendingPathComponent(bundleURL.lastPathComponent) }

    private func fail(_ reason: String, archive: URL) -> UpdateInstallOutcome {
        try? fileManager.removeItem(at: extractDir)
        var fallback: URL? = nil
        if fileManager.fileExists(atPath: archive.path) {
            let inWork = archive.path.hasPrefix(workRoot.path)
            if inWork {
                do {
                    try fileManager.createDirectory(at: downloadsDir, withIntermediateDirectories: true)
                    let dest = downloadsDir.appendingPathComponent(archive.lastPathComponent)
                    try? fileManager.removeItem(at: dest)
                    try fileManager.copyItem(at: archive, to: dest)
                    fallback = dest
                } catch {
                    fallback = archive
                }
            } else {
                fallback = archive
            }
        }
        let suffix = fallback != nil ? "，安装包已存到「下载」文件夹" : ""
        return UpdateInstallOutcome(installedApp: nil, message: reason + suffix, fallbackArchive: fallback)
    }

    /// Unzip → verify version/build/signature → swap the running .app (old bundle kept in workRoot/backup).
    func install(archive: URL, expectedVersion: String, currentBuild: String,
                 onStage: ((String) -> Void)? = nil) -> UpdateInstallOutcome {
        let wantVersion = normalizeVersionTag(expectedVersion)
        guard bundleURL.pathExtension.lowercased() == "app" else {
            return fail("当前不是从 App 包运行，无法自动替换", archive: archive)
        }
        guard fileManager.fileExists(atPath: archive.path), archive.pathExtension.lowercased() == "zip" else {
            return fail("安装包不完整或已损坏", archive: archive)
        }
        onStage?("正在校验安装包…")
        try? fileManager.removeItem(at: extractDir)
        try? fileManager.removeItem(at: backupDir)
        do {
            try fileManager.createDirectory(at: extractDir, withIntermediateDirectories: true)
            try fileManager.createDirectory(at: backupDir, withIntermediateDirectories: true)
        } catch {
            return fail("无法创建临时目录", archive: archive)
        }

        let unzip = Process()
        unzip.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        unzip.arguments = ["-x", "-k", archive.path, extractDir.path]
        let devNull = FileHandle(forWritingAtPath: "/dev/null")
        unzip.standardOutput = devNull
        unzip.standardError = devNull
        do {
            try unzip.run()
            unzip.waitUntilExit()
        } catch {
            return fail("安装包解压失败", archive: archive)
        }
        guard unzip.terminationStatus == 0 else { return fail("安装包解压失败", archive: archive) }

        let apps: [URL]
        do {
            apps = try fileManager.contentsOfDirectory(at: extractDir, includingPropertiesForKeys: nil)
                .filter { $0.pathExtension.lowercased() == "app" }
        } catch {
            return fail("安装包解压失败", archive: archive)
        }
        guard let newApp = apps.first else { return fail("安装包里没有找到应用", archive: archive) }

        guard let info = bundleVersionInfo(at: newApp),
              normalizeVersionTag(info.version) == wantVersion else {
            return fail("安装包版本与发布信息不一致", archive: archive)
        }
        if let cur = Int(currentBuild), let nb = Int(info.build), nb <= cur {
            return fail("安装包版本与发布信息不一致", archive: archive)
        }
        guard let execName = bundleExecutableName(at: newApp) else {
            return fail("安装包不完整或已损坏", archive: archive)
        }
        let exeURL = newApp.appendingPathComponent("Contents/MacOS/\(execName)")
        guard fileManager.isExecutableFile(atPath: exeURL.path) else {
            return fail("安装包不完整或已损坏", archive: archive)
        }

        if verifySignature {
            let cs = Process()
            cs.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
            cs.arguments = ["--verify", "--deep", "--strict", newApp.path]
            cs.standardOutput = devNull
            cs.standardError = devNull
            do {
                try cs.run()
                cs.waitUntilExit()
            } catch {
                return fail("安装包签名校验失败", archive: archive)
            }
            guard cs.terminationStatus == 0 else { return fail("安装包签名校验失败", archive: archive) }
        }

        onStage?("正在替换应用…")
        do {
            try fileManager.moveItem(at: bundleURL, to: backupURL)
        } catch {
            let ns = error as NSError
            if ns.code == NSFileWriteNoPermissionError || ns.code == NSFileReadNoPermissionError
                || ns.code == NSFileWriteVolumeReadOnlyError {
                return fail("没有写入权限，请把应用放到「应用程序」文件夹或手动替换", archive: archive)
            }
            return fail("替换应用失败，已保留旧版本", archive: archive)
        }
        do {
            try fileManager.moveItem(at: newApp, to: bundleURL)
        } catch {
            try? fileManager.moveItem(at: backupURL, to: bundleURL)
            return fail("替换应用失败，已恢复旧版本", archive: archive)
        }
        // Drop the quarantine flag so the replaced bundle opens without Gatekeeper prompts.
        let xa = Process()
        xa.executableURL = URL(fileURLWithPath: "/usr/bin/xattr")
        xa.arguments = ["-dr", "com.apple.quarantine", bundleURL.path]
        xa.standardOutput = devNull
        xa.standardError = devNull
        try? xa.run()
        xa.waitUntilExit()
        try? fileManager.removeItem(at: extractDir)
        return UpdateInstallOutcome(installedApp: bundleURL, message: "", fallbackArchive: nil)
    }

    /// Restore the previous bundle if the freshly installed app fails to launch.
    @discardableResult
    func rollback() -> Bool {
        guard fileManager.fileExists(atPath: backupURL.path) else { return false }
        let bad = workRoot.appendingPathComponent("failed.app")
        try? fileManager.removeItem(at: bad)
        do {
            if fileManager.fileExists(atPath: bundleURL.path) { try fileManager.moveItem(at: bundleURL, to: bad) }
            try fileManager.moveItem(at: backupURL, to: bundleURL)
            try? fileManager.removeItem(at: bad)
            return true
        } catch {
            return false
        }
    }

    /// On failure after replacement, copy the archive to Downloads for manual install.
    func fallbackArchiveCopy(of archive: URL) -> URL? {
        guard fileManager.fileExists(atPath: archive.path) else { return nil }
        if !archive.path.hasPrefix(workRoot.path) { return archive }
        do {
            try fileManager.createDirectory(at: downloadsDir, withIntermediateDirectories: true)
            let dest = downloadsDir.appendingPathComponent(archive.lastPathComponent)
            try? fileManager.removeItem(at: dest)
            try fileManager.copyItem(at: archive, to: dest)
            return dest
        } catch { return archive }
    }
}

final class AboutView: NSView {
    weak var owner: AppDelegate?
    static let size = NSSize(width: 420, height: 420)
    static let achievementsSize = NSSize(width: 420, height: 650)
    static func sizeFor(achievements: Bool) -> NSSize { achievements ? achievementsSize : size }
    private let achPadX: CGFloat = 18
    private let heroRect = NSRect(x: 18, y: 56, width: 384, height: 96)
    private let widgetH: CGFloat = 56
    private let achDetailRect = NSRect(x: 18, y: 164, width: 384, height: 436)
    // Achievements page state
    var clearStatsArmed = false
    var clearStatsProgress: Double = 0
    private let clearStatsAnim = FrameAnim()
    var selectedAchID: String?
    var hoverTileID: String?
    private var backHovered = false
    var detailAppear: Double = 1
    private let detailAnim = FrameAnim()
    private let ringAnim = FrameAnim()
    private var ringFactor: Double = 1
    private var tipTracking: NSTrackingArea?
    private var trophyHovered = false
    private var isAchPage: Bool { owner?.aboutPageAchievements ?? false }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let a = tipTracking { removeTrackingArea(a) }
        let a = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
                               owner: self, userInfo: nil)
        addTrackingArea(a)
        tipTracking = a
    }

    override func mouseMoved(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        let over = !isAchPage && trophyRect.contains(p)
        if over != trophyHovered {
            trophyHovered = over
            if over, let w = window {
                let anchor = w.convertToScreen(convert(trophyRect, to: nil))
                PanelTooltip.shared.schedule("成就", owner: self, anchor: anchor, container: w.frame, screen: w.screen)
            } else {
                PanelTooltip.shared.cancel(owner: self)
            }
        }
        guard isAchPage else { return }
        let hovBack = backRect.contains(p)
        if hovBack != backHovered { backHovered = hovBack; needsDisplay = true }
        var hovTile: String?
        if selectedAchID == nil {
            for t in tileRects() where t.rect.contains(p) { hovTile = t.def.id; break }
        }
        if hovTile != hoverTileID { hoverTileID = hovTile; needsDisplay = true }
    }

    override func mouseExited(with event: NSEvent) {
        trophyHovered = false
        PanelTooltip.shared.cancel(owner: self)
        if hoverTileID != nil { hoverTileID = nil; needsDisplay = true }
        if backHovered { backHovered = false; needsDisplay = true }
    }
    private var trophyRect: NSRect { NSRect(x: bounds.width - padX - 28, y: 21, width: 28, height: 28) }
    private var backRect: NSRect { NSRect(x: 8, y: 13, width: 36, height: 36) }
    private var clearStatsRect: NSRect {
        if isAchPage { return NSRect(x: achPadX, y: bounds.height - 40, width: bounds.width - achPadX * 2, height: 28) }
        return NSRect(x: padX, y: bounds.height - 38, width: bounds.width - padX * 2, height: 28)
    }
    static let links: [(label: String, display: String, url: String, pink: Bool)] = [
        ("B站主页", "space.bilibili.com/65320474", appBilibiliURL, true),
        ("项目源码", "github.com/780566922/screen-draw", appRepoURL, false),
        ("大伟鼓谱播放器", "github.com/780566922/dawei-drumscore", appDrumscoreURL, false),
    ]
    private let padX: CGFloat = 20
    private var copyFlashUntil: Date?
    private let btnFont = NSFont.systemFont(ofSize: 12.5, weight: .semibold)
    private let btnY: CGFloat = 340
    private let btnH: CGFloat = 32
    private let linkY0: CGFloat = 152
    private let linkH: CGFloat = 26
    private let linkStep: CGFloat = 30
    private let dividerColor = NSColor(calibratedWhite: 1, alpha: 0.09)
    private let cGreen = NSColor(calibratedRed: 0.20, green: 0.78, blue: 0.35, alpha: 1)
    private let cAmber = NSColor(calibratedRed: 1.0, green: 0.84, blue: 0.20, alpha: 1)
    private let cOrange = NSColor(calibratedRed: 1.0, green: 0.62, blue: 0.04, alpha: 1)
    private let cPink = NSColor(calibratedRed: 0.98, green: 0.45, blue: 0.60, alpha: 1)
    private let cBlue = NSColor(calibratedRed: 0.04, green: 0.52, blue: 1.0, alpha: 1)

    override var isFlipped: Bool { true }

    init(owner: AppDelegate, frame: NSRect) {
        self.owner = owner
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor(calibratedWhite: 0.13, alpha: 0.97).cgColor
        layer?.cornerRadius = 14
        layer?.borderColor = NSColor(calibratedWhite: 1, alpha: 0.08).cgColor
        layer?.borderWidth = 1
        layer?.shadowColor = NSColor.black.cgColor
        layer?.shadowOpacity = 0.38
        layer?.shadowRadius = 14
        layer?.shadowOffset = CGSize(width: 0, height: -4)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func refreshView() {
        needsDisplay = true
        window?.invalidateCursorRects(for: self)
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        for (r, _) in hitRegions() { addCursorRect(r, cursor: .pointingHand) }
    }

    private func textW(_ s: String, _ font: NSFont) -> CGFloat {
        ceil((s as NSString).size(withAttributes: [.font: font]).width)
    }
    private func lineH(_ font: NSFont) -> CGFloat {
        ceil(font.ascender - font.descender + font.leading)
    }
    @discardableResult
    private func text(_ s: String, _ x: CGFloat, _ y: CGFloat, _ font: NSFont, _ color: NSColor,
                      align: NSTextAlignment = .left, width: CGFloat? = nil) -> CGFloat {
        let w = textW(s, font)
        var rect: NSRect
        if align == .right {
            let x0 = width != nil ? x + width! - w : x - w
            rect = NSRect(x: x0, y: y, width: w + 1, height: lineH(font))
        } else if align == .center {
            let total = width ?? bounds.width
            rect = NSRect(x: x + (total - w) / 2, y: y, width: w + 1, height: lineH(font))
        } else {
            rect = NSRect(x: x, y: y, width: w + 1, height: lineH(font))
        }
        (s as NSString).draw(in: rect, withAttributes: [.font: font, .foregroundColor: color])
        return w
    }
    private func clipped(_ s: String, _ rect: NSRect, _ font: NSFont, _ color: NSColor) {
        let p = NSMutableParagraphStyle()
        p.lineBreakMode = .byTruncatingTail
        (s as NSString).draw(with: rect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                             attributes: [.font: font, .foregroundColor: color, .paragraphStyle: p])
    }

    private struct StatusInfo {
        let title: String
        let color: NSColor
        let sub: String
        let progress: Double?
    }

    private func statusInfo(for status: UpdateStatus, version: String, build: String) -> StatusInfo {
        switch status {
        case .idle:
            return StatusInfo(title: "当前版本 v\(version)", color: NSColor(calibratedWhite: 0.92, alpha: 1),
                              sub: "构建 \(build) · 免费开源（MIT 协议）", progress: nil)
        case .checking:
            return StatusInfo(title: "正在检查更新…", color: NSColor(calibratedWhite: 0.86, alpha: 1),
                              sub: "正在连接 GitHub 查看最新版本", progress: nil)
        case .latest(_):
            return StatusInfo(title: "已是最新版本 v\(version)", color: cGreen,
                              sub: "当前版本 v\(version)（build \(build)）", progress: nil)
        case .available(let r):
            return StatusInfo(title: "发现新版本 v\(r.version)", color: cAmber,
                              sub: "当前 v\(version) · 可加速下载，也可复制地址或浏览器打开", progress: nil)
        case .failed:
            return StatusInfo(title: "检查更新失败", color: cOrange,
                              sub: "无法连接 GitHub，可重试或打开 Releases 页", progress: nil)
        case .downloading(let r, let p, let got, let tot):
            let facts = tot > 0
                ? "\(formatMegabytes(got)) / \(formatMegabytes(tot)) · \(Int((p * 100).rounded(.down)))%"
                : "已下载 \(formatMegabytes(got))"
            // 等待超过 3 秒且估算还要再等 ≥3 秒时，副行淡入一句俏皮话；事实进度在图和按钮上仍然可见。
            return StatusInfo(title: "正在下载 v\(r.version)…", color: NSColor(calibratedWhite: 0.92, alpha: 1),
                              sub: owner?.updateWaitLine ?? facts, progress: p)
        case .downloadFailed(_, _):
            return StatusInfo(title: "下载失败", color: cOrange,
                              sub: "可复制地址到加速站、用浏览器下载，或重试", progress: nil)
        case .installing(let r, let msg):
            return StatusInfo(title: "正在更新 v\(r.version)…", color: NSColor(calibratedWhite: 0.92, alpha: 1),
                              sub: msg, progress: nil)
        case .installFailed(_, let reason, _):
            return StatusInfo(title: "自动更新失败", color: cOrange,
                              sub: reason, progress: nil)
        }
    }

    private func buttonSpecs() -> [(title: String, action: AboutAction, primary: Bool, enabled: Bool)] {
        guard let o = owner else { return [] }
        switch o.updateStatus {
        case .idle, .latest(_):
            return [("检查更新", .check, false, true)]
        case .checking:
            return [("检查中…", .check, false, false)]
        case .available(_):
            return [("下载更新", .download, true, true), ("复制地址", .copyAsset, false, true), ("浏览器打开", .openRelease, false, true)]
        case .failed:
            return [("重试", .check, false, true), ("打开 Releases", .openRelease, false, true)]
        case .downloading(_, _, _, _):
            return [("取消下载", .cancelDownload, false, true)]
        case .downloadFailed(_, _):
            return [("用浏览器下载", .openAsset, true, true), ("复制地址", .copyAsset, false, true), ("重试下载", .download, false, true)]
        case .installing(_, _):
            return [("正在更新…", .check, false, false)]
        case .installFailed(_, _, _):
            return [("重试安装", .install, true, true), ("重新下载", .download, false, true),
                    ("打开文件夹", .reveal, false, true), ("复制地址", .copyAsset, false, true)]
        }
    }

    private func buttonRects() -> [(rect: NSRect, title: String, action: AboutAction, primary: Bool, enabled: Bool)] {
        let specs = buttonSpecs()
        let widths = specs.map { max(70, textW($0.title, btnFont) + 28) }
        let total = widths.reduce(0, +) + CGFloat(max(0, specs.count - 1)) * 8
        var x = bounds.width - padX - total
        var out: [(rect: NSRect, title: String, action: AboutAction, primary: Bool, enabled: Bool)] = []
        for (i, s) in specs.enumerated() {
            out.append((NSRect(x: x, y: btnY, width: widths[i], height: btnH), s.title, s.action, s.primary, s.enabled))
            x += widths[i] + 8
        }
        return out
    }

    func hitRegions() -> [(NSRect, AboutHit)] {
        var out: [(NSRect, AboutHit)] = []
        if isAchPage {
            out.append((backRect, .back))
            out.append((clearStatsRect, .clearStats))
            if selectedAchID == nil {
                for t in tileRects() { out.append((t.rect, .ach(t.def.id))) }
            }
            return out
        }
        for i in AboutView.links.indices {
            out.append((NSRect(x: padX, y: linkY0 + CGFloat(i) * linkStep, width: bounds.width - padX * 2, height: linkH), .link(i)))
        }
        for b in buttonRects() where b.enabled {
            out.append((b.rect, .button(b.action)))
        }
        out.append((trophyRect, .trophy))
        return out
    }

    // MARK: Achievements page state & geometry

    private func achSectionTop(_ tier: Int) -> CGFloat { 164 + CGFloat(tier) * 148 }

    func tileRects() -> [(rect: NSRect, def: AchievementDef)] {
        let cw = (bounds.width - achPadX * 2 - 16) / 3
        var out: [(rect: NSRect, def: AchievementDef)] = []
        for tier in 0..<3 {
            let defs = achievementDefs.filter { $0.tier == tier }
            let top = achSectionTop(tier) + 22
            for (i, d) in defs.enumerated() {
                let col = i % 3, row = i / 3
                let r = NSRect(x: achPadX + CGFloat(col) * (cw + 8),
                               y: top + CGFloat(row) * (widgetH + 6), width: cw, height: widgetH)
                out.append((r, d))
            }
        }
        return out
    }

    /// Called when the about popover switches pages: clear transient state and replay the ring sweep.
    func pageWillShow(achievements: Bool) {
        selectedAchID = nil
        hoverTileID = nil
        backHovered = false
        detailAnim.cancel()
        detailAppear = 1
        setClearStatsArmed(false)
        if achievements { playRingAnimation() }
        needsDisplay = true
    }

    private func playRingAnimation() {
        ringFactor = 0
        ringAnim.run(duration: 0.85) { [weak self] p in
            self?.ringFactor = easeOutCubic(p)
            self?.needsDisplay = true
        }
    }

    private func openAchDetail(_ id: String) {
        guard achievementDefs.contains(where: { $0.id == id }) else { return }
        selectedAchID = id
        hoverTileID = nil
        detailAppear = 0
        detailAnim.run(duration: 0.22) { [weak self] p in
            self?.detailAppear = easeOutCubic(p)
            self?.needsDisplay = true
        }
        needsDisplay = true
        window?.invalidateCursorRects(for: self)
    }

    private func closeAchDetail() {
        guard selectedAchID != nil else { return }
        detailAnim.cancel()
        detailAppear = 1
        selectedAchID = nil
        needsDisplay = true
        window?.invalidateCursorRects(for: self)
    }

    /// Esc closes the achievement detail sheet first; returns true when it consumed the key.
    func dismissDetailByEscape() -> Bool {
        guard isAchPage, selectedAchID != nil else { return false }
        closeAchDetail()
        return true
    }

    private func setClearStatsArmed(_ v: Bool) {
        clearStatsAnim.cancel()
        clearStatsProgress = 0
        clearStatsArmed = v
        if v {
            if reduceMotionOn() {
                DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) { [weak self] in
                    guard let self = self, self.clearStatsArmed else { return }
                    self.setClearStatsArmed(false)
                }
            } else {
                clearStatsAnim.run(duration: 3.0) { [weak self] p in
                    guard let self = self else { return }
                    if p >= 1 {
                        self.clearStatsArmed = false
                        self.clearStatsProgress = 0
                    } else {
                        self.clearStatsProgress = p
                    }
                    self.needsDisplay = true
                }
            }
        }
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        for (r, hit) in hitRegions() where r.contains(p) {
            switch hit {
            case .link(let i): owner?.openAboutLink(AboutView.links[i].url)
            case .button(let action):
                owner?.performAboutAction(action)
                if action == .copyAsset {
                    copyFlashUntil = Date().addingTimeInterval(1.6)
                    needsDisplay = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.7) { [weak self] in
                        self?.needsDisplay = true
                    }
                }
            case .trophy:
                owner?.setAboutPage(achievements: true)
            case .ach(let id):
                openAchDetail(id)
            case .back:
                if isAchPage, selectedAchID != nil {
                    closeAchDetail()
                } else {
                    setClearStatsArmed(false)
                    owner?.setAboutPage(achievements: false)
                }
            case .clearStats:
                if !clearStatsArmed {
                    setClearStatsArmed(true)
                } else {
                    setClearStatsArmed(false)
                    owner?.clearAchievementsAndStats()
                }
            }
            return
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let o = owner else { return }
        let W = bounds.width
        let ver = appVersionString, build = appBuildString
        if isAchPage {
            drawAchievementsPage(o, width: W)
            return
        }

        // Header
        NSApp.applicationIconImage?.draw(in: NSRect(x: padX, y: 16, width: 46, height: 46))
        let fTitle = NSFont.systemFont(ofSize: 19, weight: .bold)
        let fVer = NSFont.systemFont(ofSize: 11, weight: .medium)
        text("屏幕绘制", padX + 58, 18, fTitle, .white)
        text("版本 \(ver)（build \(build)）", padX + 58, 46, fVer, NSColor(calibratedWhite: 0.62, alpha: 1))
        let pillFont = NSFont.systemFont(ofSize: 10, weight: .semibold)
        let pillText = "MIT 开源"
        let pw = textW(pillText, pillFont) + 20
        let pillRect = NSRect(x: W - padX - 36 - pw, y: 26, width: pw, height: 22)
        NSColor(calibratedWhite: 1, alpha: 0.07).setFill()
        NSBezierPath(roundedRect: pillRect, xRadius: 11, yRadius: 11).fill()
        text(pillText, pillRect.minX + 10, pillRect.minY + (22 - lineH(pillFont)) / 2, pillFont, cGreen)
        // 成就入口：纯奖杯图标，不带文字
        NSColor(calibratedWhite: 1, alpha: 0.07).setFill()
        NSBezierPath(roundedRect: trophyRect, xRadius: 8, yRadius: 8).fill()
        if !drawTintedSymbol("trophy", in: trophyRect.insetBy(dx: 5, dy: 5), color: cAmber) {
            text("🏆", trophyRect.minX + 5, trophyRect.minY + 3, NSFont.systemFont(ofSize: 15), cAmber)
        }

        dividerColor.setFill()
        NSRect(x: padX, y: 78, width: W - padX * 2, height: 1).fill()

        // Author
        let fSec = NSFont.systemFont(ofSize: 10, weight: .semibold)
        text("关于作者", padX, 88, fSec, NSColor(calibratedWhite: 0.5, alpha: 1))
        let fName = NSFont.systemFont(ofSize: 15, weight: .bold)
        let nameW = text("大伟鼓谱", padX, 105, fName, .white)
        let fTag = NSFont.systemFont(ofSize: 10, weight: .semibold)
        let tagText = "B站 UP 主"
        let tw = textW(tagText, fTag) + 16
        let tagRect = NSRect(x: padX + nameW + 10, y: 108, width: tw, height: 18)
        NSColor(calibratedRed: 0.98, green: 0.45, blue: 0.60, alpha: 0.18).setFill()
        NSBezierPath(roundedRect: tagRect, xRadius: 9, yRadius: 9).fill()
        text(tagText, tagRect.minX + 8, tagRect.minY + (18 - lineH(fTag)) / 2, fTag, cPink)
        text("鼓谱 · 教学 · 伴奏，持续更新", padX, 130,
             NSFont.systemFont(ofSize: 11.5, weight: .regular), NSColor(calibratedWhite: 0.64, alpha: 1))

        let fLink = NSFont.systemFont(ofSize: 12, weight: .medium)
        let fURL = NSFont.systemFont(ofSize: 11, weight: .regular)
        let fArrow = NSFont.systemFont(ofSize: 12, weight: .semibold)
        for (i, item) in AboutView.links.enumerated() {
            let y = linkY0 + CGFloat(i) * linkStep
            let r = NSRect(x: padX, y: y, width: W - padX * 2, height: linkH)
            NSColor(calibratedWhite: 1, alpha: 0.055).setFill()
            NSBezierPath(roundedRect: r, xRadius: 7, yRadius: 7).fill()
            let bp = NSBezierPath(roundedRect: r.insetBy(dx: 0.5, dy: 0.5), xRadius: 6.5, yRadius: 6.5)
            NSColor(calibratedWhite: 1, alpha: 0.06).setStroke()
            bp.lineWidth = 1
            bp.stroke()
            text(item.label, padX + 12, y + (linkH - lineH(fLink)) / 2, fLink, NSColor(calibratedWhite: 0.94, alpha: 1))
            text(item.display, W - padX - 26, y + (linkH - lineH(fURL)) / 2, fURL,
                 NSColor(calibratedWhite: 0.52, alpha: 1), align: .right)
            text("↗", W - padX - 20, y + (linkH - lineH(fArrow)) / 2, fArrow, item.pink ? cPink : cBlue)
        }

        dividerColor.setFill()
        NSRect(x: padX, y: 250, width: W - padX * 2, height: 1).fill()

        // Updates
        text("版本更新", padX, 260, fSec, NSColor(calibratedWhite: 0.5, alpha: 1))
        let info = statusInfo(for: o.updateStatus, version: ver, build: build)
        text(info.title, padX, 278, NSFont.systemFont(ofSize: 13.5, weight: .semibold), info.color)
        clipped(info.sub, NSRect(x: padX, y: 301, width: W - padX * 2, height: 17),
                NSFont.systemFont(ofSize: 11, weight: .regular), NSColor(calibratedWhite: 0.6, alpha: 1))
        if let prog = info.progress {
            let bar = NSRect(x: padX, y: 322, width: W - padX * 2, height: 6)
            NSColor(calibratedWhite: 1, alpha: 0.12).setFill()
            NSBezierPath(roundedRect: bar, xRadius: 3, yRadius: 3).fill()
            let p = CGFloat(max(0, min(1, prog)))
            if p > 0.001 {
                let fillR = NSRect(x: bar.minX, y: bar.minY, width: max(6, bar.width * p), height: bar.height)
                (prog >= 1 ? cGreen : cBlue).setFill()
                NSBezierPath(roundedRect: fillR, xRadius: 3, yRadius: 3).fill()
            }
        }
        for b in buttonRects() {
            let fill: NSColor
            let txtColor: NSColor
            if !b.enabled {
                fill = NSColor(calibratedWhite: 1, alpha: 0.05)
                txtColor = NSColor(calibratedWhite: 1, alpha: 0.32)
            } else if b.primary {
                fill = cBlue
                txtColor = .white
            } else {
                fill = NSColor(calibratedWhite: 1, alpha: 0.11)
                txtColor = NSColor(calibratedWhite: 0.94, alpha: 1)
            }
            fill.setFill()
            NSBezierPath(roundedRect: b.rect, xRadius: 8, yRadius: 8).fill()
            if b.enabled && !b.primary {
                let bp = NSBezierPath(roundedRect: b.rect.insetBy(dx: 0.5, dy: 0.5), xRadius: 7.5, yRadius: 7.5)
                NSColor(calibratedWhite: 1, alpha: 0.08).setStroke()
                bp.lineWidth = 1
                bp.stroke()
            }
            let flashing = b.action == .copyAsset && (copyFlashUntil.map { Date() < $0 } ?? false)
            let shownTitle = flashing ? "已复制" : b.title
            let w = textW(shownTitle, btnFont)
            text(shownTitle, b.rect.minX + (b.rect.width - w) / 2, b.rect.minY + (b.rect.height - lineH(btnFont)) / 2,
                 btnFont, txtColor)
        }

        // Footer
        text("免费开源 · 标注与偏好只保存在本机", padX, 392,
             NSFont.systemFont(ofSize: 10, weight: .regular), NSColor(calibratedWhite: 0.42, alpha: 1),
             align: .center, width: W - padX * 2)
    }

    private func formatLength(_ mm: Double) -> String {
        if mm < 10 { return String(format: "%.1f mm", mm) }
        if mm < 1000 { return String(format: "%.0f cm", mm / 10) }
        if mm < 1_000_000 { return String(format: "%.2f m", mm / 1000) }
        if mm < 1_000_000_000 { return String(format: "%.2f km", mm / 1_000_000) }
        return String(format: "%.0f km", mm / 1_000_000)
    }

    private func formatArea(_ mm2: Double) -> String {
        if mm2 < 10_000 { return String(format: "%.0f mm²", mm2) }
        if mm2 < 1_000_000 { return String(format: "%.0f cm²", mm2 / 100) }
        if mm2 < 1_000_000_000 { return String(format: "%.2f m²", mm2 / 1_000_000) }
        return String(format: "%.2f km²", mm2 / 1_000_000_000_000)
    }

    private func textCentered(_ s: String, in rect: NSRect, font: NSFont, color: NSColor) {
        text(s, rect.minX, rect.midY - lineH(font) / 2, font, color, align: .center, width: rect.width)
    }

    private func drawAchievementsPage(_ o: AppDelegate, width W: CGFloat) {
        let stats = o.stats
        let unlocked = Set(stats.unlocked)
        let total = achievementDefs.count
        let nUnlocked = achievementDefs.filter { unlocked.contains($0.id) }.count
        let frac = total > 0 ? Double(nUnlocked) / Double(total) : 0

        // ---- Header: back button, title, count pill ----
        PanelUI.bgSolid.withAlphaComponent(backHovered ? 0.9 : 0.55).setFill()
        NSBezierPath(roundedRect: backRect, xRadius: 10, yRadius: 10).fill()
        if backHovered {
            NSColor(calibratedWhite: 1, alpha: 0.10).setStroke()
            let hp = NSBezierPath(roundedRect: backRect.insetBy(dx: 0.5, dy: 0.5), xRadius: 9.5, yRadius: 9.5)
            hp.lineWidth = 1
            hp.stroke()
        }
        if !drawTintedSymbol("chevron.left", in: backRect.insetBy(dx: 10, dy: 10),
                             color: NSColor(calibratedWhite: 0.94, alpha: 1)) {
            text("←", backRect.minX + 11, backRect.minY + 7, NSFont.systemFont(ofSize: 15, weight: .medium),
                 NSColor(calibratedWhite: 0.94, alpha: 1))
        }
        text("成就", 54, 16, NSFont.systemFont(ofSize: 19, weight: .bold), .white)
        let pillW: CGFloat = 62, pillH: CGFloat = 22
        let pill = NSRect(x: W - achPadX - pillW, y: 20, width: pillW, height: pillH)
        NSColor(calibratedWhite: 1, alpha: 0.07).setFill()
        NSBezierPath(roundedRect: pill, xRadius: 11, yRadius: 11).fill()
        let pillFont = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .semibold)
        textCentered("\(nUnlocked) / \(total)", in: pill, font: pillFont, color: NSColor(calibratedWhite: 0.82, alpha: 1))

        // ---- Hero card: completion ring + level + the four cumulative numbers ----
        let hero = heroRect
        let heroPath = NSBezierPath(roundedRect: hero, xRadius: 14, yRadius: 14)
        if let g = NSGradient(colors: [NSColor(srgbRed: 0.155, green: 0.163, blue: 0.188, alpha: 1),
                                       NSColor(srgbRed: 0.095, green: 0.102, blue: 0.118, alpha: 1)]) {
            g.draw(in: heroPath, angle: -90)
        }
        NSGraphicsContext.saveGraphicsState()
        heroPath.addClip()
        achievementTierStyles[2].accent.withAlphaComponent(0.07).setFill()
        NSBezierPath(ovalIn: NSRect(x: hero.minX - 40, y: hero.minY - 50, width: 170, height: 170)).fill()
        NSGraphicsContext.restoreGraphicsState()
        NSColor(calibratedWhite: 1, alpha: 0.09).setStroke()
        heroPath.lineWidth = 1
        heroPath.stroke()

        let ringC = NSPoint(x: hero.minX + 58, y: hero.midY)
        let ringR: CGFloat = 30
        let ringW: CGFloat = 6.5
        let track = NSBezierPath(ovalIn: NSRect(x: ringC.x - ringR, y: ringC.y - ringR, width: ringR * 2, height: ringR * 2))
        track.lineWidth = ringW
        NSColor(calibratedWhite: 1, alpha: 0.08).setStroke()
        track.stroke()
        let shown = frac * ringFactor
        if shown > 0.002 {
            // Flipped view: y grows downward, so -90° is the top and increasing angle sweeps clockwise.
            let arc = NSBezierPath()
            arc.appendArc(withCenter: ringC, radius: ringR, startAngle: -90, endAngle: -90 + 360 * CGFloat(shown), clockwise: false)
            arc.lineWidth = ringW
            arc.lineCapStyle = .round
            achievementTierStyles[2].accent.setStroke()
            arc.stroke()
        }
        let pctFont = NSFont.monospacedDigitSystemFont(ofSize: 15, weight: .bold)
        textCentered("\(Int((frac * 100).rounded()))%", in: NSRect(x: ringC.x - 28, y: ringC.y - 17, width: 56, height: 17),
                     font: pctFont, color: .white)
        textCentered("完成度", in: NSRect(x: ringC.x - 26, y: ringC.y + 1, width: 52, height: 13),
                     font: NSFont.systemFont(ofSize: 8.5, weight: .regular), color: NSColor(calibratedWhite: 0.5, alpha: 1))

        let lx = hero.minX + 106
        text(achievementLevelTitle(nUnlocked), lx, hero.minY + 13, NSFont.systemFont(ofSize: 16, weight: .bold), .white)
        let subFont = NSFont.systemFont(ofSize: 10.5, weight: .medium)
        text("已解锁 \(nUnlocked) / \(total) 项", lx, hero.minY + 37, subFont, NSColor(calibratedWhite: 0.60, alpha: 1))

        let statVals = [formatLength(stats.lengthMM), formatArea(stats.areaMM2),
                        "\(stats.strokeCount)", "\(stats.exportCount)"]
        let statLabels = ["总长度", "总面积", "标注数", "导出"]
        let colW = (hero.maxX - 14 - lx) / 4
        let valFont = NSFont.monospacedDigitSystemFont(ofSize: 12.5, weight: .semibold)
        let labFont = NSFont.systemFont(ofSize: 8.5, weight: .regular)
        for i in 0..<4 {
            let cx = lx + CGFloat(i) * colW
            let vr = NSRect(x: cx, y: hero.minY + 59, width: colW - 2, height: 16)
            let p = NSMutableParagraphStyle(); p.lineBreakMode = .byTruncatingTail
            // Shrink a long value (e.g. very large distances) instead of clipping it.
            var f = valFont
            if textW(statVals[i], f) > colW - 3 { f = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .semibold) }
            if textW(statVals[i], f) > colW - 3 { f = NSFont.monospacedDigitSystemFont(ofSize: 9, weight: .semibold) }
            (statVals[i] as NSString).draw(with: vr, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                                           attributes: [.font: f, .foregroundColor: NSColor(calibratedWhite: 0.95, alpha: 1), .paragraphStyle: p])
            text(statLabels[i], cx, hero.minY + 77, labFont, NSColor(calibratedWhite: 0.46, alpha: 1))
        }

        // ---- Body: either the three tier shelves or the detail sheet ----
        if let sel = selectedAchID, let def = achievementDefs.first(where: { $0.id == sel }) {
            drawAchievementDetailSheet(def, stats: stats, unlocked: unlocked.contains(def.id))
        } else {
            drawAchievementSections(stats: stats, unlocked: unlocked, width: W)
        }

        // ---- Footer: clear stats with 3 s countdown confirm ----
        let cr = clearStatsRect
        if clearStatsArmed {
            PanelUI.danger.withAlphaComponent(0.18).setFill()
            NSBezierPath(roundedRect: cr, xRadius: 9, yRadius: 9).fill()
            PanelUI.danger.withAlphaComponent(0.5).setStroke()
            let e = NSBezierPath(roundedRect: cr.insetBy(dx: 0.5, dy: 0.5), xRadius: 8.5, yRadius: 8.5)
            e.lineWidth = 1
            e.stroke()
            textCentered("再点一次清空成就与统计数据", in: NSRect(x: cr.minX, y: cr.minY, width: cr.width, height: cr.height - 4),
                         font: NSFont.systemFont(ofSize: 11.5, weight: .medium), color: PanelUI.danger)
            let track = NSRect(x: cr.minX + 10, y: cr.maxY - 6.5, width: cr.width - 20, height: 2.5)
            PanelUI.danger.withAlphaComponent(0.2).setFill()
            NSBezierPath(roundedRect: track, xRadius: 1.25, yRadius: 1.25).fill()
            let remain = max(0, 1 - clearStatsProgress)
            if remain > 0.002 {
                PanelUI.danger.withAlphaComponent(0.95).setFill()
                NSBezierPath(roundedRect: NSRect(x: track.minX, y: track.minY, width: max(2, track.width * CGFloat(remain)), height: 2.5),
                             xRadius: 1.25, yRadius: 1.25).fill()
            }
        } else {
            NSColor(calibratedWhite: 1, alpha: 0.04).setFill()
            NSBezierPath(roundedRect: cr, xRadius: 9, yRadius: 9).fill()
            textCentered("清空成就与统计数据", in: cr, font: NSFont.systemFont(ofSize: 10.5, weight: .regular),
                         color: NSColor(calibratedWhite: 0.42, alpha: 1))
        }
    }

    private func achievementLevelTitle(_ n: Int) -> String {
        switch n {
        case 0: return "新手上路"
        case 1...5: return "涂鸦学徒"
        case 6...11: return "画室常客"
        case 12...15: return "笔耕不辍"
        case 16..<achievementDefs.count: return "就差一点"
        default: return "全成就收藏家"
        }
    }

    private func drawAchievementSections(stats: AchievementStats, unlocked: Set<String>, width W: CGFloat) {
        for tier in 0..<3 {
            let style = achievementTierStyles[tier]
            let defs = achievementDefs.filter { $0.tier == tier }
            let sY = achSectionTop(tier)
            let tu = defs.filter { unlocked.contains($0.id) }.count
            // Colored tier marker + title + one-line flavour + mini progress bar + count
            style.accent.setFill()
            NSBezierPath(roundedRect: NSRect(x: achPadX, y: sY + 5, width: 8, height: 8), xRadius: 2.5, yRadius: 2.5).fill()
            let tf = NSFont.systemFont(ofSize: 12, weight: .semibold)
            let titleW = text(achievementTierTitles[tier], achPadX + 14, sY + 1, tf, NSColor(calibratedWhite: 0.94, alpha: 1))
            text(achievementTierSubtitles[tier], achPadX + 14 + titleW + 8, sY + 2.5,
                 NSFont.systemFont(ofSize: 9.5, weight: .regular), NSColor(calibratedWhite: 0.42, alpha: 1))
            let countStr = "\(tu)/\(defs.count)"
            let cf = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .medium)
            let cw = textW(countStr, cf)
            text(countStr, W - achPadX - cw, sY + 2, cf, NSColor(calibratedWhite: 0.55, alpha: 1))
            let barW: CGFloat = 46
            let barR = NSRect(x: W - achPadX - cw - 8 - barW, y: sY + 7, width: barW, height: 3)
            NSColor(calibratedWhite: 1, alpha: 0.08).setFill()
            NSBezierPath(roundedRect: barR, xRadius: 1.5, yRadius: 1.5).fill()
            if tu > 0 {
                style.accent.withAlphaComponent(0.9).setFill()
                NSBezierPath(roundedRect: NSRect(x: barR.minX, y: barR.minY, width: max(3, barR.width * CGFloat(tu) / CGFloat(defs.count)), height: 3),
                             xRadius: 1.5, yRadius: 1.5).fill()
            }
            for (r, def) in tileRects() where def.tier == tier {
                drawAchievementTile(def, in: r, stats: stats, unlocked: unlocked.contains(def.id), tier: tier, hovered: hoverTileID == def.id)
            }
        }
    }

    private func drawAchievementTile(_ def: AchievementDef, in r: NSRect, stats: AchievementStats, unlocked: Bool, tier: Int, hovered: Bool) {
        let style = achievementTierStyles[tier]
        if unlocked {
            let path = NSBezierPath(roundedRect: r, xRadius: 11, yRadius: 11)
            if let g = NSGradient(starting: style.accent.withAlphaComponent(hovered ? 0.26 : 0.18),
                                  ending: style.dark.withAlphaComponent(hovered ? 0.17 : 0.10)) {
                g.draw(in: path, angle: -90)
            }
            style.accent.withAlphaComponent(hovered ? 0.90 : 0.52).setStroke()
            let edge = NSBezierPath(roundedRect: r.insetBy(dx: 0.5, dy: 0.5), xRadius: 10.5, yRadius: 10.5)
            edge.lineWidth = 1
            edge.stroke()
        } else {
            NSColor(calibratedWhite: 1, alpha: hovered ? 0.095 : 0.045).setFill()
            NSBezierPath(roundedRect: r, xRadius: 11, yRadius: 11).fill()
            NSColor(calibratedWhite: 1, alpha: hovered ? 0.21 : 0.075).setStroke()
            let edge = NSBezierPath(roundedRect: r.insetBy(dx: 0.5, dy: 0.5), xRadius: 10.5, yRadius: 10.5)
            edge.lineWidth = 1
            edge.stroke()
        }
        let medal = NSRect(x: r.minX + 7, y: r.minY + 8, width: 28, height: 28)
        drawAchievementMedal(tier: tier, icon: def.icon, in: medal, unlocked: unlocked)
        if !unlocked { drawAchievementLockBadge(circleFor: medal, hostSolid: PanelUI.bgSolid) }

        let tx = medal.maxX + 6
        let tw = max(20, r.maxX - 7 - tx)
        let ps = NSMutableParagraphStyle(); ps.lineBreakMode = .byTruncatingTail
        let nameFont = NSFont.systemFont(ofSize: 10, weight: .semibold)
        let nameColor = unlocked ? NSColor(calibratedWhite: 0.97, alpha: 1) : NSColor(calibratedWhite: 0.68, alpha: 1)
        (def.name as NSString).draw(with: NSRect(x: tx, y: r.minY + 7, width: tw, height: 14),
                                    options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                                    attributes: [.font: nameFont, .foregroundColor: nameColor, .paragraphStyle: ps])

        let prog = achievementProgress(for: def, stats: stats)
        let smallFont = NSFont.systemFont(ofSize: 8.5, weight: .regular)
        var line = unlocked ? (def.equivalent.isEmpty ? "已解锁" : def.equivalent) : prog.text
        if textW(line, smallFont) > tw { line = unlocked ? "已解锁" : "已完成 \(achievementPercentText(prog.fraction))" }
        if textW(line, smallFont) > tw { line = "已完成 \(achievementPercentText(prog.fraction))" }
        let smallColor = unlocked ? style.accent.withAlphaComponent(0.95) : NSColor(calibratedWhite: 0.50, alpha: 1)
        (line as NSString).draw(with: NSRect(x: tx, y: r.minY + 22, width: tw, height: 12),
                                options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                                attributes: [.font: smallFont, .foregroundColor: smallColor, .paragraphStyle: ps])

        // Thin progress bar under the text block
        let bar = NSRect(x: tx, y: r.maxY - 12, width: tw, height: 3)
        (unlocked ? style.dark.withAlphaComponent(0.35) : NSColor(calibratedWhite: 1, alpha: 0.08)).setFill()
        NSBezierPath(roundedRect: bar, xRadius: 1.5, yRadius: 1.5).fill()
        let f = unlocked ? 1.0 : prog.fraction
        if f > 0.004 {
            let fw = max(3, bar.width * CGFloat(min(1, f)))
            (unlocked ? style.accent : style.accent.withAlphaComponent(0.62)).setFill()
            NSBezierPath(roundedRect: NSRect(x: bar.minX, y: bar.minY, width: fw, height: 3), xRadius: 1.5, yRadius: 1.5).fill()
        }
    }

    private func drawAchievementDetailSheet(_ def: AchievementDef, stats: AchievementStats, unlocked: Bool) {
        let area = achDetailRect
        let style = achievementTierStyles[def.tier]
        let a = CGFloat(max(0, min(1, detailAppear)))
        let ctx = NSGraphicsContext.current?.cgContext
        ctx?.saveGState()
        if a < 0.999 {
            ctx?.setAlpha(a)
            ctx?.translateBy(x: 0, y: (1 - a) * 12)  // slide up into place
        }
        defer { ctx?.restoreGState() }

        let path = NSBezierPath(roundedRect: area, xRadius: 14, yRadius: 14)
        if let g = NSGradient(colors: [NSColor(srgbRed: 0.150, green: 0.158, blue: 0.182, alpha: 1),
                                       NSColor(srgbRed: 0.098, green: 0.105, blue: 0.122, alpha: 1)]) {
            g.draw(in: path, angle: -90)
        }
        style.accent.withAlphaComponent(unlocked ? 0.42 : 0.22).setStroke()
        let edge = NSBezierPath(roundedRect: area.insetBy(dx: 0.5, dy: 0.5), xRadius: 13.5, yRadius: 13.5)
        edge.lineWidth = 1
        edge.stroke()

        let cx = area.midX
        // Tier chip (top-left) and status chip (top-right)
        let chipFont = NSFont.systemFont(ofSize: 10, weight: .semibold)
        let tierText = achievementTierTitles[def.tier]
        let chipW = textW(tierText, chipFont) + 20
        let chip = NSRect(x: area.minX + 16, y: area.minY + 16, width: chipW, height: 22)
        style.accent.withAlphaComponent(0.16).setFill()
        NSBezierPath(roundedRect: chip, xRadius: 11, yRadius: 11).fill()
        textCentered(tierText, in: chip, font: chipFont, color: style.accent)
        let statusText = unlocked ? "已解锁" : "未解锁"
        let statusColor = unlocked ? NSColor(srgbRed: 0.38, green: 0.86, blue: 0.55, alpha: 1) : NSColor(calibratedWhite: 0.52, alpha: 1)
        let sw = textW(statusText, chipFont) + 20
        let statusChip = NSRect(x: area.maxX - 16 - sw, y: area.minY + 16, width: sw, height: 22)
        statusColor.withAlphaComponent(unlocked ? 0.16 : 0.09).setFill()
        NSBezierPath(roundedRect: statusChip, xRadius: 11, yRadius: 11).fill()
        textCentered(statusText, in: statusChip, font: chipFont, color: statusColor)

        // Big medal with a soft halo
        let medal = NSRect(x: cx - 46, y: area.minY + 40, width: 92, height: 92)
        style.accent.withAlphaComponent(unlocked ? 0.14 : 0.055).setFill()
        NSBezierPath(ovalIn: medal.insetBy(dx: -18, dy: -18)).fill()
        style.accent.withAlphaComponent(unlocked ? 0.08 : 0.03).setFill()
        NSBezierPath(ovalIn: medal.insetBy(dx: -32, dy: -32)).fill()
        drawAchievementMedal(tier: def.tier, icon: def.icon, in: medal, unlocked: unlocked)
        if !unlocked {
            let lockRect = NSRect(x: medal.maxX - 26, y: medal.maxY - 26, width: 24, height: 24)
            PanelUI.bgSolid.setFill()
            NSBezierPath(ovalIn: lockRect).fill()
            NSColor(calibratedWhite: 1, alpha: 0.26).setStroke()
            let le = NSBezierPath(ovalIn: lockRect.insetBy(dx: 0.5, dy: 0.5)); le.lineWidth = 1; le.stroke()
            _ = drawTintedSymbol("lock.fill", in: lockRect.insetBy(dx: 6.5, dy: 6.5), color: NSColor(calibratedWhite: 0.86, alpha: 1))
        }

        // Name, condition, flavour equivalent
        let nameFont = NSFont.systemFont(ofSize: 20, weight: .bold)
        let nameY = area.minY + 152
        let nameRect = NSRect(x: area.minX + 20, y: nameY, width: area.width - 40, height: 26)
        let np = NSMutableParagraphStyle(); np.alignment = .center; np.lineBreakMode = .byTruncatingTail
        (def.name as NSString).draw(with: nameRect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                                    attributes: [.font: nameFont, .foregroundColor: NSColor(calibratedWhite: 0.97, alpha: 1), .paragraphStyle: np])
        let detailFont = NSFont.systemFont(ofSize: 12.5, weight: .regular)
        textCentered(def.detail, in: NSRect(x: area.minX + 20, y: nameY + 32, width: area.width - 40, height: 18),
                     font: detailFont, color: NSColor(calibratedWhite: 0.66, alpha: 1))
        if !def.equivalent.isEmpty {
            textCentered("相当于 \(def.equivalent)", in: NSRect(x: area.minX + 20, y: nameY + 56, width: area.width - 40, height: 18),
                         font: NSFont.systemFont(ofSize: 11.5, weight: .medium), color: style.accent.withAlphaComponent(unlocked ? 0.95 : 0.72))
        }

        // Progress card
        let prog = achievementProgress(for: def, stats: stats)
        let pr = NSRect(x: area.minX + 20, y: area.minY + 252, width: area.width - 40, height: 68)
        let prPath = NSBezierPath(roundedRect: pr, xRadius: 12, yRadius: 12)
        NSColor(calibratedWhite: 1, alpha: 0.045).setFill(); prPath.fill()
        NSColor(calibratedWhite: 1, alpha: 0.07).setStroke()
        let pre = NSBezierPath(roundedRect: pr.insetBy(dx: 0.5, dy: 0.5), xRadius: 11.5, yRadius: 11.5); pre.lineWidth = 1; pre.stroke()
        text("当前进度", pr.minX + 14, pr.minY + 11, NSFont.systemFont(ofSize: 10, weight: .medium), NSColor(calibratedWhite: 0.5, alpha: 1))
        let pctText = achievementPercentText(prog.fraction)
        let numFont = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .semibold)
        let numText = unlocked ? "已达成 · \(pctText)" : "\(prog.text.replacingOccurrences(of: "/", with: " / ")) · \(pctText)"
        let numW = textW(numText, numFont)
        let shownNum = numW > pr.width - 90 ? (unlocked ? "已达成 · \(pctText)" : pctText) : numText
        text(shownNum, pr.maxX - 14 - textW(shownNum, numFont), pr.minY + 10, numFont, NSColor(calibratedWhite: 0.92, alpha: 1))
        let pbar = NSRect(x: pr.minX + 14, y: pr.maxY - 24, width: pr.width - 28, height: 6)
        NSColor(calibratedWhite: 1, alpha: 0.08).setFill()
        NSBezierPath(roundedRect: pbar, xRadius: 3, yRadius: 3).fill()
        let pf = unlocked ? 1.0 : prog.fraction
        if pf > 0.003 {
            style.accent.setFill()
            NSBezierPath(roundedRect: NSRect(x: pbar.minX, y: pbar.minY, width: max(6, pbar.width * CGFloat(min(1, pf))), height: 6),
                         xRadius: 3, yRadius: 3).fill()
        }

        // Footnote
        textCentered("统计从第一笔开始，只增不减；撤销、重做、清空都不会回退。",
                     in: NSRect(x: area.minX + 16, y: pr.maxY + 18, width: area.width - 32, height: 14),
                     font: NSFont.systemFont(ofSize: 9.5, weight: .regular), color: NSColor(calibratedWhite: 0.38, alpha: 1))
        textCentered("点左上角箭头返回全部成就",
                     in: NSRect(x: area.minX + 16, y: area.maxY - 26, width: area.width - 32, height: 14),
                     font: NSFont.systemFont(ofSize: 9.5, weight: .regular), color: NSColor(calibratedWhite: 0.3, alpha: 1))
    }
}

// MARK: - Achievement cards

final class AchievementCardView: NSView {
    private var icon = "trophy"
    private var title = ""
    private var subtitle = ""
    private var tier = 2
    override var isFlipped: Bool { true }

    func configure(icon: String, title: String, subtitle: String, tier: Int) {
        self.icon = icon
        self.title = title
        self.subtitle = subtitle
        self.tier = max(0, min(2, tier))
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let style = achievementTierStyles[tier]
        let card = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 15, yRadius: 15)
        if let g = NSGradient(colors: [NSColor(srgbRed: 0.145, green: 0.153, blue: 0.176, alpha: 0.985),
                                       NSColor(srgbRed: 0.086, green: 0.092, blue: 0.108, alpha: 0.985)]) {
            g.draw(in: card, angle: -90)
        }
        // Tier-colored wash from the medal side
        NSGraphicsContext.saveGraphicsState()
        card.addClip()
        style.accent.withAlphaComponent(0.10).setFill()
        NSBezierPath(ovalIn: NSRect(x: -34, y: -26, width: 130, height: 130)).fill()
        NSGraphicsContext.restoreGraphicsState()
        style.accent.withAlphaComponent(0.42).setStroke()
        let edge = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 15, yRadius: 15)
        edge.lineWidth = 1
        edge.stroke()

        // Medal with halo
        let medal = NSRect(x: 16, y: (bounds.height - 46) / 2, width: 46, height: 46)
        style.accent.withAlphaComponent(0.16).setFill()
        NSBezierPath(ovalIn: medal.insetBy(dx: -7, dy: -7)).fill()
        drawAchievementMedal(tier: tier, icon: icon, in: medal, unlocked: true)

        let ps = NSMutableParagraphStyle(); ps.lineBreakMode = .byTruncatingTail
        let x = medal.maxX + 14
        let w = bounds.width - x - 14
        ("成就解锁" as NSString).draw(in: NSRect(x: x, y: 11, width: w, height: 13),
                                      withAttributes: [.font: NSFont.systemFont(ofSize: 9.5, weight: .semibold),
                                                       .foregroundColor: style.accent, .kern: 1.0])
        (title as NSString).draw(with: NSRect(x: x, y: 25, width: w, height: 20),
                                 options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                                 attributes: [.font: NSFont.systemFont(ofSize: 15, weight: .bold),
                                              .foregroundColor: NSColor(calibratedWhite: 0.97, alpha: 1), .paragraphStyle: ps])
        (subtitle as NSString).draw(with: NSRect(x: x, y: 49, width: w, height: 16),
                                    options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                                    attributes: [.font: NSFont.systemFont(ofSize: 11, weight: .regular),
                                                 .foregroundColor: NSColor(calibratedWhite: 0.62, alpha: 1), .paragraphStyle: ps])
    }
}

final class WelcomeCardView: NSView {
    private var backfilled = 0
    var onOK: (() -> Void)?
    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func configure(backfilled: Int) {
        self.backfilled = backfilled
        needsDisplay = true
    }

    private var okRect: NSRect { NSRect(x: bounds.width - 20 - 80, y: bounds.height - 18 - 32, width: 80, height: 32) }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if okRect.contains(p) { onOK?() }
    }

    override func draw(_ dirtyRect: NSRect) {
        let gold = achievementTierStyles[2]
        let W = bounds.width
        let card = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 18, yRadius: 18)
        if let g = NSGradient(colors: [NSColor(srgbRed: 0.145, green: 0.153, blue: 0.176, alpha: 0.99),
                                       NSColor(srgbRed: 0.086, green: 0.092, blue: 0.108, alpha: 0.99)]) {
            g.draw(in: card, angle: -90)
        }
        NSGraphicsContext.saveGraphicsState()
        card.addClip()
        gold.accent.withAlphaComponent(0.09).setFill()
        NSBezierPath(ovalIn: NSRect(x: -40, y: -50, width: 190, height: 190)).fill()
        NSGraphicsContext.restoreGraphicsState()
        gold.accent.withAlphaComponent(0.34).setStroke()
        let edge = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 18, yRadius: 18)
        edge.lineWidth = 1
        edge.stroke()

        let medal = NSRect(x: 24, y: 24, width: 52, height: 52)
        gold.accent.withAlphaComponent(0.15).setFill()
        NSBezierPath(ovalIn: medal.insetBy(dx: -8, dy: -8)).fill()
        drawAchievementMedal(tier: 2, icon: "trophy.fill", in: medal, unlocked: true)

        let ps = NSMutableParagraphStyle(); ps.lineBreakMode = .byTruncatingTail
        ("成就" as NSString).draw(with: NSRect(x: 96, y: 20, width: 200, height: 26),
                                  options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                                  attributes: [.font: NSFont.systemFont(ofSize: 20, weight: .bold),
                                               .foregroundColor: NSColor.white, .paragraphStyle: ps])
        var lines = ["这里会记下你画了多长、涂了多大。从第一笔开始算。", "奖杯里能看到全部。"]
        if backfilled > 0 { lines.append("已把先前的 \(backfilled) 条标注补进统计。") }
        for (i, line) in lines.enumerated() {
            (line as NSString).draw(with: NSRect(x: 96, y: 54 + CGFloat(i) * 20, width: W - 120, height: 18),
                                    options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                                    attributes: [.font: NSFont.systemFont(ofSize: i == 0 ? 12 : 11, weight: .regular),
                                                 .foregroundColor: NSColor(calibratedWhite: i == 0 ? 0.82 : 0.58, alpha: 1),
                                                 .paragraphStyle: ps])
        }
        let ok = okRect
        NSColor(calibratedRed: 0.04, green: 0.52, blue: 1.0, alpha: 1).setFill()
        NSBezierPath(roundedRect: ok, xRadius: 9, yRadius: 9).fill()
        let okText = "好" as NSString
        let tf = NSFont.systemFont(ofSize: 13, weight: .semibold)
        let size = okText.size(withAttributes: [.font: tf])
        okText.draw(at: NSPoint(x: ok.midX - size.width / 2, y: ok.midY - size.height / 2),
                    withAttributes: [.font: tf, .foregroundColor: NSColor.white])
    }
}

final class ToastView: NSView {
    private var text = ""
    override var isFlipped: Bool { true }
    func setText(_ s: String) { text = s; needsDisplay = true }
    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 10, yRadius: 10)
        NSColor(calibratedRed: 0.118, green: 0.129, blue: 0.149, alpha: 0.97).setFill()
        path.fill()
        NSColor(calibratedWhite: 1, alpha: 0.14).setStroke()
        path.lineWidth = 1
        path.stroke()
        let tf = NSFont.systemFont(ofSize: 12, weight: .medium)
        let size = (text as NSString).size(withAttributes: [.font: tf])
        (text as NSString).draw(at: NSPoint(x: (bounds.width - size.width) / 2,
                                           y: (bounds.height - size.height) / 2),
                                withAttributes: [.font: tf, .foregroundColor: NSColor(calibratedWhite: 0.94, alpha: 1)])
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
            if tool != .select { selectedIndices = [] }
            panel?.refresh()
            ballWindow?.contentView?.needsDisplay = true
            refreshCursors()
            updateMusicPaletteVisibility()
        }
    }
    var musicSymbol: String = "quarter" {
        didSet {
            UserDefaults.standard.set(musicSymbol, forKey: "rf.musicSymbol")
            musicPalette?.needsDisplay = true
            panel?.refresh()
        }
    }
    var selectedIndices: Set<Int> = [] {
        didSet {
            if oldValue != selectedIndices {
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
    /// 快捷操作：按住空格临时穿透、按 Esc 关闭弹层并取消选中（两个独立开关，默认开）。
    var spacePassShortcut: Bool = true {
        didSet {
            UserDefaults.standard.set(spacePassShortcut, forKey: "rf.spacePassShortcut")
            if !spacePassShortcut { endTempPass() }
            panel?.refresh()
        }
    }
    var escShortcut: Bool = true {
        didSet {
            UserDefaults.standard.set(escShortcut, forKey: "rf.escShortcut")
            panel?.refresh()
        }
    }
    var tempPassing = false
    /// 跨屏实时预览：当前未落定的临时笔迹与橡皮指示（全局坐标），所有覆盖层都绘制。
    var liveDraft: DrawObject?
    var liveEraserPoint: NSPoint?
    var liveEraserDiameter: CGFloat = 26
    /// 速度模式慢移时的基础小圆直径（逻辑点），可在「面板设置 → 橡皮大小」里调整。
    var eraserBaseSize: CGFloat = 25
    func setEraserSize(_ value: CGFloat, fixed: Bool) {
        let v = min(eraserSizeRange.upperBound, max(eraserSizeRange.lowerBound, value.rounded()))
        if fixed { eraserFixedSize = v } else { eraserBaseSize = v }
        UserDefaults.standard.set(Double(fixed ? eraserFixedSize : eraserBaseSize),
                                  forKey: fixed ? "rf.eraserFixedSize" : "rf.eraserBaseSize")
        panel?.refresh()
    }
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
    // Achievements / cumulative stats
    var stats = AchievementStats()
    private let statsDefaultsKey = "rf.stats.v1"
    private var backfilledStrokeCount = 0
    private var achievementQueue: [AchievementDef] = []
    private var achievementCardWindow: FloatWindow?
    private var achievementCardView: AchievementCardView?
    private var achievementCardVisible = false
    private var lastAchCardHiddenAt: Date?
    private var achRetryWork: DispatchWorkItem?
    private var welcomeWindow: FloatWindow?
    private var welcomeVisible = false
    private var toastWindow: FloatWindow?
    private var toastView: ToastView?
    private var toastHideWork: DispatchWorkItem?
    var aboutPageAchievements = false

    private var undoStack: [[DrawObject]] = []
    private var redoStack: [[DrawObject]] = []
    private var eraseSession = false
    private var eraseUndoPushed = false
    private var saveWork: DispatchWorkItem?
    private var clipboardObjects: [DrawObject] = []
    private var clipboardStep = 0
    private var nextGroupID = 1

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
    private var aboutWindow: FloatWindow!
    private var aboutView: AboutView?
    private var aboutVisible = false
    var updateStatus: UpdateStatus = .idle {
        didSet {
            aboutView?.refreshView()
            if case .downloading = updateStatus {} else { stopUpdateWaitClock() }
        }
    }
    /// 下载等待超过 3 秒且预计至少还要 3 秒时才出现的一行俏皮话；完成/出错/取消立刻清空。
    var updateWaitLine: String? {
        didSet { if oldValue != updateWaitLine { aboutView?.refreshView() } }
    }
    private static let updateWaitLines: [String] = [
        "更新包还在下载，刚刚顺手把桌角的回形针捡起来了。",
        "下载还没结束，去接了杯水。",
        "进度条走得慢，顺便把窗帘拉开了一点。",
        "还在下载，刚发现键盘缝隙里有根头发。",
        "更新包正在过来，后台的歌单正好放到第二首。",
        "再等一会儿，刚把椅子调高了一格。",
        "下载进行中，顺手给绿萝浇了水。",
        "还在传输，脑子里在想晚饭吃什么。",
        "节点有点忙，刚把杯子洗了。",
        "还没下完，桌上那张便利贴顺手撕了。",
        "更新包在路上，去把灯调亮了一点。",
        "正在下载，刚换了个坐姿。",
    ]
    private var updateWaitTimer: Timer?
    private var downloadStartAt: Date?
    private var downloadSamples: [(Date, Int64)] = []
    private var updateWaitShownAt: Date?
    private var updateWaitIndex = 0
    private(set) var availableUpdate: ReleaseInfo? {
        didSet { panel?.needsDisplay = true }
    }
    var updateBadge: String? { availableUpdate?.version }
    private var checkingUpdates = false
    private var downloader: UpdateDownloader?
    private var downloadAttempt = 0
    private var musicPaletteWindow: FloatWindow!
    private var musicPalette: MusicPaletteView?
    private var statusItem: NSStatusItem!
    private var globalClickMonitor: Any?
    private var localClickMonitor: Any?
    private var keyEventMonitor: Any?
    private var globalKeyMonitor: Any?
    private var resignObserver: NSObjectProtocol?
    private var cursorTimer: Timer?
    private var tempPassWatchTimer: Timer?
    private var laserCursorCache: (color: String, cursor: NSCursor)?
    private var pencilCursorCache: (color: String, cursor: NSCursor)?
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
        case .music: return "music"
        default: return "shape"
        }
    }

    private func defaultColor(_ k: String) -> String {
        if k == "highlighter" { return "#FFCC00" }
        if k == "music" { return "#111111" }
        return palette[0]
    }
    private func defaultWidth(_ k: String) -> Double {
        if k == "highlighter" { return 24 }
        if k == "music" { return 64 }
        return 3
    }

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
            musicPalette?.needsDisplay = true
        }
    }

    private func widthLimits() -> (Double, Double) {
        if styleKey == "highlighter" { return (6, 60) }
        if styleKey == "music" { return (16, 240) }
        return (1, 20)
    }

    private var historyRetentionDays: Int? {
        let arr: [Int?] = [1, 3, 5, 10, 30, nil]
        return arr[min(max(historyDaysIndex, 0), arr.count - 1)]
    }

    var historyRetentionLabel: String {
        if let d = historyRetentionDays { return "保留 \(d) 天" }
        return "保留 永久"
    }

    func applicationDidFinishLaunching(_ n: Notification) {
        // New version launched after an in-place update: drop the old bundle backup / archives.
        UpdateInstaller.cleanupWorkRoot()
        syncAutostartPathIfEnabled()
        loadPrefs()
        load()
        loadHistory()
        loadAchievementStats()
        buildStatusBar()
        buildOverlays()
        buildBall()
        buildPanel()
        buildMusicPalette()
        buildColorPopover()
        buildHistoryPopover()
        buildAboutPopover()
        installClickMonitors()
        installKeyMonitor()
        // Space-held pass-through must survive clicking into another app. The release is
        // detected by polling the global Space key state in `tempPassWatchTimer` instead
        // of ending on `didResignActive` (which fired right after the first click-through
        // and dropped the pass-through before the user let go of Space).
        installGlobalHotKey()
        installScreenTracking()
        mode = .pass
        panel?.refresh()
        // Quiet launch check: only lights the red dot on 「关于」 when a newer release exists.
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in
            self?.checkForUpdates(silent: true)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
            self?.showWelcomeCardIfNeeded()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        stopTempPassWatch()
        if let g = globalKeyMonitor { NSEvent.removeMonitor(g); globalKeyMonitor = nil }
        downloader?.cancel()
        recordHistory(force: false)
        saveNow()
        if let ref = hotKeyRef { UnregisterEventHotKey(ref) }
        if let h = hotKeyHandler { RemoveEventHandler(h) }
        if let ob = screenObserver { NotificationCenter.default.removeObserver(ob) }
        if let k = keyEventMonitor { NSEvent.removeMonitor(k) }
        if let r = resignObserver { NotificationCenter.default.removeObserver(r) }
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
        spacePassShortcut = d.object(forKey: "rf.spacePassShortcut") as? Bool ?? true
        escShortcut = d.object(forKey: "rf.escShortcut") as? Bool ?? true
        panelOpacity = d.object(forKey: "rf.panelOpacity") as? Double ?? 1.0
        historyDaysIndex = d.object(forKey: "rf.historyDaysIndex") as? Int ?? 2
        eraserFixedSize = min(eraserSizeRange.upperBound,
                              max(eraserSizeRange.lowerBound,
                                  CGFloat(d.object(forKey: "rf.eraserFixedSize") as? Double ?? 32)))
        eraserBaseSize = min(eraserSizeRange.upperBound,
                             max(eraserSizeRange.lowerBound,
                                 CGFloat(d.object(forKey: "rf.eraserBaseSize") as? Double ?? 25)))
        let savedLaserLife = d.object(forKey: "rf.laserLife") as? Double ?? 0.9
        // 旧版允许 0.3/0.6/1.3/2.0/3.0/5.0；新版面板只有 0.5/0.9/1.5，吸附到最近一档。
        laserLife = AppDelegate.laserLifeOptions.min(by: { abs($0 - savedLaserLife) < abs($1 - savedLaserLife) }) ?? 0.9
        if let ms = d.string(forKey: "rf.musicSymbol"), musicSymbolDefs.contains(where: { $0.key == ms }) {
            musicSymbol = ms
        }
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
                (o.contentView as? OverlayView)?.abortInteraction(closing: true)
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
            if tool == .music && mode == .draw {
                alignMusicPalette()
                musicPaletteWindow?.orderFrontRegardless()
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
        let w = PanelMetrics.fullW, h = PanelMetrics.height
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

    private func buildMusicPalette() {
        let size = MusicPaletteView.baseSize
        musicPaletteWindow = FloatWindow(contentRect: NSRect(origin: .zero, size: size),
                                         styleMask: [.borderless], backing: .buffered, defer: false)
        musicPaletteWindow.isOpaque = false
        musicPaletteWindow.backgroundColor = .clear
        musicPaletteWindow.hasShadow = false
        musicPaletteWindow.level = floatLevel
        musicPaletteWindow.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        let mv = MusicPaletteView(owner: self, frame: NSRect(origin: .zero, size: size))
        musicPalette = mv
        musicPaletteWindow.contentView = mv
        alignMusicPalette()
    }

    func alignMusicPalette() {
        guard let ball = ballWindow, let mw = musicPaletteWindow, let mv = musicPalette else { return }
        let screen = ball.screen ?? NSScreen.main
        let vf = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let area = vf.insetBy(dx: 8, dy: 8)
        guard let p = palettePlacement(area: area, ball: ball.frame,
                                       panel: panelVisible ? panelWindow?.frame : nil) else { return }
        mv.applyMetrics(cellW: p.cellW, cellH: p.cellH)
        let sz = MusicPaletteView.size(cellW: p.cellW, cellH: p.cellH)
        mw.setFrame(NSRect(origin: p.origin, size: sz), display: true)
    }

    private func updateMusicPaletteVisibility() {
        guard let mw = musicPaletteWindow else { return }
        if tool == .music && mode == .draw {
            if panelVisible { alignPanel() }
            alignMusicPalette()
            musicPalette?.needsDisplay = true
            mw.orderFrontRegardless()
        } else {
            let was = mw.isVisible
            mw.orderOut(nil)
            if was && panelVisible { alignPanel() }
        }
    }

    func placeMusicStamp(at p: NSPoint) {
        let obj = DrawObject(tool: .music, pts: [PPoint(p)], color: color, width: width, musicKey: musicSymbol)
        addObject(obj)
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
        let x = max(vf.minX + 8, min(max(vf.minX + 8, sr.midX - pop.frame.width / 2), vf.maxX - pop.frame.width - 8))
        var y = panelWindow.frame.minY - pop.frame.height - 8
        if y < vf.minY + 8 { y = panelWindow.frame.maxY + 8 }
        y = max(vf.minY + 8, min(y, vf.maxY - pop.frame.height - 8))
        pop.setFrameOrigin(NSPoint(x: x, y: y))
    }

    func toggleColorPopover() {
        if colorPopVisible { hideColorPopover(); return }
        hideHistoryPopover()
        hideAbout()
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
        hideAbout()
        guard let hv = historyView else { return }
        let rows = history.enumerated().reversed().prefix(8).map {
            HistoryView.Row(index: $0.offset, date: $0.element.date, count: $0.element.objects.count)
        }
        let size = hv.update(rows: Array(rows))
        historyWindow.setFrame(NSRect(origin: historyWindow.frame.origin, size: size), display: false)
        let screen = panelWindow.screen ?? NSScreen.main
        let vf = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let pf = panelWindow.frame
        let x = max(vf.minX + 8, min(max(vf.minX + 8, pf.minX + 120), vf.maxX - size.width - 8))
        var y = pf.minY - size.height - 8
        if y < vf.minY + 8 { y = pf.maxY + 8 }
        y = max(vf.minY + 8, min(y, vf.maxY - size.height - 8))
        historyWindow.setFrameOrigin(NSPoint(x: x, y: y))
        historyWindow.orderFrontRegardless()
        historyVisible = true
    }

    private func hideHistoryPopover() {
        guard historyVisible else { return }
        historyWindow.orderOut(nil)
        historyVisible = false
    }

    // MARK: About popover & update check

    private var isArm64Mac: Bool {
        #if arch(arm64)
        return true
        #else
        return false
        #endif
    }

    private func buildAboutPopover() {
        let size = AboutView.size
        aboutWindow = FloatWindow(contentRect: NSRect(x: 0, y: 0, width: size.width, height: size.height),
                                  styleMask: [.borderless], backing: .buffered, defer: false)
        aboutWindow.isOpaque = false
        aboutWindow.backgroundColor = .clear
        aboutWindow.hasShadow = false
        aboutWindow.level = floatLevel
        aboutWindow.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        let v = AboutView(owner: self, frame: NSRect(origin: .zero, size: size))
        aboutView = v
        aboutWindow.contentView = v
    }

    @objc func toggleAbout() {
        if aboutVisible { hideAbout(); return }
        showAbout()
    }

    @objc func toggleAutostart() {
        _ = setAutostart(!isAutostartEnabled())
        panel?.refresh()
    }

    func showAbout() {
        hideColorPopover()
        hideHistoryPopover()
        guard let v = aboutView else { return }
        aboutPageAchievements = false
        let size = AboutView.sizeFor(achievements: false)
        v.frame = NSRect(origin: .zero, size: size)
        let screen = panelWindow.screen ?? NSScreen.main
        let vf = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let pf = panelWindow.frame
        let x = max(vf.minX + 8, min(max(vf.minX + 8, pf.midX - size.width / 2), vf.maxX - size.width - 8))
        var y = pf.minY - size.height - 8
        if y < vf.minY + 8 { y = pf.maxY + 8 }
        y = max(vf.minY + 8, min(y, vf.maxY - size.height - 8))
        aboutWindow.setFrame(NSRect(x: x, y: y, width: size.width, height: size.height), display: false)
        v.pageWillShow(achievements: false)
        v.refreshView()
        aboutWindow.orderFrontRegardless()
        aboutVisible = true
        switch updateStatus {
        case .idle, .failed:
            checkForUpdates(silent: false)
        default:
            break
        }
    }

    private func hideAbout() {
        guard aboutVisible else { return }
        aboutWindow.orderOut(nil)
        aboutVisible = false
        aboutPageAchievements = false
        scheduleCardRetry(after: 0.4)
    }

    func openAboutLink(_ link: String) {
        if let url = URL(string: link) { NSWorkspace.shared.open(url) }
    }

    private func currentRelease() -> ReleaseInfo? {
        switch updateStatus {
        case .available(let r): return r
        case .downloading(let r, _, _, _): return r
        case .downloadFailed(let r, _): return r
        case .installing(let r, _): return r
        case .installFailed(let r, _, _): return r
        default: return nil
        }
    }

    private func currentAssetURL() -> URL? {
        guard let rel = currentRelease() else { return nil }
        if let a = pickUpdateAsset(rel.assets, tag: rel.tag, forMac: true, isArm64: isArm64Mac) { return a.url }
        return releaseInfoFromTag(rel.tag, forMac: true, isArm64: isArm64Mac).assets.first?.url
    }

    func performAboutAction(_ action: AboutAction) {
        switch action {
        case .check:
            checkForUpdates(silent: false)
        case .download:
            if let rel = currentRelease() {
                downloadAttempt = 0
                startDownload(rel)
            }
        case .openRelease:
            openAboutLink(appReleasesPageURL)
        case .openAsset:
            if let url = currentAssetURL() {
                NSWorkspace.shared.open(url)
            } else {
                openAboutLink(appReleasesPageURL)
            }
        case .cancelDownload:
            downloader?.cancel()
        case .copyAsset:
            if let url = currentAssetURL() {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(url.absoluteString, forType: .string)
            }
        case .reveal:
            if case .installFailed(_, _, let url) = updateStatus, let url = url {
                NSWorkspace.shared.activateFileViewerSelecting([url])
            }
        case .install:
            if case .installFailed(let rel, _, let url) = updateStatus, let url = url {
                beginInstall(rel, archive: url)
            }
        }
    }

    func checkForUpdates(silent: Bool) {
        if checkingUpdates || downloader != nil { return }
        if case .downloading(_, _, _, _) = updateStatus { return }
        if case .installing(_, _) = updateStatus { return }
        checkingUpdates = true
        updateStatus = .checking
        fetchLatestRelease { [weak self] rel in
            guard let self = self else { return }
            self.checkingUpdates = false
            if let rel = rel {
                if isNewerVersion(rel.version, than: appVersionString) {
                    self.availableUpdate = rel
                    self.updateStatus = .available(rel)
                } else {
                    self.availableUpdate = nil
                    self.updateStatus = .latest(appVersionString)
                }
            } else if silent && !self.aboutVisible {
                if let known = self.availableUpdate {
                    self.updateStatus = .available(known)
                } else {
                    self.updateStatus = .idle
                }
            } else {
                self.updateStatus = .failed
            }
        }
    }

    /// Race the API against the releases/latest redirect so a blocked or rate-limited
    /// api.github.com never delays the result when github.com itself is reachable.
    private func fetchLatestRelease(completion: @escaping (ReleaseInfo?) -> Void) {
        let lock = NSLock()
        var finished = false
        var pending = 2
        let finish: (ReleaseInfo?) -> Void = { info in
            lock.lock()
            if finished {
                lock.unlock()
                return
            }
            if let info = info {
                finished = true
                lock.unlock()
                DispatchQueue.main.async { completion(info) }
                return
            }
            pending -= 1
            let allDone = pending == 0
            if allDone { finished = true }
            lock.unlock()
            if allDone { DispatchQueue.main.async { completion(nil) } }
        }
        fetchReleaseFromAPI { info in finish(info) }
        fetchReleaseFromRedirect { info in finish(info) }
    }

    private func fetchReleaseFromAPI(completion: @escaping (ReleaseInfo?) -> Void) {
        guard let url = URL(string: "https://api.github.com/repos/\(appRepoSlug)/releases/latest") else {
            completion(nil)
            return
        }
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8)
        req.setValue("ScreenDraw-Updater", forHTTPHeaderField: "User-Agent")
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        URLSession.shared.dataTask(with: req) { data, resp, _ in
            var info: ReleaseInfo?
            if let data = data, let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) {
                info = parseLatestRelease(data)
            }
            DispatchQueue.main.async { completion(info) }
        }.resume()
    }

    /// Fallback when api.github.com is blocked or rate-limited: follow the github.com
    /// releases/latest redirect and read the tag straight from the final URL.
    private func fetchReleaseFromRedirect(completion: @escaping (ReleaseInfo?) -> Void) {
        guard let url = URL(string: "https://github.com/\(appRepoSlug)/releases/latest") else {
            completion(nil)
            return
        }
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8)
        req.httpMethod = "HEAD"
        req.setValue("ScreenDraw-Updater", forHTTPHeaderField: "User-Agent")
        URLSession.shared.dataTask(with: req) { _, resp, err in
            var tag: String?
            if err == nil, let http = resp as? HTTPURLResponse, (200..<400).contains(http.statusCode),
               let final = http.url {
                let parts = final.pathComponents
                if let i = parts.firstIndex(of: "tag"), i + 1 < parts.count {
                    tag = parts[i + 1]
                } else if !final.pathComponents.contains("latest"), let last = parts.last, !last.isEmpty {
                    tag = last
                }
            }
            let info = tag.map { releaseInfoFromTag($0, forMac: true, isArm64: true) }
            DispatchQueue.main.async { completion(info) }
        }.resume()
    }

    private func startDownload(_ rel: ReleaseInfo) {
        guard let asset = pickUpdateAsset(rel.assets, tag: rel.tag, forMac: true, isArm64: isArm64Mac) else {
            updateStatus = .downloadFailed(rel, "no asset")
            return
        }
        let candidates = updateDownloadCandidateURLs(for: asset.url)
        let workDir = updateWorkRoot()
        updateStatus = .downloading(rel, 0, 0, asset.size)
        let d = UpdateDownloader(asset: asset, candidates: candidates, destDir: workDir)
        downloader = d
        downloadAttempt += 1
        startUpdateWaitClock()
        d.onProgress = { [weak self] prog, got, total in
            guard let self = self, case .downloading(let r, _, _, _) = self.updateStatus, r.tag == rel.tag else { return }
            self.updateStatus = .downloading(rel, prog, got, total)
            self.recordDownloadSample(got)
        }
        d.onFinish = { [weak self] result in
            guard let self = self else { return }
            self.stopUpdateWaitClock()
            self.downloader = nil
            switch result {
            case .success(let url):
                self.downloadAttempt = 0
                self.beginInstall(rel, archive: url)
            case .failure:
                if d.wasCancelled {
                    self.downloadAttempt = 0
                    self.updateStatus = .available(rel)
                } else if self.downloadAttempt < 2 {
                    self.startDownload(rel)
                } else {
                    self.downloadAttempt = 0
                    self.updateStatus = .downloadFailed(rel, "download")
                }
            }
        }
        d.start()
    }

    // MARK: Waiting lines during download (3 s threshold + estimated remaining >= 3 s)

    private func startUpdateWaitClock() {
        updateWaitTimer?.invalidate()
        updateWaitLine = nil
        downloadStartAt = Date()
        downloadSamples = []
        updateWaitShownAt = nil
        updateWaitIndex = 0
        let t = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in self?.evaluateUpdateWaitLine() }
        RunLoop.main.add(t, forMode: .common)
        updateWaitTimer = t
    }

    private func stopUpdateWaitClock() {
        updateWaitTimer?.invalidate()
        updateWaitTimer = nil
        downloadStartAt = nil
        downloadSamples = []
        updateWaitShownAt = nil
        updateWaitLine = nil
    }

    private func recordDownloadSample(_ got: Int64) {
        let now = Date()
        downloadSamples.append((now, got))
        downloadSamples.removeAll { now.timeIntervalSince($0.0) > 2.5 }
        if downloadSamples.count > 80 { downloadSamples.removeFirst(downloadSamples.count - 80) }
    }

    /// Most optimistic remaining seconds: faster of whole-download average and last-2s rate.
    private func optimisticRemaining(got: Int64, total: Int64) -> TimeInterval? {
        guard total > 0, got > 0, let start = downloadStartAt else { return nil }
        let elapsed = max(Date().timeIntervalSince(start), 0.2)
        var speed = Double(got) / elapsed
        let now = Date()
        let recent = downloadSamples.filter { now.timeIntervalSince($0.0) <= 2.0 }
        if let first = recent.first, let last = recent.last, last.0.timeIntervalSince(first.0) > 0.15 {
            let s = Double(last.1 - first.1) / last.0.timeIntervalSince(first.0)
            if s > 0 { speed = max(speed, s) }
        }
        guard speed > 1 else { return nil }
        return Double(max(0, total - got)) / speed
    }

    private func evaluateUpdateWaitLine() {
        guard case .downloading(_, _, let got, let total) = updateStatus,
              let start = downloadStartAt else { return }
        let now = Date()
        guard now.timeIntervalSince(start) >= 3.0 else { return }
        guard let remaining = optimisticRemaining(got: got, total: total), remaining >= 3.0 else { return }
        if updateWaitLine == nil {
            updateWaitIndex = 0
            updateWaitLine = AppDelegate.updateWaitLines[0]
            updateWaitShownAt = now
        } else if let shown = updateWaitShownAt, now.timeIntervalSince(shown) >= 4.0 {
            updateWaitIndex = (updateWaitIndex + 1) % AppDelegate.updateWaitLines.count
            updateWaitLine = AppDelegate.updateWaitLines[updateWaitIndex]
            updateWaitShownAt = now
        }
    }

    private func beginInstall(_ rel: ReleaseInfo, archive: URL) {
        stopUpdateWaitClock()
        updateStatus = .installing(rel, "正在校验安装包…")
        let installer = UpdateInstaller(bundleURL: Bundle.main.bundleURL,
                                        downloadsDir: downloadsDirectory(),
                                        workRoot: updateWorkRoot(),
                                        verifySignature: true)
        let curBuild = appBuildString
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let outcome = installer.install(archive: archive, expectedVersion: rel.version, currentBuild: curBuild) { msg in
                DispatchQueue.main.async {
                    guard let self = self, case .installing(let r, _) = self.updateStatus, r.tag == rel.tag else { return }
                    self.updateStatus = .installing(rel, msg)
                }
            }
            DispatchQueue.main.async {
                guard let self = self else { return }
                guard let appURL = outcome.installedApp else {
                    self.updateStatus = .installFailed(rel, outcome.message, outcome.fallbackArchive ?? archive)
                    return
                }
                self.updateStatus = .installing(rel, "正在重启到新版本…")
                // Flush annotations and preferences before the old process exits.
                self.recordHistory(force: false)
                self.saveNow()
                _ = UserDefaults.standard.synchronize()
                _ = CFPreferencesAppSynchronize(kCFPreferencesCurrentApplication)
                let cfg = NSWorkspace.OpenConfiguration()
                cfg.createsNewApplicationInstance = true
                cfg.activates = true
                NSWorkspace.shared.openApplication(at: appURL, configuration: cfg) { [weak self] _, err in
                    DispatchQueue.main.async {
                        guard let self = self else { return }
                        if err == nil {
                            NSApp.terminate(nil)
                        } else {
                            // Could not launch the new build: restore the previous bundle.
                            let restored = installer.rollback()
                            let fallback = installer.fallbackArchiveCopy(of: archive)
                            let msg = restored ? "无法启动新版本，已恢复旧版本" : "无法启动新版本，请手动重新安装"
                            self.updateStatus = .installFailed(rel, msg, fallback)
                        }
                    }
                }
            }
        }
    }

    func restoreHistory(_ index: Int) {
        guard index >= 0, index < history.count else { return }
        let entry = history[index]
        pushUndo()
        objects = entry.objects
        selectedIndices = []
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

    // MARK: Achievements & stats

    func saveAchievementStats() {
        if let data = try? JSONEncoder().encode(stats) {
            UserDefaults.standard.set(data, forKey: statsDefaultsKey)
        }
    }

    /// Load persisted stats. On the first run with achievements, backfill once from the current
    /// annotations plus history snapshots, de-duplicating identical objects so nothing double-counts.
    private func loadAchievementStats() {
        if let data = UserDefaults.standard.data(forKey: statsDefaultsKey),
           let saved = try? JSONDecoder().decode(AchievementStats.self, from: data) {
            stats = saved
            return
        }
        var seen = Set<String>()
        var s = AchievementStats()
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        func consider(_ arr: [DrawObject], at date: Date?) {
            for obj in arr {
                guard let keyData = try? enc.encode(obj) else { continue }
                let key = String(data: keyData, encoding: .utf8) ?? ""
                if key.isEmpty || seen.contains(key) { continue }
                seen.insert(key)
                let c = statsContribution(for: obj)
                s.lengthMM += c.lengthMM
                s.areaMM2 += c.areaMM2
                s.strokeCount += 1
                s.longestStrokeMM = max(s.longestStrokeMM, c.lengthMM)
                if !s.tools.contains(c.tool) { s.tools.append(c.tool) }
                if let d = date {
                    let hr = Calendar.current.component(.hour, from: d)
                    if hr < 5 { s.lateNight = true }
                }
            }
        }
        consider(objects, at: nil)
        for entry in history { consider(entry.objects, at: entry.date) }
        for def in achievementDefs where def.test(s) { s.unlocked.append(def.id) }
        stats = s
        backfilledStrokeCount = seen.count
        saveAchievementStats()
    }

    func recordObjectStats(_ obj: DrawObject) {
        let c = statsContribution(for: obj)
        stats.lengthMM += c.lengthMM
        stats.areaMM2 += c.areaMM2
        stats.strokeCount += 1
        stats.longestStrokeMM = max(stats.longestStrokeMM, c.lengthMM)
        if !stats.tools.contains(c.tool) { stats.tools.append(c.tool) }
        let hr = Calendar.current.component(.hour, from: Date())
        if hr < 5 { stats.lateNight = true }
        saveAchievementStats()
        evaluateAchievements()
    }

    func recordLaserToolUse() {
        guard !stats.tools.contains(Tool.laser.rawValue) else { return }
        stats.tools.append(Tool.laser.rawValue)
        saveAchievementStats()
        evaluateAchievements()
    }

    private func recordExportStat() {
        stats.exportCount += 1
        saveAchievementStats()
        evaluateAchievements()
    }

    private func evaluateAchievements() {
        var newly: [AchievementDef] = []
        for def in achievementDefs where def.test(stats) && !stats.unlocked.contains(def.id) {
            stats.unlocked.append(def.id)
            newly.append(def)
        }
        if !newly.isEmpty {
            saveAchievementStats()
            aboutView?.refreshView()
            for def in newly { enqueueAchievementCard(def) }
        }
    }

    func clearAchievementsAndStats() {
        stats = AchievementStats()
        saveAchievementStats()
        achievementQueue.removeAll()
        aboutView?.refreshView()
    }

    private func enqueueAchievementCard(_ def: AchievementDef) {
        guard achievementQueue.count < 3 else { return }   // overflow: recorded on page, not popped
        achievementQueue.append(def)
        maybeShowNextAchievementCard()
    }

    private func scheduleCardRetry(after delay: TimeInterval) {
        achRetryWork?.cancel()
        let w = DispatchWorkItem { [weak self] in
            self?.achRetryWork = nil
            self?.maybeShowNextAchievementCard()
        }
        achRetryWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: w)
    }

    private func popoversOpen() -> Bool {
        aboutVisible || historyVisible || colorPopVisible || (panel?.optionsVisible ?? false) ||
            (musicPalette?.window?.isVisible == true)
    }

    private func maybeShowNextAchievementCard() {
        guard !achievementCardVisible, !welcomeVisible, let def = achievementQueue.first else { return }
        if popoversOpen() || NSEvent.pressedMouseButtons != 0 {
            scheduleCardRetry(after: 0.4)
            return
        }
        if let last = lastAchCardHiddenAt {
            let dt = Date().timeIntervalSince(last)
            if dt < 8.0 {
                scheduleCardRetry(after: 8.0 - dt)
                return
            }
        }
        achievementQueue.removeFirst()
        showAchievementCard(def)
    }

    private func showAchievementCard(_ def: AchievementDef) {
        let size = NSSize(width: 392, height: 78)
        let w: FloatWindow
        let v: AchievementCardView
        if let ew = achievementCardWindow, let ev = achievementCardView {
            w = ew; v = ev
        } else {
            w = FloatWindow(contentRect: NSRect(origin: .zero, size: size),
                            styleMask: [.borderless], backing: .buffered, defer: false)
            w.isOpaque = false
            w.backgroundColor = .clear
            w.hasShadow = false
            w.level = NSWindow.Level(rawValue: floatLevel.rawValue + 1)
            w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
            v = AchievementCardView(frame: NSRect(origin: .zero, size: size))
            w.contentView = v
            w.ignoresMouseEvents = true
            achievementCardWindow = w
            achievementCardView = v
        }
        v.configure(icon: def.icon, title: def.name,
                    subtitle: def.equivalent.isEmpty ? def.detail : def.detail + " · " + def.equivalent,
                    tier: def.tier)
        let scr = panelWindow?.screen ?? NSScreen.main
        let vf = scr?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        var x = vf.midX - size.width / 2
        var y = vf.maxY - size.height - 14
        let panelF = panelVisible ? panelWindow.frame : .zero
        let overlapPanel = panelVisible && NSRect(x: x, y: y, width: size.width, height: size.height).intersects(panelF)
        if overlapPanel { y = vf.minY + 14 }
        x = max(vf.minX + 8, min(x, vf.maxX - size.width - 8))
        w.setFrame(NSRect(x: x, y: y - 8, width: size.width, height: size.height), display: false)
        w.alphaValue = 0
        w.orderFrontRegardless()
        achievementCardVisible = true
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.18
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            w.animator().alphaValue = 1
            w.animator().setFrame(NSRect(x: x, y: y, width: size.width, height: size.height), display: true)
        })
        let hideWork = DispatchWorkItem { [weak self] in
            guard let self = self, self.achievementCardVisible else { return }
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.16
                ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
                self.achievementCardWindow?.animator().alphaValue = 0
            }, completionHandler: {
                DispatchQueue.main.async {
                    self.achievementCardWindow?.orderOut(nil)
                    self.achievementCardVisible = false
                    self.lastAchCardHiddenAt = Date()
                    self.maybeShowNextAchievementCard()
                }
            })
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 4.5, execute: hideWork)
    }

    private func showWelcomeCardIfNeeded() {
        guard !UserDefaults.standard.bool(forKey: "rf.achWelcomeShown"), !welcomeVisible else { return }
        let size = NSSize(width: 420, height: 196)
        if welcomeWindow == nil {
            let w = FloatWindow(contentRect: NSRect(origin: .zero, size: size),
                                styleMask: [.borderless], backing: .buffered, defer: false)
            w.isOpaque = false
            w.backgroundColor = .clear
            w.hasShadow = false
            w.level = NSWindow.Level(rawValue: floatLevel.rawValue + 2)
            w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
            welcomeWindow = w
        }
        let v = WelcomeCardView(frame: NSRect(origin: .zero, size: size))
        v.configure(backfilled: backfilledStrokeCount)
        v.onOK = { [weak self] in self?.dismissWelcomeCard() }
        welcomeWindow?.contentView = v
        let scr = NSScreen.main ?? NSScreen.screens.first
        let vf = scr?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let x = vf.midX - size.width / 2
        let y = vf.midY - size.height / 2 + 40
        welcomeWindow?.setFrame(NSRect(x: x, y: y, width: size.width, height: size.height), display: true)
        welcomeWindow?.orderFrontRegardless()
        welcomeVisible = true
    }

    func dismissWelcomeCard() {
        guard welcomeVisible else { return }
        welcomeWindow?.orderOut(nil)
        welcomeVisible = false
        UserDefaults.standard.set(true, forKey: "rf.achWelcomeShown")
        lastAchCardHiddenAt = Date()
        scheduleCardRetry(after: 0.4)
    }

    func setAboutPage(achievements: Bool) {
        aboutPageAchievements = achievements
        aboutView?.pageWillShow(achievements: achievements)
        guard aboutVisible, let w = aboutWindow else { aboutView?.refreshView(); return }
        let newSize = AboutView.sizeFor(achievements: achievements)
        let old = w.frame
        var f = NSRect(x: old.minX, y: old.maxY - newSize.height, width: newSize.width, height: newSize.height)
        let scr = w.screen ?? NSScreen.main
        let vf = scr?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        if f.minY < vf.minY + 8 { f.origin.y = vf.minY + 8 }
        if f.maxY > vf.maxY - 8 { f.origin.y = vf.maxY - 8 - newSize.height }
        f.origin.x = max(vf.minX + 8, min(f.origin.x, vf.maxX - newSize.width - 8))
        w.setFrame(f, display: true)
        aboutView?.frame = NSRect(origin: .zero, size: newSize)
        aboutView?.refreshView()
        w.invalidateCursorRects(for: aboutView!)
    }

    // MARK: Panel placement & animation

    func alignPanel() {
        guard let ball = ballWindow, let pw = panelWindow else { return }
        let screen = ball.screen ?? NSScreen.main
        let vf = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        // Fit the fixed toolbar into the current logical screen width.
        let w = panelFitWidth(screenWidth: vf.width)
        let h = PanelMetrics.height
        if abs(pw.frame.width - w) > 0.5 || abs(pw.frame.height - h) > 0.5
            || abs((panel?.designWidth ?? w) - w) > 0.5 {
            var f = pw.frame
            f.size = NSSize(width: w, height: h)
            pw.setFrame(f, display: true)
            panel?.frame = NSRect(x: 0, y: 0, width: w, height: h)
            panel?.relayout(width: w)
            panel?.refresh()
        }
        let maxY = max(vf.minY + 8, vf.maxY - h - 8)
        if anchorFromStatusBar, let sr = statusButtonScreenRect() {
            let x = max(vf.minX + 8, min(max(vf.minX + 8, sr.midX - w / 2), vf.maxX - w - 8))
            let y = min(max(vf.minY + 8, sr.minY - h - 10), maxY)
            pw.setFrameOrigin(NSPoint(x: x, y: y))
            alignMusicPalette()
            return
        }
        let o = panelOrigin(vf: vf, width: w, height: h, ball: ball.frame,
                            paletteActive: tool == .music && mode == .draw)
        pw.setFrameOrigin(o)
        alignMusicPalette()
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
            PanelTooltip.shared.hide()
            panel?.hideOptions()
            hideColorPopover()
            hideHistoryPopover()
            hideAbout()
            alignMusicPalette()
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

        if let pv = panel, pv.optionsVisible {
            if pv.optionsContains(screenPoint: p) || pv.optionsTriggerContains(screenPoint: p) { return }
            pv.hideOptions()
        }

        if aboutVisible {
            if aboutWindow.frame.contains(p) { return }
            if let ab = panel?.aboutButton, let win = ab.window {
                let r = win.convertToScreen(ab.convert(ab.bounds, to: nil))
                if r.contains(p) { return }
            }
            hideAbout()
        }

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
        if musicPaletteWindow?.isVisible == true, musicPaletteWindow.frame.contains(p) { return }
        // Select mode keeps the panel open so its quick buttons stay one click away.
        if tool == .select && mode == .draw { return }
        collapsePanel()
    }

    @objc func toggleBall() {
        if ballWindow.isVisible {
            hideColorPopover()
            hideHistoryPopover()
            hideAbout()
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
        if !drawing && tempPassing { tempPassing = false; stopTempPassWatch() }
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
            for o in overlays { (o.contentView as? OverlayView)?.abortInteraction() }
            // 穿透模式里没有选框，面板上的选择动作也不该再有对象可操作。
            if !selectedIndices.isEmpty { selectedIndices = [] }
            stopCursorTimer()
            NSCursor.arrow.set()
            NSApp.deactivate()
        }
        ballWindow.orderFrontRegardless()
        if panelVisible { panelWindow.orderFrontRegardless() }
        updateMusicPaletteVisibility()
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
        chooseTool(all[sender.tag])
    }

    /// 选了工具就是准备画：自动进入绘制模式
    func chooseTool(_ t: Tool) {
        tool = t
        if mode != .draw { mode = .draw }
        panel?.refresh()
    }

    /// 音符库按钮：把（已按当前工具自动显示的）音符面板重新置顶。
    func bringMusicPaletteToFront() {
        updateMusicPaletteVisibility()
        musicPalette?.needsDisplay = true
    }

    func selectColor(_ i: Int) { color = palette[i] }

    @objc func widthDown() {
        let (lo, _) = widthLimits()
        width = max(lo, width - (styleKey == "music" ? 4 : 1))
    }

    @objc func widthUp() {
        let (_, hi) = widthLimits()
        width = min(hi, width + (styleKey == "music" ? 4 : 1))
    }

    @objc func toggleSmart() { smartStraighten.toggle() }
    @objc func toggleEraserMode() { eraserFixedMode.toggle() }
    func toggleSpacePassShortcut() { spacePassShortcut.toggle() }
    func toggleEscShortcut() { escShortcut.toggle() }

    // MARK: Keyboard shortcuts (Space temporary pass-through / Esc close & cancel)

    private func installKeyMonitor() {
        keyEventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { [weak self] event in
            guard let self = self else { return event }
            if event.type == .keyDown {
                if event.keyCode == 49 { // Space
                    if event.isARepeat { return self.tempPassing ? nil : event }
                    self.beginTempPass()
                    return self.tempPassing ? nil : event
                }
                if event.keyCode == 53 { // Esc
                    return self.handleEscape() ? nil : event
                }
            } else if event.type == .keyUp {
                if event.keyCode == 49, self.tempPassing {
                    self.endTempPass()
                    return nil
                }
            }
            return event
        }
        // Best-effort global keyUp: fires while another app is in front if the system
        // grants key monitoring; the 50 ms key-state poll covers the case where it doesn't.
        globalKeyMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.keyUp]) { [weak self] event in
            if event.keyCode == 49 { self?.endTempPass() }
        }
    }

    /// Hold Space: temporarily make overlays click-through without leaving draw mode or dropping selection.
    private func beginTempPass() {
        guard spacePassShortcut, mode == .draw, !tempPassing else { return }
        guard NSEvent.pressedMouseButtons == 0 else { return }
        if aboutVisible || historyVisible || colorPopVisible || (panel?.optionsVisible ?? false) { return }
        if musicPalette?.window?.isVisible == true { return }
        tempPassing = true
        for o in overlays { o.ignoresMouseEvents = true }
        stopCursorTimer()
        startTempPassWatch()
        NSCursor.arrow.set()
        panel?.refresh()
    }

    private func startTempPassWatch() {
        stopTempPassWatch()
        let t = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in
            guard let self = self, self.tempPassing else { return }
            // Space may be released while another app is in front (after clicking through
            // into it). The local key monitor never sees that keyUp, so poll the HID state.
            if !CGEventSource.keyState(.hidSystemState, key: 49) {
                self.endTempPass()
            }
        }
        RunLoop.main.add(t, forMode: .common)
        tempPassWatchTimer = t
    }

    private func stopTempPassWatch() {
        tempPassWatchTimer?.invalidate()
        tempPassWatchTimer = nil
    }

    private func endTempPass() {
        guard tempPassing else { return }
        tempPassing = false
        stopTempPassWatch()
        if mode == .draw {
            for o in overlays { o.ignoresMouseEvents = false }
            startCursorTimer()
            updateCursorNow()
        }
        panel?.refresh()
    }

    /// Esc priority: close current popover -> cancel armed confirm -> cancel pending confirm -> clear selection.
    @discardableResult
    func handleEscape() -> Bool {
        guard escShortcut else { return false }
        if aboutVisible {
            if aboutView?.dismissDetailByEscape() == true { return true }
            hideAbout()
            return true
        }
        if historyVisible { hideHistoryPopover(); return true }
        if colorPopVisible { hideColorPopover(); return true }
        if let pv = panel, pv.optionsVisible { pv.hideOptions(); return true }
        if let pv = panel, pv.cancelArmedAction() { return true }
        if tempPassing { endTempPass(); return true }
        if !selectedIndices.isEmpty {
            selectedIndices = []
            redraw()
            panel?.refresh()
            return true
        }
        return false
    }

    static let laserLifeOptions: [Double] = [0.5, 0.9, 1.5]
    func setLaserLife(_ v: Double) {
        guard AppDelegate.laserLifeOptions.contains(where: { abs($0 - v) < 0.005 }) else { return }
        laserLife = v
    }
    @objc func cycleLaserLife() {
        let laserLifeOptions = AppDelegate.laserLifeOptions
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

    /// 铅笔光标（除激光、选择外都用它），笔杆随当前颜色变化。
    func pencilCursor() -> NSCursor {
        let c = color
        if let cache = pencilCursorCache, cache.color == c { return cache.cursor }
        let cur = makePencilCursor(colorHex: c)
        pencilCursorCache = (c, cur)
        return cur
    }

    private func makePencilCursor(colorHex: String) -> NSCursor {
        let size: CGFloat = 24
        let scale: CGFloat = 2
        let px = Int(size * scale)
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px,
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let nsCtx = NSGraphicsContext(bitmapImageRep: rep) else { return .crosshair }
        rep.size = NSSize(width: size, height: size)
        let prev = NSGraphicsContext.current
        NSGraphicsContext.current = nsCtx
        let ctx = nsCtx.cgContext
        ctx.scaleBy(x: scale, y: scale)
        drawPencil(in: ctx, size: size, body: colorFromHex(colorHex))
        NSGraphicsContext.current = prev
        let img = NSImage(size: NSSize(width: size, height: size))
        img.addRepresentation(rep)
        return NSCursor(image: img, hotSpot: NSPoint(x: 3, y: 3))
    }

    /// 左上角笔尖对准热点 (3,3)，笔身向 45° 右下方延伸。
    private func drawPencil(in ctx: CGContext, size: CGFloat, body: NSColor) {
        ctx.saveGState()
        ctx.translateBy(x: 3, y: size - 3)
        ctx.rotate(by: -.pi / 4)
        ctx.translateBy(x: 1.8, y: 0)   // 外描边的笔尖正好落在热点上
        ctx.setLineJoin(.round)
        ctx.setLineCap(.round)

        let W: CGFloat = 1.9
        let coneLen: CGFloat = 4.8
        let leadLen: CGFloat = 2.1
        let bodyEnd: CGFloat = 15.8
        let ferruleEnd: CGFloat = 18.0
        let end: CGFloat = 20.6

        let sil = CGMutablePath()
        sil.move(to: CGPoint(x: 0, y: 0))
        sil.addLine(to: CGPoint(x: coneLen, y: W))
        sil.addLine(to: CGPoint(x: end, y: W))
        sil.addArc(center: CGPoint(x: end, y: 0), radius: W, startAngle: .pi / 2, endAngle: -.pi / 2, clockwise: true)
        sil.addLine(to: CGPoint(x: coneLen, y: -W))
        sil.closeSubpath()

        // 外深内白两圈描边，保证在亮底和暗底上都看得清。
        ctx.addPath(sil); ctx.setStrokeColor(NSColor.black.withAlphaComponent(0.55).cgColor); ctx.setLineWidth(3.6); ctx.strokePath()
        ctx.addPath(sil); ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.96).cgColor); ctx.setLineWidth(1.9); ctx.strokePath()

        // 木质笔头
        let cone = CGMutablePath()
        cone.move(to: CGPoint(x: leadLen, y: 0))
        cone.addLine(to: CGPoint(x: coneLen, y: W))
        cone.addLine(to: CGPoint(x: coneLen, y: -W))
        cone.closeSubpath()
        ctx.addPath(cone); ctx.setFillColor(NSColor(calibratedRed: 0.97, green: 0.88, blue: 0.72, alpha: 1).cgColor); ctx.fillPath()

        // 笔芯
        let leadRatio = leadLen / coneLen
        let lead = CGMutablePath()
        lead.move(to: CGPoint(x: 0, y: 0))
        lead.addLine(to: CGPoint(x: leadLen, y: W * leadRatio))
        lead.addLine(to: CGPoint(x: leadLen, y: -W * leadRatio))
        lead.closeSubpath()
        ctx.addPath(lead); ctx.setFillColor(NSColor(calibratedWhite: 0.16, alpha: 1).cgColor); ctx.fillPath()

        // 笔杆（当前颜色）＋明暗两道光影
        ctx.setFillColor(body.cgColor)
        ctx.fill(CGRect(x: coneLen, y: -W, width: bodyEnd - coneLen, height: W * 2))
        ctx.setFillColor(NSColor.black.withAlphaComponent(0.16).cgColor)
        ctx.fill(CGRect(x: coneLen, y: 0.55, width: bodyEnd - coneLen, height: W - 0.55))
        ctx.setFillColor(NSColor.white.withAlphaComponent(0.22).cgColor)
        ctx.fill(CGRect(x: coneLen, y: -W + 0.35, width: bodyEnd - coneLen, height: 0.55))

        // 金属箍
        ctx.setFillColor(NSColor(calibratedWhite: 0.84, alpha: 1).cgColor)
        ctx.fill(CGRect(x: bodyEnd, y: -W, width: ferruleEnd - bodyEnd, height: W * 2))
        ctx.setStrokeColor(NSColor(calibratedWhite: 0.55, alpha: 0.9).cgColor)
        ctx.setLineWidth(0.45)
        for x in [bodyEnd + 0.55, ferruleEnd - 0.55] {
            ctx.move(to: CGPoint(x: x, y: -W)); ctx.addLine(to: CGPoint(x: x, y: W))
        }
        ctx.strokePath()

        // 橡皮头
        let er = CGMutablePath()
        er.move(to: CGPoint(x: ferruleEnd, y: W))
        er.addLine(to: CGPoint(x: end, y: W))
        er.addArc(center: CGPoint(x: end, y: 0), radius: W, startAngle: .pi / 2, endAngle: -.pi / 2, clockwise: true)
        er.addLine(to: CGPoint(x: ferruleEnd, y: -W))
        er.closeSubpath()
        ctx.addPath(er); ctx.setFillColor(NSColor(calibratedRed: 0.96, green: 0.49, blue: 0.55, alpha: 1).cgColor); ctx.fillPath()

        ctx.restoreGState()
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
            return pencilCursor()
        }
    }

    /// Set cursor directly instead of relying on cursor rects (which only work on the key window,
    /// so with multiple overlay windows other displays never received the cursor).
    func updateCursorNow() {
        guard mode == .draw, !tempPassing, NSApp.isActive else { return }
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
            guard let self = self else { return }
            let buttons = NSEvent.pressedMouseButtons
            for o in self.overlays { (o.contentView as? OverlayView)?.reconcileHeldButtons(buttons) }
            self.updateCursorNow()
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
        selectedIndices = []
        objects = prev
        redraw()
        panel?.refresh()
    }

    @objc func redo() {
        guard let next = redoStack.popLast() else { return }
        undoStack.append(objects)
        if undoStack.count > 30 { undoStack.removeFirst(undoStack.count - 30) }
        selectedIndices = []
        objects = next
        redraw()
        panel?.refresh()
    }

    func addObject(_ o: DrawObject) {
        pushUndo()
        objects.append(o)
        redraw()
        recordObjectStats(o)
    }

    @objc func clearAll() {
        let clearedCount = objects.count
        recordHistory(force: true)
        pushUndo()
        objects.removeAll()
        selectedIndices = []
        mode = .pass
        // 清掉每块屏上还没落盘的手势与激光残留，再强制同步重绘。
        for o in overlays { (o.contentView as? OverlayView)?.abortInteraction(closing: true) }
        panel?.refresh()
        redraw(sync: true)
        if clearedCount > 0 {
            showToast("已清空 \(clearedCount) 条标注。撤销可以找回。")
        } else {
            showToast("画布已经是空的。")
        }
    }

    // MARK: Toast

    private func showToast(_ text: String) {
        let tf = NSFont.systemFont(ofSize: 12, weight: .medium)
        let tw = ceil((text as NSString).size(withAttributes: [.font: tf]).width)
        let size = NSSize(width: min(520, tw + 30), height: 34)
        let w: FloatWindow
        let v: ToastView
        if let ew = toastWindow, let ev = toastView {
            w = ew; v = ev
        } else {
            w = FloatWindow(contentRect: NSRect(origin: .zero, size: size),
                            styleMask: [.borderless], backing: .buffered, defer: false)
            w.isOpaque = false
            w.backgroundColor = .clear
            w.hasShadow = false
            w.level = NSWindow.Level(rawValue: floatLevel.rawValue + 2)
            w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
            w.ignoresMouseEvents = true
            v = ToastView(frame: NSRect(origin: .zero, size: size))
            w.contentView = v
            toastWindow = w
            toastView = v
        }
        toastHideWork?.cancel()
        v.setText(text)
        let scr = panelWindow?.screen ?? NSScreen.main
        let vf = scr?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        var x = vf.midX - size.width / 2
        var y = vf.maxY - size.height - 14
        if panelVisible && NSRect(x: x, y: y, width: size.width, height: size.height).intersects(panelWindow.frame) {
            y = vf.minY + 14
        }
        x = max(vf.minX + 8, min(x, vf.maxX - size.width - 8))
        w.alphaValue = 0
        w.orderFrontRegardless()
        let finalFrame = NSRect(x: x, y: y, width: size.width, height: size.height)
        if reduceMotionOn() {
            w.setFrame(finalFrame, display: true)
            w.alphaValue = 1
        } else {
            w.setFrame(finalFrame.offsetBy(dx: 0, dy: -6), display: true)
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.16
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                w.animator().alphaValue = 1
                w.animator().setFrame(finalFrame, display: true)
            }
        }
        let hide = DispatchWorkItem { [weak self] in
            guard let self = self else { return }
            if reduceMotionOn() {
                self.toastWindow?.orderOut(nil)
                return
            }
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.14
                ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
                self.toastWindow?.animator().alphaValue = 0
            }, completionHandler: {
                DispatchQueue.main.async { self.toastWindow?.orderOut(nil) }
            })
        }
        toastHideWork?.cancel()
        toastHideWork = hide
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.2, execute: hide)
    }

    // MARK: Selection editing

    func overlayForCenter(of obj: DrawObject) -> OverlayWindow? {
        let c = localFrame(obj).center
        return overlays.first { $0.frame.contains(c) }
    }

    func selectionFrame() -> (center: NSPoint, hw: CGFloat, hh: CGFloat, angle: CGFloat)? {
        let valid = selectedIndices.filter { $0 >= 0 && $0 < objects.count }
        guard !valid.isEmpty else { return nil }
        if valid.count == 1 { return localFrame(objects[valid.first!]) }
        var union: NSRect?
        for i in valid {
            let b = worldBounds(of: objects[i])
            union = union.map { $0.union(b) } ?? b
        }
        guard let r = union else { return nil }
        return (NSPoint(x: r.midX, y: r.midY), max(r.width / 2, 0.5), max(r.height / 2, 0.5), 0)
    }

    func selectionOriginals() -> [(index: Int, object: DrawObject)] {
        selectedIndices.filter { $0 >= 0 && $0 < objects.count }.sorted().map { ($0, objects[$0]) }
    }

    func expandedSelection(_ base: Set<Int>) -> Set<Int> {
        var result = base.filter { $0 >= 0 && $0 < objects.count }
        var gids = Set<Int>()
        for i in result { if let g = objects[i].groupID { gids.insert(g) } }
        guard !gids.isEmpty else { return result }
        for (i, obj) in objects.enumerated() {
            if let g = obj.groupID, gids.contains(g) { result.insert(i) }
        }
        return result
    }

    var hasGroupedSelection: Bool {
        selectedIndices.contains { $0 >= 0 && $0 < objects.count && objects[$0].groupID != nil }
    }

    var hasClipboard: Bool { !clipboardObjects.isEmpty }

    private func makeGroupID() -> Int {
        let maxExisting = objects.compactMap { $0.groupID }.max() ?? 0
        nextGroupID = max(nextGroupID, maxExisting + 1)
        let id = nextGroupID
        nextGroupID += 1
        return id
    }

    @objc func cancelSelection() {
        selectedIndices = []
        if tool == .select { panel?.refresh() }
    }

    @objc func selectAllObjects() {
        guard mode == .draw, tool == .select, !objects.isEmpty else { return }
        selectedIndices = Set(objects.indices)
    }

    @objc func copySelection() {
        guard mode == .draw, tool == .select, !selectedIndices.isEmpty else { return }
        clipboardObjects = selectedIndices.sorted().filter { $0 < objects.count }.map { objects[$0] }
        clipboardStep = 0
        let n = clipboardObjects.count
        // Copy immediately drops a pasted duplicate beside the original and selects it.
        pasteClipboard()
        if n > 0 { showToast("已复制 \(n) 条标注") }
    }

    @objc func cutSelection() {
        guard mode == .draw, tool == .select, !selectedIndices.isEmpty else { return }
        clipboardObjects = selectedIndices.sorted().filter { $0 < objects.count }.map { objects[$0] }
        clipboardStep = 0
        let n = clipboardObjects.count
        deleteSelected()
        if n > 0 { showToast("已剪切 \(n) 条标注") }
    }

    @objc func pasteClipboard() {
        guard mode == .draw, tool == .select, !clipboardObjects.isEmpty else { return }
        pushUndo()
        clipboardStep += 1
        let off = CGFloat(clipboardStep) * 18
        var gidMap: [Int: Int] = [:]
        var pasted: [DrawObject] = []
        for src in clipboardObjects {
            var o = src
            o.pts = src.pts.map { PPoint(NSPoint(x: $0.point.x + off, y: $0.point.y + off)) }
            if let g = src.groupID {
                if let ng = gidMap[g] {
                    o.groupID = ng
                } else {
                    let ng = makeGroupID()
                    gidMap[g] = ng
                    o.groupID = ng
                }
            }
            pasted.append(o)
        }
        let base = objects.count
        objects.append(contentsOf: pasted)
        selectedIndices = Set(base..<(base + pasted.count))
        redraw()
        panel?.refresh()
    }

    @objc func groupSelection() {
        guard mode == .draw, tool == .select, selectedIndices.count >= 2 else { return }
        pushUndo()
        let gid = makeGroupID()
        for i in selectedIndices where i >= 0 && i < objects.count {
            objects[i].groupID = gid
        }
        redraw()
        panel?.refresh()
    }

    @objc func ungroupSelection() {
        guard mode == .draw, tool == .select, hasGroupedSelection else { return }
        pushUndo()
        for i in selectedIndices where i >= 0 && i < objects.count {
            objects[i].groupID = nil
        }
        redraw()
        panel?.refresh()
    }

    @objc func deleteSelected() {
        guard mode == .draw, tool == .select, !selectedIndices.isEmpty else { return }
        pushUndo()
        for i in selectedIndices.sorted(by: >) where i >= 0 && i < objects.count {
            objects.remove(at: i)
        }
        selectedIndices = []
        redraw()
        panel?.refresh()
    }

    @objc func rotateLeft45() { rotateSelected(-45) }
    @objc func rotateRight45() { rotateSelected(45) }
    @objc func rotate90() { rotateSelected(90) }

    private func rotateSelected(_ delta: Double) {
        guard mode == .draw, let fr = selectionFrame() else { return }
        pushUndo()
        applyRotation(originals: selectionOriginals(), center: fr.center, delta: delta)
        redraw()
    }

    /// Rotate a snapshot of objects around `center` by `delta` degrees.
    func applyRotation(originals: [(index: Int, object: DrawObject)], center: NSPoint, delta: Double) {
        for (i, orig) in originals where i >= 0 && i < objects.count {
            var o = orig
            if orig.tool.isShape {
                let oc = shapeCenter(orig)
                let nc = rotPoint(oc, around: center, deg: CGFloat(delta))
                let d = NSPoint(x: nc.x - oc.x, y: nc.y - oc.y)
                o.pts = orig.pts.map { PPoint(NSPoint(x: $0.point.x + d.x, y: $0.point.y + d.y)) }
                o.angle = orig.angle + delta
                o.angle = o.angle.truncatingRemainder(dividingBy: 360)
                if o.angle < 0 { o.angle += 360 }
            } else if orig.tool == .music && (orig.musicKey ?? "") != "staff" {
                // Music symbols rotate in place: orbit the anchor, then spin the glyph.
                let anchor = orig.pts.first?.point ?? .zero
                o.pts = [PPoint(rotPoint(anchor, around: center, deg: CGFloat(delta)))]
                o.angle = orig.angle + delta
                o.angle = o.angle.truncatingRemainder(dividingBy: 360)
                if o.angle < 0 { o.angle += 360 }
            } else {
                o.pts = orig.pts.map { PPoint(rotPoint($0.point, around: center, deg: CGFloat(delta))) }
            }
            objects[i] = o
        }
    }

    func selectionCanRotate() -> Bool { true }

    @objc func flipH() { flipSelected(horizontal: true) }
    @objc func flipV() { flipSelected(horizontal: false) }

    private func flipSelected(horizontal: Bool) {
        guard mode == .draw, let fr = selectionFrame() else { return }
        pushUndo()
        let c = fr.center
        func mirror(_ p: NSPoint) -> NSPoint {
            horizontal ? NSPoint(x: 2 * c.x - p.x, y: p.y)
                       : NSPoint(x: p.x, y: 2 * c.y - p.y)
        }
        let single = selectedIndices.count == 1
        var replacements: [Int: [DrawObject]] = [:]
        for i in selectedIndices.sorted() where i >= 0 && i < objects.count {
            let orig = objects[i]
            if orig.tool.isShape && single {
                var o = orig
                let oc = shapeCenter(o)
                o.pts = o.pts.map { pt in
                    let q = pt.point
                    return PPoint(horizontal ? NSPoint(x: 2 * oc.x - q.x, y: q.y)
                                             : NSPoint(x: q.x, y: 2 * oc.y - q.y))
                }
                o.angle = -o.angle
                if o.angle < 0 { o.angle += 360 }
                objects[i] = o
            } else if orig.tool.isShape && abs(orig.angle) <= 0.001 {
                var o = orig
                o.pts = orig.pts.map { PPoint(mirror($0.point)) }
                objects[i] = o
            } else if orig.tool.isShape {
                var reps: [DrawObject] = []
                for poly in worldPolylines(for: orig) where poly.count >= 2 {
                    let np = poly.map { PPoint(mirror($0.point)) }
                    reps.append(DrawObject(tool: .pen, pts: np, color: orig.color, width: orig.width, rawPolyline: true))
                }
                replacements[i] = reps
            } else {
                if orig.tool == .music && single && orig.musicKey != "staff" { continue }
                var o = orig
                o.pts = orig.pts.map { PPoint(mirror($0.point)) }
                objects[i] = o
            }
        }
        if !replacements.isEmpty {
            var newObjects: [DrawObject] = []
            var newSelected = Set<Int>()
            for (i, ob) in objects.enumerated() {
                if let reps = replacements[i] {
                    for r in reps { newSelected.insert(newObjects.count); newObjects.append(r) }
                } else {
                    if selectedIndices.contains(i) { newSelected.insert(newObjects.count) }
                    newObjects.append(ob)
                }
            }
            objects = newObjects
            selectedIndices = newSelected
        }
        redraw()
    }

    func applyResize(originals: [(index: Int, object: DrawObject)], center: NSPoint, hw: CGFloat, hh: CGFloat,
                     angle: CGFloat, nc: NSPoint, nw: CGFloat, nh: CGFloat) {
        let sx = max(nw, 0.5) / max(hw, 0.5)
        let sy = max(nh, 0.5) / max(hh, 0.5)
        let single = originals.count == 1
        var replacements: [Int: [DrawObject]] = [:]
        var updated: [Int: DrawObject] = [:]
        for (i, orig) in originals where i >= 0 && i < objects.count {
            if orig.tool == .music {
                var o = orig
                if (orig.musicKey ?? "") == "staff", orig.pts.count >= 2 {
                    o.pts = orig.pts.map { PPoint(mapScaledPoint($0.point, from: center, angle: angle, sx: sx, sy: sy, to: nc)) }
                    o.width = max(16, orig.width * Double(max(sy, 0.05)))
                } else {
                    let oldB = musicWorldBounds(orig)
                    let desired = mapScaledPoint(NSPoint(x: oldB.midX, y: oldB.midY), from: center,
                                                 angle: angle, sx: sx, sy: sy, to: nc)
                    let scale = sqrt(max(0.0001, abs(sx * sy)))
                    o.width = max(16, orig.width * Double(scale))
                    let baseAnchor = orig.pts.first?.point ?? .zero
                    o.pts = [PPoint(baseAnchor)]
                    let nb = musicWorldBounds(o)
                    o.pts = [PPoint(NSPoint(x: baseAnchor.x + desired.x - nb.midX,
                                            y: baseAnchor.y + desired.y - nb.midY))]
                }
                updated[i] = o
                continue
            }
            if orig.tool.isShape && single {
                var o = orig
                o.pts = [PPoint(NSPoint(x: nc.x - nw, y: nc.y - nh)),
                         PPoint(NSPoint(x: nc.x + nw, y: nc.y + nh))]
                updated[i] = o
            } else if orig.tool.isShape && (abs(orig.angle) <= 0.001 || abs(sx - sy) < 0.002) {
                var o = orig
                o.pts = orig.pts.map { PPoint(mapScaledPoint($0.point, from: center, angle: angle, sx: sx, sy: sy, to: nc)) }
                updated[i] = o
            } else if orig.tool.isShape {
                var reps: [DrawObject] = []
                for poly in worldPolylines(for: orig) where poly.count >= 2 {
                    let np = poly.map { PPoint(mapScaledPoint($0.point, from: center, angle: angle, sx: sx, sy: sy, to: nc)) }
                    reps.append(DrawObject(tool: .pen, pts: np, color: orig.color, width: orig.width, rawPolyline: true))
                }
                replacements[i] = reps
            } else {
                var o = orig
                o.pts = orig.pts.map { PPoint(mapScaledPoint($0.point, from: center, angle: angle, sx: sx, sy: sy, to: nc)) }
                updated[i] = o
            }
        }
        if replacements.isEmpty {
            for (i, o) in updated { objects[i] = o }
        } else {
            var newObjects: [DrawObject] = []
            var newSelected = Set<Int>()
            for (i, ob) in objects.enumerated() {
                if let reps = replacements[i] {
                    for r in reps { newSelected.insert(newObjects.count); newObjects.append(r) }
                } else {
                    let final = updated[i] ?? ob
                    if selectedIndices.contains(i) { newSelected.insert(newObjects.count) }
                    newObjects.append(final)
                }
            }
            objects = newObjects
            selectedIndices = newSelected
        }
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
        eraseUndoPushed = false
        selectedIndices = []
    }

    func endEraseSession() {
        eraseSession = false
        eraseUndoPushed = false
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
        let circleBox = NSRect(x: center.x - radius - 1, y: center.y - radius - 1,
                               width: radius * 2 + 2, height: radius * 2 + 2)
        var kept: [DrawObject] = []
        kept.reserveCapacity(objects.count)
        var changed = false
        for obj in objects {
            // Fast path: the eraser cannot touch anything outside its bounding box.
            if !circleBox.intersects(worldBounds(of: obj)) {
                kept.append(obj)
                continue
            }
            if obj.tool == .music {
                let b = musicWorldBounds(obj).insetBy(dx: -radius, dy: -radius)
                if !b.contains(center) { kept.append(obj) } else { changed = true }
                continue
            }
            let polys = worldPolylines(for: obj)
            if polys.isEmpty { kept.append(obj); continue }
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
                changed = true
                let pieceTool: Tool = obj.tool == .highlighter ? .highlighter : .pen
                let rawPiece = obj.tool.isShape || obj.rawPolyline
                for piece in pieces where piece.count >= 2 {
                    kept.append(DrawObject(tool: pieceTool, pts: piece, color: obj.color, width: obj.width,
                                           rawPolyline: rawPiece, groupID: obj.groupID))
                }
            }
        }
        guard changed else { return }
        if eraseSession && !eraseUndoPushed {
            eraseUndoPushed = true
            pushUndo()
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
        if sp.runModal() == .OK, let url = sp.url, let data = rep.representation(using: .png, properties: [:]),
           (try? data.write(to: url)) != nil {
            recordExportStat()
            showToast("已导出 PNG · \(url.lastPathComponent)")
        }
    }

    // MARK: Misc

    func redraw(sync: Bool = false) {
        for o in overlays {
            guard let v = o.contentView else { continue }
            v.needsDisplay = true
            if sync {
                // 同步落到窗口后备存储，不等下一轮 runloop；副屏（尤其非 key 窗口）
                // 的延迟重绘在切换穿透、应用失活后可能迟迟不执行，旧笔迹会一直挂着。
                o.displayIfNeeded()
                if v.needsDisplay { v.display() }
            }
        }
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
