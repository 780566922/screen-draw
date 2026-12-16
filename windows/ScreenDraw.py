"""
屏幕绘制 (ScreenDraw) - Windows 版 v1.1.1（对应 macOS 源仓库 v1.1.0）
移植自 780566922/screen-draw (Swift/AppKit) 的交互设计与功能。

v1.1.1（Windows 适配修复）：
- 跟踪显示器热插拔 / 排列 / 缩放变化，自动重建各屏覆盖层；
- 显式绑定每块屏幕，并定时校验原生窗口位置/尺寸/DPI，发现错位立即恢复，
  修复「选好矩形后另一块屏幕无法绘制」（覆盖层跑到了主屏并错缩放）的问题。

- 悬浮球常驻最上层，点击展开面板，可拖动；圆形边框跟随当前工具颜色，图标随工具变化
- 10 种工具：自由(样条平滑) / 荧光笔 / 激光 / 选择 / 矩形 / 圆 / 直线 / 虚线 / 箭头 / 三角
- 智能线：手绘近似直线自动变直线；按住停住 0.6 秒拉直；端点吸附已有图形端点/角点
- 选择/编辑：点中图形显示 8 控制点，可拖控制点缩放、拖内部移动、旋转 45°/90°、翻转、删除
- 撤销/重做（30 步，Ctrl+Z / Ctrl+Shift+Z 或 Delete/Backspace）
- 右键拖动橡皮：速度/固定两种模式，只擦接触到的部分
- 历史画板：清空/穿透/退出自动存快照，可恢复；保留期 1/3/5/10/30 天/永久
- 导出透明 PNG（覆盖全部屏幕，默认存到桌面）
- 面板透明度滑杆；模式：绘制 / 穿透（F8 全局切换）
- 多显示器：每个显示器各建一个覆盖层；混合 DPI 适配
- 标注/偏好/历史持久化到本地 JSON

Windows 关键点：
- 分层透明窗口必须保证每个像素 alpha >= 1，否则 alpha=0 区域会变成点击穿透
  （每帧在 paintEvent 末尾用 Plus 合成补 1）。
- 穿透模式用原生 WS_EX_TRANSPARENT 切换，实时生效且不重建窗口。
"""
import copy
import ctypes
import datetime
import json
import math
import os
import sys
import time
from ctypes import wintypes

from PySide6.QtCore import Qt, QPoint, QPointF, QRectF, QTimer, QObject, QEvent
from PySide6.QtGui import (
    QGuiApplication, QPainter, QColor, QPen, QImage, QPixmap, QPolygonF, QIcon,
    QCursor, QPainterPath, QFont, QKeySequence,
)
from PySide6.QtWidgets import (
    QApplication, QWidget, QPushButton, QLabel, QSlider, QSystemTrayIcon, QMenu,
    QFileDialog,
)

user32 = ctypes.windll.user32
user32.GetWindowLongPtrW.argtypes = [wintypes.HWND, ctypes.c_int]
user32.GetWindowLongPtrW.restype = ctypes.c_ssize_t
user32.SetWindowLongPtrW.argtypes = [wintypes.HWND, ctypes.c_int, ctypes.c_ssize_t]
user32.SetWindowLongPtrW.restype = ctypes.c_ssize_t
user32.SetWindowPos.argtypes = [wintypes.HWND, wintypes.HWND, ctypes.c_int, ctypes.c_int,
                                ctypes.c_int, ctypes.c_int, ctypes.c_uint]
user32.SetWindowPos.restype = wintypes.BOOL
user32.GetAsyncKeyState.argtypes = [ctypes.c_int]
user32.GetAsyncKeyState.restype = ctypes.c_short
user32.GetWindow.argtypes = [wintypes.HWND, ctypes.c_uint]
user32.GetWindow.restype = wintypes.HWND
user32.GetWindowRect.argtypes = [wintypes.HWND, ctypes.POINTER(wintypes.RECT)]
user32.GetWindowRect.restype = wintypes.BOOL
user32.GetDpiForWindow.argtypes = [wintypes.HWND]
user32.GetDpiForWindow.restype = wintypes.UINT


def enum_physical_monitors():
    """Physical pixel rects of all monitors from the Windows API."""
    rects = []
    try:
        PROC = ctypes.WINFUNCTYPE(wintypes.BOOL, wintypes.HMONITOR, wintypes.HDC,
                                  ctypes.POINTER(wintypes.RECT), wintypes.LPARAM)

        class MI(ctypes.Structure):
            _fields_ = [("cbSize", wintypes.DWORD),
                        ("rcMonitor", wintypes.RECT),
                        ("rcWork", wintypes.RECT),
                        ("dwFlags", wintypes.DWORD)]

        user32.EnumDisplayMonitors.argtypes = [wintypes.HDC, ctypes.c_void_p, PROC, wintypes.LPARAM]
        user32.EnumDisplayMonitors.restype = wintypes.BOOL
        user32.GetMonitorInfoW.argtypes = [wintypes.HMONITOR, ctypes.c_void_p]
        user32.GetMonitorInfoW.restype = wintypes.BOOL

        def cb(hmon, hdc, lprc, data):
            mi = MI()
            mi.cbSize = ctypes.sizeof(MI)
            if user32.GetMonitorInfoW(hmon, ctypes.byref(mi)):
                r = mi.rcMonitor
                rects.append((int(r.left), int(r.top), int(r.right), int(r.bottom)))
            return True

        user32.EnumDisplayMonitors(None, None, PROC(cb), 0)
    except Exception:
        return []
    return rects

GW_HWNDPREV = 3
GWL_EXSTYLE = -20
WS_EX_TRANSPARENT = 0x20
SWP_NOSIZE = 0x0001
SWP_NOMOVE = 0x0002
SWP_NOZORDER = 0x0004
SWP_NOACTIVATE = 0x0010
SWP_FRAMECHANGED = 0x0020
VK_LBUTTON = 0x01
VK_RBUTTON = 0x02
VK_F8 = 0x77
HWND_TOPMOST = wintypes.HWND(-1)

PALETTE = ["#FF3B30", "#FF9500", "#FFCC00", "#34C759",
           "#00C7BE", "#007AFF", "#AF52DE", "#FFFFFF"]
TOOLS = [
    ("pen", "自由"), ("highlighter", "荧光"), ("laser", "激光"), ("select", "选择"),
    ("rect", "矩形"), ("ellipse", "圆"), ("line", "直线"), ("dashed", "虚线"),
    ("arrow", "箭头"), ("triangle", "三角"),
]
TOOL_KEYS = [k for k, _ in TOOLS]
SHAPE_TOOLS = {"rect", "ellipse", "line", "dashed", "arrow", "triangle"}
FREEHAND_TOOLS = {"pen", "highlighter"}
DRAWABLE_TOOLS = FREEHAND_TOOLS | SHAPE_TOOLS
HANDLE_OFFSETS = [(-1, -1), (0, -1), (1, -1), (1, 0), (1, 1), (0, 1), (-1, 1), (-1, 0)]
HIGHLIGHTER_ALPHA = 0.45
LASER_LIFE_OPTIONS = [0.3, 0.6, 0.9, 1.3, 2.0, 3.0, 5.0]
HISTORY_RETENTION_DAYS = [1, 3, 5, 10, 30, None]

CONFIG_DIR = os.path.join(os.environ.get("LOCALAPPDATA", os.path.expanduser("~")), "ScreenDraw")
STORE = os.path.join(CONFIG_DIR, "annotations.json")
PREFS = os.path.join(CONFIG_DIR, "prefs.json")
HISTORY = os.path.join(CONFIG_DIR, "history.json")


def is_shape(tool):
    return tool in SHAPE_TOOLS


def ui_font(px, weight=QFont.Weight.Normal):
    f = QFont("Microsoft YaHei UI")
    f.setPixelSize(int(px))
    f.setWeight(weight)
    return f


# ----------------------------------------------------------------------------
# geometry helpers (ported from screen-draw)
# ----------------------------------------------------------------------------

def rot_vec(vx, vy, deg):
    r = math.radians(deg)
    co, si = math.cos(r), math.sin(r)
    return vx * co - vy * si, vx * si + vy * co


def rot_point(p, c, deg):
    vx, vy = rot_vec(p[0] - c[0], p[1] - c[1], deg)
    return c[0] + vx, c[1] + vy


def bbox(pts):
    xs = [p[0] for p in pts]
    ys = [p[1] for p in pts]
    return min(xs), min(ys), max(xs), max(ys)


def shape_center(obj):
    if len(obj["pts"]) < 2:
        return tuple(obj["pts"][0]) if obj["pts"] else (0.0, 0.0)
    a, b = obj["pts"][0], obj["pts"][1]
    return (a[0] + b[0]) / 2.0, (a[1] + b[1]) / 2.0


def _triangle_pts(a, b):
    x0, x1 = min(a[0], b[0]), max(a[0], b[0])
    y0, y1 = min(a[1], b[1]), max(a[1], b[1])
    apex = ((x0 + x1) / 2.0, y0)
    bl = (x0, y1)
    br = (x1, y1)
    return [apex, bl, br, apex]


def _arrow_head(a, b, w):
    ang = math.atan2(b[1] - a[1], b[0] - a[0])
    ln = max(12.0, w * 4.0)
    p1 = (b[0] + math.cos(ang + math.pi - 0.45) * ln,
          b[1] + math.sin(ang + math.pi - 0.45) * ln)
    p2 = (b[0] + math.cos(ang + math.pi + 0.45) * ln,
          b[1] + math.sin(ang + math.pi + 0.45) * ln)
    return p1, p2


def base_polylines(obj):
    tool = obj["tool"]
    pts = obj["pts"]
    w = float(obj.get("width", 3.0))
    if tool in FREEHAND_TOOLS:
        return [[tuple(p) for p in pts]] if len(pts) >= 2 else []
    if tool in ("line", "dashed"):
        return [[tuple(pts[0]), tuple(pts[1])]] if len(pts) >= 2 else []
    if tool == "rect":
        if len(pts) < 2:
            return []
        a, b = pts[0], pts[1]
        x0, x1 = min(a[0], b[0]), max(a[0], b[0])
        y0, y1 = min(a[1], b[1]), max(a[1], b[1])
        return [[(x0, y0), (x1, y0), (x1, y1), (x0, y1), (x0, y0)]]
    if tool == "ellipse":
        if len(pts) < 2:
            return []
        a, b = pts[0], pts[1]
        cx, cy = (a[0] + b[0]) / 2.0, (a[1] + b[1]) / 2.0
        rx, ry = abs(b[0] - a[0]) / 2.0, abs(b[1] - a[1]) / 2.0
        perim = math.pi * (rx + ry) * 1.5
        n = min(720, max(72, int(perim / 3.0)))
        arr = [(cx + math.cos(i / n * 2 * math.pi) * rx,
                cy + math.sin(i / n * 2 * math.pi) * ry) for i in range(n + 1)]
        return [arr]
    if tool == "triangle":
        if len(pts) < 2:
            return []
        return [_triangle_pts(pts[0], pts[1])]
    if tool == "arrow":
        if len(pts) < 2:
            return []
        a, b = tuple(pts[0]), tuple(pts[1])
        p1, p2 = _arrow_head(a, b, w)
        return [[a, b], [p1, b, p2]]
    return []


def world_polylines(obj):
    base = base_polylines(obj)
    tool = obj["tool"]
    angle = float(obj.get("angle", 0.0))
    if not (is_shape(tool) and abs(angle) > 0.0001):
        return base
    c = shape_center(obj)
    return [[rot_point(p, c, angle) for p in poly] for poly in base]


def point_segment_distance(p, a, b):
    dx, dy = b[0] - a[0], b[1] - a[1]
    l2 = dx * dx + dy * dy
    if l2 < 1e-9:
        return math.hypot(p[0] - a[0], p[1] - a[1])
    t = ((p[0] - a[0]) * dx + (p[1] - a[1]) * dy) / l2
    t = min(max(t, 0.0), 1.0)
    return math.hypot(p[0] - (a[0] + t * dx), p[1] - (a[1] + t * dy))


def hit_object(obj, p):
    tol = max(float(obj.get("width", 3.0)) / 2.0 + 5.0, 9.0)
    for poly in world_polylines(obj):
        if len(poly) == 1:
            if math.hypot(p[0] - poly[0][0], p[1] - poly[0][1]) <= tol:
                return True
            continue
        for i in range(len(poly) - 1):
            if point_segment_distance(p, poly[i], poly[i + 1]) <= tol:
                return True
    return False


