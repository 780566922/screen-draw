# 屏幕绘制

![icon](docs/icon.png)

macOS 屏幕实时标注工具。悬浮球常驻在所有窗口之上，左键绘制、右键擦除；画完切换到**穿透模式**，标注固定在屏幕上且完全不阻挡下层应用的鼠标操作。

适合录屏讲解、演示、截图标注、远程协助时圈重点。

## 下载

前往 [Releases](../../releases) 选择对应平台的发布包：

| 平台 | 发布包 | 说明 |
| --- | --- | --- |
| macOS | `screen-draw-v1.1.9.zip` | Apple Silicon（arm64），要求 macOS 11 及以上 |
| Windows x64 | `ScreenDraw-Windows-v1.1.9.zip` | x64，Windows 10 / 11，免安装单文件 exe（压缩包内只有 `ScreenDraw.exe`） |
| Windows ARM64 | `ScreenDraw-Windows-v1.1.9-arm64.exe` | ARM64，Windows 11 Arm（骁龙本、Parallels / VMware 的 Arm 虚拟机），免安装单文件 exe |

**macOS**

1. 解压得到 `屏幕绘制.app`
2. 拖进「应用程序」文件夹
3. 首次打开如果提示无法验证开发者，右键 `屏幕绘制.app` → 打开

**Windows**

1. 解压得到 `ScreenDraw.exe`
2. 双击运行（无需 Python 环境，无需安装）
3. ARM64 设备直接下载 `ScreenDraw-Windows-v1.1.9-arm64.exe` 双击运行即可
4. exe 未做代码签名，若 SmartScreen 提示「Windows 已保护你的电脑」，点「更多信息」→「仍要运行」

## 功能

- **悬浮球**：常驻最上层，可拖动；圆形边框颜色跟随当前工具的颜色，内部图标随工具变化（铅笔 / 荧光笔 / 激光 / 箭头光标 / 音符 / 矩形 / 圆 / 直线 / 虚线 / 箭头 / 三角）。
- **面板**：点击悬浮球以气泡动画展开，再次点击或点外部位置收起；开始绘制/擦除时自动收起。面板带透明度滑杆。面板宽度随屏幕自适应：逻辑屏宽 ≥ 840 时用完整 824pt 布局；更窄时在 824pt 与 640pt 紧凑布局之间平滑压缩（字号/图标 12→11→10→9 档），再窄则等比缩放（最低 490pt），始终不超出屏幕；提示文字按可用宽度显隐。调色/历史弹层会夹在可见区域内。
- **画笔**：
  - 自由绘制：Catmull-Rom 样条平滑，不再是折线。
  - 荧光笔：半透明宽笔迹，宽度与颜色独立记忆。
  - 画笔光标：除激光（圆环光点）和选择（箭头）外，绘制工具的光标为铅笔样式，笔尖就是落笔点，笔杆跟随当前颜色。
  - 激光笔：光标变成红色光点，笔迹带光晕、松开鼠标后按设定时长（默认 0.9 秒）自动淡出，按住绘制期间不计时；不保存、不进撤销栈；面板「激光 0.9s」按钮可切换淡出时长（0.3–5 秒）。
- **形状**：矩形、圆形、直线、虚线、箭头、三角形。拖动时实时预览。
- **智能线**（可开关）：手绘长度足够且整体接近直线时，抬笔后自动变成直线；按住停住 0.6 秒也会拉直；新线的端点会自动吸附到已有图形的端点/角点（10px 内）。
- **选择 / 编辑**：
  - 单击选中（成组对象整组选中），Shift+单击多选/取消；空白处拖动**框选**范围内的对象，Shift+框选可追加。
  - 多选后显示整体外框与 8 个控制点，可整体移动/缩放、旋转、翻转、删除。
  - 选择模式下**右键**对象弹出菜单：复制、剪切、删除、组合、拆分组合；空白处可粘贴/全选。快捷键 `Cmd+C/X/V/A`、`Cmd+G` 组合、`Shift+Cmd+G` 拆分。
  - 对象可组合成组，组可以再与其它对象或组一起组合；拆分后恢复为独立对象。
