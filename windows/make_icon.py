"""Render the app icon and write a multi-size icon.ico (PNG-compressed entries)."""
import os
import struct
import sys

from PySide6.QtCore import Qt, QRect, QRectF, QBuffer, QIODevice
from PySide6.QtGui import QGuiApplication, QImage, QPainter, QColor, QPen

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import ScreenDraw as SD

app = QGuiApplication([])
imgs = []
for sz in (16, 24, 32, 48, 64, 128, 256):
    im = QImage(sz, sz, QImage.Format.Format_ARGB32)
    im.fill(Qt.transparent)
    p = QPainter(im)
    p.setRenderHint(QPainter.Antialiasing, True)
    outer = QRectF(sz * 0.04, sz * 0.04, sz * 0.92, sz * 0.92)
    p.setPen(Qt.NoPen)
    p.setBrush(QColor("#1C1C1E"))
    p.drawEllipse(outer)
    p.setBrush(Qt.NoBrush)
    p.setPen(QPen(QColor("#FF3B30"), max(1.2, sz * 0.07)))
    inset = sz * 0.05
    p.drawEllipse(outer.adjusted(inset, inset, -inset, -inset))
    p.save()
    sc = sz / 46.0
    p.translate((sz - 46 * sc) / 2, (sz - 46 * sc) / 2)
    p.scale(sc, sc)
    SD.draw_ball_glyph(p, "pen")
    p.restore()
    p.end()
    buf = QBuffer()
    buf.open(QIODevice.OpenModeFlag.WriteOnly)
    im.save(buf, "PNG")
    imgs.append((sz, bytes(buf.data())))
    if sz == 256:
        im.save(os.path.join(HERE, "icon_preview.png"))

out = os.path.join(HERE, "icon.ico")
hdr = struct.pack("<HHH", 0, 1, len(imgs))
offset = 6 + 16 * len(imgs)
entries = b""
data = b""
for sz, png in imgs:
    entries += struct.pack("<BBBBHHII", sz % 256, sz % 256, 0, 0, 1, 32, len(png), offset + len(data))
    data += png
with open(out, "wb") as f:
    f.write(hdr + entries + data)
print("wrote", out, os.path.getsize(out), "bytes")
