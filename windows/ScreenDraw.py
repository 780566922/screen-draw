"""
屏幕绘制 (ScreenDraw) - Windows 版 v1.2.5（对应 macOS 源仓库 v1.2.5）
移植自 780566922/screen-draw (Swift/AppKit) 的交互设计与功能。

v1.1.1（Windows 适配修复）：
- 跟踪显示器热插拔 / 排列 / 缩放变化，自动重建各屏覆盖层；
- 显式绑定每块屏幕，并定时校验原生窗口位置/尺寸/DPI，发现错位立即恢复，
  修复「选好矩形后另一块屏幕无法绘制」（覆盖层跑到了主屏并错缩放）的问题。

- 悬浮球常驻最上层，点击展开面板，可拖动；圆形边框跟随当前工具颜色，图标随工具变化
- 悬停提示为自绘气泡窗（压在面板与覆盖层之上），贴在面板下方/上方且不越出屏幕
- 10 种画笔 + 选择：自由(样条平滑) / 荧光笔 / 激光 / 音符 / 矩形 / 圆 / 直线 / 虚线 / 箭头 / 三角
- 音符工具：五线谱、谱号、拍号、全/二分/四分/八分/十六分音符与休止符、重音、强音，
  以及按十六分音符网格排布的常用节奏型（前八后十六、前十六后八、切分音、前附点、后附点、双十六分及休止版）；
  拖动放置、拖动距离定大小（16–240px），面板点选符号
- 智能线：手绘近似直线自动变直线；按住停住 0.6 秒拉直；端点吸附已有图形端点/角点
- 选择/编辑：单选/Shift 多选/空白框选、组合与拆分、复制（自动粘贴副本）剪切粘贴、整体移动缩放缩放框
  拖拽旋转手柄、45°/90° 旋转、翻折、删除；右键菜单；音符同样可旋转
- 撤销/重做（30 步，Ctrl+Z / Ctrl+Shift+Z 或 Delete/Backspace）
- 右键拖动橡皮：速度/固定两种模式，只擦接触到的部分；速度模式按真实移动速度（按屏幕宽度归一化，每秒划过几个屏宽）调大小：慢移保持小圆，快甩才到该屏短边的最大直径；分辨率、DPI 缩放、鼠标 DPI 不影响手感
- 历史画板：清空/穿透/退出自动存快照，可恢复；保留期 1/3/5/10/30 天/永久
- 导出透明 PNG（覆盖全部屏幕，默认存到桌面）
- 三行面板（660×160，660/620/560/490 响应式折叠）：顶栏模式分段 + 情境提示 + 开机自启开关 + 图标按钮；11 个工具瓦片分组；属性条随工具切换 + 固定动作区；清空/删除/退出二次确认；「⋯」面板设置收纳智能线/橡皮模式/面板透明度，窄屏还收纳历史/清空；模式：绘制 / 穿透（F8 全局切换）
- 多显示器：每个显示器各建一个覆盖层；混合 DPI 适配
- 标注/偏好/历史持久化到本地 JSON
- 关于弹层：版本号与 build、作者「大伟鼓谱」及 B站主页/项目/播放器链接、检查更新（GitHub API，失败时跟随 releases/latest 跳转）、应用内下载（存到「下载」文件夹，可取消，可用浏览器下载）

Windows 关键点：
- 分层透明窗口必须保证每个像素 alpha >= 1，否则 alpha=0 区域会变成点击穿透
  （每帧在 paintEvent 末尾用 Plus 合成补 1）。
- 穿透模式用原生 WS_EX_TRANSPARENT 切换，实时生效且不重建窗口。
"""
import copy
import ctypes
import datetime
import hashlib
import json
import math
import os
import platform
import re
import shutil
import subprocess
import sys
import threading
import time
import urllib.parse
import urllib.request
import zipfile
from ctypes import wintypes

from PySide6.QtCore import Qt, QPoint, QPointF, QRect, QRectF, QTimer, QObject, QEvent, QUrl, Signal
from PySide6.QtGui import (
    QGuiApplication, QPainter, QColor, QPen, QImage, QPixmap, QPolygonF, QIcon,
    QCursor, QPainterPath, QFont, QKeySequence, QTransform, QFontDatabase, QFontMetrics,
    QDesktopServices, QLinearGradient, QRadialGradient,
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
user32.GetForegroundWindow.restype = wintypes.HWND
user32.GetWindowThreadProcessId.argtypes = [wintypes.HWND, ctypes.POINTER(wintypes.DWORD)]
user32.GetWindowThreadProcessId.restype = wintypes.DWORD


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
           "#00C7BE", "#007AFF", "#AF52DE", "#FFFFFF", "#111111"]
# 11 tools in rail order: 笔类 4 | 形状 6 | 选择 (grouped with separators).
BRUSH_TOOLS = [
    ("pen", "自由"), ("highlighter", "荧光"), ("laser", "激光"), ("music", "音符"),
    ("rect", "矩形"), ("ellipse", "圆"), ("line", "直线"), ("dashed", "虚线"),
    ("arrow", "箭头"), ("triangle", "三角"),
]
TOOLS = BRUSH_TOOLS + [("select", "选择")]
TOOL_KEYS = [k for k, _ in TOOLS]
SHAPE_TOOLS = {"rect", "ellipse", "line", "dashed", "arrow", "triangle"}
FREEHAND_TOOLS = {"pen", "highlighter"}
DRAWABLE_TOOLS = FREEHAND_TOOLS | SHAPE_TOOLS | {"music"}


# User-adjustable eraser size range (logical px): speed-mode base size and fixed-mode size.
ERASER_SIZE_MIN = 8.0
ERASER_SIZE_MAX = 320.0
# Eraser speed is graded by real physical hand speed (mm/s), independent of resolution, aspect
# ratio, portrait orientation, DPI scaling or monitor size. 0.6 m/s starts growing, 5.4 m/s
# reaches the per-screen short-side cap.
ERASER_SPEED_START_MMPS = 600.0
ERASER_SPEED_FULL_MMPS = 5400.0


def eraser_speed_limits(screen):
    """速度模式橡皮在指定屏幕上的 (设计缩放, 最大直径, 屏幕宽度)，都是 Qt 逻辑像素。
    双屏各算各的：先按该屏实际分辨率 × 缩放得到物理像素（Windows 125%/150% 等），
    取物理短边后再除回缩放，落到逻辑坐标里就是这块屏的短边；
    最大时直径占满整屏短边，从屏幕中间沿着长边快速划一下就能清掉整屏。
    第三项 mm_per_px = 屏幕对角线物理毫米 / 对角线逻辑像素（用对角线，旋转/竖屏不变），
    把逻辑指针速度换算成真实物理手速 mm/s；物理尺寸取不到时按 96 DPI 名义值回退。"""
    fallback = (1.0, 1080.0, 25.4 / 96.0)
    if screen is None:
        return fallback
    try:
        g = screen.geometry()
        w, h = float(g.width()), float(g.height())
        if w <= 0 or h <= 0:
            return fallback
        dpr = float(screen.devicePixelRatio() or 1.0)
        if dpr <= 0:
            dpr = 1.0
        cap = min(w * dpr, h * dpr) / dpr
        mm_per_px = 25.4 / 96.0
        diag_px = math.hypot(w, h)
        try:
            ps = screen.physicalSize()
            diag_mm = math.hypot(float(ps.width()), float(ps.height()))
            if diag_mm > 20.0 and diag_px > 10.0:
                mm_per_px = diag_mm / diag_px
        except Exception:
            pass
        return max(0.05, min(w / 1920.0, h / 1080.0)), cap, mm_per_px
    except Exception:
        return fallback
HANDLE_OFFSETS = [(-1, -1), (0, -1), (1, -1), (1, 0), (1, 1), (0, 1), (-1, 1), (-1, 0)]
HIGHLIGHTER_ALPHA = 0.45
LASER_LIFE_OPTIONS = [0.5, 0.9, 1.5]
HISTORY_RETENTION_DAYS = [1, 3, 5, 10, 30, None]

CONFIG_DIR = os.path.join(os.environ.get("LOCALAPPDATA", os.path.expanduser("~")), "ScreenDraw")
STORE = os.path.join(CONFIG_DIR, "annotations.json")
PREFS = os.path.join(CONFIG_DIR, "prefs.json")
HISTORY = os.path.join(CONFIG_DIR, "history.json")
STATS_FILE = os.path.join(CONFIG_DIR, "stats.json")

# ---------- achievements / cumulative stats ----------
ACHIEVEMENT_TIER_TITLES = ["入门", "常用", "离谱"]


def _empty_stats():
    return {"version": 1, "length_mm": 0.0, "area_mm2": 0.0, "stroke_count": 0,
            "export_count": 0, "longest_stroke_mm": 0.0, "tools": [], "late_night": False,
            "unlocked": []}


ACHIEVEMENT_DEFS = [
    {"id": "first_stroke", "name": "第一笔", "detail": "画下第一笔", "icon": "pencil", "eq": "", "tier": 0,
     "test": lambda s: s["stroke_count"] >= 1},
    {"id": "one_meter", "name": "一米", "detail": "累计长度 1 米", "icon": "ruler", "eq": "一把直尺", "tier": 0,
     "test": lambda s: s["length_mm"] >= 1000.0},
    {"id": "long_stroke", "name": "一笔 20 厘米", "detail": "单笔长度 20 厘米", "icon": "scribble", "eq": "一支铅笔那么长", "tier": 0,
     "test": lambda s: s["longest_stroke_mm"] >= 200.0},
    {"id": "all_tools", "name": "十种笔都摸过", "detail": "用过全部 10 种绘制工具", "icon": "grid", "eq": "", "tier": 0,
     "test": lambda s: len(s["tools"]) >= 10},
    {"id": "first_png", "name": "第一张 PNG", "detail": "导出第一张 PNG", "icon": "photo", "eq": "", "tier": 0,
     "test": lambda s: s["export_count"] >= 1},
    {"id": "tenth_a4", "name": "十分之一张 A4", "detail": "累计涂抹面积 62.4 cm²", "icon": "doc", "eq": "十分之一张 A4", "tier": 0,
     "test": lambda s: s["area_mm2"] >= 62400.0 * 0.1},
    {"id": "ten_meters", "name": "十米", "detail": "累计长度 10 米", "icon": "ruler", "eq": "三层楼高", "tier": 1,
     "test": lambda s: s["length_mm"] >= 10000.0},
    {"id": "hundred_meters", "name": "百米", "detail": "累计长度 100 米", "icon": "ruler", "eq": "一个标准跑道直道", "tier": 1,
     "test": lambda s: s["length_mm"] >= 100000.0},
    {"id": "one_km", "name": "一公里", "detail": "累计长度 1 公里", "icon": "map", "eq": "400 米操场两圈半", "tier": 1,
     "test": lambda s: s["length_mm"] >= 1000000.0},
    {"id": "one_a4", "name": "一整张 A4", "detail": "累计涂抹面积 624 cm²", "icon": "doc", "eq": "一张 A4 纸", "tier": 1,
     "test": lambda s: s["area_mm2"] >= 62400.0},
    {"id": "hundred_notes", "name": "一百条笔记", "detail": "累计画下 100 条", "icon": "notes", "eq": "", "tier": 1,
     "test": lambda s: s["stroke_count"] >= 100},
    {"id": "late_night", "name": "凌晨还在画", "detail": "在 0:00–5:00 之间画过", "icon": "moon", "eq": "", "tier": 1,
     "test": lambda s: bool(s["late_night"])},
    {"id": "marathon", "name": "一个马拉松", "detail": "累计长度 42.195 公里", "icon": "run", "eq": "400 米操场 105 圈半", "tier": 2,
     "test": lambda s: s["length_mm"] >= 42195000.0},
    {"id": "around_earth", "name": "绕地球一圈", "detail": "累计长度 40,075 公里", "icon": "globe", "eq": "京沪之间往返 15 趟", "tier": 2,
     "test": lambda s: s["length_mm"] >= 40075000000.0},
    {"id": "to_moon", "name": "画到月球", "detail": "累计长度 384,400 公里", "icon": "moon", "eq": "绕地球 9.6 圈", "tier": 2,
     "test": lambda s: s["length_mm"] >= 384400000000.0},
    {"id": "ping_pong", "name": "一张乒乓球台", "detail": "累计涂抹面积 4.18 m²", "icon": "table", "eq": "67 张 A4", "tier": 2,
     "test": lambda s: s["area_mm2"] >= 4180000.0},
    {"id": "basketball", "name": "一个篮球场", "detail": "累计涂抹面积 420 m²", "icon": "court", "eq": "6,700 张 A4", "tier": 2,
     "test": lambda s: s["area_mm2"] >= 420000000.0},
    {"id": "west_lake", "name": "涂满西湖", "detail": "累计涂抹面积 6.4 km²", "icon": "lake", "eq": "1 亿张 A4", "tier": 2,
     "test": lambda s: s["area_mm2"] >= 6400000000000.0},
]


def stats_contribution(obj):
    """Ink length (mm) and estimated area (length × stroke width, mm²) for one object."""
    mm_per_pt = 25.4 / 72.0
    tool = obj.get("tool")
    if tool == "music":
        length = 20.0
        wmm = max(1.0, float(obj.get("width", 3.0) or 3.0)) * mm_per_pt
        return length, length * wmm, tool
    pts_len = 0.0
    try:
        for poly in world_polylines(obj):
            for i in range(1, len(poly)):
                pts_len += math.hypot(poly[i][0] - poly[i - 1][0], poly[i][1] - poly[i - 1][1])
    except Exception:
        pts_len = 0.0
    length = pts_len * mm_per_pt
    wmm = max(1.0, float(obj.get("width", 3.0) or 3.0)) * mm_per_pt
    return length, length * wmm, tool


def format_stat_length(mm):
    if mm < 10:
        return "%.1f mm" % mm
    if mm < 1000:
        return "%.0f cm" % (mm / 10.0)
    if mm < 1000000:
        return "%.2f m" % (mm / 1000.0)
    if mm < 1000000000:
        return "%.2f km" % (mm / 1000000.0)
    return "%.0f km" % (mm / 1000000.0)


def format_stat_area(mm2):
    if mm2 < 10000:
        return "%.0f mm²" % mm2
    if mm2 < 1000000:
        return "%.0f cm²" % (mm2 / 100.0)
    if mm2 < 1000000000:
        return "%.2f m²" % (mm2 / 1000000.0)
    return "%.2f km²" % (mm2 / 1000000000000.0)
# ---------- achievement presentation helpers (shared by page / unlock card / welcome card) ----------
ACHIEVEMENT_TIER_SUBTITLES = ["刚上手就能拿", "多用一阵子陆续解锁", "数字大得离谱"]
ACHIEVEMENT_TIER_STYLES = [
    {"light": "#EDAD7A", "dark": "#AD693D", "ink": "#331A0A", "accent": "#F0B382"},
    {"light": "#DBE8F5", "dark": "#91A3BA", "ink": "#141C29", "accent": "#D1DEEC"},
    {"light": "#FFE085", "dark": "#ED9E29", "ink": "#422908", "accent": "#FFD161"},
]


def tier_style(tier):
    return ACHIEVEMENT_TIER_STYLES[max(0, min(2, int(tier)))]


def ease_out_cubic(t):
    t = max(0.0, min(1.0, float(t)))
    return 1.0 - (1.0 - t) ** 3


def ease_out_back(t, s=1.70158):
    t = max(0.0, min(1.0, float(t))) - 1.0
    return 1.0 + (s + 1.0) * t * t * t + s * t * t


def animations_enabled():
    """Follow the system "show animations" setting (SPI_GETCLIENTAREAANIMATION)."""
    try:
        val = ctypes.c_int(1)
        if user32.SystemParametersInfoW(0x1042, 0, ctypes.byref(val), 0):
            return bool(val.value)
    except Exception:
        pass
    return True


def mix_color(c1, c2, t):
    t = max(0.0, min(1.0, float(t)))
    return QColor(int(c1.red() + (c2.red() - c1.red()) * t),
                  int(c1.green() + (c2.green() - c1.green()) * t),
                  int(c1.blue() + (c2.blue() - c1.blue()) * t),
                  int(c1.alpha() + (c2.alpha() - c1.alpha()) * t))


def compact_length_text(mm):
    if mm < 0.05:
        return "0mm"
    if mm < 10:
        return "%.1fmm" % mm
    if mm < 1000:
        return "%.0fcm" % (mm / 10.0)
    if mm < 1000000:
        return "%.2fm" % (mm / 1000.0)
    if mm < 1000000000:
        return "%.1fkm" % (mm / 1000000.0)
    return "%.0fkm" % (mm / 1000000.0)


def compact_area_text(mm2):
    if mm2 < 50:
        return "0cm²"
    if mm2 < 1000000:
        cm = mm2 / 100.0
        return ("%.1fcm²" % cm) if cm < 100 else ("%.0fcm²" % cm)
    if mm2 < 1000000000:
        return "%.2fm²" % (mm2 / 1000000.0)
    return "%.2fkm²" % (mm2 / 1000000000000.0)


def achievement_percent_text(frac):
    return "100%" if frac >= 1 else "%d%%" % int(frac * 100)


def achievement_level_title(n, total):
    if n == 0:
        return "新手上路"
    if n <= 5:
        return "涂鸦学徒"
    if n <= 11:
        return "画室常客"
    if n <= 15:
        return "笔耕不辍"
    if n < total:
        return "就差一点"
    return "全成就收藏家"


def achievement_progress(d, s):
    """(fraction 0..1, short progress caption) for one achievement definition."""
    def frac(cur, target):
        return 0.0 if target <= 0 else max(0.0, min(1.0, cur / target))
    length = float(s.get("length_mm", 0.0) or 0.0)
    area = float(s.get("area_mm2", 0.0) or 0.0)
    longest = float(s.get("longest_stroke_mm", 0.0) or 0.0)
    strokes = int(s.get("stroke_count", 0) or 0)
    exports = int(s.get("export_count", 0) or 0)
    tools = len(s.get("tools") or [])
    key = d["id"]
    if key == "first_stroke":
        return frac(strokes, 1), ("已经落笔" if strokes > 0 else "还没落笔")
    if key == "one_meter":
        return frac(length, 1000), compact_length_text(min(length, 1000)) + "/1m"
    if key == "long_stroke":
        return frac(longest, 200), "最长" + compact_length_text(min(longest, 200)) + "/20cm"
    if key == "all_tools":
        return frac(tools, 10), "%d/10 种笔" % min(tools, 10)
    if key == "first_png":
        return frac(exports, 1), ("已经导出" if exports > 0 else "还没导出")
    if key == "tenth_a4":
        return frac(area, 6240.0), compact_area_text(min(area, 6240.0)) + "/62.4cm²"
    if key == "ten_meters":
        return frac(length, 10000.0), compact_length_text(min(length, 10000.0)) + "/10m"
    if key == "hundred_meters":
        return frac(length, 100000.0), compact_length_text(min(length, 100000.0)) + "/100m"
    if key == "one_km":
        return frac(length, 1000000.0), compact_length_text(min(length, 1000000.0)) + "/1km"
    if key == "one_a4":
        return frac(area, 62400.0), compact_area_text(min(area, 62400.0)) + "/624cm²"
    if key == "hundred_notes":
        return frac(strokes, 100), "%d/100 条" % min(strokes, 100)
    if key == "late_night":
        on = bool(s.get("late_night"))
        return (1.0 if on else 0.0), ("已经有了" if on else "凌晨还没画过")
    if key == "marathon":
        return frac(length, 42195000.0), compact_length_text(min(length, 42195000.0)) + "/42.2km"
    if key == "around_earth":
        return frac(length, 40075000000.0), compact_length_text(min(length, 40075000000.0)) + "/40075km"
    if key == "to_moon":
        return frac(length, 384400000000.0), compact_length_text(min(length, 384400000000.0)) + "/38.4万km"
    if key == "ping_pong":
        return frac(area, 4180000.0), compact_area_text(min(area, 4180000.0)) + "/4.18m²"
    if key == "basketball":
        return frac(area, 420000000.0), compact_area_text(min(area, 420000000.0)) + "/420m²"
    if key == "west_lake":
        return frac(area, 6400000000000.0), compact_area_text(min(area, 6400000000000.0)) + "/6.4km²"
    try:
        ok = bool(d["test"](s))
    except Exception:
        ok = False
    return (1.0 if ok else 0.0), ("已达成" if ok else "未达成")


def draw_ach_medal(p, rect, tier, icon, unlocked):
    """Tier medallion: light→dark gradient disc with ink glyph when unlocked, grey disc + dim glyph when locked."""
    st = tier_style(tier)
    d = min(rect.width(), rect.height())
    dr = QRectF(rect.center().x() - d / 2.0, rect.center().y() - d / 2.0, d, d)
    p.save()
    p.setRenderHint(QPainter.Antialiasing, True)
    if unlocked:
        g = QLinearGradient(dr.topLeft(), dr.bottomLeft())
        g.setColorAt(0.0, QColor(st["light"]))
        g.setColorAt(1.0, QColor(st["dark"]))
        p.setPen(Qt.NoPen)
        p.setBrush(g)
        p.drawEllipse(dr)
        p.setBrush(QColor(255, 255, 255, 46))
        p.drawEllipse(QRectF(dr.x() + d * 0.14, dr.y() + d * 0.04, d * 0.72, d * 0.40))
        p.setBrush(Qt.NoBrush)
        p.setPen(QPen(QColor(255, 255, 255, 112), max(1.0, d * 0.035)))
        rim = d * 0.05 + max(1.0, d * 0.035) / 2.0
        p.drawEllipse(dr.adjusted(rim, rim, -rim, -rim))
        p.setPen(QPen(QColor(0, 0, 0, 40), 1.0))
        p.drawEllipse(dr.adjusted(0.5, 0.5, -0.5, -0.5))
        draw_ach_icon(p, dr.adjusted(d * 0.25, d * 0.25, -d * 0.25, -d * 0.25), icon, QColor(st["ink"]))
    else:
        p.setPen(QPen(QColor(255, 255, 255, 26), 1.0))
        p.setBrush(QColor(255, 255, 255, 17))
        p.drawEllipse(dr)
        draw_ach_icon(p, dr.adjusted(d * 0.25, d * 0.25, -d * 0.25, -d * 0.25), icon, QColor(255, 255, 255, 77))
    p.restore()


def draw_ach_lock_badge(p, medal, host_color=None):
    lr = QRectF(medal.right() - 11, medal.bottom() - 11, 13, 13)
    p.save()
    p.setRenderHint(QPainter.Antialiasing, True)
    p.setPen(QPen(QColor(255, 255, 255, 62), 1.0))
    p.setBrush(host_color or QColor(17, 18, 20))
    p.drawEllipse(lr)
    draw_ach_icon(p, lr.adjusted(3.6, 3.6, -3.6, -3.6), "lock", QColor(255, 255, 255, 210))
    p.restore()


UPDATE_DIR = os.path.join(CONFIG_DIR, "update")

# 开机自启：当前用户注册表 Run 项（无需管理员权限）
AUTOSTART_REG_PATH = r"Software\Microsoft\Windows\CurrentVersion\Run"
AUTOSTART_REG_NAME = "ScreenDraw"
try:
    import winreg as _winreg_mod
except Exception:
    _winreg_mod = None

# ----------------------------------------------------------------------------
# About & update check
# ----------------------------------------------------------------------------
APP_VERSION = "1.2.5"
APP_BUILD = "19"
APP_REPO_SLUG = "780566922/screen-draw"
APP_RELEASES_PAGE = "https://github.com/780566922/screen-draw/releases"
APP_BILIBILI_URL = "https://space.bilibili.com/65320474"
APP_REPO_URL = "https://github.com/780566922/screen-draw"
APP_DRUMSCORE_URL = "https://github.com/780566922/dawei-drumscore"
RELEASE_API_URL = "https://api.github.com/repos/780566922/screen-draw/releases/latest"
RELEASE_LATEST_URL = "https://github.com/780566922/screen-draw/releases/latest"
# Public GitHub acceleration prefixes tried before the direct download URL.
UPDATE_MIRROR_PREFIXES = [
    "https://gh-proxy.com/",
    "https://gh-proxy.org/",
    "https://ghfast.top/",
    "https://ghproxy.net/",
]
ABOUT_LINKS = [
    {"label": "B站主页", "display": "space.bilibili.com/65320474", "url": APP_BILIBILI_URL, "tint": "pink"},
    {"label": "项目源码", "display": "github.com/780566922/screen-draw", "url": APP_REPO_URL, "tint": "blue"},
    {"label": "大伟鼓谱播放器", "display": "github.com/780566922/dawei-drumscore",
     "url": APP_DRUMSCORE_URL, "tint": "blue"},
]


def app_arch_is_arm():
    return platform.machine().lower() in ("arm64", "aarch64")


def normalize_version_tag(tag):
    v = str(tag or "").strip()
    while v[:1] in ("v", "V"):
        v = v[1:]
    return v


def version_parts(raw):
    s = normalize_version_tag(raw)
    parts = []
    cur = ""
    for ch in s:
        if ch.isdigit():
            cur += ch
        elif ch == ".":
            if cur == "":
                break
            parts.append(int(cur))
            cur = ""
        else:
            break
    if cur != "":
        parts.append(int(cur))
    return parts or [0]


def is_newer_version(latest, current):
    a, b = version_parts(latest), version_parts(current)
    for i in range(max(len(a), len(b))):
        x = a[i] if i < len(a) else 0
        y = b[i] if i < len(b) else 0
        if x != y:
            return x > y
    return False


def parse_release_json(data):
    """Parse a GitHub releases/latest payload (bytes or dict) into our release dict."""
    if isinstance(data, (bytes, bytearray)):
        try:
            obj = json.loads(data.decode("utf-8"))
        except Exception:
            return None
    else:
        obj = data
    if not isinstance(obj, dict):
        return None
    raw_tag = obj.get("tag_name")
    if not isinstance(raw_tag, str) or not raw_tag.strip():
        return None
    tag = raw_tag.strip()
    html = obj.get("html_url")
    if not isinstance(html, str) or not html:
        html = APP_RELEASES_PAGE + "/tag/" + tag
    assets = []
    for a in obj.get("assets") or []:
        if not isinstance(a, dict):
            continue
        name, url = a.get("name"), a.get("browser_download_url")
        if isinstance(name, str) and name and isinstance(url, str) and url:
            try:
                size = int(a.get("size") or 0)
            except Exception:
                size = 0
            digest = a.get("digest") if isinstance(a.get("digest"), str) else ""
            digest = digest.lower()
            sha = digest[7:] if digest.startswith("sha256:") and len(digest) > 7 else None
            assets.append({"name": name, "url": url, "size": size, "sha256": sha})
    return {"tag": tag, "version": normalize_version_tag(tag), "html_url": html, "assets": assets}


def expected_update_asset_names(tag, is_arm):
    if is_arm:
        return ["ScreenDraw-Windows-%s-arm64.exe" % tag, "ScreenDraw-Windows-%s-arm64.zip" % tag]
    return ["ScreenDraw-Windows-%s.zip" % tag]


def pick_update_asset(assets, tag, is_arm):
    expected = expected_update_asset_names(tag, is_arm)
    valid = [a for a in (assets or []) if isinstance(a, dict) and isinstance(a.get("name"), str)
             and isinstance(a.get("url"), str) and a["url"]]
    by_name = {a["name"]: a for a in valid}
    for n in expected:
        if n in by_name:
            return by_name[n]
    for a in valid:
        low = a["name"].lower()
        if is_arm:
            if low.startswith("screendraw") and low.endswith("-arm64.exe"):
                return a
        elif low.startswith("screendraw-windows") and low.endswith(".zip") and "arm64" not in low:
            return a
    name = expected[0]
    return {"name": name,
            "url": "https://github.com/%s/releases/download/%s/%s" % (
                APP_REPO_SLUG, tag, urllib.parse.quote(name)),
            "size": 0, "sha256": None}


def release_from_tag(tag, is_arm=False):
    tag = str(tag or "").strip()
    names = expected_update_asset_names(tag, is_arm)
    assets = [{"name": n,
               "url": "https://github.com/%s/releases/download/%s/%s" % (
                   APP_REPO_SLUG, tag, urllib.parse.quote(n)),
               "size": 0, "sha256": None} for n in names]
    return {"tag": tag, "version": normalize_version_tag(tag),
            "html_url": APP_RELEASES_PAGE + "/tag/" + tag, "assets": assets}


def format_megabytes(n):
    try:
        n = max(0, int(n))
    except Exception:
        n = 0
    return "%.1f MB" % (n / 1048576.0)


def update_download_candidates(url, prefixes=None):
    """Mirror URLs (prefix + original GitHub URL) first, direct GitHub URL last."""
    try:
        host = (urllib.parse.urlsplit(url).hostname or "").lower()
    except Exception:
        return [url]
    if host != "github.com" and not host.endswith(".github.com"):
        return [url]
    out = []
    for pre in (UPDATE_MIRROR_PREFIXES if prefixes is None else prefixes):
        if not pre:
            continue
        p = pre if pre.endswith("/") else pre + "/"
        u = p + url
        if u not in out:
            out.append(u)
    if url not in out:
        out.append(url)
    return out