- **音符 / 音乐符号**：选「音符」工具后弹出 5×7 符号面板（Bravura 字体，共 34 项），格子随可用空间自动缩小，位置始终避开主面板与悬浮球：
  - 基础 22 项：五线谱（拖动绘制长度）、高音/低音/中音谱号、小节线/终止线、拍号 4/4·3/4·2/4·6/8、全/二分/四分/八分/十六分音符与休止符、重音、强。
  - 节拍节奏型 12 项（均为一拍，休止版把首音换成休止符；按十六分音符网格排布，每拍 4 格）：前八后十六、前十六后八、切分音(16+8+16)、前附点(附八+十六)、后附点(十六+附八)、双十六分，及各自休止版。
  - 放置方式：按住拖动，**拖动距离决定符号大小**（16–240px，单击则沿用当前宽度）；`− / +` 按 4px 微调，颜色独立记忆。
- **颜色 / 粗细**：面板只保留一个当前颜色块，点击弹出 9 色调色板（含黑色）；`− / +` 调整粗细。自由笔/激光/形状 1–20，荧光笔 6–60，音符 16–240；每种工具分别记住颜色和粗细。
- **橡皮**：按住右键拖动擦除，光标处有实时圆圈指示范围。两种模式可切换：`速度`（划得越快圆越大，按屏幕分辨率缩放）和 `固定`。只擦除接触到的部分，形状会被擦成断开的线段；每次擦除算一步撤销。
- **撤销 / 重做**：最多 30 步快照，覆盖绘制、橡皮、清空、移动缩放旋转翻转删除；`Cmd+Z` / `Shift+Cmd+Z`，或 `Delete` 撤销（选中图形时 `Delete` 删除选中项）。
- **历史画板**：清空、切到穿透模式或退出时自动存一份带时间戳的快照，可点开「历史」恢复任意一份；保留期可在弹层底部切换 1 / 3 / 5 / 10 / 30 天 / 永久。
- **导出 PNG**：把当前所有标注导出为透明背景 PNG（覆盖全部屏幕），弹出保存对话框默认存到桌面。
- **模式**：
  - `绘制模式`：左键画、右键擦。在面板里选任意工具会直接进入绘制模式。
  - `穿透模式`：标注继续显示在最上层，鼠标点击完全穿透到下层应用。
  - 全局快捷键 `⌥D`（Option+D）：在任意应用前台时都能一键切换绘制/穿透。
- **清空**：清除所有标注并退回穿透模式（清空前自动进历史画板）。
- **状态栏入口**：菜单栏的铅笔图标点击/右键都能打开同一个面板。即使隐藏了悬浮球，也能从状态栏打开面板继续绘制。
- **关于 / 检查更新**：面板右上角「关于」打开版本与作者信息，显示当前版本号与 build（`1.1.9` / build 11），列出 B站主页（大伟鼓谱）、项目源码与大伟鼓谱播放器链接；「检查更新」先查 GitHub Releases API，不通时改跟随 `releases/latest` 跳转解析最新版本号，发现新版本时「关于」按钮亮红点。应用内下载优先走内置加速节点，某个节点不通或文件不完整时自动换下一个，全部失败再回退 GitHub 直连；下载后校验文件大小，发布资产带 SHA-256 时同时校验。下载完成后自动解压、核对版本与 build 并校验签名，替换当前 App 后重启到新版本；替换或启动失败会自动恢复旧版本，安装包另存到「下载」文件夹。Windows 重启前会清理 PyInstaller 单文件环境变量，避免新版本弹出 “Failed to load Python DLL” 错误。也可点「复制地址」自行下载，或用浏览器打开下载。启动约 2.5 秒后静默检查一次，只亮红点不打扰。
- **开机自启**：面板顶部「开机自启」开关，开启后按钮高亮蓝色并提示已开启，点击关闭；登录/开机后自动启动（macOS 写入 LaunchAgent，Windows 写入当前用户启动项；应用移动或更新后同步修正启动路径）。
- **隐藏球 / 退出**：面板右上角按钮。
- **持久化**：标注与工具偏好保存在本机 `UserDefaults`，重启 App 后仍在原位置。