def snap_points_for(obj):
    tool = obj["tool"]
    pts = obj["pts"]
    if tool == "pen":
        if len(pts) < 2:
            return []
        return [tuple(pts[0]), tuple(pts[-1])]
    if tool in ("line", "dashed", "arrow"):
        if len(pts) < 2:
            return []
        c = shape_center(obj)
        angle = float(obj.get("angle", 0.0))
        a = tuple(pts[0])
        b = tuple(pts[1])
        if abs(angle) > 0.0001:
            a = rot_point(a, c, angle)
            b = rot_point(b, c, angle)
        return [a, b]
    if tool in ("rect", "triangle"):
        wl = world_polylines(obj)
        if wl and len(wl[0]) > 1:
            return [tuple(p) for p in wl[0][:-1]]
        return []
    return []


def point_line_signed_distance(a, b, p):
    dx, dy = b[0] - a[0], b[1] - a[1]
    ln = math.hypot(dx, dy)
    if ln < 1e-6:
        return math.hypot(p[0] - a[0], p[1] - a[1])
    return (dx * (p[1] - a[1]) - dy * (p[0] - a[0])) / ln


def looks_like_line(pts, scale):
    """Loose 'is this freehand stroke really a straight line' check."""
    if len(pts) < 2:
        return False
    if len(pts) <= 2:
        return True
    a, b = pts[0], pts[-1]
    d = math.hypot(b[0] - a[0], b[1] - a[1])
    if d < 120.0 * scale:
        return False
    tol = max(15.0, 0.03409 * (d / scale) + 10.9092) * scale
    min_d = 0.0
    max_d = 0.0
    min_dis = d
    for i in range(1, len(pts) - 1):
        sd = point_line_signed_distance(a, b, pts[i])
        if abs(sd) > tol:
            return False
        min_d = min(min_d, sd)
        max_d = max(max_d, sd)
        td = math.hypot(pts[i][0] - b[0], pts[i][1] - b[1])
        min_dis = min(min_dis, td)
        if td > min_dis + d / 4.0:
            return False
    disparity = max_d - min_d
    if disparity >= 5.0 * scale:
        trend = 0
        mark_max, mark_min = max_d, min_d
        min_fluct = max(5.0 * scale, disparity / 3.0)
        fluctuates = 0
        for i in range(1, len(pts) - 1):
            sd = point_line_signed_distance(a, b, pts[i])
            if sd > mark_min + min_fluct and trend != 1:
                trend = 1
                mark_max = sd
                fluctuates += 1
            if sd < mark_max - min_fluct and trend != 2:
                trend = 2
                mark_min = sd
                fluctuates += 1
            if trend != 2:
                mark_max = max(mark_max, sd)
            if trend != 1:
                mark_min = min(mark_min, sd)
        return fluctuates <= 4
    return True


def smooth_qpath(pts):
    path = QPainterPath()
    if not pts:
        return path
    path.moveTo(pts[0][0], pts[0][1])
    if len(pts) < 3:
        for p in pts[1:]:
            path.lineTo(p[0], p[1])
        return path
    k = 0.14
    n = len(pts)
    for i in range(n - 1):
        p0 = pts[max(i - 1, 0)]
        p1 = pts[i]
        p2 = pts[i + 1]
        p3 = pts[min(i + 2, n - 1)]
        c1 = (p1[0] + (p2[0] - p0[0]) * k, p1[1] + (p2[1] - p0[1]) * k)
        c2 = (p2[0] - (p3[0] - p1[0]) * k, p2[1] - (p3[1] - p1[1]) * k)
        path.cubicTo(c1[0], c1[1], c2[0], c2[1], p2[0], p2[1])
    return path


def local_frame(obj):
    if is_shape(obj["tool"]) and len(obj["pts"]) >= 2:
        a, b = obj["pts"][0], obj["pts"][1]
        c = ((a[0] + b[0]) / 2.0, (a[1] + b[1]) / 2.0)
        return c, max(abs(b[0] - a[0]) / 2.0, 0.5), max(abs(b[1] - a[1]) / 2.0, 0.5), float(obj.get("angle", 0.0))
    x0, y0, x1, y1 = bbox(obj["pts"])
    return ((x0 + x1) / 2.0, (y0 + y1) / 2.0), max((x1 - x0) / 2.0, 0.5), max((y1 - y0) / 2.0, 0.5), 0.0


def handle_points(center, hw, hh, angle):
    res = []
    for ox, oy in HANDLE_OFFSETS:
        vx, vy = rot_vec(ox * hw, oy * hh, angle)
        res.append((center[0] + vx, center[1] + vy))
    return res


# ----------------------------------------------------------------------------
# eraser geometry
# ----------------------------------------------------------------------------

def _segment_outside(a, b, c, r):
    dx, dy = b[0] - a[0], b[1] - a[1]
    fx, fy = a[0] - c[0], a[1] - c[1]
    qa = dx * dx + dy * dy
    if qa < 1e-9:
        return [(0.0, 1.0)] if (fx * fx + fy * fy >= r * r) else []
    qb = 2.0 * (fx * dx + fy * dy)
    qc = fx * fx + fy * fy - r * r
    disc = qb * qb - 4.0 * qa * qc
    if disc <= 0:
        return [(0.0, 1.0)]
    sq = math.sqrt(disc)
    r1 = (-qb - sq) / (2.0 * qa)
    r2 = (-qb + sq) / (2.0 * qa)
    res = []
    e1 = min(max(r1, 0.0), 1.0)
    if e1 > 0.0001:
        res.append((0.0, e1))
    s2 = min(max(r2, 0.0), 1.0)
    if s2 < 0.9999:
        res.append((s2, 1.0))
    return res


def subtract_circle(pts, center, radius):
    if len(pts) < 2:
        return []
    pieces = []
    current = []
    eps = 0.05

    def flush():
        nonlocal current
        if len(current) >= 2:
            pieces.append(current)
        current = []

    for i in range(len(pts) - 1):
        a, b = pts[i], pts[i + 1]
        intervals = _segment_outside(a, b, center, radius)
        if not intervals:
            flush()
            continue
        for idx, iv in enumerate(intervals):
            p0 = (a[0] + (b[0] - a[0]) * iv[0], a[1] + (b[1] - a[1]) * iv[0])
            p1 = (a[0] + (b[0] - a[0]) * iv[1], a[1] + (b[1] - a[1]) * iv[1])
            if current and math.hypot(current[-1][0] - p0[0], current[-1][1] - p0[1]) <= eps:
                if math.hypot(p0[0] - p1[0], p0[1] - p1[1]) > 0.0001:
                    current.append(p1)
            else:
                flush()
                current.append(p0)
                if math.hypot(p0[0] - p1[0], p0[1] - p1[1]) > 0.0001:
                    current.append(p1)
            if idx < len(intervals) - 1:
                flush()
    flush()
    return pieces


def erase_objects(objects, center, radius):
    kept = []
    for obj in objects:
        polys = world_polylines(obj)
        if not polys:
            continue
        pieces = []
        for poly in polys:
            pieces.extend(subtract_circle(poly, center, radius))
        untouched = len(pieces) == len(polys)
        if untouched:
            for pa, pb in zip(pieces, polys):
                if len(pa) != len(pb):
                    untouched = False
                    break
                for p1, p2 in zip(pa, pb):
                    if abs(p1[0] - p2[0]) > 1e-6 or abs(p1[1] - p2[1]) > 1e-6:
                        untouched = False
                        break
                if not untouched:
                    break
        if untouched:
            kept.append(obj)
        else:
            piece_tool = "highlighter" if obj["tool"] == "highlighter" else "pen"
            for piece in pieces:
                if len(piece) >= 2:
                    kept.append({"tool": piece_tool, "pts": piece, "color": obj["color"],
                                 "width": obj["width"], "angle": 0.0})
    return kept


# ----------------------------------------------------------------------------
# painting
# ----------------------------------------------------------------------------

def draw_object(p, obj, ox, oy):
    tool = obj["tool"]
    pts = [(float(x) - ox, float(y) - oy) for x, y in obj["pts"]]
    color = QColor(obj["color"])
    w = max(1.0, float(obj.get("width", 3.0)))
    angle = float(obj.get("angle", 0.0))
    if tool in FREEHAND_TOOLS:
        if len(pts) < 2:
            return
        if tool == "highlighter":
            color.setAlphaF(HIGHLIGHTER_ALPHA)
        p.setBrush(Qt.NoBrush)
        p.setPen(QPen(color, w, Qt.SolidLine, Qt.RoundCap, Qt.RoundJoin))
        p.drawPath(smooth_qpath(pts))
        return
    if len(pts) < 2:
        return
    cx = (pts[0][0] + pts[1][0]) / 2.0
    cy = (pts[0][1] + pts[1][1]) / 2.0
    p.save()
    if abs(angle) > 0.0001:
        p.translate(cx, cy)
        p.rotate(angle)
        p.translate(-cx, -cy)
    pen = QPen(color, w, Qt.SolidLine, Qt.RoundCap, Qt.RoundJoin)
    p.setPen(pen)
    p.setBrush(Qt.NoBrush)
    if tool == "rect":
        p.drawRect(QRectF(QPointF(pts[0][0], pts[0][1]), QPointF(pts[1][0], pts[1][1])).normalized())
    elif tool == "ellipse":
        p.drawEllipse(QRectF(QPointF(pts[0][0], pts[0][1]), QPointF(pts[1][0], pts[1][1])).normalized())
    elif tool == "line":
        p.drawLine(QPointF(*pts[0]), QPointF(*pts[1]))
    elif tool == "dashed":
        d1 = max(6.0, w * 3.0)
        d2 = max(5.0, w * 2.0)
        pen.setDashPattern([d1 / w, d2 / w])
        p.setPen(pen)
        p.drawLine(QPointF(*pts[0]), QPointF(*pts[1]))
    elif tool == "arrow":
        a, b = pts[0], pts[1]
        p.drawLine(QPointF(*a), QPointF(*b))
        p1, p2 = _arrow_head(a, b, w)
        p.drawLine(QPointF(*p1), QPointF(*b))
        p.drawLine(QPointF(*p2), QPointF(*b))
    elif tool == "triangle":
        tp = _triangle_pts(pts[0], pts[1])
        p.drawPolygon(QPolygonF([QPointF(*tp[0]), QPointF(*tp[1]), QPointF(*tp[2])]))
    p.restore()


def draw_eraser_indicator(p, cx, cy, r):
    r = max(r, 2.0)
    rect = QRectF(cx - r, cy - r, r * 2.0, r * 2.0)
    p.setPen(Qt.NoPen)
    p.setBrush(QColor(255, 255, 255, 26))
    p.drawEllipse(rect)
    p.setBrush(Qt.NoBrush)
    p.setPen(QPen(QColor(0, 0, 0, 204), 3.5))
    p.drawEllipse(rect)
    p.setPen(QPen(QColor(255, 255, 255, 242), 1.8))
    p.drawEllipse(rect)
    p.setPen(Qt.NoPen)
    p.setBrush(QColor(255, 255, 255))
    p.drawEllipse(QPointF(cx, cy), 1.5, 1.5)


def draw_selection(p, obj, ox, oy):
    center, hw, hh, angle = local_frame(obj)
    hs = handle_points(center, hw, hh, angle)
    local = [(x - ox, y - oy) for x, y in hs]
    box = QPolygonF([QPointF(*local[0]), QPointF(*local[2]), QPointF(*local[4]), QPointF(*local[6])])
    pen = QPen(QColor(10, 132, 255, 242), 1.5)
    pen.setDashPattern([5.0 / 1.5, 4.0 / 1.5])
    p.setPen(pen)
    p.setBrush(Qt.NoBrush)
    p.drawPolygon(box)
    for h in local:
        r = QRectF(h[0] - 4.5, h[1] - 4.5, 9.0, 9.0)
        p.setPen(QPen(QColor(10, 132, 255), 1.5))
        p.setBrush(QColor(255, 255, 255))
        p.drawRect(r)


