# ScreenDraw for Windows（屏幕绘制）v1.1.0

Windows 移植版，对应 macOS 源仓库 [`780566922/screen-draw`](https://github.com/780566922/screen-draw) v1.1.0 的交互设计与功能。
原版为 Swift + AppKit，无法直接编译到 Windows，本版使用 Python + PySide6 重写，并已打包为免安装单文件 exe。

## 文件清单

| 文件 | 说明 |
| --- | --- |
| `ScreenDraw.exe` | 免安装单文件可执行程序（46 MB，无需 Python 环境），双击即可运行 |
| `source/ScreenDraw.py` | 完整源码（单文件，约 2500 行） |
| `source/make_icon.py` | 图标生成脚本（生成多尺寸 `icon.ico`） |
| `source/icon.ico` | 应用图标 |
| `source/icon_preview.png` | 图标预览 |
| `README.md` | 本说明 |

## 运行环境

- Windows 10 / 11 x64
- 支持多显示器扩展模式与混合 DPI（如主屏 200%、副屏 100%）
- 无需管理员权限，无需安装

## 快速开始

1. 双击 `ScreenDraw.exe`，屏幕角落出现悬浮球（位置会记住）。
2. 点击悬浮球展开面板，选择工具即进入绘制模式。
3. 随时按 **F8** 在「绘制」与「穿透」模式间切换；穿透模式下鼠标可正常操作底层窗口。

## 功能

- **10 种工具**：自由（样条平滑）、荧光笔、激光笔、选择、矩形、圆形、直线、虚线、箭头、三角形
- **智能直线**：手绘近似直线自动变直线；端点自动吸附已有图形端点/角点；按住停住 0.6 秒拉直
- **荧光笔**：半透明叠加粗线条，宽度范围 6–60
- **激光笔**：红色光晕，0.3–5 秒自动淡出（面板滑杆调节）
- **选择/编辑**：点中图形显示 8 个控制点，可拖控制点缩放、拖内部移动、旋转 45°/90°、左右/上下翻转、删除
- **撤销/重做**：30 步；`Ctrl+Z` 撤销，`Ctrl+Shift+Z` / `Ctrl+Y` 重做，`Delete` / `Backspace` 删除选中
- **右键拖动橡皮**：只擦接触到的部分，支持「连续 / 固定」两种速度模式
- **历史画板**：清空、切穿透、退出时自动保存快照，可一键恢复；保留期 1/3/5/10/30 天或永久，最多保存 8 条
- **导出透明 PNG**：覆盖所有屏幕（按物理像素拼接，混合 DPI 下不空白），默认保存到桌面
- **面板透明度滑杆**：40–100 可调
- **每工具独立样式记忆**：各工具分别记住颜色与粗细
- **悬浮球**：环形边框颜色跟随当前工具颜色，图标随工具变化；可拖动、可隐藏
- **托盘菜单**：恢复悬浮球、绘制/穿透、撤销、重做、清空、退出
- **多显示器**：每个显示器各建一个覆盖层，副屏可正常绘制
- **持久化**：标注、偏好、历史保存为本地 JSON；单实例运行

## 操作速查

| 操作 | 说明 |
| --- | --- |
| 点击悬浮球 | 展开/收起面板 |
| `F8` | 切换 绘制 / 穿透 模式 |
| 左键拖动 | 使用当前工具绘制（穿透模式下不绘制） |
| 右键按住拖动 | 橡皮擦 |
| `Ctrl+Z` / `Ctrl+Shift+Z` / `Ctrl+Y` | 撤销 / 重做 |
| `Delete` / `Backspace` | 删除选中图形 |
| 点击对象（选择工具） | 显示 8 控制点进行缩放、移动、旋转、翻转 |

## 数据存储位置

- `%LOCALAPPDATA%\ScreenDraw\annotations.json` — 当前标注与悬浮球位置
- `%LOCALAPPDATA%\ScreenDraw\prefs.json` — 偏好（工具样式、面板透明度、激光时长等）
- `%LOCALAPPDATA%\ScreenDraw\history.json` — 历史画板

## 从源码运行 / 打包

```bash
pip install PySide6 pyinstaller
python ScreenDraw.py                 # 直接运行
python make_icon.py                  # 生成 icon.ico
python -m PyInstaller --noconfirm --clean --onefile --windowed ^
    --name ScreenDraw --icon icon.ico ScreenDraw.py
```

## Windows 移植技术要点

- **透明覆盖层**：每个显示器建一个无边框、置顶、不抢焦点的透明 `QWidget` 覆盖层，悬浮球与面板独立窗口常驻最上层。
- **分层窗口点击穿透**：Windows 会把 alpha=0 的像素当作点击穿透，导致空白区收不到鼠标事件。因此每帧绘制末尾用 `CompositionMode_Plus` 全屏补一层 `alpha=1`，既几乎不可见又保证整窗可交互。
- **穿透模式**：通过原生 `WS_EX_TRANSPARENT`（`SetWindowLongPtrW` + `SetWindowPos(SWP_FRAMECHANGED)`）实时切换，无需重建窗口。
- **混合 DPI 导出**：用 `EnumDisplayMonitors` 获取各显示器的物理像素矩形，逐屏裁剪并缩放后拼接到统一物理画布。
- **层级保护**：点击覆盖层会激活它，随后立即重抬悬浮球/面板，并在 33ms 轮询中用 `GetWindow(GW_HWNDPREV)` 检查层级自动纠正。
- **全局热键**：通过 `GetAsyncKeyState` 轮询实现 F8 切换与右键橡皮判定，无需注册热键（避免与其它程序冲突）。

## 与 macOS 原版的差异说明

- 界面与交互一致，底层以 Qt（PySide6）+ Win32 API 实现。
- 全局热键采用轮询方式实现 F8；macOS 原版为键盘监听。
- 导出 PNG 为兼容 Windows 混合 DPI 多屏环境，按显示器物理像素拼接生成。
- 其余功能（工具、智能线、选择编辑、撤销重做、历史画板、橡皮、持久化等）均按 v1.1.0 行为移植。

## 已验证

- 功能自测 64 项全部通过
- 真实桌面自动化（模拟真实鼠标键盘 + 抓屏像素比对）两轮 29 + 17 项全部通过
- 打包 exe 实测 12 项全部通过（启动、悬浮球、绘制、副屏矩形、荧光笔、F8 双向切换、退出）

## 许可

移植自 `780566922/screen-draw`（MIT License）。