## 使用

1. 启动后屏幕右上角出现悬浮球，菜单栏出现铅笔图标。
2. 点击悬浮球展开面板，点「绘制模式」。
3. 选择笔刷、颜色、粗细（选笔刷即进入绘制模式），左键拖动绘制；右键拖动擦除。
4. 需要调整图形时切到「选择」工具，点中图形后拖控制点或使用旋转/翻转按钮。
5. 画完点面板里的「穿透模式」或按 `⌥D`；面板会自动收起，标注固定显示，鼠标可正常操作其他应用。再按 `⌥D` 可切回绘制模式。
6. 下次要再画：点悬浮球（或菜单栏铅笔图标）→ 绘制模式 → 选笔刷继续。

## Windows 移植版

`windows/` 目录是对应的 Windows 源码：使用 Python + PySide6 + Win32 API 重写，交互与功能对齐 v1.1.9。

- 免安装 exe 在 Release 的 `ScreenDraw-Windows-v1.1.9.zip`（x64，压缩包内只有单文件 `ScreenDraw.exe`，源码见仓库 `windows/` 目录）和 `ScreenDraw-Windows-v1.1.9-arm64.exe`（ARM64）中。
- 切换绘制 / 穿透的全局热键在 Windows 上为 **F8**（macOS 为 `⌥D`）。
- 数据保存在 `%LOCALAPPDATA%\ScreenDraw\`（`annotations.json`、`prefs.json`、`history.json`）。
- 从源码运行：`pip install PySide6 pyinstaller`，然后 `python windows/ScreenDraw.py`；打包命令见 `windows/README.md`。
- 详见 [windows/README.md](windows/README.md)。

## 从源码构建

需要 macOS 11+ 与 Xcode Command Line Tools：

```bash
xcode-select --install
./scripts/build.sh
open dist/屏幕绘制.app
```

构建脚本会编译 `Sources/main.swift`，组装 `dist/屏幕绘制.app`，复制图标与 `Info.plist`，并做 ad-hoc 签名。

### 目录结构

```
Sources/main.swift      全部功能实现（Swift + AppKit，单文件）
Resources/Info.plist    App 元信息
Resources/AppIcon.icns  App 图标
Resources/BravuraText.otf  音乐符号字体（SMuFL / SIL OFL 1.1）
Resources/BravuraText-LICENSE.txt  Bravura 字体许可
scripts/build.sh        一键构建脚本
scripts/makeicon.swift  重新生成图标的母图脚本
docs/icon.png           图标预览
windows/ScreenDraw.py   Windows 移植版源码（Python + PySide6）
windows/make_icon.py    Windows 图标生成脚本
windows/icon.ico        Windows 应用图标
windows/README.md       Windows 版说明
```

### 重新生成图标

```bash
swift scripts/makeicon.swift icon.png
```

得到 1024×1024 PNG 后，用 `sips` 生成各尺寸放入 `AppIcon.iconset`，再执行 `iconutil -c icns AppIcon.iconset -o Resources/AppIcon.icns`。

## 说明

- App 不联网、不收集数据，标注与偏好保存在本机 `UserDefaults`，历史画板保存在 `~/Library/Application Support/ScreenDraw/history.json`。
- 没有后台常驻进程，退出后不保留悬浮球。
- 在双显示器环境中，菜单栏图标由系统放在当前活跃显示器的菜单栏；悬浮球固定在主屏右上角，可拖动。
- 运行中调整显示器排列、缩放、分辨率或插拔显示器时，覆盖层会自动跟随更新；悬浮球若落到屏幕外会回到主屏右上角。
- 发布包为 arm64 构建；Intel Mac 可按上面的步骤从源码编译。
- Windows 版 exe 未做代码签名，首次运行可能触发 SmartScreen 提示；介意可安装 Python 后直接运行 `windows/ScreenDraw.py`。

## License

[MIT](LICENSE)

音乐符号字体 **Bravura Text** © Steinberg Media Technologies GmbH，SIL Open Font License 1.1（见 `Resources/BravuraText-LICENSE.txt`）；字形采用 SMuFL 标准。