def draw_ball_glyph(p, tool):
    """Icons inside the 46x46 floating ball (Qt y-down coordinates)."""
    white = QColor(255, 255, 255)
    p.save()
    if tool == "pen":
        d = 0.70710678
        c = 23.0

        def P(s, off):
            return QPointF(c + d * s - d * off, c - (d * s + d * off))

        poly = QPolygonF([P(-12, 0), P(-6.5, 3.1), P(9, 3.1), P(9, -3.1), P(-6.5, -3.1)])
        p.setPen(Qt.NoPen)
        p.setBrush(white)
        p.drawPolygon(poly)
        p.setPen(QPen(QColor(31, 31, 31, 242), 1.3))
        p.drawLine(P(4, 3.1), P(4, -3.1))
    elif tool == "highlighter":
        p.setBrush(Qt.NoBrush)
        p.setPen(QPen(white, 7, Qt.SolidLine, Qt.RoundCap))
        p.drawLine(QPointF(17, 31), QPointF(30, 17))
        p.setPen(QPen(white, 4, Qt.SolidLine, Qt.SquareCap))
        p.drawLine(QPointF(12, 34), QPointF(19, 28))
    elif tool == "laser":
        p.setPen(Qt.NoPen)
        p.setBrush(white)
        p.drawEllipse(QPointF(23, 23), 4, 4)
        p.setBrush(Qt.NoBrush)
        p.setPen(QPen(white, 2.2, Qt.SolidLine, Qt.RoundCap))
        for dx, dy in ((0, -1), (0, 1), (-1, 0), (1, 0)):
            p.drawLine(QPointF(23 + dx * 11, 23 + dy * 11), QPointF(23 + dx * 16, 23 + dy * 16))
    elif tool == "select":
        coords = [(16, 14), (16, 34), (21, 29), (25, 37), (29, 35), (25, 27), (32, 27)]
        p.setPen(Qt.NoPen)
        p.setBrush(white)
        p.drawPolygon(QPolygonF([QPointF(x, y) for x, y in coords]))
    elif tool == "rect":
        p.setBrush(Qt.NoBrush)
        p.setPen(QPen(white, 2.2))
        p.drawRoundedRect(QRectF(14, 15, 18, 16), 2, 2)
    elif tool == "ellipse":
        p.setBrush(Qt.NoBrush)
        p.setPen(QPen(white, 2.2))
        p.drawEllipse(QRectF(13, 15, 20, 16))
    elif tool == "line":
        p.setBrush(Qt.NoBrush)
        p.setPen(QPen(white, 2.4, Qt.SolidLine, Qt.RoundCap))
        p.drawLine(QPointF(14, 30), QPointF(32, 16))
    elif tool == "dashed":
        p.setBrush(Qt.NoBrush)
        pen = QPen(white, 2.4, Qt.SolidLine, Qt.RoundCap)
        pen.setDashPattern([4.0 / 2.4, 4.0 / 2.4])
        p.setPen(pen)
        p.drawLine(QPointF(14, 30), QPointF(32, 16))
    elif tool == "arrow":
        a = QPointF(13, 31)
        b = QPointF(32, 15)
        p.setBrush(Qt.NoBrush)
        p.setPen(QPen(white, 2.2, Qt.SolidLine, Qt.RoundCap, Qt.RoundJoin))
        p.drawLine(a, b)
        ang = math.atan2(b.y() - a.y(), b.x() - a.x())
        ln = 9.0
        p1 = QPointF(b.x() + math.cos(ang + math.pi - 0.5) * ln, b.y() + math.sin(ang + math.pi - 0.5) * ln)
        p2 = QPointF(b.x() + math.cos(ang + math.pi + 0.5) * ln, b.y() + math.sin(ang + math.pi + 0.5) * ln)
        p.drawLine(p1, b)
        p.drawLine(b, p2)
    elif tool == "triangle":
        p.setBrush(Qt.NoBrush)
        p.setPen(QPen(white, 2.2, Qt.SolidLine, Qt.RoundCap, Qt.RoundJoin))
        p.drawPolygon(QPolygonF([QPointF(23, 14), QPointF(13, 32), QPointF(33, 32)]))
    p.restore()


def make_app_icon():
    icon = QIcon()
    for sz in (16, 24, 32, 48, 64, 128, 256):
        pm = QPixmap(sz, sz)
        pm.fill(Qt.transparent)
        p = QPainter(pm)
        p.setRenderHint(QPainter.Antialiasing, True)
        p.scale(sz / 46.0, sz / 46.0)
        outer = QRectF(3, 3, 40, 40)
        p.setPen(Qt.NoPen)
        p.setBrush(QColor("#1C1C1E"))
        p.drawEllipse(outer)
        p.setBrush(Qt.NoBrush)
        p.setPen(QPen(QColor("#FF3B30"), 2.5))
        p.drawEllipse(outer)
        draw_ball_glyph(p, "pen")
        p.end()
        icon.addPixmap(pm)
    return icon


def raise_topmost(w):
    try:
        user32.SetWindowPos(int(w.winId()), HWND_TOPMOST, 0, 0, 0, 0,
                            SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE)
    except Exception:
        pass


def is_above(a, b):
    ha, hb = int(a.winId()), int(b.winId())
    h = user32.GetWindow(hb, GW_HWNDPREV)
    while h:
        if h == ha:
            return True
        h = user32.GetWindow(h, GW_HWNDPREV)
    return False


# ----------------------------------------------------------------------------
# Overlay: one transparent topmost window per monitor
# ----------------------------------------------------------------------------