def sha256_file(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        while True:
            b = f.read(1 << 20)
            if not b:
                break
            h.update(b)
    return h.hexdigest()


def copy_update_fallback(path, downloads_dir=None):
    """Copy a downloaded update package to the Downloads folder for manual install."""
    try:
        if not path or not os.path.isfile(path):
            return ""
        if downloads_dir is None:
            downloads_dir = os.path.join(os.path.expanduser("~"), "Downloads")
        os.makedirs(downloads_dir, exist_ok=True)
        dest = os.path.join(downloads_dir, os.path.basename(path))
        if os.path.abspath(dest) != os.path.abspath(path):
            shutil.copy2(path, dest)
        return dest
    except Exception:
        return path if os.path.isfile(path) else ""


def prepare_update_binary(archive_path, dest_exe, expected_version):
    """Validate a downloaded update (.exe or .zip) and place the new ScreenDraw.exe at
    dest_exe. Returns (ok, reason). Pure stdlib so it can be unit-tested without Qt."""
    try:
        if not os.path.isfile(archive_path):
            return False, "安装包不完整或已损坏"
        parent = os.path.dirname(dest_exe)
        if parent:
            os.makedirs(parent, exist_ok=True)
        low = archive_path.lower()
        if low.endswith(".zip"):
            try:
                with zipfile.ZipFile(archive_path) as z:
                    if z.testzip() is not None:
                        return False, "安装包校验失败"
                    names = z.namelist()
                    exes = [n for n in names if n.lower().endswith(".exe") and not n.endswith("/")]
                    if not exes:
                        return False, "安装包里没有找到可执行文件"
                    exes.sort(key=lambda n: (n.count("/"), len(n)))
                    with z.open(exes[0]) as src, open(dest_exe, "wb") as out:
                        shutil.copyfileobj(src, out)
                    if expected_version:
                        srcs = [n for n in names
                                if n.lower().endswith("screendraw.py")
                                and "/source/" in ("/" + n.lower())]
                        if srcs:
                            raw = z.read(srcs[0]).decode("utf-8", "ignore")
                            m = re.search(r'^APP_VERSION\s*=\s*"([^"]+)"', raw, re.M)
                            if m and normalize_version_tag(m.group(1)) != normalize_version_tag(expected_version):
                                return False, "安装包版本与发布信息不一致"
            except zipfile.BadZipFile:
                return False, "安装包不完整或已损坏"
        else:
            shutil.copyfile(archive_path, dest_exe)
        if os.path.getsize(dest_exe) < 100000:
            return False, "安装包不完整或已损坏"
        with open(dest_exe, "rb") as f:
            if f.read(2) != b"MZ":
                return False, "安装包不完整或已损坏"
        return True, ""
    except Exception as ex:
        try:
            os.remove(dest_exe)
        except Exception:
            pass
        return False, "安装包处理失败：%s" % ex


def update_apply_env(env=None):
    """Environment for the update helper: drop PyInstaller onefile variables.
    Inherited _PYI_* vars make a newly launched PyInstaller exe reuse the old
    (already deleted) _MEI extraction directory, failing with
    "Failed to load Python DLL ... python3xx.dll"."""
    base = os.environ if env is None else env
    return {k: v for k, v in base.items() if not str(k).upper().startswith("_PYI_")}


def _ps_quote(s):
    return "'" + str(s).replace("'", "''") + "'"


def build_update_apply_script(target, staged, update_dir):
    """PowerShell helper that runs after the old exe exits: swap in the staged exe, relaunch,
    clean up, and restore the old exe if the swap fails."""
    return '''$ErrorActionPreference = "SilentlyContinue"
Get-ChildItem Env: | Where-Object { $_.Name -like "_PYI_*" } | ForEach-Object { Remove-Item -Path ("Env:" + $_.Name) -ErrorAction SilentlyContinue }
$target = %s
$staged = %s
$updateDir = %s
$old = $target + ".old"
$ready = $false
for ($i = 0; $i -lt 240; $i++) {
    try {
        $fs = [System.IO.File]::Open($target, [System.IO.FileMode]::Open, [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::None)
        $fs.Close()
        $ready = $true
        break
    } catch {
        Start-Sleep -Milliseconds 250
    }
}
$ok = $false
if ($ready) {
    try {
        if (Test-Path -LiteralPath $old) { Remove-Item -LiteralPath $old -Force }
        Move-Item -LiteralPath $target -Destination $old -Force
        Move-Item -LiteralPath $staged -Destination $target -Force
        $ok = $true
    } catch {
        if ((Test-Path -LiteralPath $old) -and -not (Test-Path -LiteralPath $target)) {
            try { Move-Item -LiteralPath $old -Destination $target -Force } catch {}
        }
    }
}
if ($ok) {
    Start-Process -FilePath $target
    Start-Sleep -Milliseconds 1500
    Remove-Item -LiteralPath $old -Force
    Remove-Item -LiteralPath $updateDir -Recurse -Force
} else {
    if ((Test-Path -LiteralPath $old) -and -not (Test-Path -LiteralPath $target)) {
        try { Move-Item -LiteralPath $old -Destination $target -Force } catch {}
    }
    if (Test-Path -LiteralPath $target) { Start-Process -FilePath $target }
    Remove-Item -LiteralPath $staged -Force
}
Remove-Item -LiteralPath $PSCommandPath -Force
''' % (_ps_quote(target), _ps_quote(staged), _ps_quote(update_dir))


def about_status_info(st):
    kind = st.get("kind", "idle") if isinstance(st, dict) else "idle"
    ver, build = APP_VERSION, APP_BUILD
    if kind == "idle":
        return ("当前版本 v%s" % ver, "white", "构建 %s · 免费开源（MIT 协议）" % build, None)
    if kind == "checking":
        return ("正在检查更新…", "white", "正在连接 GitHub 查看最新版本", None)
    if kind == "latest":
        return ("已是最新版本 v%s" % ver, "green", "当前版本 v%s（build %s）" % (ver, build), None)
    if kind == "available":
        r = st.get("release") or {}
        return ("发现新版本 v%s" % r.get("version", "?"), "amber",
                "当前 v%s · 可加速下载，也可复制地址或浏览器打开" % ver, None)
    if kind == "failed":
        return ("检查更新失败", "orange", "无法连接 GitHub，可重试或打开 Releases 页", None)
    if kind == "downloading":
        r = st.get("release") or {}
        try:
            got = int(st.get("got", 0))
            total = int(st.get("total", 0))
            prog = float(st.get("progress", 0.0) or 0.0)
        except Exception:
            got, total, prog = 0, 0, 0.0
        if total > 0:
            facts = "%s / %s · %d%%" % (format_megabytes(got), format_megabytes(total), int(prog * 100))
        else:
            facts = "已下载 %s" % format_megabytes(got)
        # 等待 ≥3s 且乐观估计还要 ≥3s 时显示一行俏皮话；完成/出错立即回到结果
        sub = st.get("wait_line") or facts
        return ("正在下载 v%s…" % r.get("version", "?"), "white", sub, prog)
    if kind == "download_failed":
        return ("下载失败", "orange", "可复制地址到加速站、用浏览器下载，或重试", None)
    if kind == "installing":
        r = st.get("release") or {}
        return ("正在更新 v%s…" % r.get("version", "?"), "white",
                str(st.get("message", "正在准备更新")), None)
    if kind == "install_failed":
        return ("自动更新失败", "orange", str(st.get("reason", "")), None)
    return ("", "white", "", None)


def about_button_specs(st):
    """Returns [(title, action, primary, enabled)] for the current update state."""
    kind = st.get("kind", "idle") if isinstance(st, dict) else "idle"
    if kind in ("idle", "latest"):
        return [("检查更新", "check", False, True)]
    if kind == "checking":
        return [("检查中…", "check", False, False)]
    if kind == "available":
        return [("下载更新", "download", True, True), ("复制地址", "copy_asset", False, True),
                ("浏览器打开", "open_release", False, True)]
    if kind == "failed":
        return [("重试", "check", False, True), ("打开 Releases", "open_release", False, True)]
    if kind == "downloading":
        return [("取消下载", "cancel", False, True)]
    if kind == "download_failed":
        return [("用浏览器下载", "open_asset", True, True), ("复制地址", "copy_asset", False, True),
                ("重试下载", "download", False, True)]
    if kind == "installing":
        return [("正在更新…", "check", False, False)]
    if kind == "install_failed":
        return [("重试安装", "install", True, True), ("重新下载", "download", False, True),
                ("打开文件夹", "reveal", False, True), ("复制地址", "copy_asset", False, True)]
    return []


def open_url(url):
    try:
        return bool(QDesktopServices.openUrl(QUrl(url)))
    except Exception:
        return False


def autostart_command():
    """Command written to the Run key: the packaged exe, or pythonw + script for source runs."""
    exe = os.path.abspath(sys.executable)
    if getattr(sys, "frozen", False):
        return '"%s"' % exe
    script = os.path.abspath(sys.argv[0] or getattr(sys, "__file__", "") or "")
    if os.path.basename(exe).lower() == "python.exe":
        pyw = os.path.join(os.path.dirname(exe), "pythonw.exe")
        if os.path.isfile(pyw):
            exe = pyw
    if script:
        return '"%s" "%s"' % (exe, script)
    return '"%s"' % exe


def is_autostart_enabled(reg=None):
    reg = _winreg_mod if reg is None else reg
    if reg is None:
        return False
    key = None
    try:
        key = reg.OpenKey(reg.HKEY_CURRENT_USER, AUTOSTART_REG_PATH, 0, reg.KEY_READ)
        val, _t = reg.QueryValueEx(key, AUTOSTART_REG_NAME)
        return bool(str(val).strip())
    except Exception:
        return False
    finally:
        if key is not None:
            try:
                reg.CloseKey(key)
            except Exception:
                pass


def set_autostart(enabled, reg=None, command=None):
    reg = _winreg_mod if reg is None else reg
    if reg is None:
        return False
    key = None
    try:
        key = reg.OpenKey(reg.HKEY_CURRENT_USER, AUTOSTART_REG_PATH, 0, reg.KEY_SET_VALUE)
        if enabled:
            reg.SetValueEx(key, AUTOSTART_REG_NAME, 0, reg.REG_SZ, command or autostart_command())
        else:
            try:
                reg.DeleteValue(key, AUTOSTART_REG_NAME)
            except OSError:
                pass  # already absent
        return True
    except Exception:
        return False
    finally:
        if key is not None:
            try:
                reg.CloseKey(key)
            except Exception:
                pass


class _DownloadCancelled(Exception):
    pass


def _http_headers(extra=None):
    h = {"User-Agent": "ScreenDraw-Updater", "Accept": "application/vnd.github+json"}
    if extra:
        h.update(extra)
    return h


def _urlopen(req, timeout):
    """On Windows follow the system (registry) proxy like native apps do, ignoring stale
    HTTP(S)_PROXY environment variables; elsewhere use urllib's default proxy handling."""
    if os.name == "nt":
        gp = getattr(urllib.request, "getproxies_registry", None)
        if gp is not None:
            try:
                proxies = gp()
            except Exception:
                proxies = None
            if proxies is not None:
                opener = urllib.request.build_opener(urllib.request.ProxyHandler(proxies))
                return opener.open(req, timeout=timeout)
    return urllib.request.urlopen(req, timeout=timeout)


def fetch_release_api(api_url=RELEASE_API_URL, timeout=8):
    try:
        req = urllib.request.Request(api_url, headers=_http_headers())
        with _urlopen(req, timeout) as r:
            status = getattr(r, "status", 200)
            if status != 200:
                return None
            data = r.read(2_000_000)
        return parse_release_json(data)
    except Exception:
        return None


def fetch_latest_tag(latest_url=RELEASE_LATEST_URL, timeout=8):
    """Follow the github.com releases/latest redirect and read the tag from the final URL."""
    for method in ("HEAD", "GET"):
        try:
            req = urllib.request.Request(latest_url, method=method,
                                         headers={"User-Agent": "ScreenDraw-Updater"})
            with _urlopen(req, timeout) as r:
                final = r.geturl() or ""
                if method == "GET":
                    try:
                        r.read(2048)
                    except Exception:
                        pass
            m = re.search(r"/releases/tag/([^/?#]+)", final)
            if m:
                return urllib.parse.unquote(m.group(1))
        except Exception:
            continue
    return ""


def fetch_latest_release(is_arm=None, api_timeout=8, tag_timeout=8):
    """Race the Releases API against the releases/latest redirect: a blocked or rate-limited
    api.github.com won't delay the result when github.com itself is reachable."""
    if is_arm is None:
        is_arm = app_arch_is_arm()
    out = {}
    lock = threading.Lock()
    done = threading.Event()
    pending = [2]

    def finish(key, val):
        with lock:
            if val and not out:
                out[key] = val
                done.set()
            pending[0] -= 1
            if pending[0] == 0:
                done.set()

    def api_job():
        try:
            rel = fetch_release_api(timeout=api_timeout)
        except Exception:
            rel = None
        finish("api", rel)

    def tag_job():
        try:
            tag = fetch_latest_tag(timeout=tag_timeout)
        except Exception:
            tag = ""
        finish("tag", release_from_tag(tag, is_arm) if tag else None)

    threading.Thread(target=api_job, daemon=True).start()
    threading.Thread(target=tag_job, daemon=True).start()
    done.wait(max(api_timeout, tag_timeout) + 6)
    with lock:
        return out.get("api") or out.get("tag")


def download_to_file(url, dest, cancel_event=None, progress_cb=None, timeout=20):
    """Stream url to dest via dest.part; raises on failure, returns bytes written."""
    tmp = dest + ".part"
    got = 0
    total = 0
    try:
        req = urllib.request.Request(url, headers={"User-Agent": "ScreenDraw-Updater"})
        with _urlopen(req, timeout) as r:
            try:
                cl = r.headers.get("Content-Length")
            except Exception:
                cl = None
            if cl and str(cl).isdigit() and int(cl) > 0:
                total = int(cl)
            with open(tmp, "wb") as f:
                while True:
                    if cancel_event is not None and cancel_event.is_set():
                        raise _DownloadCancelled()
                    chunk = r.read(64 * 1024)
                    if not chunk:
                        break
                    f.write(chunk)
                    got += len(chunk)
                    if progress_cb:
                        progress_cb(got, total)
        if cancel_event is not None and cancel_event.is_set():
            raise _DownloadCancelled()
        if total > 0 and got != total:
            raise IOError("incomplete download (%d/%d)" % (got, total))
        if os.path.exists(dest):
            os.remove(dest)
        os.replace(tmp, dest)
        return got
    except Exception:
        try:
            os.remove(tmp)
        except Exception:
            pass
        raise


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
    if obj.get("tool") == "music":
        x0, y0, x1, y1 = music_world_bounds(obj)
        return (x0 - 4.0) <= p[0] <= (x1 + 4.0) and (y0 - 4.0) <= p[1] <= (y1 + 4.0)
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


# ----------------------------------------------------------------------------
# music symbols (BravuraText / SMuFL) + rhythm patterns on a 16th grid
# ----------------------------------------------------------------------------

MUSIC_SYMBOL_DEFS = [
    ("staff", "五线谱"), ("treble", "高音谱号"), ("bass", "低音谱号"), ("alto", "中音谱号"),
    ("barline", "小节线"), ("ts44", "拍号 4/4"), ("ts34", "拍号 3/4"),
    ("ts24", "拍号 2/4"), ("ts68", "拍号 6/8"), ("finalBar", "终止线"),
    ("whole", "全音符"), ("half", "二分音符"), ("quarter", "四分音符"),
    ("eighth", "八分音符"), ("sixteenth", "十六分音符"),
    ("rWhole", "全休止符"), ("rHalf", "二分休止符"), ("rQuarter", "四分休止符"),
    ("rEighth", "八分休止符"), ("rSixteenth", "十六分休止符"),
    ("accent", "重音 >"), ("forte", "强 f"),
    ("pat_8_16_16", "前八后十六"), ("pat_16_16_8", "前十六后八"), ("pat_sync", "切分音"),
    ("pat_pre_dot", "前附点"), ("pat_post_dot", "后附点"), ("pat_16_16", "双十六分"),
    ("rpat_8_16_16", "休止·前八后十六"), ("rpat_16_16_8", "休止·前十六后八"),
    ("rpat_sync", "休止·切分音"), ("rpat_pre_dot", "休止·前附点"),
    ("rpat_post_dot", "休止·后附点"), ("rpat_16_16", "休止·双十六分"),
]
MUSIC_TITLES = dict(MUSIC_SYMBOL_DEFS)
MUSIC_KEYS = {k for k, _ in MUSIC_SYMBOL_DEFS}

# (is_rest, duration in sixteenths): every beat pattern fills one quarter-note beat
# in 4/4 (except the half-beat two-sixteenths); rest variants replace the first note.
RHYTHM_PATTERNS = {
    "pat_8_16_16":  [(False, 2), (False, 1), (False, 1)],
    "pat_16_16_8":  [(False, 1), (False, 1), (False, 2)],
    "pat_sync":     [(False, 1), (False, 2), (False, 1)],
    "pat_pre_dot":  [(False, 3), (False, 1)],
    "pat_post_dot": [(False, 1), (False, 3)],
    "pat_16_16":    [(False, 1), (False, 1)],
    "rpat_8_16_16": [(True, 2), (False, 1), (False, 1)],
    "rpat_16_16_8": [(True, 1), (False, 1), (False, 2)],
    "rpat_sync":    [(True, 1), (False, 2), (False, 1)],
    "rpat_pre_dot": [(True, 3), (False, 1)],
    "rpat_post_dot": [(True, 1), (False, 3)],
    "rpat_16_16":   [(True, 1), (False, 1)],
}
# Hidden 16th grid: a beat is four equal cells; a symbol sits at the centre of its onset cell.
MUSIC_GRID_CELL = 1.32
# Bravura flag glyphs already contain the top segment of the stem:
# (glyph top, bottom of the built-in stem) in staff-space units.
MUSIC_FLAG_METRICS = {0xE240: (1.628, 0.816), 0xE242: (1.608, 0.332)}


def music_title(key):
    return MUSIC_TITLES.get(key, "音符")


def music_size_for_drag(dist):
    return float(min(240, max(16, int(dist * 1.8 + 0.5))))


def music_pattern_width(elems, u):
    return sum(d for _, d in elems) * MUSIC_GRID_CELL * u


_music_font_family = None
_music_font_cache = {}
_music_glyph_cache = {}
_music_shape_cache = {}


def _ensure_music_font():
    global _music_font_family
    if _music_font_family is not None:
        return _music_font_family
    paths = []
    base = getattr(sys, "_MEIPASS", None)
    if base:
        paths += [os.path.join(base, "BravuraText.otf"),
                  os.path.join(base, "resources", "BravuraText.otf")]
    here = os.path.dirname(os.path.abspath(__file__))
    paths += [os.path.join(here, "BravuraText.otf")]
    fam = ""
    try:
        for path in paths:
            if os.path.exists(path):
                fid = QFontDatabase.addApplicationFont(path)
                fams = QFontDatabase.applicationFontFamilies(fid)
                if fams:
                    fam = fams[0]
                    break
    except Exception:
        fam = ""
    _music_font_family = fam
    return fam


def _music_font(size):
    key = round(float(size), 3)
    f = _music_font_cache.get(key)
    if f is None:
        f = QFont(_ensure_music_font())
        f.setPointSizeF(float(size) * 0.75)
        if len(_music_font_cache) > 96:
            _music_font_cache.clear()
        _music_font_cache[key] = f
    return f


def music_raw_glyph(cp, size):
    """Glyph outline in y-up font coordinates (baseline y=0), cached by (cp, size)."""
    key = (int(cp), round(float(size), 3))
    hit = _music_glyph_cache.get(key)
    if hit is not None:
        return (QPainterPath(hit[0]), hit[1])
    fam = _ensure_music_font()
    if not fam:
        return None
    try:
        path = QPainterPath()
        path.addText(0.0, 0.0, _music_font(size), chr(int(cp)))
        tf = QTransform()
        tf.scale(1.0, -1.0)
        path = tf.map(path)
        bounds = path.boundingRect()
    except Exception:
        return None
    if len(_music_glyph_cache) > 1600:
        _music_glyph_cache.clear()
    _music_glyph_cache[key] = (QPainterPath(path), bounds)
    return (path, bounds)


def _qp_line(a, b):
    pth = QPainterPath()
    pth.moveTo(a[0], a[1])
    pth.lineTo(b[0], b[1])
    return pth


def _qp_rect(x, y, w, h):
    pth = QPainterPath()
    pth.addRect(QRectF(x, y, w, h))
    return pth


def _qp_oval(cx, cy, r):
    pth = QPainterPath()
    pth.addEllipse(QRectF(cx - r, cy - r, r * 2.0, r * 2.0))
    return pth


def append_music_flag(flag, size, stem_x, stem_w, stem_top, u, fills):
    """Place a flag glyph so its built-in stem continues the drawn stem (same left edge,
    glyph top flush with the stem top). Returns where the drawn stem should stop."""
    g = music_raw_glyph(flag, size)
    if g is None:
        return stem_top
    pth, b = g
    tx = stem_x - stem_w / 2.0 - b.x()
    ty = stem_top - (b.y() + b.height())
    pth.translate(tx, ty)
    fills.append(pth)
    bottom = MUSIC_FLAG_METRICS.get(flag, (0.0, 0.5))[1]
    return ty + bottom * u + 0.12 * u


def rhythm_shape(elems, size):
    fills = []
    strokes = []
    u = max(size / 4.0, 1.0)
    stem_w = max(0.9, size * 0.032)
    head = music_raw_glyph(0xE0A4, size)
    if head is None:
        return ([], [])
    hw = head[1].width() / 2.0

    cw = MUSIC_GRID_CELL * u
    onsets = []
    col = 0
    for _, dur in elems:
        onsets.append(col)
        col += dur
    total_w = col * cw
    xs = [-total_w / 2.0 + (o + 0.5) * cw for o in onsets]

    beam_top = 3.5 * u
    beam_t = max(1.8, 0.5 * u)
    beam_cy = beam_top - beam_t / 2.0
    sub_cy = beam_cy - 1.25 * u

    def place_glyph(cp, cx, cy):
        g = music_raw_glyph(cp, size)
        if g is None:
            return None
        pth, b = g
        pth.translate(cx - (b.x() + b.width() / 2.0), cy - (b.y() + b.height() / 2.0))
        fills.append(pth)
        return b

    def fill_rect(x, width, cy, thickness):
        fills.append(_qp_rect(x, cy - thickness / 2.0, max(width, 0.5), thickness))

    def dot(cx, cy, radius):
        fills.append(_qp_oval(cx, cy, radius))

    def stem(x, top):
        strokes.append((_qp_line((x, -0.1 * u), (x, top)), stem_w))

    def draw_rest(cx, dur):
        if dur == 1:
            cp = 0xE4E7
        elif dur in (2, 3):
            cp = 0xE4E6
        else:
            cp = 0xE4E5
        place_glyph(cp, cx, 0.0)
        if dur in (3, 6):
            dot(cx + 0.62 * u, 0.0, 0.22 * u)

    def draw_plain_note(cx, dur):
        place_glyph(0xE0A4, cx, 0.0)
        sx = cx + hw - 0.08 * u
        stem_top = 3.5 * u
        drawn_top = stem_top
        if dur in (1, 2, 3):
            drawn_top = append_music_flag(0xE242 if dur == 1 else 0xE240, size,
                                          sx, stem_w, stem_top, u, fills)
        stem(sx, drawn_top)
        if dur in (3, 6):
            dot(cx + hw + 0.52 * u, 0.0, 0.22 * u)

    i = 0
    n = len(elems)
    while i < n:
        is_rest, dur = elems[i]
        if is_rest:
            draw_rest(xs[i], dur)
            i += 1
            continue
        if dur >= 4:
            draw_plain_note(xs[i], dur)
            i += 1
            continue
        j = i + 1
        while j < n and not elems[j][0] and elems[j][1] <= 3:
            j += 1
        if j - i == 1:
            draw_plain_note(xs[i], dur)
        else:
            half_stem = stem_w / 2.0
            stem_x = []
            for k in range(i, j):
                place_glyph(0xE0A4, xs[k], 0.0)
                sx = xs[k] + hw - 0.08 * u
                stem_x.append(sx)
                stem(sx, beam_cy)
                if elems[k][1] == 3:
                    dot(xs[k] + hw + 0.52 * u, 0.0, 0.22 * u)
            fill_rect(stem_x[0] - half_stem,
                      stem_x[-1] + half_stem - (stem_x[0] - half_stem), beam_cy, beam_t)
            for k in range(i, j):
                if elems[k][1] != 1:
                    continue
                pos = k - i
                prev16 = pos > 0 and elems[k - 1][1] == 1
                next16 = pos + 1 < j - i and elems[k + 1][1] == 1
                if prev16:
                    fill_rect(stem_x[pos - 1] - half_stem,
                              stem_x[pos] + half_stem - (stem_x[pos - 1] - half_stem),
                              sub_cy, beam_t)
                elif not next16:
                    if pos > 0:
                        fill_rect(stem_x[pos] - half_stem - 0.85 * u, 0.85 * u + stem_w, sub_cy, beam_t)
                    else:
                        fill_rect(stem_x[pos] - half_stem, 0.85 * u + stem_w, sub_cy, beam_t)
        i = j
    return (fills, strokes)


def _build_music_local_shape(key, size):
    if key in RHYTHM_PATTERNS:
        return rhythm_shape(RHYTHM_PATTERNS[key], size)
    fills = []
    strokes = []
    u = max(size / 4.0, 1.0)

    def centered_glyph(cp, cx=0.0, cy=0.0):
        g = music_raw_glyph(cp, size)
        if g is None:
            return None
        pth, b = g
        pth.translate(cx - (b.x() + b.width() / 2.0), cy - (b.y() + b.height() / 2.0))
        fills.append(pth)
        return b

    def stem_note(head_cp, flag=None):
        g = music_raw_glyph(head_cp, size)
        if g is None:
            return
        pth, b = g
        pth.translate(-(b.x() + b.width() / 2.0), -(b.y() + b.height() / 2.0))
        fills.append(pth)
        stem_x = b.width() / 2.0 - u * 0.08
        stem_w = max(0.9, size * 0.032)
        stem_top = 3.5 * u
        drawn_top = stem_top
        if flag is not None:
            drawn_top = append_music_flag(flag, size, stem_x, stem_w, stem_top, u, fills)
        strokes.append((_qp_line((stem_x, -0.1 * u), (stem_x, drawn_top)), stem_w))

    if key == "whole":
        centered_glyph(0xE0A2)
    elif key == "half":
        stem_note(0xE0A3)
    elif key == "quarter":
        stem_note(0xE0A4)
    elif key == "eighth":
        stem_note(0xE0A4, 0xE240)
    elif key == "sixteenth":
        stem_note(0xE0A4, 0xE242)
    elif key == "treble":
        centered_glyph(0xE050)
    elif key == "bass":
        centered_glyph(0xE062)
    elif key == "alto":
        centered_glyph(0xE05C)
    elif key in ("ts44", "ts34", "ts24", "ts68"):
        try:
            n1, n2 = int(key[2]), int(key[3])
            centered_glyph(0xE080 + n1, 0.0, 0.95 * u)
            centered_glyph(0xE080 + n2, 0.0, -0.95 * u)
        except Exception:
            pass
    elif key == "rWhole":
        centered_glyph(0xE4E3)
    elif key == "rHalf":
        centered_glyph(0xE4E4)
    elif key == "rQuarter":
        centered_glyph(0xE4E5)
    elif key == "rEighth":
        centered_glyph(0xE4E6)
    elif key == "rSixteenth":
        centered_glyph(0xE4E7)
    elif key == "accent":
        centered_glyph(0xE4A0)
    elif key == "forte":
        centered_glyph(0xE522)
    elif key == "barline":
        w = max(1.4, size * 0.04)
        strokes.append((_qp_line((0.0, -2.0 * u), (0.0, 2.0 * u)), w))
    elif key == "finalBar":
        thin = max(1.2, size * 0.032)
        thick = max(3.0, size * 0.13)
        strokes.append((_qp_line((-0.28 * u, -2.0 * u), (-0.28 * u, 2.0 * u)), thin))
        strokes.append((_qp_line((0.12 * u, -2.0 * u), (0.12 * u, 2.0 * u)), thick))
    else:
        centered_glyph(0xE0A4)
    return (fills, strokes)


def music_local_shape(key, size):
    ck = (key, round(float(size), 3))
    hit = _music_shape_cache.get(ck)
    if hit is not None:
        return hit
    built = _build_music_local_shape(key, float(size))
    if len(_music_shape_cache) > 300:
        _music_shape_cache.clear()
    _music_shape_cache[ck] = built
    return built


def _music_local_rect(key, size):
    """Return (x, y, w, h) in local y-up coordinates (unrotated)."""
    u = size / 4.0
    if key in RHYTHM_PATTERNS:
        half_w = music_pattern_width(RHYTHM_PATTERNS[key], u) / 2.0 + 0.9 * u
        return (-half_w, -0.7 * u, half_w * 2.0, 4.5 * u)
    if key == "whole":
        return (-0.75 * u, -0.45 * u, 1.5 * u, 0.9 * u)
    if key in ("half", "quarter", "eighth", "sixteenth"):
        return (-0.55 * u, -0.5 * u, 1.8 * u, 4.3 * u)
    if key in ("treble", "bass", "alto"):
        return (-0.55 * size, -0.78 * size, 1.1 * size, 1.56 * size)
    if key in ("ts44", "ts34", "ts24", "ts68"):
        return (-0.35 * size, -0.55 * size, 0.7 * size, 1.1 * size)
    if key in ("barline", "finalBar"):
        return (-0.35 * size, -0.5 * size, 0.7 * size, size)
    if key in ("rWhole", "rHalf", "rQuarter", "rEighth", "rSixteenth"):
        return (-0.3 * size, -0.45 * size, 0.6 * size, 0.9 * size)
    return (-0.32 * size, -0.32 * size, 0.64 * size, 0.64 * size)


def music_world_bounds(obj):
    """Axis-aligned world bounds (x0, y0, x1, y1) in Qt y-down screen coordinates."""
    size = max(float(obj.get("width", 64.0)), 1.0)
    key = obj.get("music") or "quarter"
    u = size / 4.0
    ang = float(obj.get("angle", 0.0))
    pts = obj.get("pts") or []
    if key == "staff" and len(pts) >= 2:
        a, b = pts[0], pts[1]
        if abs(ang) > 0.0001:
            c = ((a[0] + b[0]) / 2.0, (a[1] + b[1]) / 2.0)
            a = rot_point(a, c, ang)
            b = rot_point(b, c, ang)
        dx, dy = b[0] - a[0], b[1] - a[1]
        ln = math.hypot(dx, dy)
        nx, ny = (-dy / ln, dx / ln) if ln > 1e-6 else (0.0, 1.0)
        xs = []
        ys = []
        for k in (-2.0, -1.0, 0.0, 1.0, 2.0):
            ox, oy = nx * k * u, ny * k * u
            xs += [a[0] + ox, b[0] + ox]
            ys += [a[1] + oy, b[1] + oy]
        return (min(xs) - 2.0, min(ys) - 2.0, max(xs) + 2.0, max(ys) + 2.0)
    if not pts:
        return (0.0, 0.0, 0.0, 0.0)
    ax, ay = pts[0]
    rx, ry, rw, rh = _music_local_rect(key, size)
    if abs(ang) <= 0.0001:
        return (ax + rx, ay - (ry + rh), ax + rx + rw, ay - ry)
    corners = [(ax + rx, ay - ry), (ax + rx + rw, ay - ry),
               (ax + rx + rw, ay - (ry + rh)), (ax + rx, ay - (ry + rh))]
    world = [rot_point(c, (ax, ay), ang) for c in corners]
    return bbox(world)


def draw_music_object(p, obj, ox, oy):
    key = obj.get("music") or "quarter"
    size = max(float(obj.get("width", 64.0)), 1.0)
    color = QColor(obj.get("color", "#111111"))
    pts = obj.get("pts") or []
    ang = float(obj.get("angle", 0.0))
    if key == "staff":
        if len(pts) < 2:
            return
        a, b = pts[0], pts[1]
        if abs(ang) > 0.0001:
            c = ((a[0] + b[0]) / 2.0, (a[1] + b[1]) / 2.0)
            a = rot_point(a, c, ang)
            b = rot_point(b, c, ang)
        u = size / 4.0
        dx, dy = b[0] - a[0], b[1] - a[1]
        ln = math.hypot(dx, dy)
        nx, ny = (-dy / ln, dx / ln) if ln > 1e-6 else (0.0, 1.0)
        p.save()
        pen = QPen(color, max(1.0, size * 0.035))
        pen.setCapStyle(Qt.FlatCap)
        p.setPen(pen)
        p.setBrush(Qt.NoBrush)
        for k in (-2.0, -1.0, 0.0, 1.0, 2.0):
            oxk, oyk = nx * k * u, ny * k * u
            p.drawLine(QPointF(a[0] + oxk - ox, a[1] + oyk - oy),
                       QPointF(b[0] + oxk - ox, b[1] + oyk - oy))
        p.restore()
        return
    if not pts:
        return
    ax, ay = pts[0]
    fills, strokes = music_local_shape(key, size)
    p.save()
    p.translate(ax - ox, ay - oy)
    if abs(ang) > 0.0001:
        p.rotate(ang)
    p.scale(1.0, -1.0)
    p.setPen(Qt.NoPen)
    p.setBrush(color)
    for path in fills:
        p.drawPath(path)
    p.setBrush(Qt.NoBrush)
    for path, w in strokes:
        pen = QPen(color, max(0.6, w))
        pen.setCapStyle(Qt.FlatCap)
        pen.setJoinStyle(Qt.MiterJoin)
        p.setPen(pen)
        p.drawPath(path)
    p.restore()


def draw_music_preview(p, key, rect, color):
    """Fit a music symbol preview inside rect (QRectF, Qt y-down coordinates)."""
    if key == "staff":
        gap = rect.height() * 0.13
        mid_y = rect.center().y()
        x0 = rect.x() + rect.width() * 0.10
        x1 = rect.x() + rect.width() * 0.90
        pen = QPen(color, max(1.0, gap * 0.14))
        p.setPen(pen)
        p.setBrush(Qt.NoBrush)
        for k in (-2.0, -1.0, 0.0, 1.0, 2.0):
            p.drawLine(QPointF(x0, mid_y + k * gap), QPointF(x1, mid_y + k * gap))
        return
    base_size = 44.0
    fills, strokes = music_local_shape(key, base_size)
    bx0 = by0 = 1e18
    bx1 = by1 = -1e18
    for path in fills:
        b = path.boundingRect()
        bx0 = min(bx0, b.x()); by0 = min(by0, b.y())
        bx1 = max(bx1, b.x() + b.width()); by1 = max(by1, b.y() + b.height())
    for path, w in strokes:
        b = path.boundingRect()
        pad = w / 2.0
        bx0 = min(bx0, b.x() - pad); by0 = min(by0, b.y() - pad)
        bx1 = max(bx1, b.x() + b.width() + pad); by1 = max(by1, b.y() + b.height() + pad)
    bw, bh = bx1 - bx0, by1 - by0
    if bw <= 0.01 or bh <= 0.01:
        return
    sc = min(rect.width() * 0.82 / bw, rect.height() * 0.86 / bh, 1.35)
    mid_x, mid_y = (bx0 + bx1) / 2.0, (by0 + by1) / 2.0
    p.save()
    p.translate(rect.center().x(), rect.center().y())
    p.scale(sc, -sc)
    p.translate(-mid_x, -mid_y)
    p.setPen(Qt.NoPen)
    p.setBrush(color)
    for path in fills:
        p.drawPath(path)
    p.setBrush(Qt.NoBrush)
    for path, w in strokes:
        pen = QPen(color, max(0.6, w))
        pen.setCapStyle(Qt.FlatCap)
        p.setPen(pen)
        p.drawPath(path)
    p.restore()


def rotation_handle_point(center, hh, angle):
    """Drag-to-rotate handle above the top-centre resize handle (world coords)."""
    vx, vy = rot_vec(0.0, -(hh + 30.0), angle)
    return (center[0] + vx, center[1] + vy)


def map_scaled_point(p, center, angle, sx, sy, nc):
    vx, vy = rot_vec(p[0] - center[0], p[1] - center[1], -angle)
    wx, wy = rot_vec(vx * sx, vy * sy, angle)
    return (nc[0] + wx, nc[1] + wy)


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


def world_bounds(obj):
    """Axis-aligned world bounds (x0, y0, x1, y1)."""
    if obj.get("tool") == "music":
        return music_world_bounds(obj)
    pts = []
    for poly in world_polylines(obj):
        pts.extend(poly)
    if not pts:
        pts = [(p[0], p[1]) for p in obj.get("pts") or []]
    if not pts:
        return (0.0, 0.0, 0.0, 0.0)
    return bbox(pts)


def rects_intersect(a, b):
    return not (a[2] <= b[0] or b[2] <= a[0] or a[3] <= b[1] or b[3] <= a[1])


def local_frame(obj):
    if obj.get("tool") == "music":
        key = obj.get("music") or "quarter"
        if key == "staff":
            x0, y0, x1, y1 = music_world_bounds(obj)
            return ((x0 + x1) / 2.0, (y0 + y1) / 2.0), max((x1 - x0) / 2.0, 0.5), max((y1 - y0) / 2.0, 0.5), 0.0
        un = dict(obj)
        un["angle"] = 0.0
        x0, y0, x1, y1 = music_world_bounds(un)
        c0 = ((x0 + x1) / 2.0, (y0 + y1) / 2.0)
        anchor = tuple(obj["pts"][0]) if obj.get("pts") else (0.0, 0.0)
        ang = float(obj.get("angle", 0.0))
        c = rot_point(c0, anchor, ang) if abs(ang) > 0.0001 else c0
        return c, max((x1 - x0) / 2.0, 0.5), max((y1 - y0) / 2.0, 0.5), ang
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
    circle_box = (center[0] - radius - 1.0, center[1] - radius - 1.0,
                  center[0] + radius + 1.0, center[1] + radius + 1.0)
    for obj in objects:
        # Fast path: objects whose bounds miss the eraser box cannot be touched.
        if not rects_intersect(circle_box, world_bounds(obj)):
            kept.append(obj)
            continue
        if obj.get("tool") == "music":
            bx0, by0, bx1, by1 = music_world_bounds(obj)
            inside = (bx0 - radius <= center[0] <= bx1 + radius
                      and by0 - radius <= center[1] <= by1 + radius)
            if not inside:
                kept.append(obj)
            continue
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
            raw_piece = obj["tool"] in SHAPE_TOOLS or bool(obj.get("raw"))
            for piece in pieces:
                if len(piece) >= 2:
                    kept.append({"tool": piece_tool, "pts": piece, "color": obj["color"],
                                 "width": obj["width"], "angle": 0.0, "raw": raw_piece,
                                 "group": obj.get("group")})
    return kept


# ----------------------------------------------------------------------------
# painting
# ----------------------------------------------------------------------------

def draw_object(p, obj, ox, oy):
    tool = obj["tool"]
    if tool == "music":
        draw_music_object(p, obj, ox, oy)
        return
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
        if obj.get("raw"):
            path = QPainterPath()
            path.moveTo(pts[0][0], pts[0][1])
            for q in pts[1:]:
                path.lineTo(q[0], q[1])
            p.drawPath(path)
        else:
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


def draw_selection(p, mgr, ox, oy):
    frame = mgr.selection_frame()
    if frame is None:
        return
    center, hw, hh, angle = frame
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
    # rotation handle above the top-centre handle (index 1 in Qt y-down coords)
    rp = rotation_handle_point(center, hh, angle)
    rx, ry = rp[0] - ox, rp[1] - oy
    top = local[1]
    p.setPen(QPen(QColor(10, 132, 255), 1.8))
    p.setBrush(Qt.NoBrush)
    p.drawLine(QPointF(*top), QPointF(rx, ry))
    rr = 10.0
    p.setPen(QPen(QColor(255, 255, 255), 1.8))
    p.setBrush(QColor(10, 132, 255))
    p.drawEllipse(QPointF(rx, ry), rr, rr)
    # small circular arrow glyph (vector so no font dependency)
    ar = 4.3
    arc_rect = QRectF(rx - ar, ry - ar, ar * 2.0, ar * 2.0)
    p.setBrush(Qt.NoBrush)
    p.setPen(QPen(QColor(255, 255, 255), 1.8, Qt.SolidLine, Qt.RoundCap))
    p.drawArc(arc_rect, 40 * 16, 280 * 16)
    ea = math.radians(320.0)
    tip = (rx + math.cos(ea) * ar, ry - math.sin(ea) * ar)
    p.setPen(QPen(QColor(255, 255, 255), 1.8, Qt.SolidLine, Qt.RoundCap, Qt.RoundJoin))
    p.drawLine(QPointF(tip[0] - 3.6, tip[1] + 0.2), QPointF(*tip))
    p.drawLine(QPointF(tip[0] + 0.2, tip[1] - 3.6), QPointF(*tip))


def draw_marquee(p, mgr, ox, oy):
    r = mgr.marquee_rect
    if r is None:
        return
    rect = QRectF(r[0] - ox, r[1] - oy, r[2] - r[0], r[3] - r[1])
    p.setPen(Qt.NoPen)
    p.setBrush(QColor(10, 132, 255, 26))
    p.drawRect(rect)
    pen = QPen(QColor(10, 132, 255, 230), 1.3)
    pen.setDashPattern([6.0 / 1.3, 4.0 / 1.3])
    p.setPen(pen)
    p.setBrush(Qt.NoBrush)
    p.drawRect(rect)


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
    elif tool == "music":
        p.setPen(Qt.NoPen)
        p.setBrush(white)
        p.drawEllipse(QPointF(17.5, 32.5), 4.2, 3.2)
        p.drawEllipse(QPointF(29.5, 30.0), 4.2, 3.2)
        p.setPen(QPen(white, 2.2, Qt.SolidLine, Qt.RoundCap))
        p.drawLine(QPointF(20.9, 32.0), QPointF(20.9, 15.5))
        p.drawLine(QPointF(32.9, 29.5), QPointF(32.9, 13.0))
        p.setPen(QPen(white, 3.0, Qt.SolidLine, Qt.FlatCap))
        p.drawLine(QPointF(20.9, 15.8), QPointF(32.9, 13.3))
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
        self.marquee_start = None
        self.marquee_rect = None
        self.marquee_additive = False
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
    def reset_transient(self):
        """Drop per-overlay gesture/cursor state (clear-all resets every screen)."""
        try:
            self._hold_timer.stop()
        except Exception:
            pass
        self._hold_straightened = False
        self.edit_drag = None
        self.marquee_start = None
        self.marquee_rect = None
        self.marquee_additive = False
        self._laser_stroke = None

    def rebuild(self, force=False):
        self.ink.fill(QColor(0, 0, 0, 0))
        if self.mgr.objects:
            p = QPainter(self.ink)
            p.setRenderHint(QPainter.Antialiasing, True)
            for o in self.mgr.objects:
                draw_object(p, o, self.ox, self.oy)
            p.end()
        if force:
            # 同步重画：副屏在切穿透/失活后可能迟迟不处理 update()，旧笔迹会留着。
            self.repaint()
        else:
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
        if mgr.tool == "select" and mgr.mode == "draw":
            frame = mgr.selection_frame()
            if frame is not None:
                center = frame[0]
                if self.ox <= center[0] <= self.ox + self.lw and self.oy <= center[1] <= self.oy + self.lh:
                    draw_selection(p, mgr, self.ox, self.oy)
            if self.marquee_rect is not None:
                r = self.marquee_rect
                rect = QRectF(r[0] - self.ox, r[1] - self.oy, r[2] - r[0], r[3] - r[1])
                p.setPen(Qt.NoPen)
                p.setBrush(QColor(10, 132, 255, 26))
                p.drawRect(rect)
                mpen = QPen(QColor(10, 132, 255, 230), 1.3)
                mpen.setDashPattern([6.0 / 1.3, 4.0 / 1.3])
                p.setPen(mpen)
                p.setBrush(Qt.NoBrush)
                p.drawRect(rect)
        # Windows: every pixel needs alpha >= 1 so transparent areas stay clickable
        p.setRenderHint(QPainter.Antialiasing, False)
        p.setCompositionMode(QPainter.CompositionMode_Plus)
        p.fillRect(QRectF(-2, -2, self.lw + 4, self.lh + 4), QColor(0, 0, 0, 1))
        p.end()

    def _draw_lasers(self, p):
        now = time.monotonic()
        for s in self.mgr.laser_strokes:
            released = s.get("released")
            if released is None:
                k = 1.0
            else:
                k = max(0.0, 1.0 - (now - released) / s["life"])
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
        mods = e.modifiers()
        ctrl = bool(mods & Qt.ControlModifier)
        shift = bool(mods & Qt.ShiftModifier)
        key = e.key()
        if ctrl and key == Qt.Key_Z:
            if shift:
                mgr.redo()
            else:
                mgr.undo()
            e.accept()
            return
        if ctrl and key == Qt.Key_Y:
            mgr.redo()
            e.accept()
            return
        if ctrl and mgr.tool == "select":
            if key == Qt.Key_C:
                mgr.copy_selection()
                e.accept()
                return
            if key == Qt.Key_X:
                mgr.cut_selection()
                e.accept()
                return
            if key == Qt.Key_V:
                mgr.paste_clipboard()
                e.accept()
                return
            if key == Qt.Key_A:
                mgr.select_all_objects()
                e.accept()
                return
            if key == Qt.Key_G:
                if shift:
                    mgr.ungroup_selection()
                else:
                    mgr.group_selection()
                e.accept()
                return
        if key == Qt.Key_Escape:
            if mgr.esc_shortcut:
                mgr.handle_escape()
            elif mgr.tool == "select":
                mgr.cancel_selection()
            e.accept()
            return
        if key in (Qt.Key_Delete, Qt.Key_Backspace):
            if mgr.tool == "select" and mgr.selected_indices:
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
            # Select mode keeps the panel open: its bottom row is the quick adjust bar.
            if mgr.tool != "select":
                mgr.collapse_panel()
            mgr.activate_overlay(self)
            tool = mgr.tool
            if tool == "select":
                self._select_press(mgr, gx, gy, bool(e.modifiers() & Qt.ShiftModifier))
                e.accept()
                return
            if tool == "laser":
                stroke = {"pts": [(gx, gy)], "color": mgr.color, "width": max(2.0, mgr.width),
                          "start": time.monotonic(), "released": None, "life": mgr.laser_life}
                mgr.laser_strokes.append(stroke)
                self._laser_stroke = stroke
                mgr.record_laser_tool_use()
                mgr.touch()
                e.accept()
                return
            if tool == "music":
                mgr.current = {"tool": "music", "color": mgr.color, "width": mgr.width,
                               "pts": [(gx, gy), (gx, gy)], "angle": 0.0,
                               "music": mgr.music_symbol, "group": None}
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
            if mgr.tool == "select":
                self._show_selection_menu(mgr, gx, gy)
                e.accept()
                return
            mgr.collapse_panel()
            mgr.activate_overlay(self)
            mgr.begin_erase_session()
            mgr.erasing = True
            mgr.eraser_pos = (gx, gy)
            _, max_d, _ = eraser_speed_limits(QGuiApplication.screenAt(QPointF(gx, gy)) or self.target_screen)
            mgr.eraser_diameter = min(mgr.eraser_fixed_size if mgr.eraser_fixed_mode else mgr.eraser_base_size, max_d)
            mgr._last_erase_pos = (gx, gy)
            mgr._last_erase_time = time.monotonic()
            mgr._erase_speed = 0.0
            mgr.eraser_radius = max(mgr.eraser_diameter / 2.0, 2.0)
            mgr.erase_at(gx, gy, mgr.eraser_diameter / 2.0)
            mgr.touch()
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
            if self.marquee_start is not None:
                sx, sy = self.marquee_start
                self.marquee_rect = (min(sx, gx), min(sy, gy), max(sx, gx), max(sy, gy))
                self.update()
                return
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
            mgr.touch()
        elif cur["tool"] == "music":
            if len(cur["pts"]) >= 2:
                cur["pts"][1] = (gx, gy)
                if cur.get("music") != "staff":
                    dist = math.hypot(gx - cur["pts"][0][0], gy - cur["pts"][0][1])
                    cur["width"] = music_size_for_drag(dist)
                mgr.touch()
        else:
            if len(cur["pts"]) >= 2:
                if cur["tool"] in ("line", "dashed", "arrow"):
                    cur["pts"][1] = mgr.snapped((gx, gy))
                else:
                    cur["pts"][1] = (gx, gy)
                mgr.touch()

    def _continue_erase(self, mgr, gx, gy):
        now = time.monotonic()
        dt = min(max(now - mgr._last_erase_time, 0.002), 0.1)
        dist = math.hypot(gx - mgr._last_erase_pos[0], gy - mgr._last_erase_pos[1])
        instant = dist / dt
        # light smoothing on both sides: rejects jitter without feeling sluggish on slow-down
        prev = getattr(mgr, "_erase_speed", 0.0)
        speed_tau = 0.04 if instant > prev else 0.06
        mgr._erase_speed = prev + (instant - prev) * (1.0 - math.exp(-dt / speed_tau))
        # per-screen limits: resolution + Windows DPI scale of the screen under the eraser
        scr = QGuiApplication.screenAt(QPointF(gx, gy)) or self.target_screen
        scale, max_d, scr_w = eraser_speed_limits(scr)
        if mgr.eraser_fixed_mode:
            target = min(mgr.eraser_fixed_size, max_d)
        else:
            # Convert logical pointer speed to real physical hand speed (mm/s) using the actual
            # display size; the same hand speed gives the same growth fraction on any
            # resolution / aspect / orientation / DPI scaling / monitor size. Only the cap
            # (this screen's short side) varies per screen.
            v = mgr._erase_speed * mm_per_px
            t = min(1.0, max(0.0, (v - ERASER_SPEED_START_MMPS) /
                             (ERASER_SPEED_FULL_MMPS - ERASER_SPEED_START_MMPS)))
            eased = t * t * t * (t * (t * 6.0 - 15.0) + 10.0)
            base = min(mgr.eraser_base_size, max_d)
            target = base + (max_d - base) * eased
        # grow eases in quickly; shrink is quicker than before so the eraser doesn't linger
        tau = 0.075 if target > mgr.eraser_diameter else 0.09
        mgr.eraser_diameter += (target - mgr.eraser_diameter) * (1.0 - math.exp(-dt / tau))
        mgr._last_erase_pos = (gx, gy)
        mgr._last_erase_time = now
        mgr.eraser_pos = (gx, gy)
        mgr.erase_at(gx, gy, mgr.eraser_diameter / 2.0)
        # repaint every overlay so the eraser circle and live erase stay visible across screens
        mgr.touch()

    def mouseReleaseEvent(self, e):
        mgr = self.mgr
        if e.button() == Qt.RightButton and mgr.erasing:
            mgr.erasing = False
            mgr.eraser_pos = None
            mgr.end_erase_session()
            mgr.touch()
            return
        gp = e.globalPosition()
        gx, gy = gp.x(), gp.y()
        if mgr.tool == "select":
            if self.marquee_start is not None:
                rect = self.marquee_rect
                if rect is not None and (rect[2] - rect[0] >= 3.0 or rect[3] - rect[1] >= 3.0):
                    picked = {i for i, o in enumerate(mgr.objects)
                              if rects_intersect(world_bounds(o), rect)}
                    picked = mgr.expanded_selection(picked)
                    if self.marquee_additive:
                        mgr.set_selection(set(mgr.selected_indices) | picked)
                    else:
                        mgr.set_selection(picked)
                self.marquee_start = None
                self.marquee_rect = None
                self.marquee_additive = False
                self.update()
            if e.button() == Qt.LeftButton and self.edit_drag is not None:
                self.edit_drag = None
                mgr.save()
                self.update()
            return
        if mgr.tool == "laser":
            if e.button() == Qt.LeftButton:
                stroke = self._laser_stroke
                if stroke is not None and stroke.get("released") is None:
                    pts = stroke["pts"]
                    last = pts[-1]
                    if math.hypot(gx - last[0], gy - last[1]) >= 2.0:
                        pts.append((gx, gy))
                    stroke["released"] = time.monotonic()
                self._laser_stroke = None
                self.update()
            return
        cur = mgr.current
        if cur is None or e.button() != Qt.LeftButton:
            return
        if self._hold_timer.isActive():
            self._hold_timer.stop()
        tool = cur["tool"]
        if tool == "music":
            pts = cur["pts"]
            a = tuple(pts[0])
            end = (gx, gy)
            key = cur.get("music")
            dist = math.hypot(end[0] - a[0], end[1] - a[1])
            mgr.current = None
            if key == "staff":
                if dist >= 30.0:
                    cur["pts"] = [a, end]
                    cur["angle"] = 0.0
                    mgr.commit_object(cur)
                else:
                    mgr.touch()
            else:
                # Drag sets the symbol size; a plain click keeps the current width.
                if dist >= 6.0:
                    cur["width"] = music_size_for_drag(dist)
                cur["pts"] = [a]
                cur["angle"] = 0.0
                mgr.commit_object(cur)
            return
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
    def _show_selection_menu(self, mgr, gx, gy):
        p = (gx, gy)
        idx = None
        for i in range(len(mgr.objects) - 1, -1, -1):
            if hit_object(mgr.objects[i], p):
                idx = i
                break
        if idx is not None and idx not in mgr.selected_indices:
            mgr.set_selection(mgr.expanded_selection({idx}))
        menu = QMenu()
        has_sel = bool(mgr.selected_indices)

        def add(text, cb, enabled=True):
            act = menu.addAction(text)
            act.setEnabled(enabled)
            act.triggered.connect(cb)
            return act

        if has_sel:
            add("复制", mgr.copy_selection)
            add("剪切", mgr.cut_selection)
            add("删除", mgr.delete_selected)
            menu.addSeparator()
            add("组合", mgr.group_selection, len(mgr.selected_indices) >= 2)
            add("拆分组合", mgr.ungroup_selection, mgr.has_grouped_selection())
            menu.addSeparator()
            add("左转 45°", lambda: mgr.rotate_selected(-45))
            add("右转 45°", lambda: mgr.rotate_selected(45))
            add("旋转 90°", lambda: mgr.rotate_selected(90))
            add("左右翻转", lambda: mgr.flip_selected(True))
            add("上下翻转", lambda: mgr.flip_selected(False))
            menu.addSeparator()
        add("粘贴", mgr.paste_clipboard, bool(mgr.clipboard_objects))
        add("全选", mgr.select_all_objects, bool(mgr.objects))
        if has_sel:
            add("取消选择", mgr.cancel_selection)
        menu.exec(QCursor.pos())

    def _select_press(self, mgr, gx, gy, shift):
        p = (gx, gy)
        frame = mgr.selection_frame()
        if frame is not None and not shift:
            center, hw, hh, angle = frame
            rp = rotation_handle_point(center, hh, angle)
            if math.hypot(gx - rp[0], gy - rp[1]) <= 16.0:
                self.edit_drag = {"kind": "rotate", "center": center,
                                  "originals": mgr.selection_originals(),
                                  "start_angle": math.atan2(gy - center[1], gx - center[0]),
                                  "press": p, "undo_pushed": False}
                return
            hs = handle_points(center, hw, hh, angle)
            for hi, h in enumerate(hs):
                if math.hypot(gx - h[0], gy - h[1]) <= 11.0:
                    self.edit_drag = {"kind": "resize", "handle": hi,
                                      "originals": mgr.selection_originals(),
                                      "center": center, "hw": hw, "hh": hh, "angle": angle,
                                      "press": p, "undo_pushed": False}
                    return
            lv = rot_vec(gx - center[0], gy - center[1], -angle)
            if abs(lv[0]) <= hw + 6.0 and abs(lv[1]) <= hh + 6.0:
                self.edit_drag = {"kind": "move", "origin": p,
                                  "originals": mgr.selection_originals(),
                                  "press": p, "undo_pushed": False}
                return
        hit_idx = None
        for i in range(len(mgr.objects) - 1, -1, -1):
            if hit_object(mgr.objects[i], p):
                hit_idx = i
                break
        if hit_idx is not None:
            target = mgr.expanded_selection({hit_idx})
            if shift:
                cur = set(mgr.selected_indices)
                if target.issubset(cur):
                    mgr.set_selection(cur - target)
                else:
                    mgr.set_selection(cur | target)
                self.edit_drag = None
            else:
                mgr.set_selection(target)
                self.edit_drag = {"kind": "move", "origin": p, "originals": mgr.selection_originals(),
                                  "press": p, "undo_pushed": False}
        else:
            if not shift:
                mgr.set_selection(set())
            self.edit_drag = None
            self.marquee_start = p
            self.marquee_rect = None
            self.marquee_additive = shift

    def _handle_edit_drag(self, mgr, gx, gy):
        drag = self.edit_drag
        if drag is None:
            return
        press = drag.get("press")
        if press is not None and math.hypot(gx - press[0], gy - press[1]) < 1.5:
            return
        kind = drag["kind"]

        def push_undo_once():
            if not drag.get("undo_pushed"):
                drag["undo_pushed"] = True
                mgr.push_undo()

        if kind == "move":
            origin = drag["origin"]
            dx, dy = gx - origin[0], gy - origin[1]
            if abs(dx) < 0.2 and abs(dy) < 0.2:
                return
            push_undo_once()
            for idx, orig in drag["originals"]:
                if 0 <= idx < len(mgr.objects):
                    obj = copy.deepcopy(orig)
                    obj["pts"] = [(p[0] + dx, p[1] + dy) for p in obj["pts"]]
                    mgr.objects[idx] = obj
            mgr.rebuild()
        elif kind == "rotate":
            center = drag["center"]
            cur = math.atan2(gy - center[1], gx - center[0])
            delta = math.degrees(cur - drag["start_angle"])
            while delta > 180.0:
                delta -= 360.0
            while delta < -180.0:
                delta += 360.0
            if abs(delta) < 0.3:
                return
            push_undo_once()
            mgr.apply_rotation(drag["originals"], center, delta)
            mgr.rebuild()
        else:
            handle = drag["handle"]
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
            push_undo_once()
            mgr.apply_resize(drag["originals"], center, hw, hh, angle, nc, nw, nh)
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
        self._tip = "点击展开面板 · 拖动移动"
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

    def enterEvent(self, e):
        if self._tip:
            panel_tooltip().schedule(self._tip, self)

    def leaveEvent(self, e):
        panel_tooltip().hide_tip(self)

    def mousePressEvent(self, e):
        if e.button() == Qt.LeftButton:
            panel_tooltip().hide_tip()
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


# Three-row panel: 660pt full design folds controls at 620 / 560 (never shrinks
# glyphs) and keeps a 490pt floor.
PANEL_FULL_W, PANEL_COMPACT_W, PANEL_MIN_W, PANEL_H = 660, 620, 490, 160
PANEL_MID_W = 560
# Palette height at cellH=34: below this a centred panel is parked on a screen edge.
PALETTE_COMFORT_H = 275


def panel_fit_width(screen_width):
    return max(float(PANEL_MIN_W), min(float(PANEL_FULL_W), float(screen_width - 16)))


def panel_origin(vf, width, height, ball, palette_active=False):
    """Origin for the toolbar panel: left of the ball, or right-aligned to the
    screen edge when that would leave the visible frame; vertically centred on
    the ball and clamped (vf, ball are QRect). When the symbol palette is active
    and a centred panel would leave too little room above/below it, the panel is
    parked on the screen edge opposite the ball's half so the palette gets one
    tall free band (vf, ball are QRect)."""
    x = ball.x() - width - 10.0
    if x < vf.x() + 8:
        x = vf.x() + vf.width() - width - 8
    x = max(vf.x() + 8.0, x)
    y = ball.y() + ball.height() / 2.0 - height / 2.0
    y = max(vf.y() + 8.0, min(y, vf.y() + vf.height() - height - 8.0))
    if palette_active:
        top_space = y - (vf.y() + 8)
        bottom_space = (vf.y() + vf.height() - 8) - (y + height)
        if max(top_space, bottom_space) < PALETTE_COMFORT_H:
            if ball.y() + ball.height() / 2.0 < vf.y() + vf.height() / 2.0:
                y = vf.y() + vf.height() - height - 8.0   # ball in upper half -> panel at bottom
            else:
                y = vf.y() + 8.0                          # ball in lower half -> panel at top
    return int(round(x)), int(round(y))


def palette_placement(area, ball, panel=None):
    """Place the symbol palette inside `area` (visible frame inset by 8pt):
    prefers the base 328x387 size anchored to the ball, never overlaps the ball
    or the toolbar panel, and shrinks cells only when space is insufficient.
    Returns (x, y, cell_w, cell_h) or None."""
    if area.width() <= 40 or area.height() <= 40:
        return None
    baseW, baseH, gap = 328, 387, 14

    def fits(r):
        return (area.contains(r) and not r.intersects(ball)
                and (panel is None or not r.intersects(panel)))

    if area.width() >= baseW and area.height() >= baseH:
        cx = max(area.x(), min(ball.x() + ball.width() - baseW, area.x() + area.width() - baseW))
        cy = ball.y() + ball.height() // 2 - baseH // 2
        spots = [
            QRect(cx, ball.y() + ball.height() + gap, baseW, baseH),
            QRect(cx, ball.y() - baseH - gap, baseW, baseH),
            QRect(ball.x() - baseW - gap, cy, baseW, baseH),
            QRect(ball.x() + ball.width() + gap, cy, baseW, baseH),
        ]
        for spot in spots:
            if fits(spot):
                return (spot.x(), spot.y(), 62.0, 50.0)

    # Free band: whole area when the panel is closed, otherwise the taller of
    # the strips above/below the panel.
    band = QRect(area)
    below_panel = False
    if panel is not None:
        above_h = panel.y() - area.y() - 6
        below_h = (area.y() + area.height()) - (panel.y() + panel.height()) - 6
        if below_h >= above_h:
            band = QRect(area.x(), panel.y() + panel.height() + 6, area.width(), max(below_h, 1))
            below_panel = True
        else:
            band = QRect(area.x(), area.y(), area.width(), max(above_h, 1))

    # If the ball sits inside that band, keep the palette on the wider side of it.
    ball_in_band = (ball.y() + ball.height() > band.y()) and (ball.y() < band.y() + band.height())
    side = 0
    avail_w = band.width()
    if ball_in_band:
        left_w = ball.x() - band.x() - 8
        right_w = (band.x() + band.width()) - (ball.x() + ball.width()) - 8
        if left_w >= right_w:
            side = -1
            avail_w = left_w
        else:
            side = 1
            avail_w = right_w
    cw = max(24.0, min(62.0, (avail_w - 18) / 5.0))
    ch = max(20.0, min(50.0, (band.height() - 37) / 7.0))
    w = int(round(18 + 5 * cw))
    h = int(round(37 + 7 * ch))
    if side < 0:
        x = ball.x() - 8 - w
    elif side > 0:
        x = ball.x() + ball.width() + 8
    else:
        x = ball.x() + ball.width() - w
    x = max(band.x(), min(x, band.x() + band.width() - w))
    if panel is None:
        y = ball.y() + ball.height() + gap
        if y + h > area.y() + area.height():
            y = ball.y() - h - gap
        y = max(area.y(), min(y, area.y() + area.height() - h))
    elif below_panel:
        y = band.y()                        # just below the panel
    else:
        y = band.y() + band.height() - h    # just above the panel
    return (int(round(x)), int(round(y)), cw, ch)
class MusicPalette(QWidget):
    COLS, ROWS = 5, 7
    MAX_CELL_W, MAX_CELL_H = 62.0, 50.0
    MIN_CELL_W, MIN_CELL_H = 24.0, 20.0
    PAD, HEADER = 9, 28

    def __init__(self, mgr):
        super().__init__(None, Qt.FramelessWindowHint | Qt.WindowStaysOnTopHint | Qt.Tool |
                         Qt.WindowDoesNotAcceptFocus)
        self.mgr = mgr
        self.setAttribute(Qt.WA_TranslucentBackground, True)
        self.setAttribute(Qt.WA_ShowWithoutActivating, True)
        self.setFocusPolicy(Qt.NoFocus)
        self.setCursor(Qt.ArrowCursor)
        self.cell_w = self.MAX_CELL_W
        self.cell_h = self.MAX_CELL_H
        self.set_metrics(self.MAX_CELL_W, self.MAX_CELL_H)

    def set_metrics(self, cw, ch):
        """Shrink (never grow) cells to fit the space left on screen."""
        self.cell_w = float(max(self.MIN_CELL_W, min(self.MAX_CELL_W, cw)))
        self.cell_h = float(max(self.MIN_CELL_H, min(self.MAX_CELL_H, ch)))
        w = int(round(self.PAD * 2 + self.COLS * self.cell_w))
        h = int(round(self.HEADER + self.ROWS * self.cell_h + self.PAD))
        self.setFixedSize(w, h)
        self.update()

    def _cell_rect(self, i):
        col = i % self.COLS
        row = i // self.COLS
        x = self.PAD + col * self.cell_w
        y = self.HEADER + row * self.cell_h
        return QRectF(x, y, self.cell_w - 5.0, self.cell_h - 5.0)

    def paintEvent(self, e):
        mgr = self.mgr
        p = QPainter(self)
        p.setRenderHint(QPainter.Antialiasing, True)
        p.setPen(Qt.NoPen)
        p.setBrush(QColor(33, 33, 33, 246))
        p.drawRoundedRect(QRectF(0.5, 0.5, self.width() - 1.0, self.height() - 1.0), 12, 12)
        p.setPen(QColor(210, 210, 214))
        p.setFont(ui_font(11, QFont.Weight.Medium))
        title = "音符 · %s · %dpx" % (music_title(mgr.music_symbol), int(round(mgr.width)))
        p.drawText(QRectF(12, 5, self.width() - 24, 20), Qt.AlignLeft | Qt.AlignVCenter, title)
        for i, (key, _name) in enumerate(MUSIC_SYMBOL_DEFS):
            r = self._cell_rect(i)
            selected = mgr.music_symbol == key
            p.setPen(Qt.NoPen)
            p.setBrush(QColor("#0A84FF") if selected else QColor(71, 71, 74))
            p.drawRoundedRect(r, 7, 7)
            dx = min(5.0, r.width() * 0.1)
            dy = min(4.0, r.height() * 0.1)
            inner = r.adjusted(dx, dy, -dx, -dy)
            draw_music_preview(p, key, inner,
                               QColor(255, 255, 255) if selected else QColor(226, 226, 230))
        p.end()

    def mousePressEvent(self, e):
        if e.button() != Qt.LeftButton:
            return
        self.mgr._ui_press_guard = True
        pos = e.position()
        for i, (key, _name) in enumerate(MUSIC_SYMBOL_DEFS):
            if self._cell_rect(i).contains(pos):
                self.mgr.set_music_symbol(key)
                e.accept()
                return
        e.accept()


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



PANEL_TEXT = "#F5F6F8"
PANEL_SUBTEXT = "#A0A6B1"
PANEL_RED = "#FF3B30"
PANEL_BLUE = "#0A84FF"
PANEL_DANGER = "#FF6961"


def _c(hexstr, alpha=None):
    c = QColor(hexstr)
    if alpha is not None:
        c.setAlpha(alpha)
    return c


def _panel_fg(color, alpha=255):
    c = QColor(color)
    c.setAlpha(alpha)
    return c


def _pm_font(px, weight=QFont.Weight.Normal):
    return ui_font(px, weight)


def _pm_text(p, rect, text, font, color, align=Qt.AlignCenter):
    p.setFont(font)
    p.setPen(color)
    p.drawText(QRectF(rect), align | Qt.AlignVCenter, text)


def _pm_glyph(p, name, rect, color):
    """18×18 line glyphs for the panel's icon buttons, drawn in `color`."""
    p.save()
    p.setRenderHint(QPainter.Antialiasing, True)
    w, h = rect.width(), rect.height()
    lw = max(1.1, w / 18.0 * 1.5)

    def P(u, v):
        return QPointF(rect.x() + u / 18.0 * w, rect.y() + v / 18.0 * h)

    def pen(width=lw, cap=Qt.RoundCap):
        return QPen(color, width, Qt.SolidLine, cap, Qt.RoundJoin)

    p.setBrush(Qt.NoBrush)
    p.setPen(pen())
    if name == "info":
        p.drawEllipse(QRectF(P(2.8, 2.8), P(15.2, 15.2)))
        p.drawLine(P(9, 8.2), P(9, 12.2))
        p.setPen(Qt.NoPen)
        p.setBrush(color)
        p.drawEllipse(P(9, 5.8), w / 18.0 * 1.0, w / 18.0 * 1.0)
    elif name in ("eye", "eye_off"):
        path = QPainterPath()
        path.moveTo(P(2.5, 9))
        path.quadTo(P(9, 3.3), P(15.5, 9))
        path.quadTo(P(9, 14.7), P(2.5, 9))
        p.drawPath(path)
        p.drawEllipse(QRectF(P(7.0, 7.0), P(11.0, 11.0)))
        if name == "eye_off":
            p.drawLine(P(3.2, 14.8), P(14.8, 3.2))
    elif name == "logout":
        path = QPainterPath()
        path.moveTo(P(7.5, 3))
        path.lineTo(P(4.2, 3))
        path.quadTo(P(3, 3), P(3, 4.2))
        path.lineTo(P(3, 13.8))
        path.quadTo(P(3, 15), P(4.2, 15))
        path.lineTo(P(7.5, 15))
        p.drawPath(path)
        p.drawLine(P(11, 5.5), P(14.5, 9))
        p.drawLine(P(14.5, 9), P(11, 12.5))
        p.drawLine(P(14.3, 9), P(7.2, 9))
    elif name in ("undo", "redo"):
        if name == "undo":
            p.drawLine(P(6.8, 4.2), P(3.2, 7.8))
            p.drawLine(P(3.2, 7.8), P(6.8, 11.4))
            path = QPainterPath()
            path.moveTo(P(3.4, 7.8))
            path.lineTo(P(10.5, 7.8))
            path.cubicTo(P(14.0, 7.8), P(14.0, 13.2), P(10.5, 13.2))
            path.lineTo(P(8.6, 13.2))
            p.drawPath(path)
        else:
            p.drawLine(P(11.2, 4.2), P(14.8, 7.8))
            p.drawLine(P(14.8, 7.8), P(11.2, 11.4))
            path = QPainterPath()
            path.moveTo(P(14.6, 7.8))
            path.lineTo(P(7.5, 7.8))
            path.cubicTo(P(4.0, 7.8), P(4.0, 13.2), P(7.5, 13.2))
            path.lineTo(P(9.4, 13.2))
            p.drawPath(path)
    elif name == "clock":
        p.drawEllipse(QRectF(P(3, 3), P(15, 15)))
        p.drawLine(P(9, 5.6), P(9, 9))
        p.drawLine(P(9, 9), P(11.4, 10.6))
    elif name == "trash":
        p.drawLine(P(3.5, 5.2), P(14.5, 5.2))
        p.drawLine(P(7, 5.2), P(7, 3.8))
        p.drawLine(P(7, 3.8), P(11, 3.8))
        p.drawLine(P(11, 3.8), P(11, 5.2))
        p.drawLine(P(5, 5.2), P(5.6, 14.4))
        p.drawLine(P(5.6, 14.4), P(12.4, 14.4))
        p.drawLine(P(12.4, 14.4), P(13, 5.2))
        p.drawLine(P(7.6, 7.8), P(7.6, 11.8))
        p.drawLine(P(10.4, 7.8), P(10.4, 11.8))
    elif name == "dots":
        p.setPen(Qt.NoPen)
        p.setBrush(color)
        for u in (4.0, 9.0, 14.0):
            p.drawEllipse(P(u, 9), w / 18.0 * 1.45, w / 18.0 * 1.45)
    elif name == "download":
        p.drawLine(P(9, 3), P(9, 10.6))
        p.drawLine(P(6, 7.8), P(9, 10.8))
        p.drawLine(P(9, 10.8), P(12, 7.8))
        path = QPainterPath()
        path.moveTo(P(3.8, 12.8))
        path.lineTo(P(3.8, 13.8))
        path.quadTo(P(3.8, 14.6), P(4.6, 14.6))
        path.lineTo(P(13.4, 14.6))
        path.quadTo(P(14.2, 14.6), P(14.2, 13.8))
        path.lineTo(P(14.2, 12.8))
        p.drawPath(path)
    p.restore()


_PANEL_TOOLTIP = None


def panel_tooltip():
    global _PANEL_TOOLTIP
    if _PANEL_TOOLTIP is None:
        _PANEL_TOOLTIP = PanelTooltip()
    return _PANEL_TOOLTIP


class PanelTooltip(QWidget):
    """悬浮提示气泡：独立置顶小窗，压在面板与覆盖层之上。

    面板与全屏覆盖层都在 TopMost 层，系统/自带 tooltip 会被面板挡住（macOS
    上系统 tooltip 窗口级别只有 ~103）。这里自己画一个气泡窗，位置按
    「容器窗口下方优先、放不下改上方」计算并夹进屏幕可用区域。
    """

    def __init__(self):
        super().__init__(None, Qt.FramelessWindowHint | Qt.WindowStaysOnTopHint |
                         Qt.Tool | Qt.WindowDoesNotAcceptFocus)
        self.setAttribute(Qt.WA_TranslucentBackground, True)
        self.setAttribute(Qt.WA_ShowWithoutActivating, True)
        self.setAttribute(Qt.WA_TransparentForMouseEvents, True)
        self.text = ""
        self._owner = None
        self._anchor = None
        self._timer = QTimer(self)
        self._timer.setSingleShot(True)
        self._timer.setInterval(450)
        self._timer.timeout.connect(self._show_now)

    def schedule(self, text, anchor_widget):
        if not text or anchor_widget is None:
            return
        self.text = text
        self._owner = anchor_widget
        self._anchor = anchor_widget
        self._timer.stop()
        if self.isVisible():
            self._show_now()
        else:
            self._timer.start()

    def hide_tip(self, owner=None):
        if owner is not None and self._owner is not owner:
            return
        self._timer.stop()
        if self.isVisible():
            self.hide()
        self._owner = None

    def _show_now(self):
        aw = self._anchor
        if aw is None:
            return
        try:
            if not aw.isVisible():
                return
            ag = aw.mapToGlobal(aw.rect().center())
            win = aw.window()
            if not win.isVisible():
                return
            container = win.frameGeometry()
        except Exception:
            return
        scr = QGuiApplication.screenAt(ag) or QGuiApplication.primaryScreen()
        av = scr.availableGeometry() if scr is not None else container
        f = _pm_font(12)
        tw = QFontMetrics(f).horizontalAdvance(self.text)
        w, h = tw + 20, 26
        x = ag.x() - w // 2
        x = max(av.x() + 8, min(x, av.x() + av.width() - w - 8))
        # 优先放在容器窗口（面板）下方，不挡面板里的其他控件；下方放不下再放上方。
        y = container.y() - h - 8
        if y < av.y() + 8:
            y = container.y() + container.height() + 8
        if y + h > av.y() + av.height() - 8:
            y = av.y() + av.height() - h - 8
        y = max(av.y() + 8, y)
        self.resize(w, h)
        self.move(int(x), int(y))
        self.show()
        raise_topmost(self)
        self.update()

    def paintEvent(self, e):
        p = QPainter(self)
        p.setRenderHint(QPainter.Antialiasing, True)
        r = QRectF(self.rect()).adjusted(0.25, 0.25, -0.25, -0.25)
        p.setPen(QPen(QColor(255, 255, 255, 36), 0.75))
        p.setBrush(QColor(30, 33, 38, 250))
        p.drawRoundedRect(r, 8, 8)
        _pm_text(p, QRectF(self.rect()), self.text, _pm_font(12), _c(PANEL_TEXT))
        p.end()


class PanelWidget(QWidget):
    """Shared hover / click base for the custom-painted panel controls."""

    def __init__(self, parent=None):
        super().__init__(parent)
        self._hover = False
        self._enabled = True
        self._tip = ""
        self.on_click = None
        self.hold_repeat = None
        self._hold_pressed = False
        self._hold_timer = None
        self._hold_step = 0
        self.setMouseTracking(True)
        self.setFocusPolicy(Qt.NoFocus)
        self.setCursor(Qt.PointingHandCursor)

    def set_tip(self, text):
        self._tip = text or ""

    def set_enabled(self, en):
        en = bool(en)
        if self._enabled != en:
            self._enabled = en
            if not en:
                self._hover = False
                panel_tooltip().hide_tip(self)
            self.setCursor(Qt.PointingHandCursor if en else Qt.ArrowCursor)
            self.update()

    def enterEvent(self, e):
        # 提示文字对置灰按钮同样有意义（如撤销/删除为何不可用），先排期再判断可用态。
        if self._tip:
            panel_tooltip().schedule(self._tip, self)
        if self._enabled:
            self._hover = True
            self.update()

    def leaveEvent(self, e):
        if self._hover:
            self._hover = False
            self.update()
        panel_tooltip().hide_tip(self)

    def mousePressEvent(self, e):
        if e.button() == Qt.LeftButton and self._enabled:
            panel_tooltip().hide_tip()
            if self.on_click is not None:
                self.on_click()
            if self.hold_repeat is not None:
                self._hold_pressed = True
                QTimer.singleShot(300, self._start_hold_repeat)
        e.accept()

    def _start_hold_repeat(self):
        if not self._hold_pressed or self.hold_repeat is None or not self._enabled:
            return
        if self._hold_timer is None:
            t = QTimer(self)
            t.setSingleShot(True)
            t.timeout.connect(self._hold_tick)
            self._hold_timer = t
        self._hold_step = 0
        # First repeat 60 ms after the 0.3 s hold, then 60 ms, 45 ms, finally 30 ms.
        if self._hold_timer is not None:
            self._hold_timer.start(60)

    def _hold_tick(self):
        if not (self._hold_pressed and self._enabled and self.hold_repeat is not None):
            return
        self.hold_repeat()
        if not (self._hold_pressed and self._enabled):
            return
        step = self._hold_step
        self._hold_step = step + 1
        iv = 60 if step < 2 else (45 if step < 6 else 30)
        if self._hold_timer is not None:
            self._hold_timer.start(iv)

    def mouseReleaseEvent(self, e):
        self._hold_pressed = False
        if self._hold_timer is not None:
            self._hold_timer.stop()
        e.accept()


class PanelSegmented(PanelWidget):
    def __init__(self, titles, item_w, font_px=13, padding=3, gap=2, parent=None):
        super().__init__(parent)
        self.titles = list(titles)
        self.item_w = float(item_w)
        self.font_px = font_px
        self.padding = float(padding)
        self.gap = float(gap)
        self.selected = -1
        self.hover_idx = -1
        self.on_select = None
        self._thumb_pos = -1.0
        self._thumb_timer = None
        self._thumb_from = 0.0
        self._thumb_to = 0.0
        self._thumb_t0 = 0.0
        self._thumb_dur = 0.18

    def preferred_width(self):
        n = len(self.titles)
        return n * self.item_w + max(0, n - 1) * self.gap + 2 * self.padding

    def item_rect(self, i):
        return QRectF(self.padding + i * (self.item_w + self.gap), self.padding,
                      self.item_w, max(1.0, self.height() - 2 * self.padding))

    def set_selected(self, idx):
        if idx == self.selected and (idx < 0 or abs(self._thumb_pos - float(idx)) < 0.001):
            return
        target = float(idx)
        if idx < 0:
            self._stop_thumb()
            self.selected = idx
            self._thumb_pos = -1.0
            self.update()
            return
        if self._thumb_pos < 0 or not animations_enabled() or self.selected == idx:
            self._stop_thumb()
            self.selected = idx
            self._thumb_pos = target
            self.update()
            return
        self.selected = idx
        self._thumb_from = self._thumb_pos
        self._thumb_to = target
        self._thumb_t0 = time.monotonic()
        if self._thumb_timer is None:
            t = QTimer(self)
            t.setInterval(16)
            t.timeout.connect(self._tick_thumb)
            self._thumb_timer = t
        self._thumb_timer.start()
        self.update()

    def _stop_thumb(self):
        if self._thumb_timer is not None:
            self._thumb_timer.stop()

    def _tick_thumb(self):
        p = (time.monotonic() - self._thumb_t0) / self._thumb_dur
        if p >= 1.0:
            self._thumb_pos = self._thumb_to
            self._stop_thumb()
        else:
            self._thumb_pos = self._thumb_from + (self._thumb_to - self._thumb_from) * ease_out_cubic(p)
        self.update()

    def _index_at(self, pos):
        for i in range(len(self.titles)):
            if self.item_rect(i).contains(pos):
                return i
        return -1

    def mouseMoveEvent(self, e):
        i = self._index_at(e.position())
        if i != self.hover_idx:
            self.hover_idx = i
            self.update()
        self.setCursor(Qt.PointingHandCursor if (i >= 0 and self._enabled) else Qt.ArrowCursor)

    def leaveEvent(self, e):
        if self.hover_idx != -1:
            self.hover_idx = -1
            self.update()
        super().leaveEvent(e)

    def mousePressEvent(self, e):
        panel_tooltip().hide_tip()
        if e.button() != Qt.LeftButton or not self._enabled:
            return
        i = self._index_at(e.position())
        if 0 <= i < len(self.titles):
            self.set_selected(i)
            if self.on_select is not None:
                self.on_select(i)
        e.accept()

    def paintEvent(self, e):
        p = QPainter(self)
        p.setRenderHint(QPainter.Antialiasing, True)
        r = QRectF(self.rect())
        p.setPen(Qt.NoPen)
        p.setBrush(QColor(30, 33, 38))
        p.drawRoundedRect(r, 8, 8)
        # Sliding white thumb underneath the labels.
        if self.selected >= 0 and self._thumb_pos >= 0:
            tx = self.padding + self._thumb_pos * (self.item_w + self.gap)
            tr = QRectF(tx, self.padding, self.item_w, max(1.0, self.height() - 2 * self.padding))
            p.setPen(Qt.NoPen)
            p.setBrush(_c(PANEL_TEXT))
            p.drawRoundedRect(tr, 6, 6)
        for i, title in enumerate(self.titles):
            ir = self.item_rect(i)
            on = (i == self.selected)
            if not on and self.hover_idx == i and self._enabled:
                p.setPen(Qt.NoPen)
                p.setBrush(QColor(42, 46, 53))
                p.drawRoundedRect(ir, 6, 6)
            # Cross-fade label color with the thumb position so text stays legible mid-slide.
            cov = max(0.0, 1.0 - abs(i - self._thumb_pos)) if self._thumb_pos >= 0 else (1.0 if on else 0.0)
            col = mix_color(_c(PANEL_SUBTEXT), _c("#111214"), cov)
            weight = QFont.Weight.Medium if cov > 0.5 else QFont.Weight.Normal
            _pm_text(p, ir, title, _pm_font(self.font_px, weight), col)
        p.end()


class PanelIconBtn(PanelWidget):
    def __init__(self, glyph, tooltip="", parent=None):
        super().__init__(parent)
        self.glyph = glyph
        self.badge = False
        self._armed = False
        self._armed_glow = 0.0
        self._armed_timer = None
        self._armed_from = 0.0
        self._armed_to = 0.0
        self._armed_t0 = 0.0
        self.setFixedSize(32, 32)
        if tooltip:
            self.set_tip(tooltip)

    @property
    def armed(self):
        return self._armed

    @armed.setter
    def armed(self, value):
        value = bool(value)
        if value == self._armed:
            return
        self._armed = value
        self._animate_armed(1.0 if value else 0.0)

    def _animate_armed(self, to):
        self._armed_from = self._armed_glow
        self._armed_to = to
        if not animations_enabled():
            self._armed_glow = to
            self.update()
            return
        self._armed_t0 = time.monotonic()
        if self._armed_timer is None:
            t = QTimer(self)
            t.setInterval(16)
            t.timeout.connect(self._tick_armed)
            self._armed_timer = t
        self._armed_timer.start()
        self.update()

    def _tick_armed(self):
        pr = (time.monotonic() - self._armed_t0) / 0.16
        if pr >= 1.0:
            self._armed_glow = self._armed_to
            if self._armed_timer is not None:
                self._armed_timer.stop()
        else:
            self._armed_glow = self._armed_from + (self._armed_to - self._armed_from) * ease_out_cubic(pr)
        self.update()

    def paintEvent(self, e):
        p = QPainter(self)
        p.setRenderHint(QPainter.Antialiasing, True)
        r = QRectF(self.rect()).adjusted(1, 1, -1, -1)
        if self._armed or self._armed_glow > 0.001:
            p.setPen(Qt.NoPen)
            p.setBrush(_c(PANEL_DANGER, int(51 * self._armed_glow)))
            p.drawRoundedRect(r, 8, 8)
        elif self._hover and self._enabled:
            p.setPen(Qt.NoPen)
            p.setBrush(QColor(42, 46, 53))
            p.drawRoundedRect(r, 8, 8)
        if self._armed:
            col = _c(PANEL_DANGER)
        elif not self._enabled:
            col = _c(PANEL_SUBTEXT, 100)
        elif self._hover:
            col = _c(PANEL_TEXT)
        else:
            col = _c(PANEL_SUBTEXT)
        _pm_glyph(p, self.glyph, QRectF(7, 7, 18, 18), col)
        if self.badge:
            p.setPen(Qt.NoPen)
            p.setBrush(_c("#111214"))
            p.drawEllipse(QPointF(self.width() - 8, 8), 4.5, 4.5)
            p.setBrush(_c(PANEL_RED))
            p.drawEllipse(QPointF(self.width() - 8, 8), 3.2, 3.2)
        p.end()


class PanelAutoSwitch(PanelWidget):
    def __init__(self, parent=None):
        super().__init__(parent)
        self.is_on = False

    def set_on(self, on):
        on = bool(on)
        if on != self.is_on:
            self.is_on = on
            self.update()

    def paintEvent(self, e):
        p = QPainter(self)
        p.setRenderHint(QPainter.Antialiasing, True)
        r = QRectF(self.rect())
        if self._hover and self._enabled:
            p.setPen(Qt.NoPen)
            p.setBrush(QColor(42, 46, 53))
            p.drawRoundedRect(r, 8, 8)
        track = QRectF(7, (self.height() - 14) / 2.0, 24, 14)
        p.setPen(Qt.NoPen)
        p.setBrush(_c(PANEL_BLUE) if self.is_on else QColor(255, 255, 255, 36))
        p.drawRoundedRect(track, 7, 7)
        kx = track.x() + (12 if self.is_on else 2)
        p.setBrush(_c(PANEL_TEXT))
        p.drawEllipse(QRectF(kx, track.y() + 2, 10, 10))
        text_rect = QRectF(track.right() + 6, 0, self.width() - track.right() - 12, self.height())
        _pm_text(p, text_rect, "开机自启", _pm_font(12),
                 _c(PANEL_TEXT) if self.is_on else _c(PANEL_SUBTEXT), Qt.AlignLeft)
        p.end()


def draw_brush_icon(p, tool, rect, color=None):
    """Small tool-icon drawn inside a 14x14-ish box (Qt y-down coordinates)."""
    white = QColor(color) if color is not None else QColor(255, 255, 255)
    w, h = rect.width(), rect.height()

    def P(x, y):
        return QPointF(rect.x() + x / 16.0 * w, rect.y() + y / 16.0 * h)

    def L(a, b, width=1.7, cap=Qt.RoundCap):
        pen = QPen(white, width, Qt.SolidLine, cap, Qt.RoundJoin)
        p.setPen(pen)
        p.setBrush(Qt.NoBrush)
        p.drawLine(P(*a), P(*b))

    p.save()
    if tool == "pen":
        L((4.0, 12.2), (11.4, 4.8), 1.9)
        p.setPen(Qt.NoPen)
        p.setBrush(white)
        p.drawPolygon(QPolygonF([P(2.4, 13.6), P(4.2, 9.8), P(6.2, 11.8)]))
    elif tool == "highlighter":
        L((5.0, 11.0), (11.0, 5.0), 3.0, Qt.FlatCap)
        L((2.6, 13.4), (4.2, 11.8), 1.6)
    elif tool == "laser":
        p.setPen(Qt.NoPen)
        p.setBrush(white)
        p.drawEllipse(P(8.0, 8.0), 2.0, 2.0)
        for dx, dy in ((0, -1), (0, 1), (-1, 0), (1, 0)):
            L((8.0 + dx * 4.4, 8.0 + dy * 4.4), (8.0 + dx * 6.4, 8.0 + dy * 6.4), 1.6)
    elif tool == "music":
        p.setPen(Qt.NoPen)
        p.setBrush(white)
        p.drawEllipse(P(4.8, 11.8), 2.3, 1.7)
        p.drawEllipse(P(11.4, 10.6), 2.3, 1.7)
        L((6.8, 11.6), (6.8, 3.6), 1.6, Qt.FlatCap)
        L((13.2, 10.4), (13.2, 2.6), 1.6, Qt.FlatCap)
        L((6.8, 3.4), (13.2, 2.4), 2.2, Qt.FlatCap)
    elif tool == "rect":
        pen = QPen(white, 1.6, Qt.SolidLine, Qt.RoundCap, Qt.RoundJoin)
        p.setPen(pen)
        p.setBrush(Qt.NoBrush)
        p.drawRoundedRect(QRectF(P(2.8, 3.8), P(13.2, 12.2)), 1.5, 1.5)
    elif tool == "ellipse":
        p.setPen(QPen(white, 1.6))
        p.setBrush(Qt.NoBrush)
        p.drawEllipse(QRectF(P(2.4, 4.0), P(13.6, 12.0)))
    elif tool == "line":
        L((3.0, 12.6), (13.0, 3.8), 1.9)
    elif tool == "dashed":
        pen = QPen(white, 1.9, Qt.SolidLine, Qt.RoundCap)
        pen.setDashPattern([1.4, 1.2])
        p.setPen(pen)
        p.setBrush(Qt.NoBrush)
        p.drawLine(P(3.0, 12.6), P(13.0, 3.8))
    elif tool == "arrow":
        L((3.0, 12.6), (12.4, 3.8), 1.8)
        L((6.7, 3.8), (12.4, 3.8), 1.8)
        L((12.4, 3.8), (12.4, 9.4), 1.8)
    elif tool == "triangle":
        pen = QPen(white, 1.6, Qt.SolidLine, Qt.RoundCap, Qt.RoundJoin)
        p.setPen(pen)
        p.setBrush(Qt.NoBrush)
        p.drawPolygon(QPolygonF([P(8.0, 3.0), P(13.2, 12.6), P(2.8, 12.6)]))
    elif tool == "select":
        p.setPen(Qt.NoPen)
        p.setBrush(white)
        pts = [(4.4, 2.4), (4.4, 12.6), (7.2, 10.0), (9.2, 13.8), (11.0, 12.9), (9.0, 9.3), (12.6, 9.3)]
        p.drawPolygon(QPolygonF([P(x, y) for x, y in pts]))
    p.restore()


class ToolTile(PanelWidget):
    def __init__(self, tool, title, parent=None):
        super().__init__(parent)
        self.tool = tool
        self.title = title
        self.selected = False
        self.set_tip(title)
        self._bounce_scale = 1.0
        self._bounce_t0 = 0.0
        self._bounce_timer = None

    def set_selected(self, sel):
        sel = bool(sel)
        if sel != self.selected:
            self.selected = sel
            if sel:
                self._play_bounce()
            self.update()

    def _play_bounce(self):
        if not animations_enabled():
            return
        self._bounce_t0 = time.monotonic()
        if self._bounce_timer is None:
            t = QTimer(self)
            t.setInterval(16)
            t.timeout.connect(self._tick_bounce)
            self._bounce_timer = t
        self._bounce_timer.start()

    def _tick_bounce(self):
        p = (time.monotonic() - self._bounce_t0) / 0.24
        if p >= 1.0:
            self._bounce_scale = 1.0
            if self._bounce_timer is not None:
                self._bounce_timer.stop()
        elif p < 0.32:
            self._bounce_scale = 1.0 + 0.035 * ease_out_cubic(p / 0.32)
        else:
            self._bounce_scale = 1.0 + 0.035 * (1.0 - ease_out_cubic((p - 0.32) / 0.68))
        self.update()

    def mousePressEvent(self, e):
        if e.button() == Qt.LeftButton and self._enabled:
            self._play_bounce()
        super().mousePressEvent(e)

    def paintEvent(self, e):
        p = QPainter(self)
        p.setRenderHint(QPainter.Antialiasing, True)
        p.save()
        if abs(self._bounce_scale - 1.0) > 0.0005:
            c = QPointF(self.width() / 2.0, self.height() / 2.0)
            p.translate(c)
            p.scale(self._bounce_scale, self._bounce_scale)
            p.translate(-c)
        r = QRectF(self.rect())
        if self.selected:
            p.setPen(Qt.NoPen)
            p.setBrush(_c(PANEL_RED, 41))
            p.drawRoundedRect(r, 10, 10)
            p.setBrush(Qt.NoBrush)
            p.setPen(QPen(_c(PANEL_RED), 1.0))
            p.drawRoundedRect(r.adjusted(0.5, 0.5, -0.5, -0.5), 10, 10)
        elif self._hover and self._enabled:
            p.setPen(Qt.NoPen)
            p.setBrush(QColor(42, 46, 53))
            p.drawRoundedRect(r, 10, 10)
        if not self._enabled:
            fg = _c(PANEL_SUBTEXT, 100)
        elif self.selected or self._hover:
            fg = _c(PANEL_TEXT)
        else:
            fg = _c(PANEL_SUBTEXT)
        icon_side = 18.0
        top = max(2.0, (r.height() - (icon_side + 2 + 13)) / 2.0)
        icon_rect = QRectF(r.center().x() - icon_side / 2.0, top, icon_side, icon_side)
        draw_brush_icon(p, self.tool, icon_rect, fg)
        label_rect = QRectF(r.x() + 1, top + icon_side + 1, r.width() - 2, 14)
        _pm_text(p, label_rect, self.title,
                 _pm_font(11, QFont.Weight.Medium if self.selected else QFont.Weight.Normal), fg)
        if self.selected:
            p.setPen(Qt.NoPen)
            p.setBrush(_c(PANEL_RED))
            p.drawRoundedRect(QRectF(r.center().x() - 7, r.height() - 5, 14, 2), 1, 1)
        p.restore()
        p.end()


class PanelChip(PanelWidget):
    def __init__(self, title, icon=None, style="normal", font_px=12, parent=None):
        super().__init__(parent)
        self.title = title
        self.icon = icon
        self.style = style
        self.font_px = font_px
        self._armed = False
        self._armed_glow = 0.0
        self._armed_timer = None
        self._armed_from = 0.0
        self._armed_to = 0.0
        self._armed_t0 = 0.0
        self.selected = False
        if title:
            self.set_tip(title)

    @staticmethod
    def measure(title, icon=None, font_px=12, style="normal"):
        weight = QFont.Weight.Medium if style == "primary" else QFont.Weight.Normal
        fm = QFontMetrics(_pm_font(font_px, weight))
        tw = fm.horizontalAdvance(title)
        icon_w = 18 if icon else 0
        pad = 0 if style == "ghost" else (11 if style == "primary" else 10)
        return max(24 if style == "ghost" else 0, tw + icon_w + pad * 2)

    def set_title(self, text):
        if text != self.title:
            self.title = text
            self.update()

    @property
    def armed(self):
        return self._armed

    @armed.setter
    def armed(self, armed):
        self.set_armed(armed)

    def set_armed(self, armed):
        armed = bool(armed)
        if armed == self._armed:
            return
        self._armed = armed
        self._armed_from = self._armed_glow
        self._armed_to = 1.0 if armed else 0.0
        if not animations_enabled():
            self._armed_glow = self._armed_to
            self.update()
            return
        self._armed_t0 = time.monotonic()
        if self._armed_timer is None:
            t = QTimer(self)
            t.setInterval(16)
            t.timeout.connect(self._tick_armed)
            self._armed_timer = t
        self._armed_timer.start()
        self.update()

    def _tick_armed(self):
        pr = (time.monotonic() - self._armed_t0) / 0.16
        if pr >= 1.0:
            self._armed_glow = self._armed_to
            if self._armed_timer is not None:
                self._armed_timer.stop()
        else:
            self._armed_glow = self._armed_from + (self._armed_to - self._armed_from) * ease_out_cubic(pr)
        self.update()

    def paintEvent(self, e):
        p = QPainter(self)
        p.setRenderHint(QPainter.Antialiasing, True)
        r = QRectF(self.rect())
        radius = 7 if self.style == "ghost" else 8
        f = _pm_font(self.font_px, QFont.Weight.Medium if self.style == "primary" else QFont.Weight.Normal)
        draw_border = False
        if self.style == "ghost":
            if self._hover and self._enabled:
                p.setPen(Qt.NoPen)
                p.setBrush(QColor(42, 46, 53))
                p.drawRoundedRect(r, radius, radius)
            fg = _c(PANEL_TEXT) if self._enabled else _c(PANEL_SUBTEXT, 100)
        elif self.style == "primary":
            col = _c(PANEL_TEXT)
            col.setAlpha(int(255 * (0.86 if (self._hover and self._enabled) else 1.0)) if self._enabled else 102)
            p.setPen(Qt.NoPen)
            p.setBrush(col)
            p.drawRoundedRect(r, radius, radius)
            fg = _c("#111214") if self._enabled else _c("#111214", 115)
        elif self.style == "danger":
            if self.armed or self._armed_glow > 0.001:
                p.setPen(Qt.NoPen)
                p.setBrush(_c(PANEL_DANGER, int(56 * self._armed_glow)))
                p.drawRoundedRect(r, radius, radius)
            if not self.armed and not self._armed_glow > 0.001 and self._hover and self._enabled:
                p.setPen(Qt.NoPen)
                p.setBrush(_c(PANEL_DANGER, 36))
                p.drawRoundedRect(r, radius, radius)
            draw_border = True
            fg = _c(PANEL_DANGER) if self._enabled else _c(PANEL_DANGER, 100)
        else:
            if self._hover and self._enabled:
                p.setPen(Qt.NoPen)
                p.setBrush(QColor(42, 46, 53))
                p.drawRoundedRect(r, radius, radius)
            draw_border = True
            fg = _c(PANEL_TEXT) if self._enabled else _c(PANEL_SUBTEXT, 100)
        if draw_border:
            if self.style == "danger":
                bcol = _c(PANEL_DANGER) if self._enabled else _c(PANEL_DANGER, 100)
            else:
                bcol = QColor(255, 255, 255, 36)
            p.setBrush(Qt.NoBrush)
            p.setPen(QPen(bcol, 1.0))
            p.drawRoundedRect(r.adjusted(0.5, 0.5, -0.5, -0.5), radius, radius)
        fm = QFontMetrics(f)
        tw = fm.horizontalAdvance(self.title)
        icon_w = 18 if self.icon else 0
        total = tw + icon_w
        left = r.center().x() - total / 2.0
        if self.icon:
            _pm_glyph(p, self.icon, QRectF(left, r.center().y() - 7, 14, 14), fg)
        text_rect = QRectF(left + icon_w, 0, tw + 2, r.height())
        _pm_text(p, text_rect, self.title, f, fg, Qt.AlignLeft)
        p.end()


class PanelPill(PanelWidget):
    def __init__(self, text="已选 0 项", parent=None):
        super().__init__(parent)
        self.text = text
        self.font_px = 12
        self.setCursor(Qt.ArrowCursor)

    @staticmethod
    def measure(text, font_px=12):
        return QFontMetrics(_pm_font(font_px)).horizontalAdvance(text) + 18

    def set_text(self, text):
        if text != self.text:
            self.text = text
            self.update()

    def paintEvent(self, e):
        p = QPainter(self)
        p.setRenderHint(QPainter.Antialiasing, True)
        r = QRectF(self.rect())
        p.setPen(Qt.NoPen)
        p.setBrush(QColor(30, 33, 38))
        p.drawRoundedRect(r, min(13.0, r.height() / 2.0), min(13.0, r.height() / 2.0))
        _pm_text(p, r, self.text, _pm_font(self.font_px), _c(PANEL_SUBTEXT))
        p.end()


class PanelSwatches(PanelWidget):
    CELL = 20.0
    COUNT = 9

    def __init__(self, parent=None):
        super().__init__(parent)
        self.selected_index = None
        self._ring_bump = 0.0
        self._ring_timer = None
        self._ring_t0 = 0.0
        self.setFixedSize(int(self.CELL * self.COUNT), 30)
        self.setCursor(Qt.PointingHandCursor)

    def set_selected(self, idx):
        if idx != self.selected_index:
            self.selected_index = idx
            self.update()

    def _pop_ring(self):
        if not animations_enabled():
            return
        self._ring_t0 = time.monotonic()
        if self._ring_timer is None:
            t = QTimer(self)
            t.setInterval(16)
            t.timeout.connect(self._tick_ring)
            self._ring_timer = t
        self._ring_timer.start()

    def _tick_ring(self):
        p = (time.monotonic() - self._ring_t0) / 0.26
        if p >= 1.0:
            self._ring_bump = 0.0
            if self._ring_timer is not None:
                self._ring_timer.stop()
        else:
            self._ring_bump = math.sin(math.pi * p) * (1.0 - 0.25 * p)
        self.update()

    def paintEvent(self, e):
        p = QPainter(self)
        p.setRenderHint(QPainter.Antialiasing, True)
        d = 15.0
        for i in range(self.COUNT):
            cx0 = i * self.CELL + (self.CELL - d) / 2.0
            cy0 = (self.height() - d) / 2.0
            dr = QRectF(cx0, cy0, d, d)
            p.setPen(Qt.NoPen)
            p.setBrush(QColor(PALETTE[i]))
            p.drawEllipse(dr)
            if i == 8:
                p.setPen(QPen(QColor(255, 255, 255, 62), 1.0))
                p.setBrush(Qt.NoBrush)
                p.drawEllipse(dr.adjusted(0.5, 0.5, -0.5, -0.5))
            if self.selected_index == i:
                b = self._ring_bump
                rc = _c(PANEL_RED)
                rc.setAlpha(int(255 * (1.0 - 0.25 * b)))
                p.setPen(QPen(rc, 2.0 + 0.9 * b))
                p.setBrush(Qt.NoBrush)
                ex = 2.2 + 1.8 * b
                p.drawEllipse(dr.adjusted(-ex, -ex, ex, ex))
        p.end()

    def mousePressEvent(self, e):
        if e.button() != Qt.LeftButton:
            return
        self._pop_ring()
        i = int(e.position().x() // self.CELL)
        if 0 <= i < self.COUNT and self.on_click is not None:
            self.on_click(i)
        e.accept()


class PanelPreview(PanelWidget):
    def __init__(self, parent=None):
        super().__init__(parent)
        self.color = "#FF3B30"
        self.stroke_width = 3.0
        self.is_highlighter = False
        self._shown_width = 3.0
        self._pulse_x = 1.0
        self._anim_t0 = 0.0
        self._anim_timer = None
        self.setCursor(Qt.ArrowCursor)
        self.set_tip("当前笔触预览")

    def configure(self, color, width, is_highlighter):
        width_changed = abs(width - self.stroke_width) > 1e-6
        mode_changed = bool(is_highlighter) != self.is_highlighter
        if color != self.color or width_changed or mode_changed:
            old_w = self._shown_width if not mode_changed else float(width)
            self.color = color
            self.stroke_width = float(width)
            self.is_highlighter = bool(is_highlighter)
            if (width_changed or mode_changed) and animations_enabled():
                self._shown_from = old_w
                self._shown_to = float(width)
                self._anim_t0 = time.monotonic()
                if self._anim_timer is None:
                    t = QTimer(self)
                    t.setInterval(16)
                    t.timeout.connect(self._tick_anim)
                    self._anim_timer = t
                self._anim_timer.start()
            elif width_changed or mode_changed:
                self._shown_width = float(width)
            self.update()

    def _tick_anim(self):
        pr = (time.monotonic() - self._anim_t0) / 0.20
        if pr >= 1.0:
            self._shown_width = self._shown_to
            self._pulse_x = 1.0
            if self._anim_timer is not None:
                self._anim_timer.stop()
        else:
            self._shown_width = self._shown_from + (self._shown_to - self._shown_from) * ease_out_back(pr, 0.9)
            self._pulse_x = 1.0 + 0.10 * math.sin(math.pi * pr)
        self.update()

    def paintEvent(self, e):
        p = QPainter(self)
        p.setRenderHint(QPainter.Antialiasing, True)
        w = (26.0 if self.is_highlighter else 32.0) * self._pulse_x
        max_h = 8.0
        sw = float(self._shown_width)
        if self.is_highlighter:
            h = min(max_h, max(2.5, 2.5 + (sw - 6.0) / 54.0 * (max_h - 2.5)))
        else:
            h = min(max_h, max(2.0, 1.5 + sw * 0.45))
        r = QRectF((self.width() - w) / 2.0, (self.height() - h) / 2.0, w, h)
        col = QColor(self.color)
        if self.is_highlighter:
            col.setAlphaF(0.55)
        p.setPen(Qt.NoPen)
        p.setBrush(col)
        rad = min(3.0, h / 2.0)
        p.drawRoundedRect(r, rad, rad)
        p.end()


class WidthValueLabel(PanelWidget):
    """Thickness number; pops to 1.14x briefly when the value changes."""

    def __init__(self, parent=None):
        super().__init__(parent)
        self._text = "3"
        self._scale = 1.0
        self._anim_t0 = 0.0
        self._anim_timer = None
        self.setCursor(Qt.ArrowCursor)
        self.setAttribute(Qt.WA_TransparentForMouseEvents, True)

    def set_text(self, text):
        if text == self._text:
            return
        self._text = text
        if animations_enabled():
            self._anim_t0 = time.monotonic()
            if self._anim_timer is None:
                t = QTimer(self)
                t.setInterval(16)
                t.timeout.connect(self._tick)
                self._anim_timer = t
            self._anim_timer.start()
        self.update()

    def _tick(self):
        p = (time.monotonic() - self._anim_t0) / 0.20
        if p >= 1.0:
            self._scale = 1.0
            if self._anim_timer is not None:
                self._anim_timer.stop()
        elif p < 0.35:
            self._scale = 1.0 + 0.14 * ease_out_cubic(p / 0.35)
        else:
            self._scale = 1.0 + 0.14 * (1.0 - ease_out_cubic((p - 0.35) / 0.65))
        self.update()

    def paintEvent(self, e):
        p = QPainter(self)
        p.setRenderHint(QPainter.Antialiasing, True)
        p.save()
        if abs(self._scale - 1.0) > 0.0005:
            c = QPointF(self.width() / 2.0, self.height() / 2.0)
            p.translate(c)
            p.scale(self._scale, self._scale)
            p.translate(-c)
        _pm_text(p, QRectF(self.rect()), self._text, _pm_font(12, QFont.Weight.Medium), _c(PANEL_TEXT))
        p.restore()
        p.end()


class HintLabel(QWidget):
    """Cross-fading hint line: new text rises 4 px and fades in while the old one slides up and fades out."""

    def __init__(self, parent=None):
        super().__init__(parent)
        self._cur = ""
        self._prev = ""
        self._progress = 1.0
        self._t0 = 0.0
        self._timer = None
        self.setAttribute(Qt.WA_TransparentForMouseEvents, True)
        self.setAttribute(Qt.WA_TranslucentBackground, True)

    def setText(self, s):
        s = s or ""
        if s == self._cur:
            return
        self._prev = self._cur
        self._cur = s
        if not self._prev or not animations_enabled():
            self._progress = 1.0
            self.update()
            return
        self._progress = 0.0
        self._t0 = time.monotonic()
        if self._timer is None:
            t = QTimer(self)
            t.setInterval(16)
            t.timeout.connect(self._tick)
            self._timer = t
        self._timer.start()
        self.update()

    def _tick(self):
        p = (time.monotonic() - self._t0) / 0.18
        if p >= 1.0:
            self._progress = 1.0
            if self._timer is not None:
                self._timer.stop()
        else:
            self._progress = p
        self.update()

    def _draw_line(self, p, s, alpha, dy):
        if not s or alpha <= 0.003:
            return
        col = _c(PANEL_SUBTEXT)
        col.setAlphaF(max(0.0, min(1.0, alpha)))
        _pm_text(p, QRectF(0, dy, self.width(), self.height()), s, _pm_font(12), col)

    def paintEvent(self, e):
        p = QPainter(self)
        p.setRenderHint(QPainter.Antialiasing, True)
        if self._progress >= 1.0 or not self._prev:
            self._draw_line(p, self._cur, 1.0, 0.0)
        else:
            pr = self._progress
            ease = ease_out_cubic(pr)
            self._draw_line(p, self._prev, 1.0 - ease, -4.0 * ease)
            self._draw_line(p, self._cur, ease, 4.0 * (1.0 - ease))
        p.end()


class PanelOptions(QWidget):
    PAD = 12
    ROW_H = 36
    SZ_H = 52
    OP_H = 52
    QUICK_TITLE_H = 22
    QUICK_ROW_H = 32
    MENU_H = 34
    W = 252

    def __init__(self, mgr):
        super().__init__(None, Qt.FramelessWindowHint | Qt.WindowStaysOnTopHint | Qt.Tool |
                         Qt.WindowDoesNotAcceptFocus)
        self.mgr = mgr
        self.setAttribute(Qt.WA_TranslucentBackground, True)
        self.setAttribute(Qt.WA_ShowWithoutActivating, True)
        self.setFocusPolicy(Qt.NoFocus)
        self.smart_on = True
        self.eraser_fixed = False
        self.speed_size = 25.0
        self.fixed_size = 32.0
        self.space_on = True
        self.esc_on = True
        self.opacity = 1.0
        self.show_hist_clear = False
        self.clear_armed = False
        self._arm_gen = 0
        self._dragging = None

    def _active_size(self):
        return self.fixed_size if self.eraser_fixed else self.speed_size

    def preferred_height(self):
        h = self._esc_row().y() + self.QUICK_ROW_H + 8
        if self.show_hist_clear:
            h += 8 + self.MENU_H * 2
        return h + 10

    def configure(self, smart_on, eraser_fixed, speed_size, fixed_size, space_on, esc_on,
                  opacity, show_hist_clear):
        self.smart_on = bool(smart_on)
        self.eraser_fixed = bool(eraser_fixed)
        self.speed_size = float(speed_size)
        self.fixed_size = float(fixed_size)
        self.space_on = bool(space_on)
        self.esc_on = bool(esc_on)
        self.opacity = float(opacity)
        self.show_hist_clear = bool(show_hist_clear)
        if not self.show_hist_clear:
            self.clear_armed = False
        self.setFixedSize(self.W, self.preferred_height())
        self.update()

    def _smart_row(self):
        return QRectF(0, self.PAD, self.W, self.ROW_H)

    def _eraser_row(self):
        return QRectF(0, self.PAD + self.ROW_H, self.W, self.ROW_H)

    def _eraser_switch(self):
        r = self._eraser_row()
        return QRectF(self.W - self.PAD - 84, r.y() + 6, 84, 24)

    def _size_y(self):
        return self.PAD + self.ROW_H * 2

    def _size_hit(self):
        return QRectF(self.PAD - 4, self._size_y() + 22, self.W - self.PAD * 2 + 8, 24)

    def _size_track(self):
        return QRectF(self.PAD, self._size_y() + 33, self.W - self.PAD * 2, 4)

    def _opacity_y(self):
        return self.PAD + self.ROW_H * 2 + self.SZ_H

    def _slider_hit(self):
        return QRectF(self.PAD - 4, self._opacity_y() + 22, self.W - self.PAD * 2 + 8, 24)

    def _slider_track(self):
        return QRectF(self.PAD, self._opacity_y() + 33, self.W - self.PAD * 2, 4)

    def _quick_title_y(self):
        return self._opacity_y() + self.OP_H + 4

    def _space_row(self):
        return QRectF(0, self._quick_title_y() + self.QUICK_TITLE_H, self.W, self.QUICK_ROW_H)

    def _esc_row(self):
        return QRectF(0, self._space_row().y() + self.QUICK_ROW_H, self.W, self.QUICK_ROW_H)

    def _history_row(self):
        return QRectF(0, self._esc_row().y() + self.QUICK_ROW_H + 8, self.W, self.MENU_H)

    def _clear_row(self):
        return QRectF(0, self._history_row().y() + self.MENU_H, self.W, self.MENU_H)

    def _expire_clear(self, gen):
        if gen == self._arm_gen and self.clear_armed:
            self.clear_armed = False
            self.update()

    def _set_opacity_from_x(self, x):
        tr = self._slider_track()
        t = max(0.0, min(1.0, (x - tr.x()) / max(1.0, tr.width())))
        v = round((0.4 + 0.6 * t) * 100) / 100.0
        if abs(v - self.opacity) > 0.001:
            self.opacity = v
            self.update()
            self.mgr.set_panel_opacity(v)

    def _set_size_from_x(self, x):
        tr = self._size_track()
        t = max(0.0, min(1.0, (x - tr.x()) / max(1.0, tr.width())))
        v = round(ERASER_SIZE_MIN + (ERASER_SIZE_MAX - ERASER_SIZE_MIN) * t)
        if abs(v - self._active_size()) > 0.001:
            if self.eraser_fixed:
                self.fixed_size = float(v)
            else:
                self.speed_size = float(v)
            self.update()
            self.mgr.set_eraser_size(v, self.eraser_fixed)

    def mousePressEvent(self, e):
        if e.button() != Qt.LeftButton:
            return
        self.mgr._ui_press_guard = True
        pos = e.position()
        if self._smart_row().contains(pos):
            self.mgr.toggle_smart()
            e.accept()
            return
        if self._eraser_row().contains(pos):
            fixed = pos.x() >= self._eraser_switch().center().x()
            if fixed != bool(self.mgr.eraser_fixed_mode):
                self.mgr.toggle_eraser_mode()
            e.accept()
            return
        if self._size_hit().contains(pos):
            self._dragging = "size"
            self._set_size_from_x(pos.x())
            e.accept()
            return
        if self._slider_hit().contains(pos):
            self._dragging = "opacity"
            self._set_opacity_from_x(pos.x())
            e.accept()
            return
        if self._space_row().contains(pos):
            self.mgr.set_space_pass_shortcut(not self.mgr.space_pass_shortcut)
            e.accept()
            return
        if self._esc_row().contains(pos):
            self.mgr.set_esc_shortcut(not self.mgr.esc_shortcut)
            e.accept()
            return
        if self.show_hist_clear and self._history_row().contains(pos):
            self.mgr.panel.hide_options()
            self.mgr.toggle_history_popover()
            e.accept()
            return
        if self.show_hist_clear and self._clear_row().contains(pos):
            if not self.clear_armed:
                self.clear_armed = True
                self._arm_gen += 1
                gen = self._arm_gen
                QTimer.singleShot(3000, lambda: self._expire_clear(gen))
                self.update()
            else:
                self.clear_armed = False
                self._arm_gen += 1
                self.mgr.panel.hide_options()
                self.mgr.clear_all()
            e.accept()
            return
        e.accept()

    def mouseMoveEvent(self, e):
        if self._dragging == "size":
            self._set_size_from_x(e.position().x())
            e.accept()
        elif self._dragging == "opacity":
            self._set_opacity_from_x(e.position().x())
            e.accept()

    def mouseReleaseEvent(self, e):
        if e.button() == Qt.LeftButton:
            self._dragging = None
        e.accept()

    def paintEvent(self, e):
        p = QPainter(self)
        p.setRenderHint(QPainter.Antialiasing, True)
        r = QRectF(self.rect()).adjusted(0.5, 0.5, -0.5, -0.5)
        p.setPen(QPen(QColor(255, 255, 255, 36), 1.0))
        p.setBrush(QColor(30, 33, 38, 252))
        p.drawRoundedRect(r, 12, 12)
        pad = self.PAD
        label_font = _pm_font(12)

        # 智能线
        sr = self._smart_row()
        _pm_text(p, QRectF(pad, sr.y(), 90, sr.height()), "智能线", label_font, _c(PANEL_TEXT), Qt.AlignLeft)
        sw = QRectF(self.W - pad - 24, sr.center().y() - 7, 24, 14)
        p.setPen(Qt.NoPen)
        p.setBrush(_c(PANEL_BLUE) if self.smart_on else QColor(255, 255, 255, 36))
        p.drawRoundedRect(sw, 7, 7)
        p.setBrush(_c(PANEL_TEXT))
        p.drawEllipse(QRectF(sw.x() + (12 if self.smart_on else 2), sw.y() + 2, 10, 10))

        # 橡皮模式
        er = self._eraser_row()
        _pm_text(p, QRectF(pad, er.y(), 90, er.height()), "橡皮模式", label_font, _c(PANEL_TEXT), Qt.AlignLeft)
        seg = self._eraser_switch()
        p.setPen(Qt.NoPen)
        p.setBrush(_c("#111214"))
        p.drawRoundedRect(seg, 7, 7)
        half = (seg.width() - 4) / 2.0
        speed_r = QRectF(seg.x() + 2, seg.y() + 2, half, seg.height() - 4)
        fixed_r = QRectF(speed_r.x() + half, seg.y() + 2, half, seg.height() - 4)
        active = fixed_r if self.eraser_fixed else speed_r
        p.setBrush(_c(PANEL_TEXT))
        p.drawRoundedRect(active, 5, 5)
        _pm_text(p, speed_r, "速度", _pm_font(11, QFont.Weight.Normal if self.eraser_fixed else QFont.Weight.Medium),
                 _c(PANEL_SUBTEXT) if self.eraser_fixed else _c("#111214"))
        _pm_text(p, fixed_r, "固定", _pm_font(11, QFont.Weight.Medium if self.eraser_fixed else QFont.Weight.Normal),
                 _c("#111214") if self.eraser_fixed else _c(PANEL_SUBTEXT))

        # 橡皮大小（速度模式基础小圆 / 固定模式固定直径）
        sz_y = self._size_y()
        _pm_text(p, QRectF(pad, sz_y + 4, 130, 18), "橡皮大小", label_font, _c(PANEL_TEXT), Qt.AlignLeft)
        _pm_text(p, QRectF(self.W - pad - 52, sz_y + 4, 52, 18), "%d" % int(round(self._active_size())),
                 _pm_font(12, QFont.Weight.Medium), _c(PANEL_SUBTEXT), Qt.AlignRight)
        sz_tr = self._size_track()
        p.setPen(Qt.NoPen)
        p.setBrush(QColor(255, 255, 255, 36))
        p.drawRoundedRect(sz_tr, 2, 2)
        sz_t = max(0.0, min(1.0, (self._active_size() - ERASER_SIZE_MIN) / (ERASER_SIZE_MAX - ERASER_SIZE_MIN)))
        sz_fill = max(4.0, sz_tr.width() * sz_t)
        p.setBrush(_c(PANEL_BLUE))
        p.drawRoundedRect(QRectF(sz_tr.x(), sz_tr.y(), sz_fill, sz_tr.height()), 2, 2)
        p.setBrush(_c(PANEL_TEXT))
        p.drawEllipse(QRectF(sz_tr.x() + sz_tr.width() * sz_t - 6, sz_tr.center().y() - 6, 12, 12))

        # 面板透明度
        oy = self._opacity_y()
        _pm_text(p, QRectF(pad, oy + 4, 130, 18), "面板透明度", label_font, _c(PANEL_TEXT), Qt.AlignLeft)
        _pm_text(p, QRectF(self.W - pad - 52, oy + 4, 52, 18), "%d%%" % int(round(self.opacity * 100)),
                 _pm_font(12, QFont.Weight.Medium), _c(PANEL_SUBTEXT), Qt.AlignRight)
        tr = self._slider_track()
        p.setPen(Qt.NoPen)
        p.setBrush(QColor(255, 255, 255, 36))
        p.drawRoundedRect(tr, 2, 2)
        t = max(0.0, min(1.0, (self.opacity - 0.4) / 0.6))
        fill_w = max(4.0, tr.width() * t)
        p.setBrush(_c(PANEL_BLUE))
        p.drawRoundedRect(QRectF(tr.x(), tr.y(), fill_w, tr.height()), 2, 2)
        p.setBrush(_c(PANEL_TEXT))
        p.drawEllipse(QRectF(tr.x() + tr.width() * t - 6, tr.center().y() - 6, 12, 12))

        # 快捷操作
        qy = self._quick_title_y()
        p.fillRect(QRectF(pad, qy - 1, self.W - pad * 2, 1), QColor(255, 255, 255, 36))
        _pm_text(p, QRectF(pad, qy + 3, 140, 16), "快捷操作", _pm_font(10.5, QFont.Weight.DemiBold),
                 _c(PANEL_SUBTEXT), Qt.AlignLeft)
        for row, label, on in ((self._space_row(), "按住空格 临时穿透", self.space_on),
                               (self._esc_row(), "按 Esc 关闭弹层与取消", self.esc_on)):
            _pm_text(p, QRectF(pad, row.y(), self.W - pad * 2 - 32, row.height()), label,
                     _pm_font(11.5), _c(PANEL_TEXT), Qt.AlignLeft)
            swr = QRectF(self.W - pad - 24, row.center().y() - 7, 24, 14)
            p.setPen(Qt.NoPen)
            p.setBrush(_c(PANEL_BLUE) if on else QColor(255, 255, 255, 36))
            p.drawRoundedRect(swr, 7, 7)
            p.setBrush(_c(PANEL_TEXT))
            p.drawEllipse(QRectF(swr.x() + (12 if on else 2), swr.y() + 2, 10, 10))

        if self.show_hist_clear:
            sep_y = self._esc_row().y() + self.QUICK_ROW_H + 4
            p.fillRect(QRectF(pad, sep_y, self.W - pad * 2, 1), QColor(255, 255, 255, 36))
            hr = self._history_row()
            _pm_glyph(p, "clock", QRectF(pad, hr.y() + 8, 18, 18), _c(PANEL_SUBTEXT))
            _pm_text(p, QRectF(pad + 24, hr.y(), 160, hr.height()), "历史画板", label_font, _c(PANEL_TEXT), Qt.AlignLeft)
            cr = self._clear_row()
            if self.clear_armed:
                p.setPen(Qt.NoPen)
                p.setBrush(_c(PANEL_DANGER, 56))
                p.drawRoundedRect(cr.adjusted(6, 3, -6, -3), 7, 7)
                _pm_text(p, cr, "再点一次清空全部标注", _pm_font(12, QFont.Weight.Medium), _c(PANEL_DANGER))
            else:
                _pm_text(p, QRectF(pad, cr.y(), 210, cr.height()), "清空标注", label_font, _c(PANEL_DANGER), Qt.AlignLeft)
        p.end()


class ConfirmBubble(QWidget):
    """Destructive-action confirm bubble, a raised transparent child so tiles can never paint over it."""

    def __init__(self, parent=None):
        super().__init__(parent)
        self.setAttribute(Qt.WA_TransparentForMouseEvents, True)
        self.setAttribute(Qt.WA_TranslucentBackground, True)
        self.text = ""
        self.target = QRectF()
        self.progress = 0.0
        self.hide()

    def paintEvent(self, e):
        if not self.text:
            return
        p = QPainter(self)
        p.setRenderHint(QPainter.Antialiasing, True)
        f = _pm_font(12)
        tw = QFontMetrics(f).horizontalAdvance(self.text)
        bw, bh = tw + 20, 28
        bx = self.target.center().x() - bw / 2.0
        bx = max(6.0, min(bx, self.width() - 6 - bw))
        by = self.target.bottom() + 8
        if by + bh > self.height() - 4:
            by = self.target.top() - 8 - bh
        by = max(4.0, min(by, self.height() - bh - 4))
        br = QRectF(bx, by, bw, bh)
        calm = not animations_enabled()
        elapsed = self.progress * 3.0
        appear = 1.0 if calm else min(1.0, elapsed / 0.12)
        pop = 1.0 if calm else 0.88 + 0.12 * ease_out_back(min(1.0, elapsed / 0.16), 2.2)
        p.save()
        p.setOpacity(max(0.0, min(1.0, appear)))
        if abs(pop - 1.0) > 0.001:
            ax = max(br.left() + 12, min(self.target.center().x(), br.right() - 12))
            ay = br.top() if br.center().y() > self.target.center().y() else br.bottom()
            p.translate(ax, ay)
            p.scale(pop, pop)
            p.translate(-ax, -ay)
        p.setPen(QPen(QColor(255, 255, 255, 44), 1.0))
        p.setBrush(QColor(34, 37, 43, 255))
        p.drawRoundedRect(br, 9, 9)
        _pm_text(p, QRectF(br.left(), br.top(), br.width(), br.height() - 4), self.text, f, _c(PANEL_DANGER))
        track = QRectF(br.left() + 10, br.bottom() - 5.5, br.width() - 20, 2)
        p.setPen(Qt.NoPen)
        p.setBrush(_c(PANEL_DANGER, 56))
        p.drawRoundedRect(track, 1, 1)
        remain = max(0.0, 1.0 - self.progress)
        if remain > 0.002:
            p.setBrush(_c(PANEL_DANGER, 242))
            p.drawRoundedRect(QRectF(track.left(), track.top(), max(1.5, track.width() * remain), 2), 1, 1)
        p.restore()
        p.end()


class Panel(QWidget):
    H = PANEL_H

    def __init__(self, mgr):
        super().__init__(None, Qt.FramelessWindowHint | Qt.WindowStaysOnTopHint | Qt.Tool |
                         Qt.WindowDoesNotAcceptFocus)
        self.mgr = mgr
        self.setAttribute(Qt.WA_TranslucentBackground, True)
        self.setAttribute(Qt.WA_ShowWithoutActivating, True)
        self.setFocusPolicy(Qt.NoFocus)
        self._w = float(PANEL_FULL_W)
        self._tier = 2
        self._items = []
        self._brand = self._label("屏幕绘制", 13, QFont.Weight.Medium, PANEL_TEXT, Qt.AlignLeft | Qt.AlignVCenter)
        self._brand_dot = QRectF(10, 21, 8, 8)
        self._row_divs = []
        self._rail_seps = []
        self._ctx_divs = []

        self.mode_seg = PanelSegmented(["绘制", "穿透"], 50, font_px=13)
        self._add(self.mode_seg)
        self.mode_seg.on_select = lambda i: (self.mgr.set_mode("draw") if i == 0 else self.mgr.set_pass())

        self._hint = HintLabel(self)
        self._hint.show()

        self.auto_switch = PanelAutoSwitch()
        self._add(self.auto_switch)
        self.auto_switch.on_click = lambda: self.mgr.toggle_autostart()

        self.btn_about = PanelIconBtn("info", "版本信息、关于作者、检查更新")
        self._add(self.btn_about)
        self.btn_about.on_click = lambda: self.mgr.toggle_about()

        self.btn_hide = PanelIconBtn("eye", "隐藏悬浮球")
        self._add(self.btn_hide)
        self.btn_hide.on_click = lambda: self.mgr.toggle_ball()

        self.btn_quit = PanelIconBtn("logout", "退出屏幕绘制")
        self._add(self.btn_quit)
        self.btn_quit.on_click = self._quit_clicked

        self._tool_order = [k for k, _ in TOOLS]
        self._tiles = {}
        for key, name in TOOLS:
            t = ToolTile(key, name)
            self._add(t)
            t.on_click = (lambda k=key: self._pick_tool(k))
            self._tiles[key] = t

        self.swatch = PanelSwatches()
        self.swatches = self.swatch
        self._add(self.swatch)
        self.swatch.on_click = (lambda i: self._pick_color(i))

        self._width_title = self._label("粗细", 12, QFont.Weight.Normal, PANEL_SUBTEXT, Qt.AlignLeft | Qt.AlignVCenter)
        self.btn_wdown = PanelChip("−", style="ghost", font_px=15)
        self._add(self.btn_wdown)
        self.btn_wdown.set_tip("减小粗细")
        self.btn_wdown.on_click = lambda: self._with_disarm(self.mgr.width_down)
        self.btn_wdown.hold_repeat = lambda: self.mgr.width_down()
        self.lbl_w = WidthValueLabel(self)
        self.btn_wup = PanelChip("+", style="ghost", font_px=15)
        self._add(self.btn_wup)
        self.btn_wup.set_tip("增大粗细")
        self.btn_wup.on_click = lambda: self._with_disarm(self.mgr.width_up)
        self.btn_wup.hold_repeat = lambda: self.mgr.width_up()
        self.preview = PanelPreview()
        self._add(self.preview)

        self._laser_title = self._label("淡出", 12, QFont.Weight.Normal, PANEL_SUBTEXT, Qt.AlignLeft | Qt.AlignVCenter)
        self.laser_seg = PanelSegmented(["0.5s", "0.9s", "1.5s"], 36, font_px=12, padding=2, gap=2)
        self._add(self.laser_seg)
        self.laser_seg.set_tip("激光笔淡出时长")
        self.laser_seg.on_select = self._laser_pick

        self.music_btn = PanelChip("音符库 · %d" % len(MUSIC_SYMBOL_DEFS), icon="clock", style="normal", font_px=12)
        self._add(self.music_btn)
        self.music_btn.set_tip("显示 / 置顶音符库")
        self.music_btn.on_click = lambda: self._with_disarm(self.mgr.update_music_palette_visibility)

        self.sel_pill = PanelPill("已选 0 项")
        self._add(self.sel_pill)
        self.sel_copy = PanelChip("复制", style="normal", font_px=12)
        self._add(self.sel_copy)
        self.sel_copy.on_click = lambda: self._with_disarm(self.mgr.copy_selection)
        self.sel_cut = PanelChip("剪切", style="normal", font_px=12)
        self._add(self.sel_cut)
        self.sel_cut.on_click = lambda: self._with_disarm(self.mgr.cut_selection)
        self.sel_group = PanelChip("组合", style="normal", font_px=12)
        self._add(self.sel_group)
        self.sel_group.on_click = lambda: self._with_disarm(self.mgr.group_selection)
        self.sel_ungroup = PanelChip("拆分", style="normal", font_px=12)
        self._add(self.sel_ungroup)
        self.sel_ungroup.on_click = lambda: self._with_disarm(self.mgr.ungroup_selection)
        self.sel_more = PanelChip("更多 ▾", style="normal", font_px=12)
        self._add(self.sel_more)
        self.sel_more.set_tip("取消选择 / 剪切 / 组合 / 拆分 / 旋转 / 翻转")
        self.sel_more.on_click = self._show_selection_menu
        self.sel_delete = PanelChip("删除", style="danger", font_px=12)
        self._add(self.sel_delete)
        self.sel_delete.on_click = self._delete_clicked

        self.btn_undo = PanelIconBtn("undo", "撤销 (Ctrl+Z)")
        self._add(self.btn_undo)
        self.btn_undo.on_click = lambda: self._with_disarm(self.mgr.undo)
        self.btn_redo = PanelIconBtn("redo", "重做 (Ctrl+Shift+Z)")
        self._add(self.btn_redo)
        self.btn_redo.on_click = lambda: self._with_disarm(self.mgr.redo)
        self.btn_history = PanelIconBtn("clock", "历史画板")
        self._add(self.btn_history)
        self.btn_history.on_click = lambda: self._with_disarm(self.mgr.toggle_history_popover)
        self.btn_clear = PanelIconBtn("trash", "清空全部标注")
        self._add(self.btn_clear)
        self.btn_clear.on_click = self._clear_clicked
        self.btn_export = PanelChip("导出", icon="download", style="primary", font_px=12)
        self._add(self.btn_export)
        self.btn_export.set_tip("导出透明背景 PNG")
        self.btn_export.on_click = lambda: self._with_disarm(self.mgr.export_png)
        self.btn_options = PanelIconBtn("dots", "面板设置：智能线 / 橡皮模式 / 橡皮大小 / 面板透明度")
        self._add(self.btn_options)
        self.btn_options.on_click = self.toggle_options

        self.armed_action = None
        self._arm_gen = 0
        self._hidden_sel = set()
        self.options = None
        self._options_visible = False
        self._arm_progress = 0.0
        self._arm_t0 = 0.0
        self._arm_tick = None
        self._bubble = ConfirmBubble(self)

        self.relayout(PANEL_FULL_W)
        self.refresh()

    # ---------- construction helpers ----------
    def _label(self, text, px, weight, color, align):
        l = QLabel(text, self)
        l.setFont(_pm_font(px, weight))
        l.setStyleSheet("color:%s; background:transparent;" % color)
        l.setAlignment(align)
        l.setAttribute(Qt.WA_TransparentForMouseEvents, True)
        l.show()
        return l

    def _add(self, w):
        w.setParent(self)
        w.show()
        return w

    # ---------- confirm (secondary click) ----------
    def _arm(self, action):
        # Destructive-action confirm: 3 s window with a pop-in bubble and countdown bar.
        self.armed_action = action
        self._arm_gen += 1
        gen = self._arm_gen
        self._arm_progress = 0.0
        self._stop_arm_tick()
        if animations_enabled():
            self._arm_t0 = time.monotonic()
            t = QTimer(self)
            t.setInterval(16)
            t.timeout.connect(lambda: self._tick_arm(gen))
            t.start()
            self._arm_tick = t
        else:
            QTimer.singleShot(3000, lambda: self._expire_arm(gen))
        self._update_armed()
        self._sync_bubble()
        self.update()

    def _stop_arm_tick(self):
        if self._arm_tick is not None:
            self._arm_tick.stop()
            self._arm_tick = None

    def _tick_arm(self, gen):
        if gen != self._arm_gen or self.armed_action is None:
            self._stop_arm_tick()
            return
        p = (time.monotonic() - self._arm_t0) / 3.0
        if p >= 1.0:
            self._stop_arm_tick()
            self._expire_arm(gen)
            return
        self._arm_progress = p
        self._sync_bubble()

    def _expire_arm(self, gen):
        if gen == self._arm_gen and self.armed_action is not None:
            self.armed_action = None
            self._arm_progress = 0.0
            self._stop_arm_tick()
            self._update_armed()
            self._sync_bubble()
            self.update()

    def _disarm(self):
        if self.armed_action is None:
            return
        self.armed_action = None
        self._arm_gen += 1
        self._arm_progress = 0.0
        self._stop_arm_tick()
        self._update_armed()
        self._sync_bubble()
        self.update()

    def _update_armed(self):
        self.btn_clear.armed = (self.armed_action == "clear")
        self.sel_delete.set_armed(self.armed_action == "delete")
        self.btn_quit.armed = (self.armed_action == "quit")
        self.btn_clear.update()
        self.btn_quit.update()

    def _sync_bubble(self):
        b = self._bubble
        if b is None:
            return
        if self.armed_action is not None:
            target, text = self._target_for(self.armed_action)
            if target is not None and not target.isHidden():
                g = target.geometry()
                b.setGeometry(0, 0, self.width(), self.height())
                b.target = QRectF(g.x(), g.y(), g.width(), g.height())
                b.text = text
                b.progress = self._arm_progress
                b.show()
                b.raise_()
                b.update()
                return
        b.hide()

    def _target_for(self, action):
        if action == "clear":
            return self.btn_clear, "再点一次清空全部标注"
        if action == "delete":
            return self.sel_delete, "再点一次删除所选"
        if action == "quit":
            return self.btn_quit, "再点一次退出屏幕绘制"
        return None, ""

    def _clear_clicked(self):
        if self.armed_action == "clear":
            self._disarm()
            self.mgr.clear_all()
        else:
            self._arm("clear")

    def _delete_clicked(self):
        m = self.mgr
        if m.tool != "select" or not m.selected_indices:
            return
        if self.armed_action == "delete":
            self._disarm()
            m.delete_selected()
        else:
            self._arm("delete")

    def _quit_clicked(self):
        if self.armed_action == "quit":
            self._disarm()
            self.mgr.quit()
        else:
            self._arm("quit")

    def _with_disarm(self, fn):
        self._disarm()
        fn()

    def _pick_tool(self, key):
        self._disarm()
        self.mgr.select_tool(key)

    def _pick_color(self, i):
        self._disarm()
        self.mgr.select_color(i)

    def _laser_pick(self, i):
        self._disarm()
        if 0 <= i < len(LASER_LIFE_OPTIONS):
            self.mgr.set_laser_life(LASER_LIFE_OPTIONS[i])

    # ---------- selection "更多" menu ----------
    def _show_selection_menu(self):
        m = self.mgr
        sel = m.selected_indices
        has_sel = bool(sel)
        can_group = has_sel and len(sel) >= 2
        can_ungroup = has_sel and m.has_grouped_selection()
        menu = QMenu(self)
        menu.setStyleSheet(
            "QMenu{background:#1E2126;color:#F5F6F8;border:1px solid rgba(255,255,255,36);"
            "border-radius:8px;padding:4px;}"
            "QMenu::item{padding:6px 18px;border-radius:6px;}"
            "QMenu::item:selected{background:#2A2E35;}"
            "QMenu::item:disabled{color:#6B7078;}"
            "QMenu::separator{height:1px;background:rgba(255,255,255,36);margin:4px 8px;}"
        )

        def add(title, cb, enabled=True):
            act = menu.addAction(title)
            act.setEnabled(bool(enabled))
            if enabled:
                act.triggered.connect(cb)

        add("取消选择", m.cancel_selection, has_sel)
        menu.addSeparator()
        add("剪切", m.cut_selection, has_sel)
        add("组合", m.group_selection, can_group)
        add("拆分", m.ungroup_selection, can_ungroup)
        menu.addSeparator()
        add("旋转 −45°", lambda: m.rotate_selected(-45), has_sel)
        add("旋转 +45°", lambda: m.rotate_selected(45), has_sel)
        add("旋转 90°", lambda: m.rotate_selected(90), has_sel)
        add("左右翻转", lambda: m.flip_selected(True), has_sel)
        add("上下翻转", lambda: m.flip_selected(False), has_sel)
        self._disarm()
        menu.exec(self.sel_more.mapToGlobal(QPoint(0, self.sel_more.height() + 4)))

    # ---------- options popover ----------
    def options_is_open(self):
        return self._options_visible and self.options is not None and self.options.isVisible()

    def _ensure_options(self):
        if self.options is None:
            self.options = PanelOptions(self.mgr)
        return self.options

    def _sync_options(self):
        if self.options is not None:
            o = self.options
            o.configure(bool(self.mgr.smart_straighten), bool(self.mgr.eraser_fixed_mode),
                        float(self.mgr.eraser_base_size), float(self.mgr.eraser_fixed_size),
                        bool(self.mgr.space_pass_shortcut), bool(self.mgr.esc_shortcut),
                        float(self.mgr.panel_opacity), self._tier == 0)

    def toggle_options(self):
        if self.options_is_open():
            self.hide_options()
        else:
            self.show_options()

    def show_options(self):
        o = self._ensure_options()
        o.configure(bool(self.mgr.smart_straighten), bool(self.mgr.eraser_fixed_mode),
                    float(self.mgr.eraser_base_size), float(self.mgr.eraser_fixed_size),
                    bool(self.mgr.space_pass_shortcut), bool(self.mgr.esc_shortcut),
                    float(self.mgr.panel_opacity), self._tier == 0)
        w, h = o.width(), o.height()
        pf = self.frameGeometry()
        scr = QGuiApplication.screenAt(pf.center()) or QGuiApplication.primaryScreen()
        av = scr.availableGeometry() if scr is not None else pf
        x = max(av.x() + 8, min(pf.x() + pf.width() - w - 10, av.x() + av.width() - w - 8))
        y = pf.y() - h - 8
        if y < av.y() + 8:
            y = pf.y() + pf.height() + 8
        y = max(av.y() + 8, min(y, av.y() + av.height() - h - 8))
        o.move(int(x), int(y))
        o.show()
        raise_topmost(o)
        o.update()
        self._options_visible = True

    def hide_options(self):
        if self.options is not None and self._options_visible:
            self.options.hide()
        self._options_visible = False

    def options_contains_global(self, pos):
        if not self.options_is_open():
            return False
        return self.options.frameGeometry().contains(pos)

    def options_trigger_contains_global(self, pos):
        return self.btn_options.geometry().translated(self.pos()).contains(pos)

    # ---------- refresh ----------
    def _hint_text(self):
        m = self.mgr
        if getattr(m, "temp_passing", False):
            return "松开空格回到绘制"
        if m.mode == "pass":
            return "穿透中 · 点击直达下层"
        t = m.tool
        if t == "pen":
            return "左键画 · 右键拖擦 · F8 切穿透"
        if t == "highlighter":
            return "半透明宽笔迹 · 右键拖擦"
        if t == "laser":
            return "松手后开始淡出 · 右键拖擦"
        if t == "music":
            return "点一下放音符 · %d 个符号可选" % len(MUSIC_SYMBOL_DEFS)
        if t == "select":
            sel = m.selected_indices
            if not sel:
                return "拖动框选 · 拖手柄缩放与旋转"
            if len(sel) > 1:
                return "已选 %d 项 · 拖动整体移动/缩放" % len(sel)
            return "拖角点缩放 · 上方圆点旋转"
        return "按住拖拽绘制 · 右键拖擦"

    def refresh(self):
        m = self.mgr
        panel_tooltip().hide_tip()
        self._disarm()
        self.mode_seg.set_selected(0 if m.mode == "draw" else 1)
        self._hint.setText(self._hint_text())
        auto_on = False
        try:
            auto_on = bool(is_autostart_enabled())
        except Exception:
            auto_on = False
        self.auto_switch.set_on(auto_on)
        self.auto_switch.set_tip("开机自启：已开启（点击关闭）" if auto_on else "开机自启：未开启（点击开启）")
        self.btn_about.badge = bool(getattr(m, "update_badge", None))
        self.btn_about.update()
        ball_vis = m.ball.isVisible() if hasattr(m, "ball") else True
        self.btn_hide.glyph = "eye_off" if ball_vis else "eye"
        self.btn_hide.set_tip("隐藏悬浮球" if ball_vis else "显示悬浮球")
        self.btn_hide.update()
        for k, b in self._tiles.items():
            b.set_selected(k == m.tool)
        cur = (m.color or "").upper()
        sel_idx = None
        for i, c in enumerate(PALETTE):
            if c.upper() == cur:
                sel_idx = i
                break
        self.swatches.set_selected(sel_idx)
        self.lbl_w.setText(str(int(round(m.width))))
        self.preview.configure(m.color, m.width, m.tool == "highlighter")
        li = -1
        for i, v in enumerate(LASER_LIFE_OPTIONS):
            if abs(v - m.laser_life) < 0.005:
                li = i
                break
        self.laser_seg.set_selected(li)

        editing = (m.tool == "select")
        sel = m.selected_indices
        has_sel = bool(editing and sel)
        self.sel_pill.set_text("已选 %d 项" % len(sel))
        self.sel_copy.set_enabled(has_sel)
        self.sel_cut.set_enabled(has_sel)
        self.sel_group.set_enabled(has_sel and len(sel) >= 2)
        self.sel_ungroup.set_enabled(has_sel and m.has_grouped_selection())
        self.sel_more.set_enabled(has_sel)
        self.sel_delete.set_enabled(has_sel)

        self.btn_undo.set_enabled(bool(getattr(m, "undo_stack", [])))
        self.btn_redo.set_enabled(bool(getattr(m, "redo_stack", [])))
        self.btn_history.set_enabled(True)
        self.btn_clear.set_enabled(True)
        self.btn_export.set_enabled(True)

        self._apply_visibility()
        self._layout_children()
        self._sync_options()
        self.update()

    # ---------- visibility & layout ----------
    def _apply_visibility(self):
        t = self.mgr.tool
        is_select = (t == "select")
        is_laser = (t == "laser")
        is_music = (t == "music")
        color_props = not (is_select or is_laser or is_music)
        self.swatches.setVisible(not is_select)
        for w in (self._width_title, self.btn_wdown, self.lbl_w, self.btn_wup, self.preview):
            w.setVisible(color_props)
        self._laser_title.setVisible(is_laser)
        self.laser_seg.setVisible(is_laser)
        self.music_btn.setVisible(is_music)
        self.sel_pill.setVisible(is_select)
        self.sel_copy.setVisible(is_select)
        self.sel_cut.setVisible(is_select and "cut" not in self._hidden_sel)
        self.sel_group.setVisible(is_select and "group" not in self._hidden_sel)
        self.sel_ungroup.setVisible(is_select and "ungroup" not in self._hidden_sel)
        self.sel_more.setVisible(is_select)
        self.sel_delete.setVisible(is_select)

    def relayout(self, width):
        W = max(float(PANEL_MIN_W), min(float(width), float(PANEL_FULL_W)))
        self._w = W
        self._tier = 2 if W >= PANEL_COMPACT_W else (1 if W >= PANEL_MID_W else 0)
        self.setFixedSize(int(round(W)), self.H)
        self._apply_visibility()
        self._layout_children()
        if self._options_visible:
            self.hide_options()
        self._sync_bubble()
        self.update()

    def _place(self, widget, x, y, w, h):
        if widget is None:
            return
        widget.setFixedSize(max(1, int(round(w))), max(1, int(round(h))))
        widget.move(int(round(x)), int(round(y)))

    def _layout_children(self):
        m = self.mgr
        W = self._w
        H = self.H
        left_pad, right_pad = 10.0, 10.0
        center_y = 25.0

        brand_w = QFontMetrics(_pm_font(13, QFont.Weight.Medium)).horizontalAdvance("屏幕绘制")
        self._place(self._brand, left_pad + 14, center_y - 9, brand_w + 2, 18)
        self._brand_dot = QRectF(left_pad, center_y - 4, 8, 8)

        seg_w = self.mode_seg.preferred_width()
        seg_x = left_pad + 14 + brand_w + 10
        self._place(self.mode_seg, seg_x, center_y - 15, seg_w, 30)

        rx = W - right_pad
        self._place(self.btn_quit, rx - 32, center_y - 16, 32, 32); rx -= 34
        self._place(self.btn_hide, rx - 32, center_y - 16, 32, 32); rx -= 34
        self._place(self.btn_about, rx - 32, center_y - 16, 32, 32); rx -= 34
        self._place(self.auto_switch, rx - 93, center_y - 16, 93, 32); rx -= 93

        hint_x = seg_x + seg_w + 8
        hint_w = max(0.0, (rx - 8) - hint_x)
        self._hint.setVisible(self._tier == 2 and hint_w >= 40)
        self._place(self._hint, hint_x, center_y - 9, max(1.0, hint_w), 18)

        self._row_divs = [
            QRectF(left_pad, 49, W - left_pad - right_pad, 1),
            QRectF(left_pad, 109, W - left_pad - right_pad, 1),
        ]
        rail_top = 56.0
        tile_h = 44 if self._tier == 0 else 46
        tile_y = rail_top + (46 - tile_h) / 2.0
        gap = 2.0 if self._tier == 0 else 4.0
        sep_margin = 1.5 if self._tier == 0 else 3.0
        sep_total = 2 * (1.0 + sep_margin * 2)
        avail_w = W - left_pad - right_pad
        tile_w = max(40.0, min(46.0, math.floor((avail_w - gap * 10 - sep_total) / 11.0)))
        self._rail_seps = []
        cx = left_pad
        tiles = [self._tiles[k] for k in self._tool_order]
        for i, tile in enumerate(tiles):
            if i in (4, 10):
                sx = cx + sep_margin
                self._rail_seps.append(QRectF(sx, 67, 1, 24))
                cx = sx + 1.0 + sep_margin
            self._place(tile, cx, tile_y, tile_w, tile_h)
            cx += tile_w + (0 if i == len(tiles) - 1 else gap)
        rail_w = cx - left_pad
        slack = max(0.0, avail_w - rail_w)
        if slack > 0:
            shift = min(slack / 2.0, 6.0)
            for tile in tiles:
                tile.move(tile.x() + int(round(shift)), tile.y())
            for i in range(len(self._rail_seps)):
                r = self._rail_seps[i]
                self._rail_seps[i] = QRectF(r.x() + shift, r.y(), r.width(), r.height())

        chip_y = 118.0
        icon_y = 117.0
        self.btn_history.setVisible(self._tier >= 1)
        self.btn_clear.setVisible(self._tier >= 1)
        ar = W - right_pad
        self._place(self.btn_options, ar - 32, icon_y, 32, 32); ar -= 34
        export_w = PanelChip.measure("导出", icon="download", font_px=12, style="primary")
        self._place(self.btn_export, ar - export_w, chip_y, export_w, 30); ar -= export_w
        self._ctx_divs = []
        show_hist_clear = self._tier >= 1
        ar -= 2
        self._ctx_divs.append(QRectF(ar - 1, 124, 1, 18)); ar -= 1 + 2
        if show_hist_clear:
            self._place(self.btn_clear, ar - 32, icon_y, 32, 32); ar -= 32
            self._place(self.btn_history, ar - 32, icon_y, 32, 32); ar -= 32
            ar -= 2
            self._ctx_divs.append(QRectF(ar - 1, 124, 1, 18)); ar -= 1 + 2
        self._place(self.btn_redo, ar - 32, icon_y, 32, 32); ar -= 32
        self._place(self.btn_undo, ar - 32, icon_y, 32, 32); ar -= 32
        left_limit = ar - 6

        t = m.tool
        if t == "select":
            self._layout_selection(left_limit)
        elif t == "laser":
            self._layout_laser(left_limit)
        elif t == "music":
            self._layout_music(left_limit)
        else:
            self._layout_paint(left_limit)

    def _layout_paint(self, max_x):
        x = 10.0
        sw_w = PanelSwatches.CELL * PanelSwatches.COUNT
        self._place(self.swatches, x, 118, sw_w, 30)
        x += sw_w
        self._ctx_divs.append(QRectF(x + 3, 124, 1, 18))
        x += 3 + 1 + 3
        value_w, preview_w, title_w = 26.0, 34.0, 34.0
        stepper_w = 24 + value_w + 24
        show_title = (self._tier == 2)
        if x + (title_w if show_title else 0) + stepper_w + preview_w > max_x:
            show_title = False
        show_preview = True
        if x + (title_w if show_title else 0) + stepper_w + preview_w > max_x:
            show_preview = False
        self._width_title.setVisible(show_title)
        self.preview.setVisible(show_preview)
        if show_title:
            self._place(self._width_title, x, 124, title_w, 18)
            x += title_w
        self._place(self.btn_wdown, x, 119, 24, 28); x += 24
        self._place(self.lbl_w, x, 124, value_w, 18); x += value_w
        self._place(self.btn_wup, x, 119, 24, 28); x += 24
        if show_preview:
            self._place(self.preview, x, 118, preview_w, 30)

    def _layout_laser(self, max_x):
        x = 10.0
        sw_w = PanelSwatches.CELL * PanelSwatches.COUNT
        self._place(self.swatches, x, 118, sw_w, 30)
        x += sw_w
        self._ctx_divs.append(QRectF(x + 3, 124, 1, 18))
        x += 3 + 1 + 3
        item_w = 36 if self._tier == 2 else (34 if self._tier == 1 else 32)
        self.laser_seg.item_w = float(item_w)
        seg_w = self.laser_seg.preferred_width()
        laser_title_w = 34.0
        show_title = (self._tier == 2 and x + laser_title_w + 4 + seg_w <= max_x)
        self._laser_title.setVisible(show_title)
        if show_title:
            self._place(self._laser_title, x, 124, laser_title_w, 18)
            x += laser_title_w + 4
        self._place(self.laser_seg, x, 120, seg_w, 26)

    def _layout_music(self, max_x):
        x = 10.0
        sw_w = PanelSwatches.CELL * PanelSwatches.COUNT
        self._place(self.swatches, x, 118, sw_w, 30)
        x += sw_w
        self._ctx_divs.append(QRectF(x + 3, 124, 1, 18))
        x += 3 + 1 + 3
        title = "音符库 · %d" % len(MUSIC_SYMBOL_DEFS)
        w = PanelChip.measure(title, icon="clock", font_px=12, style="normal")
        avail = max(60.0, max_x - x)
        self._place(self.music_btn, x, 118, min(w, avail), 30)

    def _layout_selection(self, max_x):
        m = self.mgr
        pill_w = PanelPill.measure(self.sel_pill.text, 12)
        gap = 6.0
        copy_w = PanelChip.measure("复制", font_px=12)
        cut_w = PanelChip.measure("剪切", font_px=12)
        group_w = PanelChip.measure("组合", font_px=12)
        ungroup_w = PanelChip.measure("拆分", font_px=12)
        more_w = PanelChip.measure("更多 ▾", font_px=12)
        delete_w = PanelChip.measure("删除", font_px=12)

        hidden = set()
        if self._tier <= 1:
            hidden.add("cut")
            hidden.add("ungroup")
            if self._tier == 0:
                hidden.add("group")

        def total(h):
            w = pill_w + gap + copy_w + gap
            if "cut" not in h:
                w += cut_w + gap
            if "group" not in h:
                w += group_w + gap
            if "ungroup" not in h:
                w += ungroup_w + gap
            return w + more_w + gap + delete_w

        avail = max(0.0, max_x - 10)
        if total(hidden) > avail:
            hidden.add("cut")
        if total(hidden) > avail:
            hidden.add("ungroup")
        if total(hidden) > avail:
            hidden.add("group")
        self._hidden_sel = hidden
        is_select = (m.tool == "select")
        self.sel_cut.setVisible(is_select and "cut" not in hidden)
        self.sel_group.setVisible(is_select and "group" not in hidden)
        self.sel_ungroup.setVisible(is_select and "ungroup" not in hidden)

        x = 10.0
        self._place(self.sel_pill, x, 120, pill_w, 26); x += pill_w + gap
        self._place(self.sel_copy, x, 118, copy_w, 30); x += copy_w + gap
        if "cut" not in hidden:
            self._place(self.sel_cut, x, 118, cut_w, 30); x += cut_w + gap
        if "group" not in hidden:
            self._place(self.sel_group, x, 118, group_w, 30); x += group_w + gap
        if "ungroup" not in hidden:
            self._place(self.sel_ungroup, x, 118, ungroup_w, 30); x += ungroup_w + gap
        self._place(self.sel_more, x, 118, more_w, 30); x += more_w + gap
        self._place(self.sel_delete, x, 118, delete_w, 30)

    # ---------- paint ----------
    def paintEvent(self, e):
        p = QPainter(self)
        p.setRenderHint(QPainter.Antialiasing, True)
        r = QRectF(0.5, 0.5, max(1, self.width() - 1), max(1, self.height() - 1))
        p.setPen(QPen(QColor(255, 255, 255, 28), 1.0))
        p.setBrush(QColor(17, 18, 20, 245))
        p.drawRoundedRect(r, 14, 14)
        p.setPen(Qt.NoPen)
        p.setBrush(_c(PANEL_RED))
        p.drawEllipse(self._brand_dot)
        p.setBrush(QColor(255, 255, 255, 36))
        for rd in self._row_divs:
            p.fillRect(rd, QColor(255, 255, 255, 36))
        for rs in self._rail_seps:
            p.fillRect(rs, QColor(255, 255, 255, 36))
        for cd in self._ctx_divs:
            p.fillRect(cd, QColor(255, 255, 255, 36))

        p.end()



def draw_ach_icon(p, r, key, color):
    """Simple monochrome vector icons for the achievement wall / cards."""
    p.save()
    p.setRenderHint(QPainter.Antialiasing, True)
    w = max(1.4, r.width() * 0.095)
    pen = QPen(color, w, Qt.SolidLine, Qt.RoundCap, Qt.RoundJoin)
    p.setPen(pen)
    p.setBrush(Qt.NoBrush)
    x0, y0, x1, y1 = r.x(), r.y(), r.right(), r.bottom()
    cx, cy = r.center().x(), r.center().y()
    if key in ("pencil", "scribble"):
        p.drawLine(QPointF(x0 + 2, y1 - 2), QPointF(x1 - 3, y0 + 3))
        p.setBrush(color)
        p.drawEllipse(QPointF(x0 + 2.5, y1 - 2.5), w * 0.55, w * 0.55)
    elif key == "ruler":
        p.drawRoundedRect(r.adjusted(0, 2, 0, -2), 2, 2)
        for i in range(1, 4):
            xx = x0 + r.width() * i / 4.0
            p.drawLine(QPointF(xx, y0 + 4), QPointF(xx, y0 + r.height() * 0.42))
    elif key == "grid":
        g = r.width() * 0.08
        sw = (r.width() - g) / 2.0
        for i in range(2):
            for j in range(2):
                p.drawRoundedRect(QRectF(x0 + i * (sw + g), y0 + j * (sw + g), sw, sw), 1.5, 1.5)
    elif key == "photo":
        p.drawRoundedRect(r, 2, 2)
        p.setBrush(color)
        p.drawEllipse(QPointF(x0 + r.width() * 0.68, y0 + r.height() * 0.32), w * 0.8, w * 0.8)
        p.setBrush(Qt.NoBrush)
        p.drawPolyline([QPointF(x0 + 2, y1 - 2), QPointF(x0 + r.width() * 0.42, cy), QPointF(x1 - 2, y1 - 2)])
    elif key == "doc":
        p.drawRoundedRect(r, 2, 2)
        for k in (0.34, 0.52, 0.70):
            p.drawLine(QPointF(x0 + 3, y0 + r.height() * k), QPointF(x1 - 3, y0 + r.height() * k))
    elif key == "map":
        p.drawRoundedRect(r, 2, 2)
        p.drawPolyline([QPointF(x0 + 3, y0 + r.height() * 0.7), QPointF(cx, y0 + r.height() * 0.3),
                        QPointF(x1 - 3, y0 + r.height() * 0.6)])
        p.setBrush(color)
        p.drawEllipse(QPointF(cx, y0 + r.height() * 0.3), w * 0.7, w * 0.7)
    elif key == "notes":
        for k in (0.25, 0.5, 0.75):
            yy = y0 + r.height() * k
            p.drawLine(QPointF(x0 + 2, yy), QPointF(x1 - 1, yy))
    elif key == "moon":
        p.setBrush(color)
        p.setPen(Qt.NoPen)
        p.drawEllipse(QRectF(x0 + 1, y0 + 1, r.width() * 0.72, r.height() * 0.78))
        # bite out a crescent using the widget's dark card color approximation is unreliable;
        # instead draw a simple star next to a small circle
        p.drawEllipse(QRectF(x0 + r.width() * 0.5, y0 + 1, r.width() * 0.42, r.height() * 0.42))
    elif key == "run":
        p.setBrush(color)
        p.drawEllipse(QRectF(x0 + r.width() * 0.28, y0 + 1, r.height() * 0.32, r.height() * 0.32))
        p.setBrush(Qt.NoBrush)
        p.drawLine(QPointF(cx, y0 + r.height() * 0.42), QPointF(cx - r.width() * 0.12, y1 - 2))
        p.drawLine(QPointF(cx, y0 + r.height() * 0.55), QPointF(x1 - 2, y0 + r.height() * 0.5))
        p.drawLine(QPointF(cx - r.width() * 0.12, y1 - 2), QPointF(x0 + 2, y1 - 1))
    elif key == "globe":
        p.drawEllipse(r)
        p.drawLine(QPointF(x0 + 1, cy), QPointF(x1 - 1, cy))
        p.drawEllipse(QRectF(cx - r.width() * 0.22, y0, r.width() * 0.44, r.height()))
    elif key == "table":
        p.drawRoundedRect(r, 2, 2)
        p.drawLine(QPointF(x0, cy), QPointF(x1, cy))
        p.drawLine(QPointF(cx, y0 + 1), QPointF(cx, y1 - 1))
    elif key == "court":
        p.drawRoundedRect(r, 2, 2)
        p.drawLine(QPointF(cx, y0 + 1), QPointF(cx, y1 - 1))
        p.drawEllipse(QPointF(cx, cy), r.width() * 0.16, r.width() * 0.16)
    elif key == "lake":
        for k in (0.3, 0.55, 0.8):
            yy = y0 + r.height() * k
            p.drawPolyline([QPointF(x0 + 1, yy), QPointF(x0 + r.width() * 0.3, yy - 2),
                            QPointF(x0 + r.width() * 0.55, yy + 1), QPointF(x1 - 1, yy - 1)])
    elif key == "lock":
        p.setBrush(Qt.NoBrush)
        p.drawArc(QRectF(cx - r.width() * 0.24, y0 + r.height() * 0.04, r.width() * 0.48, r.height() * 0.56),
                  0, 180 * 16)
        p.setPen(Qt.NoPen)
        p.setBrush(color)
        p.drawRoundedRect(QRectF(x0 + r.width() * 0.14, cy - r.height() * 0.02, r.width() * 0.72, r.height() * 0.54),
                          1.5, 1.5)
    else:  # trophy
        p.drawPolyline([QPointF(x0 + 2, y0 + 2), QPointF(x1 - 2, y0 + 2), QPointF(x1 - 4, cy),
                        QPointF(cx, cy + r.height() * 0.18), QPointF(x0 + 4, cy)])
        p.drawLine(QPointF(cx, cy + r.height() * 0.18), QPointF(cx, y1 - 3))
        p.drawLine(QPointF(cx - r.width() * 0.22, y1 - 2), QPointF(cx + r.width() * 0.22, y1 - 2))
    p.restore()


class AboutView(QWidget):
    W, H = 420, 420
    ACH_H = 650
    BTN_Y, BTN_H = 340, 32
    LINK_Y0, LINK_H, LINK_STEP = 152, 26, 30
    ACH_PAD = 18

    def __init__(self, mgr):
        super().__init__(None, Qt.FramelessWindowHint | Qt.WindowStaysOnTopHint | Qt.Tool |
                         Qt.WindowDoesNotAcceptFocus)
        self.mgr = mgr
        self.setAttribute(Qt.WA_TranslucentBackground, True)
        self.setAttribute(Qt.WA_ShowWithoutActivating, True)
        self.setFixedSize(self.W, self.H)
        self.setMouseTracking(True)
        self._hover = None
        self._copy_flash = False
        self._icon_pm = None
        self.page = "about"
        self._clear_armed = False
        self._clear_progress = 0.0
        self._clear_timer = None
        self._clear_gen = 0
        self._detail_id = None
        self._hover_tile = None
        self._hover_back = False
        self._detail_t = 1.0
        self._detail_timer = None
        self._detail_t0 = 0.0
        self._ring_factor = 1.0
        self._ring_timer = None
        self._ring_t0 = 0.0

    # ---------- page lifecycle & animations ----------
    def apply_page(self, page):
        self.page = "ach" if page == "ach" else "about"
        self._clear_armed = False
        self._clear_progress = 0.0
        self._clear_gen += 1
        self._stop_timer("_clear_timer")
        self._detail_id = None
        self._detail_t = 1.0
        self._stop_timer("_detail_timer")
        self._hover = None
        self._hover_tile = None
        self._hover_back = False
        h = self.ACH_H if self.page == "ach" else self.H
        self.setFixedSize(self.W, h)
        if self.page == "ach":
            self._play_ring()
        else:
            self._ring_factor = 1.0
            self._stop_timer("_ring_timer")
        self.update()

    def _stop_timer(self, name):
        t = getattr(self, name, None)
        if t is not None:
            t.stop()
            setattr(self, name, None)

    def _play_ring(self):
        if not animations_enabled():
            self._ring_factor = 1.0
            return
        self._ring_factor = 0.0
        self._ring_t0 = time.monotonic()
        t = self._ring_timer
        if t is None:
            t = QTimer(self)
            t.setInterval(16)
            t.timeout.connect(self._tick_ring)
            self._ring_timer = t
        t.start()

    def _tick_ring(self):
        pr = (time.monotonic() - self._ring_t0) / 0.85
        if pr >= 1.0:
            self._ring_factor = 1.0
            self._stop_timer("_ring_timer")
        else:
            self._ring_factor = ease_out_cubic(pr)
        self.update()

    def _open_detail(self, def_id):
        if not any(d["id"] == def_id for d in ACHIEVEMENT_DEFS):
            return
        self._detail_id = def_id
        self._hover_tile = None
        if animations_enabled():
            self._detail_t = 0.0
            self._detail_t0 = time.monotonic()
            t = self._detail_timer
            if t is None:
                t = QTimer(self)
                t.setInterval(16)
                t.timeout.connect(self._tick_detail)
                self._detail_timer = t
            t.start()
        else:
            self._detail_t = 1.0
        self.update()

    def _tick_detail(self):
        pr = (time.monotonic() - self._detail_t0) / 0.22
        if pr >= 1.0:
            self._detail_t = 1.0
            self._stop_timer("_detail_timer")
        else:
            self._detail_t = ease_out_cubic(pr)
        self.update()

    def _close_detail(self):
        if self._detail_id is None:
            return
        self._detail_id = None
        self._detail_t = 1.0
        self._stop_timer("_detail_timer")
        self.update()

    def dismiss_detail_if_open(self):
        if self.page == "ach" and self._detail_id is not None:
            self._close_detail()
            return True
        return False

    # ---------- geometry ----------
    def _trophy_rect(self):
        return QRectF(self.W - 20 - 28, 21, 28, 28)

    def _back_rect(self):
        return QRectF(8, 13, 36, 36)

    def _clear_stats_rect(self):
        h = self.height()
        if self.page == "ach":
            return QRectF(self.ACH_PAD, h - 40, self.W - self.ACH_PAD * 2, 28)
        return QRectF(20, h - 38, self.W - 40, 28)

    def _hero_rect(self):
        return QRectF(18, 56, 384, 96)

    def _detail_rect(self):
        return QRectF(18, 164, 384, 436)

    def _tile_rects(self):
        """[(tile QRectF, def)] in the same 3-column, 2-row-per-tier layout as macOS."""
        cw = (self.W - self.ACH_PAD * 2 - 16) / 3.0
        out = []
        for tier in range(3):
            defs = [d for d in ACHIEVEMENT_DEFS if d["tier"] == tier]
            top = 164 + tier * 148 + 22
            for i, d in enumerate(defs):
                col, row = i % 3, i // 3
                r = QRectF(self.ACH_PAD + col * (cw + 8), top + row * 62, cw, 56)
                out.append((r, d))
        return out

    def _clear_copy_flash(self):
        if self._copy_flash:
            self._copy_flash = False
            try:
                self.update()
            except Exception:
                pass

    # ---------- layout ----------
    def _button_rects(self):
        specs = about_button_specs(self.mgr.update_state)
        fm = QFontMetrics(ui_font(12, QFont.Weight.DemiBold))
        widths = [max(70, int(math.ceil(fm.horizontalAdvance(t))) + 28) for t, a, pr, en in specs]
        total = sum(widths) + 8 * max(0, len(specs) - 1)
        x = self.W - 20 - total
        out = []
        for (title, action, primary, enabled), w in zip(specs, widths):
            out.append((QRectF(x, self.BTN_Y, w, self.BTN_H), ("btn", action), title, primary, enabled))
            x += w + 8
        return out

    def _hit_regions(self):
        out = []
        if self.page == "ach":
            out.append((self._back_rect(), ("back", 0)))
            out.append((self._clear_stats_rect(), ("clear_stats", 0)))
            if self._detail_id is None:
                for r, d in self._tile_rects():
                    out.append((r, ("ach", d["id"])))
            return out
        for i in range(len(ABOUT_LINKS)):
            out.append((QRectF(20, self.LINK_Y0 + i * self.LINK_STEP, self.W - 40, self.LINK_H),
                        ("link", i)))
        for rect, hit, _title, _primary, enabled in self._button_rects():
            if enabled:
                out.append((rect, hit))
        out.append((self._trophy_rect(), ("trophy", 0)))
        return out

    # ---------- input ----------
    def _arm_clear_stats(self):
        self._clear_armed = True
        self._clear_progress = 0.0
        self._clear_gen += 1
        gen = self._clear_gen
        self._stop_timer("_clear_timer")
        if animations_enabled():
            self._clear_t0 = time.monotonic()
            t = QTimer(self)
            t.setInterval(16)
            t.timeout.connect(lambda: self._tick_clear_stats(gen))
            t.start()
            self._clear_timer = t
        else:
            QTimer.singleShot(3000, lambda: self._expire_clear_stats(gen))
        self.update()

    def _tick_clear_stats(self, gen):
        if gen != self._clear_gen or not self._clear_armed:
            self._stop_timer("_clear_timer")
            return
        pr = (time.monotonic() - self._clear_t0) / 3.0
        if pr >= 1.0:
            self._expire_clear_stats(gen)
            return
        self._clear_progress = pr
        self.update()

    def _expire_clear_stats(self, gen=None):
        if gen is not None and gen != self._clear_gen:
            return
        self._stop_timer("_clear_timer")
        if self._clear_armed:
            self._clear_armed = False
            self._clear_progress = 0.0
            self.update()

    def _disarm_clear_stats(self):
        self._clear_gen += 1
        self._stop_timer("_clear_timer")
        self._clear_armed = False
        self._clear_progress = 0.0
        self.update()

    def _activate(self, hit):
        kind, val = hit
        if kind == "link":
            open_url(ABOUT_LINKS[val]["url"])
        elif kind == "btn":
            self.mgr.about_action(val)
            if val == "copy_asset":
                self._copy_flash = True
                self.update()
                QTimer.singleShot(1600, self._clear_copy_flash)
        elif kind == "trophy":
            self.mgr.set_about_page("ach")
        elif kind == "ach":
            self._open_detail(val)
        elif kind == "back":
            if self.page == "ach" and self._detail_id is not None:
                self._close_detail()
            else:
                self._expire_clear_stats()
                self.mgr.set_about_page("about")
        elif kind == "clear_stats":
            if not self._clear_armed:
                self._arm_clear_stats()
            else:
                self._disarm_clear_stats()
                self.mgr.clear_achievements_stats()

    def mousePressEvent(self, e):
        if e.button() != Qt.LeftButton:
            return
        self.mgr._ui_press_guard = True
        pos = e.position()
        for rect, hit in self._hit_regions():
            if rect.contains(pos):
                self._activate(hit)
                e.accept()
                return
        e.accept()

    def mouseMoveEvent(self, e):
        pos = e.position()
        hit = None
        for rect, h in self._hit_regions():
            if rect.contains(pos):
                hit = h
                break
        self.setCursor(Qt.PointingHandCursor if hit else Qt.ArrowCursor)
        if hit != self._hover:
            self._hover = hit
            self.update()
        if self.page == "ach":
            hb = self._back_rect().contains(pos)
            if hb != self._hover_back:
                self._hover_back = hb
                self.update()
            ht = None
            if self._detail_id is None:
                for r, d in self._tile_rects():
                    if r.contains(pos):
                        ht = d["id"]
                        break
            if ht != self._hover_tile:
                self._hover_tile = ht
                self.update()
        e.accept()

    def leaveEvent(self, e):
        changed = False
        if self._hover is not None:
            self._hover = None
            changed = True
        if self._hover_tile is not None:
            self._hover_tile = None
            changed = True
        if self._hover_back:
            self._hover_back = False
            changed = True
        if changed:
            self.update()

    # ---------- paint: about page ----------
    def paintEvent(self, e):
        p = QPainter(self)
        p.setRenderHint(QPainter.Antialiasing, True)
        st = self.mgr.update_state
        W, H = self.W, self.height()

        def white(a=255):
            return QColor(255, 255, 255, a)

        green = QColor(52, 199, 89)
        amber = QColor(255, 214, 10)
        orange = QColor(255, 159, 10)
        pink = QColor(251, 114, 153)
        blue = QColor(10, 132, 255)
        colmap = {"white": white(235), "green": green, "amber": amber, "orange": orange}

        p.setPen(QPen(QColor(255, 255, 255, 22), 1))
        p.setBrush(QColor(33, 33, 33, 255))
        p.drawRoundedRect(QRectF(0.5, 0.5, W - 1, H - 1), 14, 14)
        if self.page == "ach":
            self._paint_ach_page(p, W, H)
            p.end()
            return

        def text(s, x, y, px, weight, color, width=None, align=Qt.AlignLeft):
            f = ui_font(px, weight)
            fm = QFontMetrics(f)
            p.setFont(f)
            p.setPen(color)
            if width is None:
                p.drawText(QRectF(x, y, 600, fm.height()), align | Qt.AlignVCenter, s)
            else:
                p.drawText(QRectF(x, y, width, fm.height()), align | Qt.AlignVCenter, s)
            return fm.horizontalAdvance(s), fm.height()

        # header
        try:
            if self._icon_pm is None:
                self._icon_pm = make_app_icon().pixmap(46, 46)
            if self._icon_pm is not None and not self._icon_pm.isNull():
                p.drawPixmap(QRectF(20, 16, 46, 46), self._icon_pm, QRectF(self._icon_pm.rect()))
        except Exception:
            pass
        text("屏幕绘制", 78, 18, 19, QFont.Weight.Bold, white())
        text("版本 %s（build %s）" % (APP_VERSION, APP_BUILD), 78, 46, 11, QFont.Weight.Medium, white(158))

        pf = ui_font(10, QFont.Weight.DemiBold)
        pfm = QFontMetrics(pf)
        ptxt = "MIT 开源"
        pw = pfm.horizontalAdvance(ptxt) + 20
        p.setPen(Qt.NoPen)
        p.setBrush(QColor(255, 255, 255, 18))
        p.drawRoundedRect(QRectF(W - 20 - 36 - pw, 26, pw, 22), 11, 11)
        p.setFont(pf)
        p.setPen(green)
        p.drawText(QRectF(W - 20 - 36 - pw, 26, pw, 22), Qt.AlignCenter, ptxt)
        # trophy entry (icon only)
        tr_ = self._trophy_rect()
        p.setBrush(QColor(255, 255, 255, 44 if self._hover == ("trophy", 0) else 18))
        p.drawRoundedRect(tr_, 8, 8)
        draw_ach_icon(p, tr_.adjusted(5, 5, -5, -5), "trophy", amber)

        p.setPen(QPen(QColor(255, 255, 255, 23), 1))
        p.drawLine(QPointF(20, 78.5), QPointF(W - 20, 78.5))

        # author block
        text("关于作者", 20, 88, 10, QFont.Weight.DemiBold, white(128))
        nw, _ = text("大伟鼓谱", 20, 104, 15, QFont.Weight.Bold, white())
        tf = ui_font(10, QFont.Weight.DemiBold)
        tfm = QFontMetrics(tf)
        ttxt = "B站 UP 主"
        tw = tfm.horizontalAdvance(ttxt) + 16
        tx = 20 + nw + 10
        p.setPen(Qt.NoPen)
        p.setBrush(QColor(251, 114, 153, 46))
        p.drawRoundedRect(QRectF(tx, 109, tw, 18), 9, 9)
        p.setFont(tf)
        p.setPen(pink)
        p.drawText(QRectF(tx, 109, tw, 18), Qt.AlignCenter, ttxt)
        text("鼓谱 · 教学 · 伴奏，持续更新", 20, 130, 11, QFont.Weight.Normal, white(163))

        # author links
        for i, item in enumerate(ABOUT_LINKS):
            y = self.LINK_Y0 + i * self.LINK_STEP
            r = QRectF(20, y, W - 40, self.LINK_H)
            hovered = self._hover == ("link", i)
            p.setPen(QPen(QColor(255, 255, 255, 16), 1))
            p.setBrush(QColor(255, 255, 255, 40 if hovered else 15))
            p.drawRoundedRect(r.adjusted(0.5, 0.5, -0.5, -0.5), 7, 7)
            lf = ui_font(12, QFont.Weight.Medium)
            p.setFont(lf)
            p.setPen(white(240))
            p.drawText(QRectF(32, y, 130, self.LINK_H), Qt.AlignLeft | Qt.AlignVCenter, item["label"])
            uf = ui_font(11, QFont.Weight.Normal)
            ufm = QFontMetrics(uf)
            url = item["display"]
            uw = ufm.horizontalAdvance(url)
            right = W - 20 - 26
            p.setFont(uf)
            p.setPen(white(135))
            p.drawText(QRectF(right - uw, y, uw + 2, self.LINK_H), Qt.AlignLeft | Qt.AlignVCenter, url)
            af = ui_font(12, QFont.Weight.DemiBold)
            p.setFont(af)
            p.setPen(pink if item.get("tint") == "pink" else blue)
            p.drawText(QRectF(W - 20 - 20, y, 18, self.LINK_H), Qt.AlignCenter, "↗")

        p.setPen(QPen(QColor(255, 255, 255, 23), 1))
        p.drawLine(QPointF(20, 250.5), QPointF(W - 20, 250.5))
        text("版本更新", 20, 258, 10, QFont.Weight.DemiBold, white(128))

        title, ckey, sub, prog = about_status_info(st)
        text(title, 20, 277, 14, QFont.Weight.Bold, colmap.get(ckey, white(235)))
        sf = ui_font(11, QFont.Weight.Normal)
        sfm = QFontMetrics(sf)
        sub_el = sfm.elidedText(sub, Qt.TextElideMode.ElideRight, W - 40)
        p.setFont(sf)
        p.setPen(white(150))
        p.drawText(QRectF(20, 301, W - 40, 17), Qt.AlignLeft | Qt.AlignVCenter, sub_el)
        if prog is not None:
            pr = max(0.0, min(1.0, float(prog)))
            p.setPen(Qt.NoPen)
            p.setBrush(QColor(255, 255, 255, 32))
            p.drawRoundedRect(QRectF(20, 322, W - 40, 6), 3, 3)
            if pr > 0.001:
                p.setBrush(green if pr >= 1.0 else blue)
                p.drawRoundedRect(QRectF(20, 322, max(6.0, (W - 40) * pr), 6), 3, 3)

        # buttons
        bf = ui_font(12, QFont.Weight.DemiBold)
        for rect, hit, btitle, primary, enabled in self._button_rects():
            hovered = self._hover == hit and enabled
            if not enabled:
                bg = QColor(255, 255, 255, 14)
                fg = white(82)
                pen = Qt.NoPen
            elif primary:
                bg = QColor(10, 132, 255, 240 if hovered else 255)
                fg = white(255)
                pen = Qt.NoPen
            else:
                bg = QColor(255, 255, 255, 42 if hovered else 26)
                fg = white(238)
                pen = QPen(QColor(255, 255, 255, 24), 1)
            p.setPen(pen)
            p.setBrush(bg)
            p.drawRoundedRect(rect.adjusted(0.5, 0.5, -0.5, -0.5), 8, 8)
            p.setFont(bf)
            p.setPen(fg)
            shown_title = "已复制" if hit[1] == "copy_asset" and self._copy_flash else btitle
            p.drawText(rect, Qt.AlignCenter, shown_title)

        # footer
        ff = ui_font(10, QFont.Weight.Normal)
        p.setFont(ff)
        p.setPen(white(108))
        p.drawText(QRectF(20, 390, W - 40, 16), Qt.AlignCenter, "免费开源 · 标注与偏好只保存在本机")
        p.end()

    # ---------- paint: achievements page ----------
    def _ach_text(self, p, s, rect, px, weight, color, align=Qt.AlignLeft | Qt.AlignVCenter):
        f = ui_font(px, weight)
        p.setFont(f)
        p.setPen(color)
        p.drawText(QRectF(rect), align, s)
        return QFontMetrics(f).horizontalAdvance(s)

    def _ach_elided(self, p, s, x, y, w, h, px, weight, color):
        f = ui_font(px, weight)
        fm = QFontMetrics(f)
        p.setFont(f)
        p.setPen(color)
        p.drawText(QRectF(x, y, w, h), Qt.AlignLeft | Qt.AlignVCenter,
                   fm.elidedText(s, Qt.TextElideMode.ElideRight, int(max(1, w))))

    def _paint_ach_page(self, p, W, H):
        mgr = self.mgr
        stats = mgr.stats or _empty_stats()
        unlocked = set(stats.get("unlocked") or [])
        total = len(ACHIEVEMENT_DEFS)
        n_unlocked = sum(1 for d in ACHIEVEMENT_DEFS if d["id"] in unlocked)
        frac = (n_unlocked / float(total)) if total else 0.0
        gold = tier_style(2)

        # ---- Header: back button, title, count pill ----
        br = self._back_rect()
        p.setPen(Qt.NoPen)
        p.setBrush(QColor(17, 18, 20, 230 if self._hover_back else 140))
        p.drawRoundedRect(br, 10, 10)
        if self._hover_back:
            p.setBrush(Qt.NoBrush)
            p.setPen(QPen(QColor(255, 255, 255, 28), 1.0))
            p.drawRoundedRect(br.adjusted(0.5, 0.5, -0.5, -0.5), 9.5, 9.5)
        p.setBrush(Qt.NoBrush)
        p.setPen(QPen(QColor(240, 240, 240), 1.8, Qt.SolidLine, Qt.RoundCap, Qt.RoundJoin))
        p.drawPolyline([QPointF(br.x() + 21, br.y() + 11), QPointF(br.x() + 13, br.center().y()),
                        QPointF(br.x() + 21, br.y() + br.height() - 11)])
        self._ach_text(p, "成就", QRectF(54, 15, 120, 26), 19, QFont.Weight.Bold, QColor(255, 255, 255))
        pill = QRectF(W - self.ACH_PAD - 62, 20, 62, 22)
        p.setPen(Qt.NoPen)
        p.setBrush(QColor(255, 255, 255, 18))
        p.drawRoundedRect(pill, 11, 11)
        self._ach_text(p, "%d / %d" % (n_unlocked, total), pill, 11.5, QFont.Weight.DemiBold,
                       QColor(210, 210, 210), Qt.AlignCenter)

        # ---- Hero card ----
        hero = self._hero_rect()
        g = QLinearGradient(hero.topLeft(), hero.bottomLeft())
        g.setColorAt(0.0, QColor(40, 42, 48))
        g.setColorAt(1.0, QColor(24, 26, 30))
        p.setPen(QPen(QColor(255, 255, 255, 23), 1.0))
        p.setBrush(g)
        p.drawRoundedRect(hero, 14, 14)
        clip = QPainterPath()
        clip.addRoundedRect(hero, 14, 14)
        p.save()
        p.setClipPath(clip)
        p.setPen(Qt.NoPen)
        p.setBrush(_c(gold["accent"], 18))
        p.drawEllipse(QRectF(hero.x() - 40, hero.y() - 50, 170, 170))
        p.restore()

        # Completion ring
        rcx, rcy = hero.x() + 58, hero.center().y()
        rr = 30.0
        p.setBrush(Qt.NoBrush)
        p.setPen(QPen(QColor(255, 255, 255, 20), 6.5))
        p.drawEllipse(QPointF(rcx, rcy), rr, rr)
        shown = frac * self._ring_factor
        if shown > 0.002:
            pen = QPen(_c(gold["accent"]), 6.5, Qt.SolidLine, Qt.RoundCap)
            p.setPen(pen)
            p.drawArc(QRectF(rcx - rr, rcy - rr, rr * 2, rr * 2), 90 * 16, -int(round(360 * 16 * shown)))
        self._ach_text(p, "%d%%" % int(round(frac * 100)), QRectF(rcx - 28, rcy - 17, 56, 17), 15,
                       QFont.Weight.Bold, QColor(255, 255, 255), Qt.AlignCenter)
        self._ach_text(p, "完成度", QRectF(rcx - 26, rcy + 1, 52, 13), 8.5, QFont.Weight.Normal,
                       QColor(128, 128, 128), Qt.AlignCenter)

        lx = hero.x() + 106
        self._ach_text(p, achievement_level_title(n_unlocked, total), QRectF(lx, hero.y() + 11, hero.right() - lx - 10, 24),
                       16, QFont.Weight.Bold, QColor(255, 255, 255))
        self._ach_text(p, "已解锁 %d / %d 项" % (n_unlocked, total), QRectF(lx, hero.y() + 35, 200, 16),
                       10.5, QFont.Weight.Medium, QColor(153, 153, 153))
        values = [format_stat_length(float(stats.get("length_mm", 0.0))),
                  format_stat_area(float(stats.get("area_mm2", 0.0))),
                  str(int(stats.get("stroke_count", 0))),
                  str(int(stats.get("export_count", 0)))]
        labels = ["总长度", "总面积", "标注数", "导出"]
        col_w = (hero.right() - 14 - lx) / 4.0
        for i in range(4):
            cx0 = lx + i * col_w
            px = 12.5
            f_val = ui_font(px, QFont.Weight.DemiBold)
            while px > 9.0 and QFontMetrics(f_val).horizontalAdvance(values[i]) > col_w - 3:
                px -= 1.5
                f_val = ui_font(px, QFont.Weight.DemiBold)
            self._ach_elided(p, values[i], cx0, hero.y() + 57, col_w - 2, 16, px, QFont.Weight.DemiBold,
                             QColor(242, 242, 242))
            self._ach_text(p, labels[i], QRectF(cx0, hero.y() + 75, col_w - 2, 12), 8.5, QFont.Weight.Normal,
                           QColor(117, 117, 117))

        # ---- Body: tier shelves or detail sheet ----
        sel_def = None
        if self._detail_id is not None:
            for d in ACHIEVEMENT_DEFS:
                if d["id"] == self._detail_id:
                    sel_def = d
                    break
        if sel_def is not None:
            self._paint_ach_detail(p, sel_def, stats, self._detail_id in unlocked)
        else:
            self._paint_ach_sections(p, W, stats, unlocked)

        # ---- Footer: clear stats with 3 s countdown confirm ----
        cr = self._clear_stats_rect()
        if self._clear_armed:
            p.setPen(QPen(_c(PANEL_DANGER, 128), 1.0))
            p.setBrush(_c(PANEL_DANGER, 46))
            p.drawRoundedRect(cr.adjusted(0.5, 0.5, -0.5, -0.5), 9, 9)
            self._ach_text(p, "再点一次清空成就与统计数据",
                           QRectF(cr.x(), cr.y(), cr.width(), cr.height() - 4), 11.5, QFont.Weight.DemiBold,
                           _c(PANEL_DANGER), Qt.AlignCenter)
            track = QRectF(cr.x() + 10, cr.bottom() - 6.5, cr.width() - 20, 2.5)
            p.setPen(Qt.NoPen)
            p.setBrush(_c(PANEL_DANGER, 51))
            p.drawRoundedRect(track, 1.25, 1.25)
            remain = max(0.0, 1.0 - self._clear_progress)
            if remain > 0.002:
                p.setBrush(_c(PANEL_DANGER, 242))
                p.drawRoundedRect(QRectF(track.x(), track.y(), max(2.0, track.width() * remain), 2.5), 1.25, 1.25)
        else:
            p.setPen(Qt.NoPen)
            p.setBrush(QColor(255, 255, 255, 10))
            p.drawRoundedRect(cr, 9, 9)
            self._ach_text(p, "清空成就与统计数据", cr, 10.5, QFont.Weight.Normal,
                           QColor(107, 107, 107), Qt.AlignCenter)

    def _paint_ach_sections(self, p, W, stats, unlocked):
        for tier in range(3):
            st = tier_style(tier)
            defs = [d for d in ACHIEVEMENT_DEFS if d["tier"] == tier]
            sY = 164 + tier * 148
            tu = sum(1 for d in defs if d["id"] in unlocked)
            p.setPen(Qt.NoPen)
            p.setBrush(QColor(st["accent"]))
            p.drawRoundedRect(QRectF(self.ACH_PAD, sY + 5, 8, 8), 2.5, 2.5)
            tw = self._ach_text(p, ACHIEVEMENT_TIER_TITLES[tier], QRectF(self.ACH_PAD + 14, sY, 90, 18),
                                12, QFont.Weight.DemiBold, QColor(240, 240, 240))
            self._ach_text(p, ACHIEVEMENT_TIER_SUBTITLES[tier],
                           QRectF(self.ACH_PAD + 14 + tw + 8, sY + 1, 180, 16), 9.5, QFont.Weight.Normal,
                           QColor(107, 107, 107))
            count_str = "%d/%d" % (tu, len(defs))
            cf = ui_font(10, QFont.Weight.Medium)
            cw = QFontMetrics(cf).horizontalAdvance(count_str)
            self._ach_text(p, count_str, QRectF(W - self.ACH_PAD - cw, sY, cw + 2, 18), 10,
                           QFont.Weight.Medium, QColor(140, 140, 140))
            bar = QRectF(W - self.ACH_PAD - cw - 8 - 46, sY + 7, 46, 3)
            p.setPen(Qt.NoPen)
            p.setBrush(QColor(255, 255, 255, 20))
            p.drawRoundedRect(bar, 1.5, 1.5)
            if tu > 0:
                p.setBrush(_c(st["accent"], 230))
                p.drawRoundedRect(QRectF(bar.x(), bar.y(), max(3.0, bar.width() * tu / float(len(defs))), 3), 1.5, 1.5)
            for r, d in self._tile_rects():
                if d["tier"] == tier:
                    self._paint_ach_tile(p, r, d, stats, d["id"] in unlocked, tier, self._hover_tile == d["id"])

    def _paint_ach_tile(self, p, r, d, stats, unlocked, tier, hovered):
        st = tier_style(tier)
        rr = r.adjusted(0.5, 0.5, -0.5, -0.5)
        if unlocked:
            g = QLinearGradient(r.topLeft(), r.bottomLeft())
            g.setColorAt(0.0, _c(st["accent"], 66 if hovered else 46))
            g.setColorAt(1.0, _c(st["dark"], 43 if hovered else 26))
            p.setPen(QPen(_c(st["accent"], 230 if hovered else 133), 1.0))
            p.setBrush(g)
            p.drawRoundedRect(rr, 11, 11)
        else:
            p.setPen(QPen(QColor(255, 255, 255, 54 if hovered else 19), 1.0))
            p.setBrush(QColor(255, 255, 255, 24 if hovered else 11))
            p.drawRoundedRect(rr, 11, 11)
        medal = QRectF(r.x() + 7, r.y() + 8, 28, 28)
        draw_ach_medal(p, medal, tier, d["icon"], unlocked)
        if not unlocked:
            draw_ach_lock_badge(p, medal)
        tx = medal.x() + medal.width() + 6
        tw = max(20.0, r.right() - 7 - tx)
        self._ach_elided(p, d["name"], tx, r.y() + 5, tw, 16, 10, QFont.Weight.DemiBold,
                         QColor(247, 247, 247) if unlocked else QColor(173, 173, 173))
        frac, caption = achievement_progress(d, stats)
        if unlocked:
            line = d.get("eq") or "已解锁"
        else:
            line = caption
        small_f = ui_font(8.5)
        sfm = QFontMetrics(small_f)
        if sfm.horizontalAdvance(line) > tw:
            line = "已解锁" if unlocked else ("已完成 " + achievement_percent_text(frac))
        if sfm.horizontalAdvance(line) > tw:
            line = "已完成 " + achievement_percent_text(frac)
        p.setFont(small_f)
        p.setPen(_c(st["accent"], 242) if unlocked else QColor(128, 128, 128))
        p.drawText(QRectF(tx, r.y() + 21, tw, 13), Qt.AlignLeft | Qt.AlignVCenter,
                   sfm.elidedText(line, Qt.TextElideMode.ElideRight, int(max(1, tw))))
        bar = QRectF(tx, r.bottom() - 12, tw, 3)
        p.setPen(Qt.NoPen)
        if unlocked:
            p.setBrush(_c(st["dark"], 90))
        else:
            p.setBrush(QColor(255, 255, 255, 20))
        p.drawRoundedRect(bar, 1.5, 1.5)
        f = 1.0 if unlocked else frac
        if f > 0.004:
            p.setBrush(_c(st["accent"], 255 if unlocked else 158))
            p.drawRoundedRect(QRectF(bar.x(), bar.y(), max(3.0, bar.width() * min(1.0, f)), 3), 1.5, 1.5)

    def _paint_ach_detail(self, p, d, stats, unlocked):
        area = self._detail_rect()
        st = tier_style(d["tier"])
        p.save()
        if self._detail_t < 0.999:
            p.setOpacity(max(0.0, self._detail_t))
            p.translate(0, (1.0 - self._detail_t) * 12.0)
        g = QLinearGradient(area.topLeft(), area.bottomLeft())
        g.setColorAt(0.0, QColor(38, 40, 46))
        g.setColorAt(1.0, QColor(25, 27, 31))
        p.setPen(QPen(_c(st["accent"], 107 if unlocked else 56), 1.0))
        p.setBrush(g)
        p.drawRoundedRect(area.adjusted(0.5, 0.5, -0.5, -0.5), 14, 14)

        # Tier chip (left) and status chip (right)
        chip_f = ui_font(10, QFont.Weight.DemiBold)
        cfm = QFontMetrics(chip_f)
        tier_text = ACHIEVEMENT_TIER_TITLES[d["tier"]]
        cw = cfm.horizontalAdvance(tier_text) + 20
        chip = QRectF(area.x() + 16, area.y() + 16, cw, 22)
        p.setPen(Qt.NoPen)
        p.setBrush(_c(st["accent"], 41))
        p.drawRoundedRect(chip, 11, 11)
        self._ach_text(p, tier_text, chip, 10, QFont.Weight.DemiBold, _c(st["accent"]), Qt.AlignCenter)
        status_text = "已解锁" if unlocked else "未解锁"
        status_col = QColor(97, 219, 140) if unlocked else QColor(133, 133, 133)
        sw = cfm.horizontalAdvance(status_text) + 20
        schip = QRectF(area.right() - 16 - sw, area.y() + 16, sw, 22)
        p.setBrush(_c("#61DB8C", 41) if unlocked else QColor(255, 255, 255, 23))
        p.setPen(Qt.NoPen)
        p.drawRoundedRect(schip, 11, 11)
        self._ach_text(p, status_text, schip, 10, QFont.Weight.DemiBold, status_col, Qt.AlignCenter)

        # Big medal with halo
        cx = area.center().x()
        medal = QRectF(cx - 46, area.y() + 40, 92, 92)
        p.setPen(Qt.NoPen)
        p.setBrush(_c(st["accent"], 36 if unlocked else 14))
        p.drawEllipse(medal.adjusted(-18, -18, 18, 18))
        p.setBrush(_c(st["accent"], 20 if unlocked else 8))
        p.drawEllipse(medal.adjusted(-32, -32, 32, 32))
        draw_ach_medal(p, medal, d["tier"], d["icon"], unlocked)
        if not unlocked:
            lr = QRectF(medal.right() - 26, medal.bottom() - 26, 24, 24)
            p.setPen(QPen(QColor(255, 255, 255, 66), 1.0))
            p.setBrush(QColor(17, 18, 20))
            p.drawEllipse(lr)
            draw_ach_icon(p, lr.adjusted(6.5, 6.5, -6.5, -6.5), "lock", QColor(219, 219, 219))

        # Name, condition, equivalent
        name_y = area.y() + 152
        p.setPen(QColor(247, 247, 247))
        nf = ui_font(20, QFont.Weight.Bold)
        nfm = QFontMetrics(nf)
        p.setFont(nf)
        p.drawText(QRectF(area.x() + 20, name_y, area.width() - 40, 26), Qt.AlignCenter,
                   nfm.elidedText(d["name"], Qt.TextElideMode.ElideRight, int(area.width() - 40)))
        self._ach_text(p, d["detail"], QRectF(area.x() + 20, name_y + 32, area.width() - 40, 18), 12.5,
                       QFont.Weight.Normal, QColor(168, 168, 168), Qt.AlignCenter)
        if d.get("eq"):
            self._ach_text(p, "相当于 " + d["eq"], QRectF(area.x() + 20, name_y + 56, area.width() - 40, 18),
                           11.5, QFont.Weight.Medium, _c(st["accent"], 242 if unlocked else 184), Qt.AlignCenter)

        # Progress card
        frac, caption = achievement_progress(d, stats)
        pct = achievement_percent_text(frac)
        pr = QRectF(area.x() + 20, area.y() + 252, area.width() - 40, 68)
        p.setPen(QPen(QColor(255, 255, 255, 18), 1.0))
        p.setBrush(QColor(255, 255, 255, 11))
        p.drawRoundedRect(pr.adjusted(0.5, 0.5, -0.5, -0.5), 12, 12)
        self._ach_text(p, "当前进度", QRectF(pr.x() + 14, pr.y() + 9, 100, 16), 10, QFont.Weight.Medium,
                       QColor(128, 128, 128))
        num_f = ui_font(11.5, QFont.Weight.DemiBold)
        nfm = QFontMetrics(num_f)
        num_text = ("已达成 · " + pct) if unlocked else (caption.replace("/", " / ") + " · " + pct)
        if nfm.horizontalAdvance(num_text) > pr.width() - 90:
            num_text = ("已达成 · " + pct) if unlocked else pct
        if nfm.horizontalAdvance(num_text) > pr.width() - 90:
            num_text = pct
        nw = nfm.horizontalAdvance(num_text)
        self._ach_text(p, num_text, QRectF(pr.right() - 14 - nw, pr.y() + 8, nw + 2, 18), 11.5,
                       QFont.Weight.DemiBold, QColor(235, 235, 235))
        pbar = QRectF(pr.x() + 14, pr.bottom() - 24, pr.width() - 28, 6)
        p.setPen(Qt.NoPen)
        p.setBrush(QColor(255, 255, 255, 20))
        p.drawRoundedRect(pbar, 3, 3)
        pf = 1.0 if unlocked else frac
        if pf > 0.003:
            p.setBrush(_c(st["accent"]))
            p.drawRoundedRect(QRectF(pbar.x(), pbar.y(), max(6.0, pbar.width() * min(1.0, pf)), 6), 3, 3)

        self._ach_text(p, "统计从第一笔开始，只增不减；撤销、重做、清空都不会回退。",
                       QRectF(area.x() + 16, pr.bottom() + 16, area.width() - 32, 16), 9.5, QFont.Weight.Normal,
                       QColor(97, 97, 97), Qt.AlignCenter)
        self._ach_text(p, "点左上角箭头返回全部成就",
                       QRectF(area.x() + 16, area.bottom() - 28, area.width() - 32, 16), 9.5, QFont.Weight.Normal,
                       QColor(77, 77, 77), Qt.AlignCenter)
        p.restore()


class AchievementCard(QWidget):
    W, H = 392, 78

    def __init__(self):
        super().__init__(None, Qt.FramelessWindowHint | Qt.WindowStaysOnTopHint | Qt.Tool |
                         Qt.WindowDoesNotAcceptFocus)
        self.setAttribute(Qt.WA_TranslucentBackground, True)
        self.setAttribute(Qt.WA_ShowWithoutActivating, True)
        self.setAttribute(Qt.WA_TransparentForMouseEvents, True)
        self.setFixedSize(self.W, self.H)
        self.icon = "trophy"
        self.title = ""
        self.subtitle = ""
        self.tier = 2

    def configure(self, icon, title, subtitle, tier=2):
        self.icon = icon
        self.title = title
        self.subtitle = subtitle
        self.tier = max(0, min(2, int(tier)))
        self.update()

    def paintEvent(self, e):
        p = QPainter(self)
        p.setRenderHint(QPainter.Antialiasing, True)
        st = tier_style(self.tier)
        card = QRectF(self.rect()).adjusted(0.5, 0.5, -0.5, -0.5)
        g = QLinearGradient(card.topLeft(), card.bottomLeft())
        g.setColorAt(0.0, QColor(37, 39, 45, 251))
        g.setColorAt(1.0, QColor(22, 23, 28, 251))
        p.setPen(QPen(_c(st["accent"], 107), 1.0))
        p.setBrush(g)
        p.drawRoundedRect(card, 15, 15)
        clip = QPainterPath()
        clip.addRoundedRect(card, 15, 15)
        p.save()
        p.setClipPath(clip)
        p.setPen(Qt.NoPen)
        p.setBrush(_c(st["accent"], 26))
        p.drawEllipse(QRectF(-34, -26, 130, 130))
        p.restore()
        medal = QRectF(16, (self.H - 46) / 2.0, 46, 46)
        p.setPen(Qt.NoPen)
        p.setBrush(_c(st["accent"], 41))
        p.drawEllipse(medal.adjusted(-7, -7, 7, 7))
        draw_ach_medal(p, medal, self.tier, self.icon, True)
        x = medal.right() + 14
        w = self.W - x - 14
        self._c_text(p, "成就解锁", QRectF(x, 9, w, 14), 9.5, QFont.Weight.DemiBold, _c(st["accent"]))
        self._c_elide(p, self.title, QRectF(x, 23, w, 21), 15, QFont.Weight.Bold, QColor(247, 247, 247))
        self._c_elide(p, self.subtitle, QRectF(x, 47, w, 17), 11, QFont.Weight.Normal, QColor(158, 158, 158))
        p.end()

    def _c_text(self, p, s, rect, px, weight, color):
        f = ui_font(px, weight)
        p.setFont(f)
        p.setPen(color)
        p.drawText(rect, Qt.AlignLeft | Qt.AlignVCenter, s)

    def _c_elide(self, p, s, rect, px, weight, color):
        f = ui_font(px, weight)
        p.setFont(f)
        p.setPen(color)
        p.drawText(rect, Qt.AlignLeft | Qt.AlignVCenter,
                   QFontMetrics(f).elidedText(s, Qt.TextElideMode.ElideRight, int(max(1, rect.width()))))


class WelcomeCard(QWidget):
    W, H = 420, 196

    def __init__(self):
        super().__init__(None, Qt.FramelessWindowHint | Qt.WindowStaysOnTopHint | Qt.Tool |
                         Qt.WindowDoesNotAcceptFocus)
        self.setAttribute(Qt.WA_TranslucentBackground, True)
        self.setAttribute(Qt.WA_ShowWithoutActivating, True)
        self.setFixedSize(self.W, self.H)
        self.backfilled = 0
        self.on_ok = None

    def configure(self, backfilled):
        self.backfilled = int(backfilled or 0)
        self.update()

    def _ok_rect(self):
        return QRectF(self.W - 20 - 80, self.H - 18 - 32, 80, 32)

    def mousePressEvent(self, e):
        if e.button() == Qt.LeftButton and self._ok_rect().contains(e.position()):
            if self.on_ok is not None:
                self.on_ok()
            e.accept()
            return
        e.accept()

    def paintEvent(self, e):
        p = QPainter(self)
        p.setRenderHint(QPainter.Antialiasing, True)
        gold = tier_style(2)
        card = QRectF(self.rect()).adjusted(0.5, 0.5, -0.5, -0.5)
        g = QLinearGradient(card.topLeft(), card.bottomLeft())
        g.setColorAt(0.0, QColor(37, 39, 45, 252))
        g.setColorAt(1.0, QColor(22, 23, 28, 252))
        p.setPen(QPen(_c(gold["accent"], 87), 1.0))
        p.setBrush(g)
        p.drawRoundedRect(card, 18, 18)
        clip = QPainterPath()
        clip.addRoundedRect(card, 18, 18)
        p.save()
        p.setClipPath(clip)
        p.setPen(Qt.NoPen)
        p.setBrush(_c(gold["accent"], 23))
        p.drawEllipse(QRectF(-40, -50, 190, 190))
        p.restore()
        medal = QRectF(24, 24, 52, 52)
        p.setPen(Qt.NoPen)
        p.setBrush(_c(gold["accent"], 38))
        p.drawEllipse(medal.adjusted(-8, -8, 8, 8))
        draw_ach_medal(p, medal, 2, "trophy", True)
        p.setFont(ui_font(20, QFont.Weight.Bold))
        p.setPen(QColor(255, 255, 255))
        p.drawText(QRectF(96, 18, 200, 28), Qt.AlignLeft | Qt.AlignVCenter, "成就")
        lines = ["这里会记下你画了多长、涂了多大。从第一笔开始算。", "奖杯里能看到全部。"]
        if self.backfilled > 0:
            lines.append("已把先前的 %d 条标注补进统计。" % self.backfilled)
        for i, line in enumerate(lines):
            f = ui_font(12 if i == 0 else 11, QFont.Weight.Normal)
            p.setFont(f)
            p.setPen(QColor(209, 209, 209) if i == 0 else QColor(148, 148, 148))
            fm = QFontMetrics(f)
            p.drawText(QRectF(96, 52 + i * 20, self.W - 120, 18), Qt.AlignLeft | Qt.AlignVCenter,
                       fm.elidedText(line, Qt.TextElideMode.ElideRight, self.W - 120))
        ok = self._ok_rect()
        p.setPen(Qt.NoPen)
        p.setBrush(QColor(10, 132, 255))
        p.drawRoundedRect(ok, 9, 9)
        p.setFont(ui_font(13, QFont.Weight.DemiBold))
        p.setPen(QColor(255, 255, 255))
        p.drawText(ok, Qt.AlignCenter, "好")
        p.end()


class Toast(QWidget):
    def __init__(self):
        super().__init__(None, Qt.FramelessWindowHint | Qt.WindowStaysOnTopHint | Qt.Tool |
                         Qt.WindowDoesNotAcceptFocus)
        self.setAttribute(Qt.WA_TranslucentBackground, True)
        self.setAttribute(Qt.WA_ShowWithoutActivating, True)
        self.setAttribute(Qt.WA_TransparentForMouseEvents, True)
        self._text = ""
        self._font = ui_font(12, QFont.Weight.Medium)
        self.setFixedSize(120, 34)

    def set_text(self, s):
        self._text = s
        tw = QFontMetrics(self._font).horizontalAdvance(s)
        self.setFixedSize(min(520, int(tw) + 30), 34)
        self.update()

    def paintEvent(self, e):
        p = QPainter(self)
        p.setRenderHint(QPainter.Antialiasing, True)
        r = QRectF(self.rect()).adjusted(0.5, 0.5, -0.5, -0.5)
        p.setPen(QPen(QColor(255, 255, 255, 36), 1))
        p.setBrush(QColor(30, 33, 38, 248))
        p.drawRoundedRect(r, 10, 10)
        p.setFont(self._font)
        p.setPen(QColor(240, 240, 240))
        p.drawText(self.rect(), Qt.AlignCenter, self._text)
        p.end()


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

class UpdateBridge(QObject):
    checked = Signal(object)
    downloaded = Signal(object)
    install_stage = Signal(object)
    install_done = Signal(object)


def normalize_object(o):
    if not isinstance(o, dict):
        return None
    tool = o.get("tool")
    if tool not in DRAWABLE_TOOLS:
        return None
    music_key = None
    if tool == "music":
        mk = o.get("music")
        if not isinstance(mk, str) or mk not in MUSIC_KEYS:
            mk = "quarter"
        music_key = mk
    pts = o.get("pts")
    if not isinstance(pts, list):
        return None
    need = 2 if (tool != "music" or music_key == "staff") else 1
    if len(pts) < need:
        return None
    try:
        clean_pts = [(float(p[0]), float(p[1])) for p in pts]
    except Exception:
        return None
    if tool == "music" and music_key != "staff":
        clean_pts = clean_pts[:1]
    try:
        width = float(o.get("width", 3.0))
        angle = float(o.get("angle", 0.0))
    except Exception:
        width, angle = 3.0, 0.0
    g = o.get("group")
    group = int(g) if isinstance(g, (int, float)) and not isinstance(g, bool) else None
    res = {"tool": tool, "pts": clean_pts, "color": str(o.get("color", PALETTE[0])),
           "width": width, "angle": angle, "raw": bool(o.get("raw", False)), "group": group}
    if tool == "music":
        res["music"] = music_key
    return res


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
        self.eraser_base_size = 25.0
        self.space_pass_shortcut = True
        self.esc_shortcut = True
        self.temp_passing = False
        self._space_prev = False
        self._esc_prev = False
        self.laser_life = 0.9
        self.panel_opacity = 1.0
        self.history_days_index = 2

        self.objects = []
        self.undo_stack = []
        self.redo_stack = []
        self.current = None
        self.selected_indices = set()
        self.clipboard_objects = []
        self.clipboard_step = 0
        self.next_group_id = 1
        self.music_symbol = "quarter"
        self.laser_strokes = []
        self.erasing = False
        self.eraser_pos = None
        self.eraser_diameter = 25.0
        self.eraser_radius = 12.5
        self._erase_session = False
        self._erase_undo_pushed = False
        self._last_erase_pos = (0.0, 0.0)
        self._last_erase_time = 0.0

        self.history = []
        self.stats = _empty_stats()
        self._backfilled_stroke_count = 0
        self.ach_welcome_shown = False
        self.about_page = "about"
        self._ach_queue = []
        self._ach_card = None
        self._ach_card_visible = False
        self._ach_last_hidden = None
        self._ach_retry_pending = False
        self._welcome = None
        self._welcome_visible = False
        self._toast = None
        self._toast_seq = 0
        self._ball_pos = None
        self.panel_visible = False
        self.palette_visible = False
        self.history_visible = False
        self.about_visible = False
        self.update_state = {"kind": "idle"}
        self._dl_started_at = None
        self._dl_samples = []
        self._wait_shown_at = None
        self._wait_index = 0
        self._last_wait_eval = 0.0
        self.wait_lines = [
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
        self.update_badge = None
        self._checking_updates = False
        self._check_seq = 0
        self._dl_thread = None
        self._dl_cancel = None
        self._dl_progress = None
        self._install_thread = None
        self._install_seq = 0
        self._restarting_for_update = False
        self._bridge = UpdateBridge()
        self._bridge.checked.connect(self._on_update_checked)
        self._bridge.downloaded.connect(self._on_update_downloaded)
        self._bridge.install_stage.connect(self._on_install_stage)
        self._bridge.install_done.connect(self._on_install_done)
        self._f8_prev = False
        self._lb_prev = False
        self._rb_prev = False
        self._ui_press_guard = False
        self._laser_cursor_cache = None
        self._pencil_cursor_cache = None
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
        for _o in self.objects:
            _g = _o.get("group")
            if isinstance(_g, int) and _g >= self.next_group_id:
                self.next_group_id = _g + 1
        self._load_history()
        self._load_stats()

        self.overlays = [Overlay(self, s) for s in app.screens()]
        self.ball = Ball(self)
        self.panel = Panel(self)
        self.palette = Palette(self)
        self.music_palette = MusicPalette(self)
        self.music_palette_visible = False
        self.history_view = HistoryView(self)
        self.about_view = AboutView(self)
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
            self.abort_active_gestures()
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
        if self.panel_visible:
            self.align_panel()
        elif self.music_palette_visible:
            self.align_music_palette()

    # ---------- dynamic tool color / width ----------
    @property
    def style_key(self):
        if self.tool == "highlighter":
            return "highlighter"
        if self.tool == "pen":
            return "pen"
        if self.tool == "laser":
            return "laser"
        if self.tool == "music":
            return "music"
        return "shape"

    def _default_color(self, k):
        if k == "highlighter":
            return "#FFCC00"
        if k == "music":
            return "#111111"
        return PALETTE[0]

    def _default_width(self, k):
        if k == "highlighter":
            return 24.0
        if k == "music":
            return 64.0
        return 3.0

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
        if k == "music" and getattr(self, "music_palette_visible", False):
            self.music_palette.update()

    def width_limits(self):
        if self.style_key == "highlighter":
            return 6.0, 60.0
        if self.style_key == "music":
            return 16.0, 240.0
        return 1.0, 20.0

    def width_down(self):
        lo, _ = self.width_limits()
        self.width = max(lo, self.width - (4.0 if self.style_key == "music" else 1.0))

    def width_up(self):
        _, hi = self.width_limits()
        self.width = min(hi, self.width + (4.0 if self.style_key == "music" else 1.0))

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
            if isinstance(d.get("spacePassShortcut"), bool):
                self.space_pass_shortcut = d["spacePassShortcut"]
            if isinstance(d.get("escShortcut"), bool):
                self.esc_shortcut = d["escShortcut"]
            if isinstance(d.get("achWelcomeShown"), bool):
                self.ach_welcome_shown = d["achWelcomeShown"]
            if isinstance(d.get("eraserFixedSize"), (int, float)):
                self.eraser_fixed_size = min(ERASER_SIZE_MAX, max(ERASER_SIZE_MIN, float(d["eraserFixedSize"])))
            if isinstance(d.get("eraserBaseSize"), (int, float)):
                self.eraser_base_size = min(ERASER_SIZE_MAX, max(ERASER_SIZE_MIN, float(d["eraserBaseSize"])))
            if isinstance(d.get("laserLife"), (int, float)):
                saved_ll = float(d["laserLife"])
                self.laser_life = min(LASER_LIFE_OPTIONS, key=lambda v: abs(v - saved_ll))
            if isinstance(d.get("panelOpacity"), (int, float)):
                self.panel_opacity = min(1.0, max(0.4, float(d["panelOpacity"])))
            if isinstance(d.get("historyDaysIndex"), int):
                self.history_days_index = min(5, max(0, d["historyDaysIndex"]))
            ms = d.get("musicSymbol")
            if isinstance(ms, str) and ms in MUSIC_KEYS:
                self.music_symbol = ms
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
                "eraserBaseSize": float(self.eraser_base_size),
                "spacePassShortcut": bool(self.space_pass_shortcut),
                "escShortcut": bool(self.esc_shortcut),
                "achWelcomeShown": bool(self.ach_welcome_shown),
                "laserLife": float(self.laser_life),
                "panelOpacity": float(self.panel_opacity),
                "historyDaysIndex": int(self.history_days_index),
                "musicSymbol": str(self.music_symbol),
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
        self.selected_indices = set()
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
        # A previous in-place update may have left temp files behind; clean them on launch.
        try:
            if os.path.isdir(UPDATE_DIR):
                shutil.rmtree(UPDATE_DIR, ignore_errors=True)
            if getattr(sys, "frozen", False):
                old = os.path.abspath(sys.executable) + ".old"
                if os.path.exists(old):
                    os.remove(old)
        except Exception:
            pass
        for ov in self.overlays:
            ov.show()
        self.ball.show()
        self._build_tray()
        self.apply_mode()
        self.rebuild()
        self.timer = QTimer(self)
        self.timer.timeout.connect(self._tick)
        self.timer.start(33)
        # Quiet launch check: only lights the red dot on 「关于」 when a newer release exists.
        QTimer.singleShot(2500, lambda: self.check_for_updates(silent=True))
        QTimer.singleShot(1200, self._show_welcome_if_needed)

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
        a = menu.addAction("关于 / 检查更新")
        a.triggered.connect(self.toggle_about)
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
        if self.music_palette_visible:
            raise_topmost(self.music_palette)
        if self.history_visible:
            raise_topmost(self.history_view)
        if self.about_visible:
            raise_topmost(self.about_view)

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
              (self.music_palette, self.music_palette_visible),
              (self.history_view, self.history_visible),
              (self.about_view, self.about_visible)]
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

    def _make_pencil_cursor(self, color_hex):
        # 铅笔光标：左上角笔尖对准热点 (3,3)，笔杆用当前颜色，与 macOS 版同一套画法。
        pm = QPixmap(24, 24)
        pm.fill(Qt.transparent)
        p = QPainter(pm)
        p.setRenderHint(QPainter.Antialiasing, True)
        body = QColor(color_hex)
        W = 1.9
        cone_len = 4.8
        lead_len = 2.1
        body_end = 15.8
        ferrule_end = 18.0
        end = 20.6
        k = W * 4.0 / 3.0

        p.translate(3.0, 3.0)
        p.rotate(45.0)
        p.translate(1.8, 0.0)      # 外描边的笔尖正好落在热点上
        p.scale(1.0, -1.0)         # 本地 +y 朝右上，与 macOS 画法一致

        sil = QPainterPath()
        sil.moveTo(0.0, 0.0)
        sil.lineTo(cone_len, W)
        sil.lineTo(end, W)
        sil.cubicTo(end + k, W, end + k, -W, end, -W)
        sil.lineTo(cone_len, -W)
        sil.closeSubpath()

        # 外深内白两圈描边，亮底暗底都看得清
        p.setBrush(Qt.NoBrush)
        pen = QPen(QColor(0, 0, 0, 140))
        pen.setWidthF(3.6)
        pen.setCapStyle(Qt.RoundCap)
        pen.setJoinStyle(Qt.RoundJoin)
        p.setPen(pen)
        p.drawPath(sil)
        pen = QPen(QColor(255, 255, 255, 245))
        pen.setWidthF(1.9)
        pen.setCapStyle(Qt.RoundCap)
        pen.setJoinStyle(Qt.RoundJoin)
        p.setPen(pen)
        p.drawPath(sil)

        p.setPen(Qt.NoPen)
        # 木质笔头
        cone = QPainterPath()
        cone.moveTo(lead_len, 0.0)
        cone.lineTo(cone_len, W)
        cone.lineTo(cone_len, -W)
        cone.closeSubpath()
        p.setBrush(QColor(247, 224, 184))
        p.drawPath(cone)
        # 笔芯
        lr = lead_len / cone_len
        lead = QPainterPath()
        lead.moveTo(0.0, 0.0)
        lead.lineTo(lead_len, W * lr)
        lead.lineTo(lead_len, -W * lr)
        lead.closeSubpath()
        p.setBrush(QColor(41, 41, 41))
        p.drawPath(lead)
        # 笔杆（当前颜色）＋明暗两道光影
        p.setBrush(body)
        p.drawRect(QRectF(cone_len, -W, body_end - cone_len, 2 * W))
        p.setBrush(QColor(0, 0, 0, 41))
        p.drawRect(QRectF(cone_len, 0.55, body_end - cone_len, W - 0.55))
        p.setBrush(QColor(255, 255, 255, 56))
        p.drawRect(QRectF(cone_len, -W + 0.35, body_end - cone_len, 0.55))
        # 金属箍
        p.setBrush(QColor(214, 214, 214))
        p.drawRect(QRectF(body_end, -W, ferrule_end - body_end, 2 * W))
        p.setBrush(Qt.NoBrush)
        pen = QPen(QColor(140, 140, 140, 230))
        pen.setWidthF(0.45)
        p.setPen(pen)
        for x in (body_end + 0.55, ferrule_end - 0.55):
            p.drawLine(QPointF(x, -W), QPointF(x, W))
        # 橡皮头
        p.setPen(Qt.NoPen)
        er = QPainterPath()
        er.moveTo(ferrule_end, W)
        er.lineTo(end, W)
        er.cubicTo(end + k, W, end + k, -W, end, -W)
        er.lineTo(ferrule_end, -W)
        er.closeSubpath()
        p.setBrush(QColor(245, 125, 140))
        p.drawPath(er)
        p.end()
        return QCursor(pm, 3, 3)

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
            col = self.color
            if self._pencil_cursor_cache is not None and self._pencil_cursor_cache[0] == col:
                cur = self._pencil_cursor_cache[1]
            else:
                cur = self._make_pencil_cursor(col)
                self._pencil_cursor_cache = (col, cur)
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
        if not draw and self.temp_passing:
            self.temp_passing = False
        try:
            panel_tooltip().hide_tip()
        except Exception:
            pass
        if not draw:
            self.abort_active_gestures()
            # 穿透模式没有选框，面板上的选择动作也应随之失效。
            self.set_selection(set())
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
        self.update_music_palette_visibility()

    def abort_active_gestures(self):
        """Drop any half-finished gesture; after leaving draw mode its mouse-up never arrives."""
        had_erase = self.erasing or self._erase_session
        had_edit = any(getattr(ov, "edit_drag", None) is not None for ov in self.overlays)
        self.current = None
        self.erasing = False
        self.eraser_pos = None
        now = time.monotonic()
        for s in self.laser_strokes:
            if s.get("released") is None:
                s["released"] = now
        for ov in self.overlays:
            try:
                ov._hold_timer.stop()
                ov._hold_straightened = False
                ov.edit_drag = None
                ov.marquee_start = None
                ov.marquee_rect = None
                ov.marquee_additive = False
                ov._laser_stroke = None
            except Exception:
                pass
        if had_erase:
            self.end_erase_session()
        elif had_edit:
            self.save()
        self.touch()

    def select_tool(self, key):
        if key not in TOOL_KEYS:
            return
        self.tool = key
        if key != "select":
            self.selected_indices = set()
        if self.mode != "draw":
            self.mode = "draw"
            self.apply_mode()
        else:
            self.touch()
        self.update_music_palette_visibility()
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

    def set_eraser_size(self, v, fixed):
        v = min(ERASER_SIZE_MAX, max(ERASER_SIZE_MIN, round(float(v))))
        if fixed:
            self.eraser_fixed_size = v
        else:
            self.eraser_base_size = v
        self._save_prefs()
        self.panel.refresh()

    def set_space_pass_shortcut(self, on):
        self.space_pass_shortcut = bool(on)
        if not self.space_pass_shortcut:
            self.end_temp_pass()
        self._save_prefs()
        self.panel.refresh()

    def set_esc_shortcut(self, on):
        self.esc_shortcut = bool(on)
        self._save_prefs()
        self.panel.refresh()

    # ---------- keyboard shortcuts (Space temp pass-through / Esc close & cancel) ----------
    def _app_is_foreground(self):
        try:
            hwnd = user32.GetForegroundWindow()
            if not hwnd:
                return False
            pid = wintypes.DWORD()
            user32.GetWindowThreadProcessId(hwnd, ctypes.byref(pid))
            return int(pid.value) == os.getpid()
        except Exception:
            return False

    def begin_temp_pass(self):
        if not self.space_pass_shortcut or self.mode != "draw" or self.temp_passing:
            return
        if not self._app_is_foreground():
            return
        if self.about_visible or self.history_visible or self.palette_visible or self.music_palette_visible:
            return
        if self.panel is not None and self.panel.options_is_open():
            return
        if bool(user32.GetAsyncKeyState(VK_LBUTTON) & 0x8000) or bool(user32.GetAsyncKeyState(VK_RBUTTON) & 0x8000):
            return
        self.temp_passing = True
        for ov in self.overlays:
            ov.set_click_through(True)
            try:
                ov.setCursor(QCursor(Qt.ArrowCursor))
            except Exception:
                pass
        self.panel.refresh()

    def end_temp_pass(self):
        if not self.temp_passing:
            return
        self.temp_passing = False
        if self.mode == "draw":
            for ov in self.overlays:
                ov.set_click_through(False)
            self.refresh_cursors()
        try:
            self.panel.refresh()
        except Exception:
            pass

    def handle_escape(self):
        if not self.esc_shortcut:
            return False
        if self.about_visible:
            if self.about_view is not None and self.about_view.dismiss_detail_if_open():
                return True
            self.hide_about()
            return True
        if self.history_visible:
            self.hide_history()
            return True
        if self.palette_visible:
            self.hide_color_popover()
            return True
        if self.panel is not None and self.panel.options_is_open():
            self.panel.hide_options()
            return True
        if self.panel is not None and self.panel.armed_action is not None:
            self.panel._disarm()
            return True
        if self.temp_passing:
            self.end_temp_pass()
            return True
        if self.selected_indices:
            self.cancel_selection()
            return True
        return False

    def cycle_laser_life(self):
        nxt = None
        for v in LASER_LIFE_OPTIONS:
            if v > self.laser_life + 0.01:
                nxt = v
                break
        self.laser_life = nxt if nxt is not None else LASER_LIFE_OPTIONS[0]
        self._save_prefs()
        self.panel.refresh()

    def set_laser_life(self, v):
        v = float(v)
        if not any(abs(v - o) < 0.005 for o in LASER_LIFE_OPTIONS):
            return
        if abs(self.laser_life - v) > 0.001:
            self.laser_life = v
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
        W = panel_fit_width(av.width())
        H = PANEL_H
        if abs(self.panel._w - W) > 0.5:
            self.panel.relayout(W)
            self.panel.refresh()
        x, y = panel_origin(av, W, H, b, self.tool == "music" and self.mode == "draw")
        self.panel.move(x, int(round(y)))
        if self.music_palette_visible:
            self.align_music_palette()

    # ---------- music palette ----------
    def align_music_palette(self):
        scr = QGuiApplication.screenAt(self.ball.frameGeometry().center()) or QGuiApplication.primaryScreen()
        if scr is None:
            return
        area = scr.availableGeometry().adjusted(8, 8, -8, -8)
        pf = self.panel.frameGeometry() if self.panel_visible else None
        placed = palette_placement(area, self.ball.frameGeometry(), pf)
        if placed is None:
            return
        x, y, cw, ch = placed
        self.music_palette.set_metrics(cw, ch)
        self.music_palette.move(int(x), int(y))

    def update_music_palette_visibility(self):
        mp = getattr(self, "music_palette", None)
        if mp is None:
            return
        show = self.tool == "music" and self.mode == "draw"
        if show:
            if self.panel_visible:
                self.align_panel()
            self.align_music_palette()
            mp.update()
            if not self.music_palette_visible:
                self.music_palette_visible = True
                mp.show()
            raise_topmost(mp)
        else:
            was = self.music_palette_visible
            if self.music_palette_visible:
                self.music_palette_visible = False
                mp.hide()
            if was and self.panel_visible:
                self.align_panel()

    def set_music_symbol(self, key):
        if key in MUSIC_KEYS and key != self.music_symbol:
            self.music_symbol = key
            self._save_prefs()
            self.music_palette.update()
            self.panel.refresh()

    def open_panel(self):
        self.panel_visible = True
        self.align_panel()
        self.panel.refresh()
        self.panel.show()
        raise_topmost(self.panel)
        self._raise_ui()

    def collapse_panel(self):
        try:
            panel_tooltip().hide_tip()
        except Exception:
            pass
        try:
            self.panel.hide_options()
        except Exception:
            pass
        self.hide_color_popover()
        self.hide_history()
        self.hide_about()
        if self.panel_visible:
            self.panel_visible = False
            self.panel.hide()
            if self.music_palette_visible:
                self.align_music_palette()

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
        y = max(av.y() + 8, min(y, av.y() + av.height() - H - 8))
        self.palette.move(int(x), int(y))

    def toggle_color_popover(self):
        if self.palette_visible:
            self.hide_color_popover()
            return
        self.hide_history()
        self.hide_about()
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
        y = max(av.y() + 8, min(y, av.y() + av.height() - h - 8))
        hv.move(int(x), int(y))

    def toggle_history_popover(self):
        if self.history_visible:
            self.hide_history()
        else:
            self.show_history()

    def show_history(self):
        self.hide_color_popover()
        self.hide_about()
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

    # ---------- about & update check ----------
    def toggle_about(self):
        if self.about_visible:
            self.hide_about()
        else:
            self.show_about()

    def show_about(self):
        self.hide_color_popover()
        self.hide_history()
        if not self.panel_visible:
            self.open_panel()
        self.about_page = "about"
        self.about_view.apply_page("about")
        self._align_about()
        self.about_visible = True
        self.about_view._hover = None
        self.about_view.update()
        self.about_view.show()
        raise_topmost(self.about_view)
        self._raise_ui()
        if self.update_state.get("kind") in ("idle", "failed"):
            self.check_for_updates(silent=False)

    def hide_about(self):
        if self.about_visible:
            self.about_visible = False
            self.about_page = "about"
            self.about_view.hide()
            self._schedule_ach_retry(0.4)

    def _align_about(self):
        w, h = self.about_view.W, self.about_view.height()
        pf = self.panel.frameGeometry()
        scr = QGuiApplication.screenAt(pf.center()) or QGuiApplication.primaryScreen()
        if scr is None:
            return
        av = scr.availableGeometry()
        x = max(av.x() + 8, min(pf.center().x() - w // 2, av.x() + av.width() - w - 8))
        y = pf.y() - h - 8
        if y < av.y() + 8:
            y = pf.y() + pf.height() + 8
        y = max(av.y() + 8, min(y, av.y() + av.height() - h - 8))
        self.about_view.move(int(x), int(y))

    def about_action(self, action):
        st = self.update_state
        if action == "check":
            self.check_for_updates(silent=False)
        elif action == "download":
            rel = st.get("release")
            if isinstance(rel, dict):
                self.start_update_download(rel)
        elif action == "open_release":
            open_url(APP_RELEASES_PAGE)
        elif action == "open_asset":
            rel = st.get("release")
            asset = (pick_update_asset(rel.get("assets", []), rel.get("tag", ""), app_arch_is_arm())
                     if isinstance(rel, dict) else None)
            open_url(asset["url"] if asset else APP_RELEASES_PAGE)
        elif action == "copy_asset":
            rel = st.get("release")
            asset = (pick_update_asset(rel.get("assets", []), rel.get("tag", ""), app_arch_is_arm())
                     if isinstance(rel, dict) else None)
            if asset and asset.get("url"):
                try:
                    cb = QGuiApplication.clipboard()
                    if cb is not None:
                        cb.setText(asset["url"])
                except Exception:
                    pass
        elif action == "cancel":
            if self._dl_cancel is not None:
                self._dl_cancel.set()
        elif action == "reveal":
            path = st.get("path")
            if path:
                try:
                    if os.name == "nt":
                        subprocess.Popen('explorer /select,"%s"' % os.path.normpath(path))
                    else:
                        open_url("file://" + os.path.dirname(path))
                except Exception:
                    pass
        elif action == "install":
            rel = st.get("release")
            path = st.get("path")
            if isinstance(rel, dict) and path and os.path.isfile(path):
                self._begin_install(rel, path)

    def check_for_updates(self, silent=False):
        if self._checking_updates:
            return
        if self._dl_thread is not None and self._dl_thread.is_alive():
            return
        if self._install_thread is not None and self._install_thread.is_alive():
            return
        if self.update_state.get("kind") == "installing":
            return
        self._checking_updates = True
        self._check_seq += 1
        seq = self._check_seq
        self.update_state = {"kind": "checking"}
        self.about_view.update()
        self.panel.refresh()
        threading.Thread(target=self._check_worker, args=(seq, silent), daemon=True).start()

    def _check_worker(self, seq, silent):
        try:
            release = fetch_latest_release()
        except Exception:
            release = None
        try:
            self._bridge.checked.emit({"seq": seq, "silent": silent, "release": release})
        except Exception:
            pass

    def _on_update_checked(self, payload):
        if not isinstance(payload, dict) or payload.get("seq") != self._check_seq:
            return
        self._checking_updates = False
        rel = payload.get("release")
        silent = bool(payload.get("silent"))
        if isinstance(rel, dict):
            if is_newer_version(rel.get("version", ""), APP_VERSION):
                self.update_state = {"kind": "available", "release": rel}
                self.update_badge = rel.get("version")
            else:
                self.update_state = {"kind": "latest"}
                self.update_badge = None
        else:
            if silent and not self.about_visible and self.update_badge is None:
                self.update_state = {"kind": "idle"}
            else:
                self.update_state = {"kind": "failed"}
        self.about_view.update()
        self.panel.refresh()
        self.panel.update()

    def start_update_download(self, rel):
        if not isinstance(rel, dict):
            return
        if self._dl_thread is not None and self._dl_thread.is_alive():
            return
        if self._install_thread is not None and self._install_thread.is_alive():
            return
        asset = pick_update_asset(rel.get("assets", []), rel.get("tag", ""), app_arch_is_arm())
        if asset is None:
            self.update_state = {"kind": "download_failed", "release": rel}
            self.about_view.update()
            return
        name = os.path.basename(asset.get("name") or "update.bin")
        try:
            os.makedirs(UPDATE_DIR, exist_ok=True)
        except Exception:
            pass
        dest = os.path.join(UPDATE_DIR, name)
        total = int(asset.get("size") or 0)
        self._dl_started_at = time.monotonic()
        self._dl_samples = []
        self._wait_shown_at = None
        self._wait_index = 0
        self._last_wait_eval = 0.0
        self.update_state = {"kind": "downloading", "release": rel, "got": 0, "total": total,
                             "progress": 0.0, "wait_line": None}
        self._dl_progress = (rel, 0, total)
        cancel = threading.Event()
        self._dl_cancel = cancel
        t = threading.Thread(target=self._download_worker, args=(rel, asset, dest, cancel), daemon=True)
        self._dl_thread = t
        self.about_view.update()
        t.start()

    def _download_worker(self, rel, asset, dest, cancel):
        last_emit = [0.0]

        def on_progress(got, total):
            self._dl_progress = (rel, got, total)
            now = time.monotonic()
            if now - last_emit[0] >= 0.1:
                last_emit[0] = now
                try:
                    self._bridge.downloaded.emit({"progress": True, "release": rel, "got": got, "total": total})
                except Exception:
                    pass

        expected = int(asset.get("size") or 0)
        want_sha = (asset.get("sha256") or "").strip().lower()
        candidates = update_download_candidates(asset.get("url", ""))
        last_err = ""
        for attempt in (0, 1):
            for url in candidates:
                if cancel.is_set():
                    self._bridge.downloaded.emit({"ok": False, "cancelled": True, "release": rel})
                    return
                try:
                    on_progress(0, expected)
                    size = download_to_file(url, dest, cancel_event=cancel, progress_cb=on_progress, timeout=10)
                    if expected > 0 and size != expected:
                        raise IOError("incomplete download (%d/%d)" % (size, expected))
                    if want_sha and sha256_file(dest).lower() != want_sha:
                        raise IOError("checksum mismatch")
                    self._bridge.downloaded.emit({"ok": True, "release": rel, "path": dest, "size": size})
                    return
                except _DownloadCancelled:
                    self._bridge.downloaded.emit({"ok": False, "cancelled": True, "release": rel})
                    return
                except Exception as ex:
                    last_err = str(ex)
                    try:
                        if os.path.exists(dest):
                            os.remove(dest)
                    except Exception:
                        pass
                    if cancel.is_set():
                        self._bridge.downloaded.emit({"ok": False, "cancelled": True, "release": rel})
                        return
                    continue
            if attempt == 0:
                time.sleep(0.5)
        self._bridge.downloaded.emit({"ok": False, "error": last_err, "release": rel})

    def _on_update_downloaded(self, payload):
        if not isinstance(payload, dict):
            return
        rel = payload.get("release")
        if payload.get("progress"):
            if self.update_state.get("kind") == "downloading" and self.update_state.get("release") is rel:
                got = int(payload.get("got", 0))
                total = int(payload.get("total", 0))
                if total <= 0:
                    total = int(self.update_state.get("total") or 0)
                self.update_state["got"] = got
                self.update_state["total"] = total
                self.update_state["progress"] = (got / total) if total > 0 else 0.0
                now_m = time.monotonic()
                self._dl_samples.append((now_m, got))
                self._dl_samples = [x for x in self._dl_samples if now_m - x[0] <= 2.5][-80:]
                self.about_view.update()
            return
        self._dl_thread = None
        self._dl_cancel = None
        self._dl_progress = None
        self._dl_started_at = None
        self._dl_samples = []
        self._wait_shown_at = None
        if payload.get("ok"):
            self._begin_install(rel, payload.get("path", ""))
            return
        if payload.get("cancelled"):
            self.update_state = {"kind": "available", "release": rel}
        else:
            self.update_state = {"kind": "download_failed", "release": rel}
        self.about_view.update()
        self.panel.refresh()

    # ---------- in-place update (Windows) ----------
    def _update_target_exe(self):
        if getattr(sys, "frozen", False):
            return os.path.abspath(sys.executable)
        ov = os.environ.get("SCREENDRAW_UPDATE_TARGET", "").strip()
        if ov:
            return os.path.abspath(ov)
        return ""

    def _begin_install(self, rel, archive):
        if not isinstance(rel, dict):
            return
        self._dl_started_at = None
        self._dl_samples = []
        self._wait_shown_at = None
        self.update_state = {"kind": "installing", "release": rel, "message": "正在校验安装包…"}
        self.about_view.update()
        self.panel.refresh()
        self._install_seq += 1
        seq = self._install_seq
        t = threading.Thread(target=self._install_worker, args=(seq, rel, archive), daemon=True)
        self._install_thread = t
        t.start()

    def _emit_install_stage(self, seq, rel, msg):
        try:
            self._bridge.install_stage.emit({"seq": seq, "release": rel, "message": msg})
        except Exception:
            pass

    def _install_worker(self, seq, rel, archive):
        def failure(reason):
            fallback = copy_update_fallback(archive)
            msg = reason + ("，安装包已存到「下载」文件夹" if fallback else "")
            try:
                self._bridge.install_done.emit({"seq": seq, "ok": False, "release": rel,
                                                "reason": msg, "path": fallback or archive})
            except Exception:
                pass

        target = self._update_target_exe()
        if not target or not target.lower().endswith(".exe"):
            failure("当前不是以可执行文件运行，无法自动替换")
            return
        try:
            os.makedirs(UPDATE_DIR, exist_ok=True)
        except Exception:
            pass
        self._emit_install_stage(seq, rel, "正在校验安装包…")
        new_exe = os.path.join(UPDATE_DIR, "new", "ScreenDraw.exe")
        try:
            if os.path.exists(new_exe):
                os.remove(new_exe)
        except Exception:
            pass
        ok, reason = prepare_update_binary(archive, new_exe, rel.get("version", ""))
        if not ok:
            failure(reason)
            return
        target_dir = os.path.dirname(target)
        try:
            probe = os.path.join(target_dir, ".screendraw_write_test_%d" % os.getpid())
            with open(probe, "wb") as f:
                f.write(b"ok")
            os.remove(probe)
        except Exception:
            failure("程序所在目录不可写，请把应用移到可写位置或手动替换")
            return
        staged = target + ".new"
        try:
            if os.path.exists(staged):
                os.remove(staged)
            shutil.copyfile(new_exe, staged)
            if os.path.getsize(staged) != os.path.getsize(new_exe):
                raise IOError("copy size mismatch")
        except Exception:
            try:
                if staged and os.path.exists(staged):
                    os.remove(staged)
            except Exception:
                pass
            failure("无法写入新版本文件，请手动替换")
            return
        self._emit_install_stage(seq, rel, "正在替换并重启…")
        try:
            import tempfile
            ps1 = os.path.join(tempfile.gettempdir(), "screendraw_apply_update_%d.ps1" % os.getpid())
            with open(ps1, "w", encoding="utf-8-sig") as f:
                f.write(build_update_apply_script(target, staged, UPDATE_DIR))
            flags = 0
            for name in ("CREATE_NO_WINDOW", "CREATE_NEW_PROCESS_GROUP"):
                flags |= int(getattr(subprocess, name, 0) or 0)
            subprocess.Popen(
                ["powershell.exe", "-NoProfile", "-ExecutionPolicy", "Bypass",
                 "-WindowStyle", "Hidden", "-File", ps1],
                creationflags=flags, close_fds=True, env=update_apply_env(),
                stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        except Exception as ex:
            try:
                if os.path.exists(staged):
                    os.remove(staged)
            except Exception:
                pass
            failure("无法启动更新程序：%s" % ex)
            return
        try:
            self._bridge.install_done.emit({"seq": seq, "ok": True, "release": rel})
        except Exception:
            pass

    def _on_install_stage(self, payload):
        if not isinstance(payload, dict) or payload.get("seq") != self._install_seq:
            return
        rel = payload.get("release")
        if self.update_state.get("kind") == "installing" and self.update_state.get("release") is rel:
            self.update_state = {"kind": "installing", "release": rel,
                                 "message": str(payload.get("message", ""))}
            self.about_view.update()

    def _on_install_done(self, payload):
        if not isinstance(payload, dict) or payload.get("seq") != self._install_seq:
            return
        self._install_thread = None
        rel = payload.get("release")
        if payload.get("ok"):
            self.update_state = {"kind": "installing", "release": rel, "message": "正在重启到新版本…"}
            self.about_view.update()
            self._restarting_for_update = True
            try:
                self.record_history(force=False)
            except Exception:
                pass
            try:
                self.save()
            except Exception:
                pass
            QTimer.singleShot(250, self.quit)
        else:
            self.update_state = {"kind": "install_failed", "release": rel,
                                 "reason": str(payload.get("reason", "")),
                                 "path": str(payload.get("path", "") or "")}
            self.about_view.update()
            self.panel.refresh()

    # ---------- objects / undo ----------
    def touch(self):
        for ov in self.overlays:
            ov.update()

    def rebuild(self, force=False):
        for ov in self.overlays:
            ov.rebuild(force)

    # ---------- multi selection / clipboard / groups ----------
    def set_selection(self, indices):
        new = {i for i in indices if 0 <= i < len(self.objects)}
        if new != self.selected_indices:
            self.selected_indices = new
            self.panel.refresh()
            self.touch()

    def expanded_selection(self, base):
        result = {i for i in base if 0 <= i < len(self.objects)}
        gids = set()
        for i in result:
            g = self.objects[i].get("group")
            if g is not None:
                gids.add(g)
        if not gids:
            return result
        for i, obj in enumerate(self.objects):
            if obj.get("group") in gids:
                result.add(i)
        return result

    def has_grouped_selection(self):
        return any(self.objects[i].get("group") is not None
                   for i in self.selected_indices if 0 <= i < len(self.objects))

    def selection_originals(self):
        return [(i, copy.deepcopy(self.objects[i]))
                for i in sorted(self.selected_indices) if 0 <= i < len(self.objects)]

    def selection_frame(self):
        valid = [i for i in sorted(self.selected_indices) if 0 <= i < len(self.objects)]
        if not valid:
            return None
        if len(valid) == 1:
            return local_frame(self.objects[valid[0]])
        xs0 = ys0 = 1e18
        xs1 = ys1 = -1e18
        for i in valid:
            x0, y0, x1, y1 = world_bounds(self.objects[i])
            xs0 = min(xs0, x0); ys0 = min(ys0, y0)
            xs1 = max(xs1, x1); ys1 = max(ys1, y1)
        return (((xs0 + xs1) / 2.0, (ys0 + ys1) / 2.0),
                max((xs1 - xs0) / 2.0, 0.5), max((ys1 - ys0) / 2.0, 0.5), 0.0)

    def make_group_id(self):
        m = 0
        for obj in self.objects:
            g = obj.get("group")
            if isinstance(g, int) and g > m:
                m = g
        self.next_group_id = max(self.next_group_id, m + 1)
        gid = self.next_group_id
        self.next_group_id += 1
        return gid

    def cancel_selection(self):
        self.set_selection(set())

    def select_all_objects(self):
        if self.mode != "draw" or self.tool != "select" or not self.objects:
            return
        self.set_selection(set(range(len(self.objects))))

    def copy_selection(self):
        if self.mode != "draw" or self.tool != "select" or not self.selected_indices:
            return
        self.clipboard_objects = [copy.deepcopy(self.objects[i])
                                  for i in sorted(self.selected_indices)
                                  if 0 <= i < len(self.objects)]
        self.clipboard_step = 0
        n = len(self.clipboard_objects)
        # Copy immediately drops a pasted duplicate beside the original and selects it.
        self.paste_clipboard()
        if n > 0:
            self.show_toast("已复制 %d 条标注" % n)

    def cut_selection(self):
        if self.mode != "draw" or self.tool != "select" or not self.selected_indices:
            return
        self.clipboard_objects = [copy.deepcopy(self.objects[i])
                                  for i in sorted(self.selected_indices)
                                  if 0 <= i < len(self.objects)]
        self.clipboard_step = 0
        n = len(self.clipboard_objects)
        self.delete_selected()
        if n > 0:
            self.show_toast("已剪切 %d 条标注" % n)

    def paste_clipboard(self):
        if self.mode != "draw" or self.tool != "select" or not self.clipboard_objects:
            return
        self.push_undo()
        self.clipboard_step += 1
        off = self.clipboard_step * 18.0
        gid_map = {}
        pasted = []
        for src in self.clipboard_objects:
            o = copy.deepcopy(src)
            o["pts"] = [(p[0] + off, p[1] + off) for p in o["pts"]]
            g = src.get("group")
            if g is not None:
                if g not in gid_map:
                    gid_map[g] = self.make_group_id()
                o["group"] = gid_map[g]
            pasted.append(o)
        base = len(self.objects)
        self.objects.extend(pasted)
        self.selected_indices = set(range(base, base + len(pasted)))
        self.rebuild()
        self.save()
        self.panel.refresh()

    def group_selection(self):
        if self.mode != "draw" or self.tool != "select" or len(self.selected_indices) < 2:
            return
        self.push_undo()
        gid = self.make_group_id()
        for i in self.selected_indices:
            if 0 <= i < len(self.objects):
                self.objects[i]["group"] = gid
        self.rebuild()
        self.save()
        self.panel.refresh()

    def ungroup_selection(self):
        if self.mode != "draw" or self.tool != "select" or not self.has_grouped_selection():
            return
        self.push_undo()
        for i in self.selected_indices:
            if 0 <= i < len(self.objects):
                self.objects[i]["group"] = None
        self.rebuild()
        self.save()
        self.panel.refresh()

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
        self.record_object_stats(obj)

    def undo(self):
        if not self.undo_stack:
            return
        prev = self.undo_stack.pop()
        self.redo_stack.append(copy.deepcopy(self.objects))
        if len(self.redo_stack) > 30:
            self.redo_stack = self.redo_stack[-30:]
        self.selected_indices = set()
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
        self.selected_indices = set()
        self.current = None
        self.objects = nxt
        self.rebuild()
        self.save()
        self.panel.refresh()

    def clear_all(self):
        cleared_count = len(self.objects)
        self.record_history(force=True)
        self.push_undo()
        self.objects = []
        self.selected_indices = set()
        self.current = None
        self.erasing = False
        self.eraser_pos = None
        self.laser_strokes = []
        self.set_mode("pass")
        for ov in self.overlays:
            try:
                ov.reset_transient()
            except Exception:
                pass
        self.rebuild(force=True)
        self.save()
        self.panel.refresh()
        if cleared_count > 0:
            self.show_toast("已清空 %d 条标注。撤销可以找回。" % cleared_count)
        else:
            self.show_toast("画布已经是空的。")

    def show_toast(self, text):
        if self._toast is None:
            self._toast = Toast()
        t = self._toast
        t.set_text(text)
        self._toast_seq += 1
        seq = self._toast_seq
        scr = QGuiApplication.screenAt(self.panel.frameGeometry().center()) or QGuiApplication.primaryScreen()
        av = scr.availableGeometry() if scr is not None else None
        w, h = t.width(), t.height()
        if av is not None:
            x = av.x() + (av.width() - w) // 2
            y = av.y() + 14
            if self.panel_visible and t.rect().translated(x, y).intersects(self.panel.frameGeometry()):
                y = av.y() + av.height() - h - 14
            x = max(av.x() + 8, min(x, av.x() + av.width() - w - 8))
            t.move(int(x), int(y))
        t_anim = getattr(t, "_toast_anim", None)
        if t_anim is not None:
            try:
                t_anim.stop()
            except Exception:
                pass
        if animations_enabled():
            # Slide up 6 px while fading in (160 ms), then fade out (140 ms) after 2.2 s.
            t.setWindowOpacity(0.0)
            t.move(int(x), int(y) + 6)
            t.show()
            raise_topmost(t)
            from PySide6.QtCore import QPropertyAnimation, QParallelAnimationGroup, QEasingCurve
            a_op = QPropertyAnimation(t, b"windowOpacity", t)
            a_op.setDuration(160)
            a_op.setStartValue(0.0)
            a_op.setEndValue(1.0)
            a_op.setEasingCurve(QEasingCurve.Type.OutCubic)
            a_pos = QPropertyAnimation(t, b"pos", t)
            a_pos.setDuration(160)
            a_pos.setStartValue(QPoint(int(x), int(y) + 6))
            a_pos.setEndValue(QPoint(int(x), int(y)))
            a_pos.setEasingCurve(QEasingCurve.Type.OutCubic)
            grp = QParallelAnimationGroup(t)
            grp.addAnimation(a_op)
            grp.addAnimation(a_pos)
            t._toast_anim = grp
            grp.start()
        else:
            t.move(int(x), int(y))
            t.setWindowOpacity(1.0)
            t.show()
            raise_topmost(t)
        QTimer.singleShot(2200, lambda: self._hide_toast(seq, t))

    def _hide_toast(self, seq, t):
        if seq != self._toast_seq:
            return
        def done():
            if seq == self._toast_seq:
                t.hide()
        if animations_enabled():
            self._fade_ach(t, t.windowOpacity(), 0.0, 140, done)
        else:
            t.setWindowOpacity(0.0)
            done()

    # ---------- selection editing ----------
    def delete_selected(self):
        if self.mode != "draw" or self.tool != "select" or not self.selected_indices:
            return
        self.push_undo()
        for i in sorted(self.selected_indices, reverse=True):
            if 0 <= i < len(self.objects):
                del self.objects[i]
        self.selected_indices = set()
        self.rebuild()
        self.save()
        self.panel.refresh()

    def rotate_selected(self, delta):
        if self.mode != "draw" or self.tool != "select" or not self.selected_indices:
            return
        frame = self.selection_frame()
        if frame is None:
            return
        self.push_undo()
        self.apply_rotation(self.selection_originals(), frame[0], delta)
        self.rebuild()
        self.save()
        self.panel.refresh()

    def apply_rotation(self, originals, center, delta):
        for idx, orig in originals:
            if not (0 <= idx < len(self.objects)):
                continue
            o = copy.deepcopy(orig)
            if is_shape(orig["tool"]):
                oc = shape_center(orig)
                nc = rot_point(oc, center, delta)
                dx, dy = nc[0] - oc[0], nc[1] - oc[1]
                o["pts"] = [(p[0] + dx, p[1] + dy) for p in orig["pts"]]
                ang = (float(orig.get("angle", 0.0)) + delta) % 360.0
                if ang < 0:
                    ang += 360.0
                o["angle"] = ang
            elif orig.get("tool") == "music" and (orig.get("music") or "quarter") != "staff":
                # Music symbols rotate in place: orbit the anchor, then spin the glyph.
                anchor = tuple(orig["pts"][0])
                na = rot_point(anchor, center, delta)
                o["pts"] = [na]
                ang = (float(orig.get("angle", 0.0)) + delta) % 360.0
                if ang < 0:
                    ang += 360.0
                o["angle"] = ang
            else:
                o["pts"] = [rot_point(p, center, delta) for p in orig["pts"]]
            self.objects[idx] = o

    def apply_resize(self, originals, center, hw, hh, angle, nc, nw, nh):
        sx = max(nw, 0.5) / max(hw, 0.5)
        sy = max(nh, 0.5) / max(hh, 0.5)
        single = len(originals) == 1
        updated = {}
        for idx, orig in originals:
            if not (0 <= idx < len(self.objects)):
                continue
            o = copy.deepcopy(orig)
            if orig.get("tool") == "music":
                key = orig.get("music") or "quarter"
                if key == "staff" and len(orig["pts"]) >= 2:
                    o["pts"] = [map_scaled_point(p, center, angle, sx, sy, nc) for p in orig["pts"]]
                    o["width"] = max(16.0, float(orig["width"]) * max(sy, 0.05))
                else:
                    old_b = music_world_bounds(orig)
                    old_mid = ((old_b[0] + old_b[2]) / 2.0, (old_b[1] + old_b[3]) / 2.0)
                    desired = map_scaled_point(old_mid, center, angle, sx, sy, nc)
                    scale = math.sqrt(max(0.0001, abs(sx * sy)))
                    o["width"] = max(16.0, min(240.0, float(orig["width"]) * scale))
                    base_anchor = tuple(orig["pts"][0])
                    o["pts"] = [base_anchor]
                    nb = music_world_bounds(o)
                    nb_mid = ((nb[0] + nb[2]) / 2.0, (nb[1] + nb[3]) / 2.0)
                    o["pts"] = [(base_anchor[0] + desired[0] - nb_mid[0],
                                 base_anchor[1] + desired[1] - nb_mid[1])]
                updated[idx] = o
                continue
            if is_shape(orig["tool"]) and single:
                o["pts"] = [(nc[0] - nw, nc[1] - nh), (nc[0] + nw, nc[1] + nh)]
                updated[idx] = o
            else:
                # Rotated shapes in a group resize by mapping their endpoints (keeps one
                # stable object per selection item while dragging).
                o["pts"] = [map_scaled_point(p, center, angle, sx, sy, nc) for p in orig["pts"]]
                updated[idx] = o
        for idx, o in updated.items():
            self.objects[idx] = o

    def flip_selected(self, horizontal):
        if self.mode != "draw" or self.tool != "select" or not self.selected_indices:
            return
        frame = self.selection_frame()
        if frame is None:
            return
        self.push_undo()
        c = frame[0]
        single = len(self.selected_indices) == 1

        def mirror(p):
            return (2.0 * c[0] - p[0], p[1]) if horizontal else (p[0], 2.0 * c[1] - p[1])

        replacements = {}
        for idx, orig in self.selection_originals():
            o = copy.deepcopy(orig)
            if is_shape(orig["tool"]) and single:
                oc = shape_center(orig)
                if horizontal:
                    o["pts"] = [(2.0 * oc[0] - p[0], p[1]) for p in orig["pts"]]
                else:
                    o["pts"] = [(p[0], 2.0 * oc[1] - p[1]) for p in orig["pts"]]
                ang = -float(orig.get("angle", 0.0))
                if ang < 0:
                    ang += 360.0
                o["angle"] = ang
            elif is_shape(orig["tool"]) and abs(float(orig.get("angle", 0.0))) <= 0.001:
                o["pts"] = [mirror(p) for p in orig["pts"]]
            elif is_shape(orig["tool"]):
                reps = []
                for poly in world_polylines(orig):
                    if len(poly) >= 2:
                        reps.append({"tool": "pen", "pts": [mirror(p) for p in poly],
                                     "color": orig["color"], "width": orig["width"],
                                     "angle": 0.0, "raw": True, "group": None})
                replacements[idx] = reps
                continue
            elif orig.get("tool") == "music" and (orig.get("music") or "quarter") != "staff":
                if single:
                    continue
                o["pts"] = [mirror(tuple(orig["pts"][0]))]
                ang = -float(orig.get("angle", 0.0))
                if ang < 0:
                    ang += 360.0
                o["angle"] = ang
            else:
                o["pts"] = [mirror(p) for p in orig["pts"]]
            self.objects[idx] = o
        if replacements:
            new_objects = []
            new_selected = set()
            for i, ob in enumerate(self.objects):
                if i in replacements:
                    for r in replacements[i]:
                        new_selected.add(len(new_objects))
                        new_objects.append(r)
                else:
                    if i in self.selected_indices:
                        new_selected.add(len(new_objects))
                    new_objects.append(ob)
            self.objects = new_objects
            self.selected_indices = new_selected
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
        self._erase_undo_pushed = False
        self.selected_indices = set()

    def end_erase_session(self):
        self._erase_session = False
        self._erase_undo_pushed = False
        self.save()
        self.panel.refresh()

    def erase_at(self, x, y, radius):
        new = erase_objects(self.objects, (x, y), radius)
        changed = (len(new) != len(self.objects)
                   or any(a is not b for a, b in zip(new, self.objects)))
        if changed:
            if self._erase_session and not self._erase_undo_pushed:
                self._erase_undo_pushed = True
                self.push_undo()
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
        if img.save(path, "PNG"):
            self.record_export_stat()
            self.show_toast("已导出 PNG · " + os.path.basename(path))

    # ---------- achievements & cumulative stats ----------
    def _save_stats(self):
        try:
            os.makedirs(CONFIG_DIR, exist_ok=True)
            tmp = STATS_FILE + ".tmp"
            with open(tmp, "w", encoding="utf-8") as f:
                json.dump(self.stats, f, ensure_ascii=False)
            os.replace(tmp, STATS_FILE)
        except Exception:
            pass

    def _load_stats(self):
        try:
            with open(STATS_FILE, encoding="utf-8") as f:
                raw = json.load(f)
            if isinstance(raw, dict):
                s = _empty_stats()
                s.update(raw)
                s["tools"] = [str(x) for x in s.get("tools") or []]
                s["unlocked"] = [str(x) for x in s.get("unlocked") or []]
                self.stats = s
                return
        except Exception:
            pass
        # First run with achievements: one-time backfill from current objects + history snapshots,
        # de-duplicated by canonical JSON so the same object counted across snapshots only once.
        seen = set()
        s = _empty_stats()
        def consider(objs, date_ts=None):
            for obj in objs or []:
                try:
                    key = json.dumps(obj, sort_keys=True, ensure_ascii=False, separators=(",", ":"))
                except Exception:
                    continue
                if key in seen:
                    continue
                seen.add(key)
                length, area, tool = stats_contribution(obj)
                s["length_mm"] += length
                s["area_mm2"] += area
                s["stroke_count"] += 1
                s["longest_stroke_mm"] = max(s["longest_stroke_mm"], length)
                if tool and tool not in s["tools"]:
                    s["tools"].append(tool)
                if date_ts is not None:
                    try:
                        hr = time.localtime(float(date_ts)).tm_hour
                        if hr < 5:
                            s["late_night"] = True
                    except Exception:
                        pass
        consider(self.objects)
        for entry in self.history:
            try:
                consider(entry.get("objects"), entry.get("date"))
            except Exception:
                pass
        for d in ACHIEVEMENT_DEFS:
            try:
                if d["test"](s):
                    s["unlocked"].append(d["id"])
            except Exception:
                pass
        self.stats = s
        self._backfilled_stroke_count = len(seen)
        self._save_stats()

    def record_object_stats(self, obj):
        try:
            length, area, tool = stats_contribution(obj)
        except Exception:
            return
        s = self.stats
        s["length_mm"] = float(s.get("length_mm", 0.0)) + length
        s["area_mm2"] = float(s.get("area_mm2", 0.0)) + area
        s["stroke_count"] = int(s.get("stroke_count", 0)) + 1
        s["longest_stroke_mm"] = max(float(s.get("longest_stroke_mm", 0.0)), length)
        if tool and tool not in s["tools"]:
            s["tools"].append(tool)
        if time.localtime().tm_hour < 5:
            s["late_night"] = True
        self._save_stats()
        self.evaluate_achievements()

    def record_laser_tool_use(self):
        if "laser" in self.stats["tools"]:
            return
        self.stats["tools"].append("laser")
        self._save_stats()
        self.evaluate_achievements()

    def record_export_stat(self):
        self.stats["export_count"] = int(self.stats.get("export_count", 0)) + 1
        self._save_stats()
        self.evaluate_achievements()

    def evaluate_achievements(self):
        newly = []
        for d in ACHIEVEMENT_DEFS:
            try:
                ok = d["test"](self.stats)
            except Exception:
                ok = False
            if ok and d["id"] not in self.stats["unlocked"]:
                self.stats["unlocked"].append(d["id"])
                newly.append(d)
        if newly:
            self._save_stats()
            if self.about_visible:
                self.about_view.update()
            for d in newly:
                self.enqueue_achievement(d)

    def clear_achievements_stats(self):
        self.stats = _empty_stats()
        self._save_stats()
        self._ach_queue = []
        if self.about_visible:
            self.about_view.update()

    def enqueue_achievement(self, d):
        if len(self._ach_queue) >= 3:
            return
        self._ach_queue.append(d)
        self._maybe_show_next_ach()

    def _popovers_open(self):
        return (self.about_visible or self.history_visible or self.palette_visible or
                getattr(self, "music_palette_visible", False) or
                (self.panel is not None and self.panel.options_is_open()))

    def _schedule_ach_retry(self, delay):
        if self._ach_retry_pending:
            return
        self._ach_retry_pending = True
        def fire():
            self._ach_retry_pending = False
            self._maybe_show_next_ach()
        QTimer.singleShot(max(50, int(delay * 1000)), fire)

    def _maybe_show_next_ach(self):
        if self._ach_card_visible or self._welcome_visible or not self._ach_queue:
            return
        if self._popovers_open() or (user32.GetAsyncKeyState(VK_LBUTTON) & 0x8000) or (user32.GetAsyncKeyState(VK_RBUTTON) & 0x8000):
            self._schedule_ach_retry(0.4)
            return
        if self._ach_last_hidden is not None:
            dt = time.monotonic() - self._ach_last_hidden
            if dt < 8.0:
                self._schedule_ach_retry(8.0 - dt)
                return
        d = self._ach_queue.pop(0)
        self._show_ach_card(d)

    def _show_ach_card(self, d):
        if self._ach_card is None:
            self._ach_card = AchievementCard()
        card = self._ach_card
        sub = d["detail"] if not d.get("eq") else (d["detail"] + " · " + d["eq"])
        card.configure(d["icon"], d["name"], sub, d.get("tier", 2))
        scr = QGuiApplication.screenAt(self.panel.frameGeometry().center()) or QGuiApplication.primaryScreen()
        av = scr.availableGeometry() if scr is not None else None
        w, h = card.width(), card.height()
        if av is not None:
            x = av.x() + (av.width() - w) // 2
            y = av.y() + 14
            if self.panel_visible and card.rect().translated(x, y).intersects(self.panel.frameGeometry()):
                y = av.y() + av.height() - h - 14
            x = max(av.x() + 8, min(x, av.x() + av.width() - w - 8))
            card.move(int(x), int(y))
        card.setWindowOpacity(0.0)
        card.show()
        raise_topmost(card)
        self._ach_card_visible = True
        self._fade_ach(card, 0.0, 1.0, 180, None)
        QTimer.singleShot(4500, lambda: self._hide_ach_card(card))

    def _fade_ach(self, w, start, end, ms, done):
        try:
            from PySide6.QtCore import QPropertyAnimation
            anim = QPropertyAnimation(w, b"windowOpacity", w)
            anim.setDuration(ms)
            anim.setStartValue(start)
            anim.setEndValue(end)
            if done is not None:
                anim.finished.connect(done)
            w._ach_anim = anim
            anim.start()
        except Exception:
            w.setWindowOpacity(end)
            if done is not None:
                done()

    def _hide_ach_card(self, card):
        if not self._ach_card_visible:
            return
        def finished():
            card.hide()
            self._ach_card_visible = False
            self._ach_last_hidden = time.monotonic()
            self._maybe_show_next_ach()
        self._fade_ach(card, card.windowOpacity(), 0.0, 160, finished)

    def _show_welcome_if_needed(self):
        if self.ach_welcome_shown or self._welcome_visible:
            return
        if self._welcome is None:
            self._welcome = WelcomeCard()
        w = self._welcome
        w.configure(self._backfilled_stroke_count)
        w.on_ok = self.dismiss_welcome
        scr = QGuiApplication.primaryScreen()
        av = scr.availableGeometry() if scr is not None else None
        if av is not None:
            w.move(int(av.x() + (av.width() - w.width()) // 2),
                   int(av.y() + (av.height() - w.height()) // 2 + 40))
        w.show()
        raise_topmost(w)
        self._welcome_visible = True

    def dismiss_welcome(self):
        if not self._welcome_visible:
            return
        if self._welcome is not None:
            self._welcome.hide()
        self._welcome_visible = False
        self.ach_welcome_shown = True
        self._save_prefs()
        self._ach_last_hidden = time.monotonic()
        self._schedule_ach_retry(0.4)

    def set_about_page(self, page):
        self.about_page = "ach" if page == "ach" else "about"
        if self.about_visible and self.about_view is not None:
            self.about_view.apply_page(self.about_page)
            self._align_about()
            self.about_view.update()

    # ---------- ball visibility / quit ----------
    def toggle_autostart(self):
        desired = not is_autostart_enabled()
        if set_autostart(desired):
            try:
                self.panel.refresh()
            except Exception:
                pass

    def toggle_ball(self):
        if self.ball.isVisible():
            self.hide_color_popover()
            self.hide_history()
            self.hide_about()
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
        try:
            if self._dl_cancel is not None:
                self._dl_cancel.set()
        except Exception:
            pass
        if self.tray is not None:
            self.tray.hide()
        for ov in self.overlays:
            ov.hide()
            ov.close()
        for w in (self.ball, self.panel, self.palette, self.music_palette, self.history_view, self.about_view):
            w.hide()
            w.close()
        self.app.quit()

    # ---------- waiting line during download ----------
    def _evaluate_wait_line(self, now):
        if now - self._last_wait_eval < 0.25:
            return
        self._last_wait_eval = now
        st = self.update_state
        if not isinstance(st, dict) or st.get("kind") != "downloading" or self._dl_started_at is None:
            return
        if now - self._dl_started_at < 3.0:
            return
        try:
            got = int(st.get("got", 0))
            total = int(st.get("total", 0))
        except Exception:
            return
        if got <= 0 or total <= 0:
            return
        elapsed = max(now - self._dl_started_at, 0.2)
        speed = got / elapsed
        recent = [x for x in self._dl_samples if now - x[0] <= 2.0]
        if len(recent) >= 2 and recent[-1][0] - recent[0][0] > 0.15:
            s = (recent[-1][1] - recent[0][1]) / (recent[-1][0] - recent[0][0])
            if s > 0:
                speed = max(speed, s)
        if speed <= 1.0:
            return
        remaining = max(0, total - got) / speed
        if remaining < 3.0:
            return
        cur = st.get("wait_line")
        if not cur:
            self._wait_index = 0
            st["wait_line"] = self.wait_lines[0]
            self._wait_shown_at = now
            self.about_view.update()
        elif self._wait_shown_at is not None and now - self._wait_shown_at >= 4.0:
            self._wait_index = (self._wait_index + 1) % len(self.wait_lines)
            st["wait_line"] = self.wait_lines[self._wait_index]
            self._wait_shown_at = now
            self.about_view.update()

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

        lb = bool(user32.GetAsyncKeyState(VK_LBUTTON) & 0x8000)
        rb = bool(user32.GetAsyncKeyState(VK_RBUTTON) & 0x8000)

        # 快捷操作：按住空格临时穿透（绘制模式、无弹层时开始），松开空格才恢复。
        # 点击穿透到别的窗口后本程序会失去前台，此时仍要继续穿透，直到空格松开。
        space_down = bool(user32.GetAsyncKeyState(0x20) & 0x8000)
        if space_down and not self._space_prev:
            self.begin_temp_pass()
        if self.temp_passing and (not space_down or self.mode != "draw"):
            self.end_temp_pass()
        self._space_prev = space_down
        esc_edge = bool(user32.GetAsyncKeyState(0x1B) & 0x0001)
        if esc_edge and not self._esc_prev and self._app_is_foreground():
            self.handle_escape()
        self._esc_prev = esc_edge
        self._evaluate_wait_line(now)

        if self.erasing and not rb:
            # Fallback for a right mouse-up that never reached the overlay.
            self.erasing = False
            self.eraser_pos = None
            self.end_erase_session()
            self.touch()

        if self.laser_strokes:
            now = time.monotonic()
            changed = False
            if not lb:
                # Fallback for a mouse-up that never reached the overlay.
                for s in self.laser_strokes:
                    if s.get("released") is None:
                        s["released"] = now
                        changed = True
                        for ov in self.overlays:
                            if getattr(ov, "_laser_stroke", None) is s:
                                ov._laser_stroke = None
            alive = [s for s in self.laser_strokes
                     if s.get("released") is None or now - s["released"] <= s["life"]]
            if len(alive) != len(self.laser_strokes):
                self.laser_strokes = alive
                changed = True
            if changed or any(s.get("released") is not None for s in alive):
                self.touch()

        down = (lb and not self._lb_prev) or (rb and not self._rb_prev)
        if down and not self._ui_press_guard and (self.panel_visible or self.palette_visible
                                                  or self.history_visible or self.about_visible):
            pos = QCursor.pos()
            in_panel = self.panel_visible and self.panel.frameGeometry().contains(pos)
            in_ball = self.ball.isVisible() and self.ball.frameGeometry().contains(pos)
            in_pal = self.palette_visible and self.palette.frameGeometry().contains(pos)
            in_music_pal = (getattr(self, "music_palette_visible", False)
                            and self.music_palette.frameGeometry().contains(pos))
            in_hist = self.history_visible and self.history_view.frameGeometry().contains(pos)
            in_about = self.about_visible and self.about_view.frameGeometry().contains(pos)
            in_about_btn = False
            if self.panel_visible and getattr(self.panel, "btn_about", None) is not None:
                in_about_btn = self.panel.btn_about.geometry().translated(self.panel.pos()).contains(pos)
            in_opts = bool(getattr(self.panel, "options_is_open", lambda: False)()
                           and self.panel.options_contains_global(pos))
            in_opts_btn = bool(getattr(self.panel, "options_trigger_contains_global", lambda p: False)(pos))
            if getattr(self.panel, "options_is_open", lambda: False)() and not (in_opts or in_opts_btn):
                self.panel.hide_options()
            if self.about_visible and not in_about and not in_about_btn:
                self.hide_about()
            if self.history_visible and not in_hist and not in_panel:
                self.hide_history()
            if self.palette_visible and not in_pal and not in_panel:
                self.hide_color_popover()
            if self.panel_visible and not (in_panel or in_ball or in_pal or in_hist or in_music_pal
                                           or in_about or in_about_btn or in_opts or in_opts_btn):
                # Select mode keeps the panel open so its quick buttons stay one click away.
                if not (self.tool == "select" and self.mode == "draw"):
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