class Overlay(QWidget):
    def __init__(self, mgr, screen):
        super().__init__(None, Qt.FramelessWindowHint | Qt.WindowStaysOnTopHint | Qt.Tool)
        self.mgr = mgr
        self.target_screen = screen
        self.setAttribute(Qt.WA_TranslucentBackground, True)
        self.setAttribute(Qt.WA_ShowWithoutActivating, True)
        self.setAttribute(Qt.WA_NoSystemBackground, True)
        self.setFocusPolicy(Qt.StrongFocus)
        self.setCursor(QCursor(Qt.CrossCursor))

        # Make sure the top-level window is created on the right monitor:
        # a QWidget without a parent defaults to the primary screen and on
        # mixed-DPI setups that can scale/misplace its geometry.
        try:
            self.setScreen(screen)
        except Exception:
            pass

        geo = screen.geometry()
        self.ox, self.oy = geo.x(), geo.y()
        self.lw, self.lh = geo.width(), geo.height()
        self.dpr = float(screen.devicePixelRatio())
        self.setGeometry(geo)
        self._expected_native = None

        pw = max(1, int(round(self.lw * self.dpr)))
        ph = max(1, int(round(self.lh * self.dpr)))
        self.ink = QImage(pw, ph, QImage.Format.Format_ARGB32_Premultiplied)
        self.ink.setDevicePixelRatio(self.dpr)
        self.ink.fill(Qt.transparent)

        self.edit_drag = None
        self._hold_timer = QTimer(self)
        self._hold_timer.setInterval(80)
        self._hold_timer.timeout.connect(self._check_hold_straighten)
        self._last_move_time = 0.0
        self._hold_straightened = False
        self._laser_stroke = None

    # ---- native placement monitoring ----
    def _native_metrics(self):
        try:
            hwnd = int(self.winId())
            r = wintypes.RECT()
            if not user32.GetWindowRect(hwnd, ctypes.byref(r)):
                return None
            return (int(r.left), int(r.top), int(r.right - r.left), int(r.bottom - r.top),
                    int(user32.GetDpiForWindow(hwnd)))
        except Exception:
            return None

    def check_geometry(self):
        """True while this overlay is still on its monitor with the right size/DPI."""
        cur = self._native_metrics()
        if cur is None:
            return True
        x, y, w, h, dpi = cur
        exp_w = max(1, int(round(self.lw * self.dpr)))
        exp_h = max(1, int(round(self.lh * self.dpr)))
        exp_dpi = int(round(96.0 * self.dpr))
        if abs(w - exp_w) > 2 or abs(h - exp_h) > 2 or abs(dpi - exp_dpi) > 1:
            return False
        if self._expected_native is None:
            self._expected_native = cur
            return True
        return cur == self._expected_native

    # ---- ink cache ----
    def rebuild(self):
        self.ink.fill(Qt.transparent)
        if self.mgr.objects:
            p = QPainter(self.ink)
            p.setRenderHint(QPainter.Antialiasing, True)
            for o in self.mgr.objects:
                draw_object(p, o, self.ox, self.oy)
            p.end()
        self.update()

    def set_cursor_for_tool(self, cursor):
        self.setCursor(cursor)

    def paintEvent(self, e):
        mgr = self.mgr
        p = QPainter(self)
        p.setRenderHint(QPainter.Antialiasing, True)
        p.drawImage(0, 0, self.ink)
        if mgr.current is not None:
            draw_object(p, mgr.current, self.ox, self.oy)
        self._draw_lasers(p)
        if mgr.erasing and mgr.eraser_pos is not None:
            draw_eraser_indicator(p, mgr.eraser_pos[0] - self.ox, mgr.eraser_pos[1] - self.oy,
                                  mgr.eraser_diameter / 2.0)
        if mgr.tool == "select" and mgr.selected is not None and mgr.selected < len(mgr.objects):
            obj = mgr.objects[mgr.selected]
            center = local_frame(obj)[0]
            if self.ox <= center[0] <= self.ox + self.lw and self.oy <= center[1] <= self.oy + self.lh:
                draw_selection(p, obj, self.ox, self.oy)
        # Windows: every pixel needs alpha >= 1 so transparent areas stay clickable
        p.setRenderHint(QPainter.Antialiasing, False)
        p.setCompositionMode(QPainter.CompositionMode_Plus)
        p.fillRect(QRectF(-2, -2, self.lw + 4, self.lh + 4), QColor(0, 0, 0, 1))
        p.end()

    def _draw_lasers(self, p):
        now = time.monotonic()
        for s in self.mgr.laser_strokes:
            age = now - s["start"]
            k = max(0.0, 1.0 - age / s["life"])
            if k <= 0.0:
                continue
            col = QColor(s["color"])
            w = float(s["width"])
            pts = [(x - self.ox, y - self.oy) for x, y in s["pts"]]
            if len(pts) < 2:
                if pts:
                    r = w * 0.9
                    p.setPen(Qt.NoPen)
                    c = QColor(col)
                    c.setAlphaF(0.35 * k)
                    p.setBrush(c)
                    p.drawEllipse(QPointF(pts[0][0], pts[0][1]), r * 1.8, r * 1.8)
                    c = QColor(col)
                    c.setAlphaF(0.95 * k)
                    p.setBrush(c)
                    p.drawEllipse(QPointF(pts[0][0], pts[0][1]), r, r)
                    c = QColor(255, 255, 255)
                    c.setAlphaF(0.8 * k)
                    p.setBrush(c)
                    p.drawEllipse(QPointF(pts[0][0], pts[0][1]), r * 0.45, r * 0.45)
                continue
            path = smooth_qpath(pts)
            p.setBrush(Qt.NoBrush)
            passes = [(w * 2.8, QColor(col), 0.22 * k),
                      (w, QColor(col), 0.95 * k),
                      (max(1.0, w * 0.38), QColor(255, 255, 255), 0.75 * k)]
            for lw, c, a in passes:
                c.setAlphaF(a)
                p.setPen(QPen(c, lw, Qt.SolidLine, Qt.RoundCap, Qt.RoundJoin))
                p.drawPath(path)

    # ---- native click-through ----
    def set_click_through(self, on):
        hwnd = int(self.winId())
        ex = user32.GetWindowLongPtrW(hwnd, GWL_EXSTYLE)
        new = (ex | WS_EX_TRANSPARENT) if on else (ex & ~WS_EX_TRANSPARENT)
        if new != ex:
            user32.SetWindowLongPtrW(hwnd, GWL_EXSTYLE, new)
            user32.SetWindowPos(hwnd, 0, 0, 0, 0, 0,
                                SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE | SWP_FRAMECHANGED)

    # ---- keyboard ----
    def keyPressEvent(self, e):
        mgr = self.mgr
        ctrl = bool(e.modifiers() & Qt.ControlModifier)
        if ctrl and e.key() == Qt.Key_Z:
            if e.modifiers() & Qt.ShiftModifier:
                mgr.redo()
            else:
                mgr.undo()
            e.accept()
            return
        if ctrl and e.key() == Qt.Key_Y:
            mgr.redo()
            e.accept()
            return
        if e.key() in (Qt.Key_Delete, Qt.Key_Backspace):
            if mgr.tool == "select" and mgr.selected is not None:
                mgr.delete_selected()
            else:
                mgr.undo()
            e.accept()
            return
        super().keyPressEvent(e)

    # ---- input ----
    def mousePressEvent(self, e):
        mgr = self.mgr
        if mgr.mode != "draw":
            e.ignore()
            return
        gp = e.globalPosition()
        gx, gy = gp.x(), gp.y()
        if e.button() == Qt.LeftButton:
            mgr.collapse_panel()
            mgr.activate_overlay(self)
            tool = mgr.tool
            if tool == "select":
                self._select_press(mgr, gx, gy)
                e.accept()
                return
            if tool == "laser":
                stroke = {"pts": [(gx, gy)], "color": mgr.color, "width": max(2.0, mgr.width),
                          "start": time.monotonic(), "life": mgr.laser_life}
                mgr.laser_strokes.append(stroke)
                self._laser_stroke = stroke
                mgr.touch()
                e.accept()
                return
            if tool in FREEHAND_TOOLS:
                mgr.current = {"tool": tool, "color": mgr.color, "width": mgr.width,
                               "pts": [(gx, gy)], "angle": 0.0}
                if tool == "pen":
                    self._start_hold_timer()
            else:
                mgr.current = {"tool": tool, "color": mgr.color, "width": mgr.width,
                               "pts": [(gx, gy), (gx, gy)], "angle": 0.0}
            mgr.touch()
            e.accept()
        elif e.button() == Qt.RightButton:
            mgr.collapse_panel()
            mgr.activate_overlay(self)
            mgr.begin_erase_session()
            mgr.erasing = True
            mgr.eraser_pos = (gx, gy)
            scale = mgr.scale
            mgr.eraser_diameter = mgr.eraser_fixed_size if mgr.eraser_fixed_mode else 25.0 * scale
            mgr._last_erase_pos = (gx, gy)
            mgr._last_erase_time = time.monotonic()
            mgr.eraser_radius = max(mgr.eraser_diameter / 2.0, 2.0)
            mgr.erase_at(gx, gy, mgr.eraser_diameter / 2.0)
            self.update()
            e.accept()

    def mouseMoveEvent(self, e):
        mgr = self.mgr
        if mgr.mode != "draw":
            return
        gp = e.globalPosition()
        gx, gy = gp.x(), gp.y()
        if mgr.erasing:
            self._continue_erase(mgr, gx, gy)
            return
        if mgr.tool == "select":
            if self.edit_drag is not None:
                self._handle_edit_drag(mgr, gx, gy)
            return
        if mgr.tool == "laser":
            if self._laser_stroke is not None:
                last = self._laser_stroke["pts"][-1]
                if math.hypot(gx - last[0], gy - last[1]) >= 2.0:
                    self._laser_stroke["pts"].append((gx, gy))
                    mgr.touch()
            return
        cur = mgr.current
        if cur is None or not (e.buttons() & Qt.LeftButton):
            return
        if cur["tool"] in FREEHAND_TOOLS:
            pts = cur["pts"]
            if cur["tool"] == "pen" and self._hold_straightened:
                cur["pts"] = [pts[0], mgr.snapped((gx, gy))]
            else:
                last = pts[-1]
                if math.hypot(gx - last[0], gy - last[1]) >= 2.0:
                    pts.append((gx, gy))
                    if cur["tool"] == "pen":
                        self._last_move_time = time.monotonic()
            self.update()
        else:
            if len(cur["pts"]) >= 2:
                if cur["tool"] in ("line", "dashed", "arrow"):
                    cur["pts"][1] = mgr.snapped((gx, gy))
                else:
                    cur["pts"][1] = (gx, gy)
                self.update()

    def _continue_erase(self, mgr, gx, gy):
        now = time.monotonic()
        dt = max(now - mgr._last_erase_time, 0.001)
        dist = math.hypot(gx - mgr._last_erase_pos[0], gy - mgr._last_erase_pos[1])
        speed = dist / dt
        scale = mgr.scale
        if mgr.eraser_fixed_mode:
            target = mgr.eraser_fixed_size
        else:
            if speed <= 30:
                d = max(25.0, speed * 2.33 + 2.33)
            else:
                d = min(200.0, speed + 30.0)
            target = d * scale
        delta = (target - mgr.eraser_diameter) / 50.0
        if mgr.eraser_diameter < target:
            mgr.eraser_diameter += max(0.1, delta)
        elif mgr.eraser_diameter > target:
            mgr.eraser_diameter += min(-0.1, delta)
        mgr._last_erase_pos = (gx, gy)
        mgr._last_erase_time = now
        mgr.eraser_pos = (gx, gy)
        mgr.erase_at(gx, gy, mgr.eraser_diameter / 2.0)
        self.update()

    def mouseReleaseEvent(self, e):
        mgr = self.mgr
        if e.button() == Qt.RightButton and mgr.erasing:
            mgr.erasing = False
            mgr.eraser_pos = None
            mgr.end_erase_session()
            self.update()
            return
        gp = e.globalPosition()
        gx, gy = gp.x(), gp.y()
        if mgr.tool == "select":
            if e.button() == Qt.LeftButton and self.edit_drag is not None:
                self.edit_drag = None
                mgr.save()
                self.update()
            return
        if mgr.tool == "laser":
            if e.button() == Qt.LeftButton:
                self._laser_stroke = None
                self.update()
            return
        cur = mgr.current
        if cur is None or e.button() != Qt.LeftButton:
            return
        if self._hold_timer.isActive():
            self._hold_timer.stop()
        tool = cur["tool"]
        if tool == "pen":
            pts = [tuple(p) for p in cur["pts"]]
            if not pts:
                pts = [(gx, gy)]
            last = pts[-1]
            if math.hypot(gx - last[0], gy - last[1]) > 0.5:
                pts.append((gx, gy))
            mgr.current = None
            self._hold_straightened = False
            obj = mgr.finalize_pen(pts)
            if len(obj["pts"]) >= 2:
                mgr.commit_object(obj)
            else:
                mgr.touch()
        elif tool == "highlighter":
            pts = [tuple(p) for p in cur["pts"]]
            if not pts:
                pts = [(gx, gy)]
            last = pts[-1]
            if math.hypot(gx - last[0], gy - last[1]) > 0.5:
                pts.append((gx, gy))
            mgr.current = None
            self._hold_straightened = False
            if len(pts) >= 2:
                obj = {"tool": "highlighter", "pts": pts, "color": cur["color"],
                       "width": cur["width"], "angle": 0.0}
                mgr.commit_object(obj)
            else:
                mgr.touch()
        else:
            pts = cur["pts"]
            end = (gx, gy)
            if tool in ("line", "dashed", "arrow"):
                end = mgr.snapped((gx, gy))
                pts[0] = mgr.snapped(tuple(pts[0]))
            pts[1] = end
            mgr.current = None
            self._hold_straightened = False
            s = pts[0]
            if math.hypot(end[0] - s[0], end[1] - s[1]) >= 4.0:
                cur["pts"] = [tuple(pts[0]), tuple(pts[1])]
                mgr.commit_object(cur)
            else:
                mgr.touch()

    # ---- selection ----
    def _select_press(self, mgr, gx, gy):
        idx = mgr.selected
        if idx is not None and idx < len(mgr.objects):
            obj = mgr.objects[idx]
            center, hw, hh, angle = local_frame(obj)
            hs = handle_points(center, hw, hh, angle)
            for hi, h in enumerate(hs):
                if math.hypot(gx - h[0], gy - h[1]) <= 11.0:
                    mgr.push_undo()
                    self.edit_drag = {"kind": "resize", "handle": hi,
                                      "original": copy.deepcopy(obj),
                                      "center": center, "hw": hw, "hh": hh, "angle": angle}
                    return
            lv = rot_vec(gx - center[0], gy - center[1], -angle)
            if abs(lv[0]) <= hw + 6.0 and abs(lv[1]) <= hh + 6.0:
                mgr.push_undo()
                self.edit_drag = {"kind": "move", "origin": (gx, gy),
                                  "original": copy.deepcopy(obj)}
                return
        new_idx = None
        for i in range(len(mgr.objects) - 1, -1, -1):
            if hit_object(mgr.objects[i], (gx, gy)):
                new_idx = i
                break
        mgr.set_selected(new_idx)

    def _handle_edit_drag(self, mgr, gx, gy):
        drag = self.edit_drag
        idx = mgr.selected
        if drag is None or idx is None or idx >= len(mgr.objects):
            return
        if drag["kind"] == "move":
            origin = drag["origin"]
            dx, dy = gx - origin[0], gy - origin[1]
            if abs(dx) < 0.2 and abs(dy) < 0.2:
                return
            obj = copy.deepcopy(drag["original"])
            obj["pts"] = [(p[0] + dx, p[1] + dy) for p in obj["pts"]]
            mgr.objects[idx] = obj
            mgr.rebuild()
        else:
            handle = drag["handle"]
            original = drag["original"]
            center = drag["center"]
            hw, hh, angle = drag["hw"], drag["hh"], drag["angle"]
            vx, vy = rot_vec(gx - center[0], gy - center[1], -angle)
            ox, oy = HANDLE_OFFSETS[handle]
            x0, x1 = -hw, hw
            y0, y1 = -hh, hh
            if ox < 0:
                x0 = min(vx, x1 - 4.0)
            elif ox > 0:
                x1 = max(vx, x0 + 4.0)
            if oy < 0:
                y0 = min(vy, y1 - 4.0)
            elif oy > 0:
                y1 = max(vy, y0 + 4.0)
            cl = ((x0 + x1) / 2.0, (y0 + y1) / 2.0)
            nw, nh = (x1 - x0) / 2.0, (y1 - y0) / 2.0
            rcx, rcy = rot_vec(cl[0], cl[1], angle)
            nc = (center[0] + rcx, center[1] + rcy)
            obj = copy.deepcopy(original)
            if is_shape(original["tool"]):
                obj["pts"] = [(nc[0] - nw, nc[1] - nh), (nc[0] + nw, nc[1] + nh)]
            else:
                sx = nw / max(hw, 0.5)
                sy = nh / max(hh, 0.5)
                new_pts = []
                for p in original["pts"]:
                    lx, ly = rot_vec(p[0] - center[0], p[1] - center[1], -angle)
                    wx, wy = rot_vec(lx * sx, ly * sy, angle)
                    new_pts.append((nc[0] + wx, nc[1] + wy))
                obj["pts"] = new_pts
            mgr.objects[idx] = obj
            mgr.rebuild()

    # ---- hold to straighten ----
    def _start_hold_timer(self):
        self._last_move_time = time.monotonic()
        self._hold_straightened = False
        self._hold_timer.start()

    def _stop_hold_timer(self, keep_flag=False):
        self._hold_timer.stop()
        if not keep_flag:
            self._hold_straightened = False

    def _check_hold_straighten(self):
        mgr = self.mgr
        if mgr.mode != "draw" or mgr.tool != "pen" or not mgr.smart_straighten or self._hold_straightened:
            return
        ip = mgr.current
        if ip is None or ip.get("tool") != "pen":
            return
        if time.monotonic() - self._last_move_time < 0.6:
            return
        pts = [tuple(p) for p in ip["pts"]]
        if len(pts) < 2 or not looks_like_line(pts, mgr.scale):
            return
        a = mgr.snapped(pts[0])
        b = pts[-1]
        self._hold_straightened = True
        ip["tool"] = "line"
        ip["pts"] = [a, b]
        mgr.touch()


# ----------------------------------------------------------------------------
# Floating UI: ball / panel / color popover / history popover
# ----------------------------------------------------------------------------

class Ball(QWidget):
    SIZE = 46

    def __init__(self, mgr):
        super().__init__(None, Qt.FramelessWindowHint | Qt.WindowStaysOnTopHint | Qt.Tool |
                         Qt.WindowDoesNotAcceptFocus)
        self.mgr = mgr
        self.setAttribute(Qt.WA_TranslucentBackground, True)
        self.setAttribute(Qt.WA_ShowWithoutActivating, True)
        self.setFixedSize(self.SIZE, self.SIZE)
        self.setCursor(Qt.PointingHandCursor)
        self.setToolTip("点击展开面板 · 拖动移动")
        self._drag_offset = None
        self._press_global = None
        self._moved = False

    def paintEvent(self, e):
        p = QPainter(self)
        p.setRenderHint(QPainter.Antialiasing, True)
        r = QRectF(self.rect()).adjusted(3, 3, -3, -3)
        p.setPen(Qt.NoPen)
        p.setBrush(QColor(31, 31, 31, 230))
        p.drawEllipse(r)
        p.setBrush(Qt.NoBrush)
        p.setPen(QPen(QColor(self.mgr.color), 2.5))
        p.drawEllipse(r)
        draw_ball_glyph(p, self.mgr.tool)
        p.end()

    def mousePressEvent(self, e):
        if e.button() == Qt.LeftButton:
            gp = e.globalPosition().toPoint()
            self._drag_offset = gp - self.frameGeometry().topLeft()
            self._press_global = gp
            self._moved = False
            e.accept()

    def mouseMoveEvent(self, e):
        if self._drag_offset is not None and (e.buttons() & Qt.LeftButton):
            gp = e.globalPosition().toPoint()
            if not self._moved and (gp - self._press_global).manhattanLength() > 4:
                self._moved = True
                self.mgr.hide_color_popover()
                self.mgr.hide_history()
            if self._moved:
                self.move(gp - self._drag_offset)
                self.mgr.align_panel()
            e.accept()

    def mouseReleaseEvent(self, e):
        if e.button() == Qt.LeftButton and self._drag_offset is not None:
            moved = self._moved
            self._drag_offset = None
            self._moved = False
            if moved:
                self.mgr.save()
            else:
                self.mgr.toggle_panel_from_ball()
            e.accept()


class PanelButton(QPushButton):
    def __init__(self, text, w, h=30):
        super().__init__(text, None)
        self.setFixedSize(w, h)
        self.setCursor(Qt.PointingHandCursor)
        self.setFocusPolicy(Qt.NoFocus)
        self.setFlat(True)
        self._checked = False
        self._checked_color = QColor("#0A84FF")
        self._hover = False

    def set_checked_visual(self, checked, color=None):
        if color is not None:
            self._checked_color = QColor(color)
        if self._checked != checked:
            self._checked = checked
            self.update()

    def enterEvent(self, e):
        self._hover = True
        self.update()

    def leaveEvent(self, e):
        self._hover = False
        self.update()

    def paintEvent(self, e):
        p = QPainter(self)
        p.setRenderHint(QPainter.Antialiasing, True)
        rect = QRectF(self.rect()).adjusted(0.5, 0.5, -0.5, -0.5)
        if not self.isEnabled():
            bg = QColor(51, 51, 51)
        elif self._checked:
            bg = self._checked_color
        elif self.isDown():
            bg = QColor("#3A3A3C")
        elif self._hover:
            bg = QColor("#5C5C5E")
        else:
            bg = QColor("#4D4D4E")
        p.setPen(Qt.NoPen)
        p.setBrush(bg)
        p.drawRoundedRect(rect, 7, 7)
        if self.isEnabled():
            p.setPen(QColor("#FFFFFF"))
        else:
            p.setPen(QColor(255, 255, 255, 105))
        p.setFont(ui_font(12, QFont.Weight.Medium))
        p.drawText(self.rect(), Qt.AlignCenter, self.text())
        p.end()


class Swatch(QWidget):
    def __init__(self, mgr):
        super().__init__()
        self.mgr = mgr
        self.setFixedSize(28, 26)
        self.setCursor(Qt.PointingHandCursor)
        self.setToolTip("选择颜色")
        self.setFocusPolicy(Qt.NoFocus)

    def paintEvent(self, e):
        p = QPainter(self)
        p.setRenderHint(QPainter.Antialiasing, True)
        r = QRectF(2, 2, 24, 22)
        p.setPen(QPen(QColor(255, 255, 255, 217), 1.6))
        p.setBrush(QColor(self.mgr.color))
        p.drawRoundedRect(r, 5, 5)
        p.end()

    def mousePressEvent(self, e):
        if e.button() == Qt.LeftButton:
            self.mgr._ui_press_guard = True
            self.mgr.toggle_color_popover()
            e.accept()


class Panel(QWidget):
    W, H = 824, 164

    def __init__(self, mgr):
        super().__init__(None, Qt.FramelessWindowHint | Qt.WindowStaysOnTopHint | Qt.Tool |
                         Qt.WindowDoesNotAcceptFocus)
        self.mgr = mgr
        self.setAttribute(Qt.WA_TranslucentBackground, True)
        self.setAttribute(Qt.WA_ShowWithoutActivating, True)
        self.setFixedSize(self.W, self.H)
        self.setFocusPolicy(Qt.NoFocus)

        self.tool_btns = {}
        self.sel_btns = {}

        # Row A (y=10, h=28)
        y = 10
        self.btn_draw = self._btn("绘制模式", 12, y, 84, 28)
        self.btn_draw.clicked.connect(lambda: mgr.set_mode("draw"))
        self.btn_pass = self._btn("穿透模式", 100, y, 84, 28)
        self.btn_pass.clicked.connect(mgr.set_pass)
        tip = QLabel("左键画 · 右键拖擦 · F8 切换绘制/穿透", self)
        tip.setGeometry(196, 14, 430, 20)
        tip.setStyleSheet('color:#B8B8BC; font-size:11px; background:transparent;'
                          'font-family:"Microsoft YaHei UI";')
        tip.setAttribute(Qt.WA_TransparentForMouseEvents, True)
        self.btn_hide = self._btn("隐藏球", 650, y, 74, 28)
        self.btn_hide.clicked.connect(mgr.toggle_ball)
        self.btn_quit = self._btn("退出", 730, y, 82, 28)
        self.btn_quit.clicked.connect(mgr.quit)

        # Row B (y=48, h=30)
        y = 48
        for i, (key, name) in enumerate(TOOLS):
            b = self._btn(name, 12 + i * 59, y, 54, 30)
            b.clicked.connect(lambda _=False, k=key: mgr.select_tool(k))
            self.tool_btns[key] = b
        self.swatch = Swatch(mgr)
        self.swatch.setParent(self)
        self.swatch.move(610, 50)
        self.swatch.show()
        self.btn_wdown = self._btn("−", 648, y, 26, 30)
        self.btn_wdown.setToolTip("减小粗细")
        self.btn_wdown.clicked.connect(mgr.width_down)
        self.lbl_w = QLabel("3", self)
        self.lbl_w.setGeometry(676, y, 34, 30)
        self.lbl_w.setAlignment(Qt.AlignCenter)
        self.lbl_w.setStyleSheet('color:#FFFFFF; font-size:12px; font-weight:bold; background:transparent;')
        self.btn_wup = self._btn("+", 710, y, 26, 30)
        self.btn_wup.setToolTip("增大粗细")
        self.btn_wup.clicked.connect(mgr.width_up)

        # Row C (y=88, h=30)
        y = 88
        self.btn_undo = self._btn("撤销", 12, y, 54)
        self.btn_undo.setToolTip("撤销 (Ctrl+Z / Delete)")
        self.btn_undo.clicked.connect(mgr.undo)
        self.btn_redo = self._btn("重做", 70, y, 54)
        self.btn_redo.setToolTip("重做 (Ctrl+Shift+Z)")
        self.btn_redo.clicked.connect(mgr.redo)
        self.btn_clear = self._btn("清空", 128, y, 54)
        self.btn_clear.clicked.connect(mgr.clear_all)
        self.btn_history = self._btn("历史", 186, y, 54)
        self.btn_history.clicked.connect(mgr.toggle_history_popover)
        self.btn_export = self._btn("导出", 244, y, 54)
        self.btn_export.setToolTip("导出透明背景 PNG")
        self.btn_export.clicked.connect(mgr.export_png)
        self.btn_smart = self._btn("智能线", 310, y, 78)
        self.btn_smart.setToolTip("手绘接近直线自动变直线，端点吸附")
        self.btn_smart.clicked.connect(mgr.toggle_smart)
        self.btn_eraser = self._btn("橡皮·速度", 394, y, 92)
        self.btn_eraser.setToolTip("切换橡皮：速度 / 固定大小")
        self.btn_eraser.clicked.connect(mgr.toggle_eraser_mode)
        op_label = QLabel("面板透明度", self)
        op_label.setGeometry(496, y + 6, 68, 18)
        op_label.setStyleSheet('color:#B8B8BC; font-size:11px; background:transparent;'
                               'font-family:"Microsoft YaHei UI";')
        op_label.setAttribute(Qt.WA_TransparentForMouseEvents, True)
        self.slider = QSlider(Qt.Horizontal, self)
        self.slider.setGeometry(566, y + 3, 110, 24)
        self.slider.setRange(40, 100)
        self.slider.setValue(100)
        self.slider.setFocusPolicy(Qt.NoFocus)
        self.slider.setStyleSheet(
            'QSlider { background: transparent; }'
            'QSlider::groove:horizontal { height: 4px; background: #4A4A4E; border-radius: 2px; }'
            'QSlider::sub-page:horizontal { background: #0A84FF; border-radius: 2px; }'
            'QSlider::handle:horizontal { width: 12px; margin: -4px 0; border-radius: 6px; background: #FFFFFF; }')
        self.slider.valueChanged.connect(lambda v: mgr.set_panel_opacity(v / 100.0))
        self.btn_laser = self._btn("激光 0.9s", 690, y, 86)
        self.btn_laser.setToolTip("切换激光笔淡出时长")
        self.btn_laser.clicked.connect(mgr.cycle_laser_life)

        # Row D (y=126, h=30): selection actions
        y = 126
        specs = [
            ("cancel", "取消", 12, 50, mgr.cancel_selection),
            ("rotL", "−45°", 66, 54, lambda: mgr.rotate_selected(-45)),
            ("rotR", "+45°", 124, 54, lambda: mgr.rotate_selected(45)),
            ("rot90", "90°", 182, 54, lambda: mgr.rotate_selected(90)),
            ("flipH", "左右翻", 240, 60, lambda: mgr.flip_selected(True)),
            ("flipV", "上下翻", 304, 60, lambda: mgr.flip_selected(False)),
            ("delete", "删除", 368, 54, mgr.delete_selected),
        ]
        for key, text, x, w, cb in specs:
            b = self._btn(text, x, y, w)
            b.clicked.connect(cb)
            self.sel_btns[key] = b
        self.sel_hint = QLabel("", self)
        self.sel_hint.setGeometry(432, y + 6, 380, 18)
        self.sel_hint.setStyleSheet('color:#B8B8BC; font-size:11px; background:transparent;'
                                    'font-family:"Microsoft YaHei UI";')
        self.refresh()

    def _btn(self, text, x, y, w, h=30):
        b = PanelButton(text, w, h)
        b.setParent(self)
        b.move(x, y)
        b.show()
        return b

    def paintEvent(self, e):
        p = QPainter(self)
        p.setRenderHint(QPainter.Antialiasing, True)
        r = QRectF(1, 1, self.W - 2, self.H - 2)
        p.setPen(QPen(QColor(255, 255, 255, 28), 1))
        p.setBrush(QColor(33, 33, 33, 246))
        p.drawRoundedRect(r, 12, 12)
        p.end()

    def refresh(self):
        m = self.mgr
        for k, b in self.tool_btns.items():
            b.set_checked_visual(k == m.tool, "#FF3B30")
        self.btn_draw.set_checked_visual(m.mode == "draw", "#0A84FF")
        self.btn_pass.set_checked_visual(m.mode == "pass", "#0A84FF")
        self.swatch.update()
        self.lbl_w.setText(str(int(round(m.width))))
        self.btn_hide.setText("隐藏球" if m.ball.isVisible() else "显示球")
        self.btn_undo.setEnabled(bool(m.undo_stack))
        self.btn_redo.setEnabled(bool(m.redo_stack))
        self.btn_smart.set_checked_visual(bool(m.smart_straighten), "#058557")
        self.btn_eraser.set_checked_visual(bool(m.eraser_fixed_mode), "#0A84FF")
        self.btn_eraser.setText("橡皮·固定" if m.eraser_fixed_mode else "橡皮·速度")
        val = int(round(m.panel_opacity * 100))
        if self.slider.value() != val:
            self.slider.blockSignals(True)
            self.slider.setValue(val)
            self.slider.blockSignals(False)
        self.btn_laser.setText("激光 %.1fs" % m.laser_life)

        editing = m.tool == "select"
        has_sel = editing and m.selected is not None
        for b in self.sel_btns.values():
            b.setVisible(editing)
            b.setEnabled(has_sel)
        if not editing:
            self.sel_hint.setText("选「选择」后可点图形：拖控制点缩放、拖内部移动")
        elif has_sel:
            self.sel_hint.setText("已选中：可缩放 / 旋转 / 翻转 / 删除")
        else:
            self.sel_hint.setText("点击一个图形选中它")


class Palette(QWidget):
    PAD, DOT, SPACING = 12, 22, 28

    def __init__(self, mgr):
        super().__init__(None, Qt.FramelessWindowHint | Qt.WindowStaysOnTopHint | Qt.Tool |
                         Qt.WindowDoesNotAcceptFocus)
        self.mgr = mgr
        self.setAttribute(Qt.WA_TranslucentBackground, True)
        self.setAttribute(Qt.WA_ShowWithoutActivating, True)
        w = self.PAD * 2 + self.SPACING * (len(PALETTE) - 1) + self.DOT
        self.setFixedSize(w, 46)
        self.setCursor(Qt.PointingHandCursor)

    def _center_x(self, i):
        return self.PAD + self.SPACING * i + self.DOT / 2.0

    def paintEvent(self, e):
        p = QPainter(self)
        p.setRenderHint(QPainter.Antialiasing, True)
        p.setPen(QPen(QColor(255, 255, 255, 28), 1))
        p.setBrush(QColor(33, 33, 33, 248))
        p.drawRoundedRect(QRectF(1, 1, self.width() - 2, self.height() - 2), 12, 12)
        cy = self.height() / 2.0
        for i, c in enumerate(PALETTE):
            cx = self._center_x(i)
            p.setPen(QPen(QColor(0, 0, 0, 90), 1))
            p.setBrush(QColor(c))
            p.drawEllipse(QPointF(cx, cy), self.DOT / 2.0, self.DOT / 2.0)
            if c == self.mgr.color:
                p.setBrush(Qt.NoBrush)
                p.setPen(QPen(QColor(255, 255, 255, 235), 1.7))
                p.drawEllipse(QPointF(cx, cy), self.DOT / 2.0 + 2.0, self.DOT / 2.0 + 2.0)
        p.end()

    def mousePressEvent(self, e):
        if e.button() != Qt.LeftButton:
            return
        self.mgr._ui_press_guard = True
        x = e.position().x()
        idx = int(round((x - self.PAD - self.DOT / 2.0) / self.SPACING))
        if 0 <= idx < len(PALETTE) and abs(x - self._center_x(idx)) <= self.SPACING / 2.0 + 2:
            self.mgr.select_color(idx)
        e.accept()


class HistoryView(QWidget):
    HEADER = 30
    ROW = 34
    FOOTER = 34
    EMPTY = 40
    WIDTH = 300

    def __init__(self, mgr):
        super().__init__(None, Qt.FramelessWindowHint | Qt.WindowStaysOnTopHint | Qt.Tool |
                         Qt.WindowDoesNotAcceptFocus)
        self.mgr = mgr
        self.setAttribute(Qt.WA_TranslucentBackground, True)
        self.setAttribute(Qt.WA_ShowWithoutActivating, True)
        self.setFixedSize(self.WIDTH, self.HEADER + self.EMPTY + self.FOOTER)
        self.rows = []

    def set_rows(self, rows):
        self.rows = rows
        content_h = len(rows) * self.ROW if rows else self.EMPTY
        self.setFixedSize(self.WIDTH, self.HEADER + content_h + self.FOOTER)
        self.update()

    def paintEvent(self, e):
        p = QPainter(self)
        p.setRenderHint(QPainter.Antialiasing, True)
        w, h = self.width(), self.height()
        p.setPen(QPen(QColor(255, 255, 255, 28), 1))
        p.setBrush(QColor(33, 33, 33, 248))
        p.drawRoundedRect(QRectF(1, 1, w - 2, h - 2), 12, 12)
        p.setPen(QColor(173, 173, 177))
        p.setFont(ui_font(11, QFont.Weight.DemiBold))
        p.drawText(QRectF(14, 6, w - 28, 18), Qt.AlignLeft | Qt.AlignVCenter, "历史画板 · 点一行恢复")
        y_top = self.HEADER
        if not self.rows:
            p.setPen(QColor(153, 153, 158))
            p.setFont(ui_font(12))
            p.drawText(QRectF(14, y_top, w - 28, self.EMPTY), Qt.AlignLeft | Qt.AlignVCenter, "暂无历史记录")
        else:
            for i, r in enumerate(self.rows):
                row_y = y_top + i * self.ROW
                if i > 0:
                    p.setPen(Qt.NoPen)
                    p.setBrush(QColor(255, 255, 255, 20))
                    p.drawRect(QRectF(14, row_y, w - 28, 1))
                dt = datetime.datetime.fromtimestamp(r["date"])
                text = "%s   ·   %d 个对象" % (dt.strftime("%m-%d %H:%M"), r["count"])
                p.setPen(QColor(255, 255, 255))
                p.setFont(ui_font(12, QFont.Weight.Medium))
                p.drawText(QRectF(14, row_y, w - 28, self.ROW), Qt.AlignLeft | Qt.AlignVCenter, text)
        foot_y = h - self.FOOTER
        p.setPen(Qt.NoPen)
        p.setBrush(QColor(255, 255, 255, 26))
        p.drawRect(QRectF(0, foot_y, w, 1))
        p.setPen(QColor(199, 199, 203))
        p.setFont(ui_font(11, QFont.Weight.Medium))
        p.drawText(QRectF(14, foot_y, w * 0.55 - 14, self.FOOTER), Qt.AlignLeft | Qt.AlignVCenter,
                   self.mgr.history_retention_label + " ▾")
        p.setPen(QColor(255, 69, 58, 242))
        p.drawText(QRectF(w - 90, foot_y, 76, self.FOOTER), Qt.AlignRight | Qt.AlignVCenter, "清空历史")
        p.end()

    def mousePressEvent(self, e):
        if e.button() != Qt.LeftButton:
            return
        self.mgr._ui_press_guard = True
        pos = e.position()
        w, h = self.width(), self.height()
        if pos.y() >= h - self.FOOTER:
            if pos.x() < w * 0.55:
                self.mgr.cycle_history_retention()
            else:
                self.mgr.clear_history()
            e.accept()
            return
        if pos.y() >= self.HEADER and pos.y() < h - self.FOOTER:
            idx = int((pos.y() - self.HEADER) // self.ROW)
            if 0 <= idx < len(self.rows):
                self.mgr.restore_history(self.rows[idx]["index"])
            e.accept()


# ----------------------------------------------------------------------------
# Manager
# ----------------------------------------------------------------------------

def normalize_object(o):
    if not isinstance(o, dict):
        return None
    tool = o.get("tool")
    if tool not in DRAWABLE_TOOLS:
        return None
    pts = o.get("pts")
    if not isinstance(pts, list) or len(pts) < 2:
        return None
    try:
        clean_pts = [(float(p[0]), float(p[1])) for p in pts]
    except Exception:
        return None
    try:
        width = float(o.get("width", 3.0))
        angle = float(o.get("angle", 0.0))
    except Exception:
        width, angle = 3.0, 0.0
    return {"tool": tool, "pts": clean_pts, "color": str(o.get("color", PALETTE[0])),
            "width": width, "angle": angle}


class Manager(QObject):
    def __init__(self, app):
        super().__init__()
        self.app = app
        primary = QGuiApplication.primaryScreen()
        if primary is not None:
            g = primary.geometry()
            self.scale = min(g.width() / 1920.0, g.height() / 1080.0)
            if self.scale <= 0:
                self.scale = 1.0
        else:
            self.scale = 1.0

        self.mode = "pass"
        self.tool = "pen"
        self.style_colors = {}
        self.style_widths = {}
        self.smart_straighten = True
        self.eraser_fixed_mode = False
        self.eraser_fixed_size = 32.0
        self.laser_life = 0.9
        self.panel_opacity = 1.0
        self.history_days_index = 2

        self.objects = []
        self.undo_stack = []
        self.redo_stack = []
        self.current = None
        self.selected = None
        self.laser_strokes = []
        self.erasing = False
        self.eraser_pos = None
        self.eraser_diameter = 25.0
        self.eraser_radius = 12.5
        self._erase_session = False
        self._last_erase_pos = (0.0, 0.0)
        self._last_erase_time = 0.0

        self.history = []
        self._ball_pos = None
        self.panel_visible = False
        self.palette_visible = False
        self.history_visible = False
        self._f8_prev = False
        self._lb_prev = False
        self._rb_prev = False
        self._ui_press_guard = False
        self._laser_cursor_cache = None
        self._syncing_screens = False
        self._last_screen_poll = 0.0
        self._last_overlay_rebuild = 0.0
        self._watched_screens = []
        self._screen_sync_timer = QTimer(self)
        self._screen_sync_timer.setSingleShot(True)
        self._screen_sync_timer.setInterval(180)
        self._screen_sync_timer.timeout.connect(lambda: self._sync_screens(False))

        self._load_prefs()
        self._load_objects()
        self._load_history()

        self.overlays = [Overlay(self, s) for s in app.screens()]
        self.ball = Ball(self)
        self.panel = Panel(self)
        self.palette = Palette(self)
        self.history_view = HistoryView(self)
        self.tray = None
        self._menu = None
        self.timer = None
        self._place_ball()
        self.panel.setWindowOpacity(self.panel_opacity)
        self.refresh_cursors()

        # Follow monitor hot-plug / arrangement / scaling changes so overlays
        # always stay on their own monitor with the right size and DPI.
        try:
            app.screenAdded.connect(self._schedule_screen_sync)
            app.screenRemoved.connect(self._schedule_screen_sync)
            app.primaryScreenChanged.connect(self._schedule_screen_sync)
        except Exception:
            pass
        self._install_screen_watchers()

    # ---------- monitor layout tracking ----------
    def _install_screen_watchers(self):
        live = list(QGuiApplication.screens())
        for s in live:
            if any(s is w for w in self._watched_screens):
                continue
            for sig in ("geometryChanged", "availableGeometryChanged",
                        "logicalDotsPerInchChanged", "physicalDotsPerInchChanged"):
                try:
                    getattr(s, sig).connect(self._schedule_screen_sync)
                except Exception:
                    pass
            self._watched_screens.append(s)
        self._watched_screens = [w for w in self._watched_screens if any(w is s for s in live)]

    def _schedule_screen_sync(self, *args):
        try:
            if self._screen_sync_timer is not None:
                self._screen_sync_timer.start()
        except Exception:
            pass

    def _sync_screens(self, force=False):
        if self._syncing_screens:
            return
        screens = list(QGuiApplication.screens())
        self._install_screen_watchers()
        ok = len(screens) == len(self.overlays) and len(screens) > 0
        if ok:
            for s, ov in zip(screens, self.overlays):
                g = s.geometry()
                dpr = float(s.devicePixelRatio())
                if (ov.target_screen is not s
                        or ov.ox != g.x() or ov.oy != g.y()
                        or ov.lw != g.width() or ov.lh != g.height()
                        or abs(ov.dpr - dpr) > 1e-6):
                    ok = False
                    break
        if ok:
            for ov in self.overlays:
                if not ov.check_geometry():
                    ok = False
                    break
        if ok and not force:
            return
        now = time.monotonic()
        if not force and now - self._last_overlay_rebuild < 0.8:
            return
        self._last_overlay_rebuild = now
        self._rebuild_overlays(screens)

    def _rebuild_overlays(self, screens):
        old = list(self.overlays)
        self._syncing_screens = True
        try:
            self.current = None
            self.erasing = False
            self.eraser_pos = None
            self._erase_session = False
            for ov in old:
                try:
                    ov._hold_timer.stop()
                    ov.hide()
                except Exception:
                    pass
            new = [Overlay(self, s) for s in screens]
            self.overlays = new
            for ov in new:
                ov.show()
            self._install_screen_watchers()
            self.apply_mode()
            self.rebuild()
        finally:
            self._syncing_screens = False
        for ov in old:
            try:
                ov.close()
                ov.deleteLater()
            except Exception:
                pass

    # ---------- dynamic tool color / width ----------
    @property
    def style_key(self):
        if self.tool == "highlighter":
            return "highlighter"
        if self.tool == "pen":
            return "pen"
        if self.tool == "laser":
            return "laser"
        return "shape"

    def _default_color(self, k):
        return "#FFCC00" if k == "highlighter" else PALETTE[0]

    def _default_width(self, k):
        return 24.0 if k == "highlighter" else 3.0

    @property
    def color(self):
        k = self.style_key
        return self.style_colors.get(k, self._default_color(k))

    @color.setter
    def color(self, c):
        k = self.style_key
        self.style_colors[k] = c
        self._save_prefs()
        self.panel.refresh()
        self.palette.update()
        self.ball.update()
        self.refresh_cursors()

    @property
    def width(self):
        k = self.style_key
        return self.style_widths.get(k, self._default_width(k))

    @width.setter
    def width(self, v):
        k = self.style_key
        self.style_widths[k] = float(v)
        self._save_prefs()
        self.panel.refresh()

    def width_limits(self):
        if self.style_key == "highlighter":
            return 6.0, 60.0
        return 1.0, 20.0

    def width_down(self):
        lo, _ = self.width_limits()
        self.width = max(lo, self.width - 1.0)

    def width_up(self):
        _, hi = self.width_limits()
        self.width = min(hi, self.width + 1.0)

    # ---------- persistence ----------
    def _load_prefs(self):
        try:
            with open(PREFS, encoding="utf-8") as f:
                d = json.load(f)
        except Exception:
            return
        try:
            sc = d.get("styleColors")
            if isinstance(sc, dict):
                self.style_colors = {str(k): str(v) for k, v in sc.items()}
            sw = d.get("styleWidths")
            if isinstance(sw, dict):
                self.style_widths = {str(k): float(v) for k, v in sw.items()}
            if isinstance(d.get("smartStraighten"), bool):
                self.smart_straighten = d["smartStraighten"]
            if isinstance(d.get("eraserFixedMode"), bool):
                self.eraser_fixed_mode = d["eraserFixedMode"]
            if isinstance(d.get("eraserFixedSize"), (int, float)):
                self.eraser_fixed_size = max(6.0, float(d["eraserFixedSize"]))
            if isinstance(d.get("laserLife"), (int, float)):
                self.laser_life = max(0.1, float(d["laserLife"]))
            if isinstance(d.get("panelOpacity"), (int, float)):
                self.panel_opacity = min(1.0, max(0.4, float(d["panelOpacity"])))
            if isinstance(d.get("historyDaysIndex"), int):
                self.history_days_index = min(5, max(0, d["historyDaysIndex"]))
        except Exception:
            pass

    def _save_prefs(self):
        try:
            os.makedirs(CONFIG_DIR, exist_ok=True)
            data = {
                "styleColors": self.style_colors,
                "styleWidths": self.style_widths,
                "smartStraighten": bool(self.smart_straighten),
                "eraserFixedMode": bool(self.eraser_fixed_mode),
                "eraserFixedSize": float(self.eraser_fixed_size),
                "laserLife": float(self.laser_life),
                "panelOpacity": float(self.panel_opacity),
                "historyDaysIndex": int(self.history_days_index),
            }
            tmp = PREFS + ".tmp"
            with open(tmp, "w", encoding="utf-8") as f:
                json.dump(data, f, ensure_ascii=False)
            os.replace(tmp, PREFS)
        except Exception:
            pass

    def _load_objects(self):
        try:
            with open(STORE, encoding="utf-8") as f:
                d = json.load(f)
        except Exception:
            return
        try:
            clean = []
            for o in d.get("objects") or []:
                no = normalize_object(o)
                if no is not None:
                    clean.append(no)
            self.objects = clean
            bp = d.get("ball")
            if isinstance(bp, list) and len(bp) == 2:
                self._ball_pos = (float(bp[0]), float(bp[1]))
        except Exception:
            pass

    def save(self):
        try:
            os.makedirs(CONFIG_DIR, exist_ok=True)
            data = {"objects": self.objects, "ball": [self.ball.x(), self.ball.y()]}
            tmp = STORE + ".tmp"
            with open(tmp, "w", encoding="utf-8") as f:
                json.dump(data, f, ensure_ascii=False)
            os.replace(tmp, STORE)
        except Exception:
            pass

    # ---------- history ----------
    @property
    def history_retention_days(self):
        return HISTORY_RETENTION_DAYS[min(max(self.history_days_index, 0), len(HISTORY_RETENTION_DAYS) - 1)]

    @property
    def history_retention_label(self):
        d = self.history_retention_days
        return "保留 永久" if d is None else "保留 %d 天" % d

    def _load_history(self):
        try:
            with open(HISTORY, encoding="utf-8") as f:
                raw = json.load(f)
            hist = []
            if isinstance(raw, list):
                for entry in raw:
                    if not isinstance(entry, dict):
                        continue
                    try:
                        dt = float(entry.get("date"))
                    except Exception:
                        continue
                    objs = []
                    for o in entry.get("objects") or []:
                        no = normalize_object(o)
                        if no is not None:
                            objs.append(no)
                    hist.append({"date": dt, "objects": objs})
            self.history = hist
            self._prune_history(save=False)
        except Exception:
            pass

    def _save_history(self):
        try:
            os.makedirs(CONFIG_DIR, exist_ok=True)
            tmp = HISTORY + ".tmp"
            with open(tmp, "w", encoding="utf-8") as f:
                json.dump(self.history, f, ensure_ascii=False)
            os.replace(tmp, HISTORY)
        except Exception:
            pass

    def _prune_history(self, save=True):
        days = self.history_retention_days
        changed = False
        if days is not None:
            cutoff = time.time() - days * 86400.0
            before = len(self.history)
            self.history = [e for e in self.history if e["date"] >= cutoff]
            if len(self.history) != before:
                changed = True
        if len(self.history) > 100:
            self.history = self.history[-100:]
            changed = True
        if changed and save:
            self._save_history()

    def record_history(self, force=False):
        if not self.objects:
            return
        if self.history and self.history[-1]["objects"] == self.objects:
            return
        now = time.time()
        if not force and self.history and now - self.history[-1]["date"] < 5.0:
            return
        self.history.append({"date": now, "objects": copy.deepcopy(self.objects)})
        self._prune_history(save=False)
        self._save_history()
        if self.history_visible:
            self.history_view.update()

    def cycle_history_retention(self):
        self.history_days_index = (self.history_days_index + 1) % len(HISTORY_RETENTION_DAYS)
        self._save_prefs()
        self._prune_history(save=True)
        self.history_view.update()

    def clear_history(self):
        self.history = []
        self._save_history()
        self.history_view.update()

    def restore_history(self, index):
        if index < 0 or index >= len(self.history):
            return
        entry = self.history[index]
        self.push_undo()
        self.objects = copy.deepcopy(entry["objects"])
        self.selected = None
        self.current = None
        self.hide_history()
        self.rebuild()
        self.save()
        self.panel.refresh()
        self.ball.update()

    # ---------- startup ----------
    def _place_ball(self):
        scr = QGuiApplication.primaryScreen()
        size = Ball.SIZE
        if scr is not None:
            av = scr.availableGeometry()
            if self._ball_pos:
                x, y = self._ball_pos
                x = max(av.x(), min(x, av.x() + av.width() - size))
                y = max(av.y(), min(y, av.y() + av.height() - size))
            else:
                x = av.x() + av.width() - size - 16
                y = av.y() + 16
            self.ball.move(int(x), int(y))
        elif self._ball_pos:
            self.ball.move(int(self._ball_pos[0]), int(self._ball_pos[1]))

    def start(self):
        for ov in self.overlays:
            ov.show()
        self.ball.show()
        self._build_tray()
        self.apply_mode()
        self.rebuild()
        self.timer = QTimer(self)
        self.timer.timeout.connect(self._tick)
        self.timer.start(33)

    def _build_tray(self):
        if not QSystemTrayIcon.isSystemTrayAvailable():
            return
        icon = make_app_icon()
        self.app.setWindowIcon(icon)
        self.tray = QSystemTrayIcon(icon, self.app)
        self.tray.setToolTip("屏幕绘制")
        menu = QMenu()
        self._act_ball = menu.addAction("隐藏悬浮球")
        self._act_ball.triggered.connect(self.toggle_ball)
        menu.addSeparator()
        a = menu.addAction("绘制模式")
        a.triggered.connect(lambda: self.set_mode("draw"))
        a = menu.addAction("穿透模式")
        a.triggered.connect(self.set_pass)
        menu.addSeparator()
        a = menu.addAction("撤销")
        a.triggered.connect(self.undo)
        a = menu.addAction("重做")
        a.triggered.connect(self.redo)
        a = menu.addAction("清空")
        a.triggered.connect(self.clear_all)
        menu.addSeparator()
        a = menu.addAction("退出")
        a.triggered.connect(self.quit)
        self._menu = menu
        self.tray.setContextMenu(menu)
        self.tray.activated.connect(self._tray_activated)
        self.tray.show()

    def _tray_activated(self, reason):
        if reason == QSystemTrayIcon.ActivationReason.Trigger:
            if not self.ball.isVisible():
                self.ball.show()
                self._update_tray_text()
            self.toggle_panel_from_ball()

    def _update_tray_text(self):
        if getattr(self, "_act_ball", None) is not None:
            self._act_ball.setText("隐藏悬浮球" if self.ball.isVisible() else "显示悬浮球")

    def _raise_ui(self):
        raise_topmost(self.ball)
        if self.panel_visible:
            raise_topmost(self.panel)
        if self.palette_visible:
            raise_topmost(self.palette)
        if self.history_visible:
            raise_topmost(self.history_view)

    def activate_overlay(self, ov):
        try:
            ov.activateWindow()
        except Exception:
            pass
        self._raise_ui()

    def _ensure_ui_on_top(self):
        ui = [(self.ball, self.ball.isVisible()),
              (self.panel, self.panel_visible),
              (self.palette, self.palette_visible),
              (self.history_view, self.history_visible)]
        need = False
        for w, vis in ui:
            if not vis:
                continue
            for ov in self.overlays:
                if not is_above(w, ov):
                    need = True
                    break
            if need:
                break
        if need:
            for w, vis in ui:
                if vis:
                    raise_topmost(w)

    # ---------- cursor ----------
    def _make_laser_cursor(self, color_hex):
        pm = QPixmap(24, 24)
        pm.fill(Qt.transparent)
        p = QPainter(pm)
        p.setRenderHint(QPainter.Antialiasing, True)
        col = QColor(color_hex)
        c = QColor(col)
        c.setAlphaF(0.22)
        p.setPen(Qt.NoPen)
        p.setBrush(c)
        p.drawEllipse(QPointF(12, 12), 10.0, 10.0)
        p.setBrush(Qt.NoBrush)
        w = QColor(255, 255, 255)
        w.setAlphaF(0.95)
        p.setPen(QPen(w, 1.6))
        p.drawEllipse(QPointF(12, 12), 5.5, 5.5)
        p.setPen(Qt.NoPen)
        p.setBrush(col)
        p.drawEllipse(QPointF(12, 12), 4.0, 4.0)
        p.end()
        return QCursor(pm, 12, 12)

    def refresh_cursors(self):
        if self.tool == "select":
            cur = QCursor(Qt.ArrowCursor)
        elif self.tool == "laser":
            col = self.color
            if self._laser_cursor_cache is not None and self._laser_cursor_cache[0] == col:
                cur = self._laser_cursor_cache[1]
            else:
                cur = self._make_laser_cursor(col)
                self._laser_cursor_cache = (col, cur)
        else:
            cur = QCursor(Qt.CrossCursor)
        for ov in self.overlays:
            ov.set_cursor_for_tool(cur)

    # ---------- modes & tools ----------
    def set_mode(self, mode):
        self.mode = mode
        self.apply_mode()

    def set_pass(self):
        self.record_history(force=False)
        self.set_mode("pass")

    def toggle_mode(self):
        if self.mode == "draw":
            self.set_pass()
        else:
            self.set_mode("draw")
        self.panel.refresh()

    def apply_mode(self):
        draw = self.mode == "draw"
        for ov in self.overlays:
            ov.set_click_through(not draw)
            if draw:
                raise_topmost(ov)
        if draw:
            scr = QGuiApplication.screenAt(QCursor.pos()) or QGuiApplication.primaryScreen()
            for ov in self.overlays:
                if ov.target_screen is scr:
                    try:
                        ov.activateWindow()
                    except Exception:
                        pass
        else:
            self.hide_color_popover()
        self._raise_ui()
        self.refresh_cursors()
        self.panel.refresh()
        self.ball.update()

    def select_tool(self, key):
        if key not in TOOL_KEYS:
            return
        self.tool = key
        if key != "select":
            self.selected = None
        if self.mode != "draw":
            self.mode = "draw"
            self.apply_mode()
        else:
            self.touch()
        self.panel.refresh()
        self.ball.update()
        self.refresh_cursors()

    def select_color(self, i):
        if 0 <= i < len(PALETTE):
            self.color = PALETTE[i]
        self.hide_color_popover()

    def toggle_smart(self):
        self.smart_straighten = not self.smart_straighten
        self._save_prefs()
        self.panel.refresh()

    def toggle_eraser_mode(self):
        self.eraser_fixed_mode = not self.eraser_fixed_mode
        self._save_prefs()
        self.panel.refresh()

    def cycle_laser_life(self):
        nxt = None
        for v in LASER_LIFE_OPTIONS:
            if v > self.laser_life + 0.01:
                nxt = v
                break
        self.laser_life = nxt if nxt is not None else LASER_LIFE_OPTIONS[0]
        self._save_prefs()
        self.panel.refresh()

    def set_panel_opacity(self, v):
        v = min(1.0, max(0.4, float(v)))
        self.panel_opacity = v
        self.panel.setWindowOpacity(v)
        self._save_prefs()
        self.panel.refresh()

    # ---------- panel & popovers ----------
    def align_panel(self):
        b = self.ball.frameGeometry()
        scr = QGuiApplication.screenAt(b.center()) or QGuiApplication.primaryScreen()
        if scr is None:
            return
        av = scr.availableGeometry()
        W, H = self.panel.width(), self.panel.height()
        x = b.x() - W - 10
        if x < av.x() + 8:
            x = av.x() + av.width() - W - 8
        y = b.y() + b.height() // 2 - H // 2
        y = max(av.y() + 8, min(y, av.y() + av.height() - H - 8))
        self.panel.move(int(max(av.x() + 8, x)), int(y))

    def open_panel(self):
        self.align_panel()
        self.panel_visible = True
        self.panel.refresh()
        self.panel.show()
        raise_topmost(self.panel)
        self._raise_ui()

    def collapse_panel(self):
        self.hide_color_popover()
        self.hide_history()
        if self.panel_visible:
            self.panel_visible = False
            self.panel.hide()

    def toggle_panel_from_ball(self):
        if self.panel_visible:
            self.collapse_panel()
        else:
            self.open_panel()

    def _align_color_popover(self):
        sw = self.panel.swatch
        center = sw.mapToGlobal(sw.rect().center())
        scr = QGuiApplication.screenAt(center) or QGuiApplication.primaryScreen()
        if scr is None:
            return
        av = scr.availableGeometry()
        W, H = self.palette.width(), self.palette.height()
        x = center.x() - W // 2
        x = max(av.x() + 8, min(x, av.x() + av.width() - W - 8))
        y = self.panel.y() - H - 8
        if y < av.y() + 8:
            y = self.panel.y() + self.panel.height() + 8
        self.palette.move(int(x), int(y))

    def toggle_color_popover(self):
        if self.palette_visible:
            self.hide_color_popover()
            return
        self.hide_history()
        if not self.panel_visible:
            self.open_panel()
        self._align_color_popover()
        self.palette_visible = True
        self.palette.update()
        self.palette.show()
        raise_topmost(self.palette)
        self._raise_ui()

    def hide_color_popover(self):
        if self.palette_visible:
            self.palette_visible = False
            self.palette.hide()

    def _align_history(self):
        hv = self.history_view
        pf = self.panel.frameGeometry()
        scr = QGuiApplication.screenAt(pf.center()) or QGuiApplication.primaryScreen()
        if scr is None:
            return
        av = scr.availableGeometry()
        w, h = hv.width(), hv.height()
        x = max(av.x() + 8, min(pf.x() + 120, av.x() + av.width() - w - 8))
        y = pf.y() - h - 8
        if y < av.y() + 8:
            y = pf.y() + pf.height() + 8
        hv.move(int(x), int(y))

    def toggle_history_popover(self):
        if self.history_visible:
            self.hide_history()
        else:
            self.show_history()

    def show_history(self):
        self.hide_color_popover()
        rows = []
        items = list(enumerate(self.history))[::-1][:8]
        for idx, entry in items:
            rows.append({"index": idx, "date": entry["date"], "count": len(entry["objects"])})
        self.history_view.set_rows(rows)
        self._align_history()
        self.history_visible = True
        self.history_view.show()
        raise_topmost(self.history_view)
        self._raise_ui()

    def hide_history(self):
        if self.history_visible:
            self.history_visible = False
            self.history_view.hide()

    # ---------- objects / undo ----------
    def touch(self):
        for ov in self.overlays:
            ov.update()

    def rebuild(self):
        for ov in self.overlays:
            ov.rebuild()

    def set_selected(self, idx):
        if self.selected != idx:
            self.selected = idx
            self.panel.refresh()
            self.touch()

    def push_undo(self):
        self.undo_stack.append(copy.deepcopy(self.objects))
        if len(self.undo_stack) > 30:
            self.undo_stack = self.undo_stack[-30:]
        self.redo_stack = []
        self.panel.refresh()

    def commit_object(self, obj):
        self.push_undo()
        self.objects.append(obj)
        self.rebuild()
        self.save()

    def undo(self):
        if not self.undo_stack:
            return
        prev = self.undo_stack.pop()
        self.redo_stack.append(copy.deepcopy(self.objects))
        if len(self.redo_stack) > 30:
            self.redo_stack = self.redo_stack[-30:]
        self.selected = None
        self.current = None
        self.objects = prev
        self.rebuild()
        self.save()
        self.panel.refresh()

    def redo(self):
        if not self.redo_stack:
            return
        nxt = self.redo_stack.pop()
        self.undo_stack.append(copy.deepcopy(self.objects))
        if len(self.undo_stack) > 30:
            self.undo_stack = self.undo_stack[-30:]
        self.selected = None
        self.current = None
        self.objects = nxt
        self.rebuild()
        self.save()
        self.panel.refresh()

    def clear_all(self):
        self.record_history(force=True)
        self.push_undo()
        self.objects = []
        self.selected = None
        self.current = None
        self.erasing = False
        self.eraser_pos = None
        self.laser_strokes = []
        self.set_mode("pass")
        self.rebuild()
        self.save()
        self.panel.refresh()

    # ---------- selection editing ----------
    def cancel_selection(self):
        self.set_selected(None)

    def delete_selected(self):
        if self.tool != "select" or self.selected is None or self.selected >= len(self.objects):
            return
        idx = self.selected
        self.push_undo()
        self.selected = None
        del self.objects[idx]
        self.rebuild()
        self.save()
        self.panel.refresh()

    def rotate_selected(self, delta):
        idx = self.selected
        if idx is None or idx >= len(self.objects):
            return
        self.push_undo()
        o = copy.deepcopy(self.objects[idx])
        if is_shape(o["tool"]):
            ang = (float(o.get("angle", 0.0)) + delta) % 360.0
            if ang < 0:
                ang += 360.0
            o["angle"] = ang
        else:
            c = local_frame(o)[0]
            o["pts"] = [rot_point(p, c, delta) for p in o["pts"]]
        self.objects[idx] = o
        self.rebuild()
        self.save()
        self.panel.refresh()

    def flip_selected(self, horizontal):
        idx = self.selected
        if idx is None or idx >= len(self.objects):
            return
        self.push_undo()
        o = copy.deepcopy(self.objects[idx])
        c = local_frame(o)[0]
        if horizontal:
            o["pts"] = [(2 * c[0] - p[0], p[1]) for p in o["pts"]]
        else:
            o["pts"] = [(p[0], 2 * c[1] - p[1]) for p in o["pts"]]
        if is_shape(o["tool"]):
            ang = -float(o.get("angle", 0.0))
            if ang < 0:
                ang += 360.0
            o["angle"] = ang
        self.objects[idx] = o
        self.rebuild()
        self.save()
        self.panel.refresh()

    # ---------- smart pen ----------
    def snapped(self, p):
        if not self.smart_straighten:
            return p
        max_d = 10.0 * self.scale
        best = p
        best_d = max_d
        for obj in self.objects:
            for q in snap_points_for(obj):
                d = math.hypot(q[0] - p[0], q[1] - p[1])
                if d < best_d:
                    best_d = d
                    best = q
        return best

    def finalize_pen(self, pts):
        if self.smart_straighten and len(pts) >= 2 and looks_like_line(pts, self.scale):
            a = self.snapped(pts[0])
            b = self.snapped(pts[-1])
            return {"tool": "line", "pts": [a, b], "color": self.color,
                    "width": self.width, "angle": 0.0}
        return {"tool": "pen", "pts": list(pts), "color": self.color,
                "width": self.width, "angle": 0.0}

    # ---------- erasing ----------
    def begin_erase_session(self):
        if self._erase_session:
            return
        self._erase_session = True
        self.selected = None
        if self.objects:
            self.push_undo()

    def end_erase_session(self):
        self._erase_session = False
        self.save()
        self.panel.refresh()

    def erase_at(self, x, y, radius):
        new = erase_objects(self.objects, (x, y), radius)
        changed = len(new) != len(self.objects) or any(a is not b for a, b in zip(new, self.objects))
        if changed:
            self.objects = new
            self.rebuild()

    # ---------- export PNG ----------
    def build_export_image(self):
        screens = QGuiApplication.screens()
        if not screens:
            return None
        # Prefer a per-monitor physical-pixel canvas (handles mixed DPI scaling
        # without the logical-coordinate gaps Qt leaves between screens).
        mons = enum_physical_monitors()
        pairs = []
        used = set()
        for s in screens:
            g = s.geometry()
            dpr = float(s.devicePixelRatio())
            if dpr <= 0:
                dpr = 1.0
            want = (int(round(g.width() * dpr)), int(round(g.height() * dpr)))
            found = None
            for i, m in enumerate(mons):
                if i in used:
                    continue
                if (m[2] - m[0], m[3] - m[1]) == want:
                    found = (i, m)
                    break
            if found is not None:
                used.add(found[0])
                pairs.append((s, found[1]))
        if len(pairs) == len(screens):
            left = min(m[0] for _, m in pairs)
            top = min(m[1] for _, m in pairs)
            right = max(m[2] for _, m in pairs)
            bottom = max(m[3] for _, m in pairs)
            img = QImage(max(1, right - left), max(1, bottom - top),
                         QImage.Format.Format_ARGB32_Premultiplied)
            img.fill(Qt.transparent)
            p = QPainter(img)
            p.setRenderHint(QPainter.Antialiasing, True)
            for s, m in pairs:
                g = s.geometry()
                dpr = float(s.devicePixelRatio())
                if dpr <= 0:
                    dpr = 1.0
                p.save()
                p.setClipRect(QRectF(m[0] - left, m[1] - top, m[2] - m[0], m[3] - m[1]))
                p.translate(m[0] - left, m[1] - top)
                p.scale(dpr, dpr)
                p.translate(-g.x(), -g.y())
                for obj in self.objects:
                    draw_object(p, obj, 0.0, 0.0)
                p.restore()
            p.end()
            return img
        # Fallback: uniform-scale canvas over the logical screen union.
        left = min(s.geometry().x() for s in screens)
        top = min(s.geometry().y() for s in screens)
        right = max(s.geometry().x() + s.geometry().width() for s in screens)
        bottom = max(s.geometry().y() + s.geometry().height() for s in screens)
        vw, vh = right - left, bottom - top
        scale = float(screens[0].devicePixelRatio())
        if scale <= 0:
            scale = 1.0
        img = QImage(max(1, int(round(vw * scale))), max(1, int(round(vh * scale))),
                     QImage.Format.Format_ARGB32_Premultiplied)
        img.fill(Qt.transparent)
        p = QPainter(img)
        p.setRenderHint(QPainter.Antialiasing, True)
        p.scale(scale, scale)
        p.translate(-left, -top)
        for obj in self.objects:
            draw_object(p, obj, 0.0, 0.0)
        p.end()
        return img

    def export_png(self):
        self.record_history(force=False)
        img = self.build_export_image()
        if img is None:
            return
        name = "屏幕绘制-%s.png" % datetime.datetime.now().strftime("%Y%m%d-%H%M%S")
        desktop = os.path.join(os.path.expanduser("~"), "Desktop")
        start_path = os.path.join(desktop, name)
        path, _ = QFileDialog.getSaveFileName(None, "导出 PNG", start_path, "PNG 图片 (*.png)")
        if not path:
            return
        if not path.lower().endswith(".png"):
            path += ".png"
        img.save(path, "PNG")

    # ---------- ball visibility / quit ----------
    def toggle_ball(self):
        if self.ball.isVisible():
            self.hide_color_popover()
            self.hide_history()
            self.collapse_panel()
            self.ball.hide()
        else:
            self.ball.show()
            raise_topmost(self.ball)
            self._raise_ui()
        self._update_tray_text()
        self.panel.refresh()

    def quit(self):
        try:
            self.record_history(force=False)
        except Exception:
            pass
        try:
            if self.timer is not None:
                self.timer.stop()
        except Exception:
            pass
        try:
            self.save()
        except Exception:
            pass
        if self.tray is not None:
            self.tray.hide()
        for ov in self.overlays:
            ov.hide()
            ov.close()
        for w in (self.ball, self.panel, self.palette, self.history_view):
            w.hide()
            w.close()
        self.app.quit()

    # ---------- global polling ----------
    def _tick(self):
        now = time.monotonic()
        if now - self._last_screen_poll >= 0.5:
            self._last_screen_poll = now
            self._sync_screens(False)
        self._ensure_ui_on_top()
        f8 = bool(user32.GetAsyncKeyState(VK_F8) & 0x0001)
        if f8 and not self._f8_prev:
            self.toggle_mode()
        self._f8_prev = f8

        if self.laser_strokes:
            now = time.monotonic()
            alive = [s for s in self.laser_strokes if now - s["start"] <= s["life"]]
            if len(alive) != len(self.laser_strokes):
                self.laser_strokes = alive
            self.touch()

        lb = bool(user32.GetAsyncKeyState(VK_LBUTTON) & 0x8000)
        rb = bool(user32.GetAsyncKeyState(VK_RBUTTON) & 0x8000)
        down = (lb and not self._lb_prev) or (rb and not self._rb_prev)
        if down and not self._ui_press_guard and (self.panel_visible or self.palette_visible or self.history_visible):
            pos = QCursor.pos()
            in_panel = self.panel_visible and self.panel.frameGeometry().contains(pos)
            in_ball = self.ball.isVisible() and self.ball.frameGeometry().contains(pos)
            in_pal = self.palette_visible and self.palette.frameGeometry().contains(pos)
            in_hist = self.history_visible and self.history_view.frameGeometry().contains(pos)
            if self.history_visible and not in_hist and not in_panel:
                self.hide_history()
            if self.palette_visible and not in_pal and not in_panel:
                self.hide_color_popover()
            if self.panel_visible and not (in_panel or in_ball or in_pal or in_hist):
                self.collapse_panel()
        if not lb and not rb:
            self._ui_press_guard = False
        self._lb_prev = lb
        self._rb_prev = rb


# ----------------------------------------------------------------------------
# entry point
# ----------------------------------------------------------------------------

def main():
    # single instance
    try:
        kernel32 = ctypes.windll.kernel32
        kernel32.CreateMutexW.restype = wintypes.HANDLE
        kernel32.CreateMutexW.argtypes = [ctypes.c_void_p, wintypes.BOOL, wintypes.LPCWSTR]
        kernel32.CreateMutexW(None, False, "Local\\ScreenDrawSingleton")
        if kernel32.GetLastError() == 183:  # ERROR_ALREADY_EXISTS
            return 0
    except Exception:
        pass

    QApplication.setHighDpiScaleFactorRoundingPolicy(
        Qt.HighDpiScaleFactorRoundingPolicy.PassThrough)
    app = QApplication(sys.argv)
    app.setApplicationName("屏幕绘制")
    app.setQuitOnLastWindowClosed(False)
    mgr = Manager(app)
    mgr.start()
    return app.exec()


if __name__ == "__main__":
    sys.exit(main())
