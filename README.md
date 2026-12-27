# WOSM for macOS

WOSM（WPF OpenStreetMap Editor）的 **macOS 原生移植版**：用 Swift + Objective-C 重写，基于 AppKit /
CoreGraphics / CoreText，不依赖任何第三方包。

- 原项目：[KaltsitEsperantor/WPF-OpenStreetmap-Editor](https://github.com/KaltsitEsperantor/WPF-OpenStreetmap-Editor)（C# / WPF，Windows）
- 最低系统：**macOS 10.13 High Sierra**（x86_64，App 内嵌 Swift 运行时，可在无系统 Swift 运行时的旧系统上运行）
- 当前版本：0.1.2（macOS 原生版正式版，功能对应原项目 v0.5.2-beta.1 的部分能力）
- 许可：GNU GPL v3.0（见 `LICENSE.txt`）

> 状态：第一阶段可用版本已可运行 —— 瓦片底图 + 矢量数据浏览/编辑/保存 + 基础 OSM 下载。完整 1:1 对齐原项目
> 还需要后续迭代（见下文"与原项目的差距"与 `docs/PORTING.md`）。

## 功能概览（当前已实现）

**地图与图层**
- XYZ / TMS / ArcGIS / WMTS 风格瓦片源；`{z}` `{x}` `{y}` `{-y}` `{s}` `{switch:a,b,c}` `{zoom}`
  `{TileMatrix}` `{TileRow}` `{TileCol}` `{access_token}` `{quadkey}` 等占位符
- 内置 6 个影像源预设（Esri 世界影像、Esri Clarity、Mapbox 卫星、OpenAerialMap、OpenStreetMap、OpenTopoMap）
- 磁盘缓存（`~/Library/Caches/WOSM/Tiles`，按源哈希分目录、`.notile` 标记、按时间/容量清理）+ 内存 LRU 缓存
- 瓦片校验（字节级 PNG/JPEG/GIF/BMP 头检查，拒绝超大图）、无瓦片签名（ETag/MD5）与父级瓦片回退
- 图层：可见性、不透明度、添加影像源、删除、主图层、旋转影像顺序、右键/中键平移、滚轮以鼠标为中心缩放、适配数据范围

**矢量数据**
- 导入：GeoJSON、OSM XML (`.osm`)、OSM PBF (`.pbf`)、Shapefile（`.shp/.dbf/.prj/.cpg`）、KML、KMZ、GML、GPX
- 保存/导出：GeoJSON、OSM XML、GPX、KML、GML（原子写入，可选保留 `.bak` 备份）
- 导入投影：WGS 84、Web Mercator、CGCS2000（经纬度 / Mercator）、JGD2011、JGD2000、ETRS89
  （经纬度 / UTM 32N / 33N）、自定义 WKT（Transverse Mercator、Mercator 1SP/2SP、LCC 等）
- 渲染：按标签分类着色（道路分级、水系、绿地、建筑、POI 点位与配色），浅色/深色主题色板，虚线/描边，名称标签

**编辑**
- 选择 / Shift 加选 / 框选、移动（拖动或 Move 模式，共享顶点联动）、旋转（Rotate 模式拖动，或输入 `r20`）
- 绘制线 / 面（吸附到已有顶点与线段，点击首个顶点或 Enter/双击闭合，Backspace 退点，Esc 取消）、添加点
- 顶点：拖动、删除（悬停 Delete）、双击线段插入顶点
- 复制 / 剪切 / 粘贴 / 粘贴标签 / 创建副本 / 删除 / 隐藏 / 显示全部 / 全选
- 撤销 / 重做（⌘Z / ⇧⌘Z）
- 几何工具：直角化 Q、对齐成圆 O、对齐成线 L、均匀分布 Shift+B、镜像 Shift+M、由两点创建圆 Shift+O、简化、反转
- 输入命令：`r<角度>` 旋转、`mx<n>y<n>` 按分米向东/向北移动、`a` 完成草稿
- 数据校验窗口：无标签、坐标越界、连续重复点、未闭合面、退化面、空几何；可选中并定位到要素
- 预设浏览器（⇧⌘B）：搜索内置 JOSM 预设（500+，随界面语言显示本地化名称），一键把固定标签套用到选中要素
- 右侧面板：图层 / 要素列表（搜索、与画布选择同步）/ 标签编辑

**OSM 与界面**
- 文件 > 下载 OSM 数据（⇧⌘↓）：复刻原版的下载窗口 —— 在 OSM 标准瓦片预览图上左键拖拽画选区、右键拖拽平移、滚轮缩放，
  支持 Nominatim 地名搜索；面积 ≤0.25 平方度走标准 API，≤25 平方度自动改用 Overpass 回退；含进度条、取消、丢弃修改确认与错误映射
- 上传到 OSM（⇧⌘↑）：复刻原版 `OsmUploadWindow` —— 待创建/修改/删除对象列表、变更说明（含 BetterID AI 生成）、来源、请求审阅、
  上传策略（单请求 / 分包 / 逐个对象）与分块大小、不完整关系警告；文档同步、`.osc` 变更集序列化与 diffResult 回填、
  分包上传协调（413 拆分、gzip 重试、变更集 bbox 超限自动轮换新变更集）、错误映射与权限错误弹窗；"编辑原始 ID" 元数据对话框
- OSM 账户管理器（工具 > OSM 账户管理器）：多账户列表（当前/名称/平台/认证方式/API 地址/凭据），用户名密码或 OAuth 2.0（PKCE + 本地回环回调），
  验证 / 保存 / 激活 / 删除 / 授权；密钥存 Keychain，元数据兼容原版 `osm.accounts.json`
- 回退 OSM 变更集（左侧工具条撤销图标）：复刻原版 `OsmRevertWindow` —— 输入变更集 ID 检查预览（自动跳过已变更或缺失对象）、
  填写原因、确认后创建并上传反向变更集
- 设置：语言（原项目 10 种语言）、主题（系统/浅色/深色）、影像源管理（含仅会话有效的访问令牌）、默认导入投影
- 帮助窗口（快捷键参考）、关于窗口
- 命令行：`WOSM help | --version | import --input <file> | convert --input <file> --output <file> [--projection id] [--wkt wkt]`

## 与原项目的差距（后续迭代）

- BetterID AI 标签建议（变更说明生成已实现）、更新检查、启动诊断、CLI 的 `download`/`changeset`/`upload` 子命令
- 插件系统（进程/原生插件、信任库、JSON5 清单）、完整 CLI（download/changeset/upload）
- 预设工具栏、魔棒/快速选择/贝塞尔钢笔/建筑/挤出工具、拆分/合并/连接节点等拓扑操作
- 主题包安装 UI、主题编辑器、欢迎/启动画面、关系编辑器、图层面板独立窗口、参考图片/PDF 叠加层
- 瓦片编排高级特性（分级晋升、预测预取、Bing 元数据、自动最大缩放级别探测）

各子系统的详细移植规格保存在 `docs/port-specs/`，实现状态与平台差异记录在 `docs/PORTING.md`。

## 构建与运行

需要 Xcode 命令行工具（Swift 6.x 工具链）与 macOS。无需第三方依赖，无需网络。

```bash
swift build                        # 调试构建
swift test                         # 运行单元测试（84 个用例）
scripts/build-app.sh release       # 生成 build/WOSM.app（x86_64，最低 macOS 10.13，内嵌 Swift 运行时）
open build/WOSM.app
```

说明：
- `Package.swift` 设置 `platforms: [.macOS(.v10_13)]`，产物的最低系统版本为 10.13。
- 由于 10.13/10.14 系统不带 Swift 运行时，`scripts/build-app.sh` 会把 Xcode 工具链中的
  `swift-5.0/macosx/libswift*.dylib` 拷贝到 `Contents/Frameworks` 并写入 `@executable_path/../Frameworks` rpath。
- 当前仅构建 x86_64 切片（可在 Apple Silicon 上经 Rosetta 运行）；如需原生 arm64，需要以 macOS 11.0
  为最低版本单独构建并 `lipo` 合并（见 `docs/PORTING.md`）。
- 遵守 10.13 兼容约束：不使用 async/await、Combine、SwiftUI、SF Symbols 及 10.14+ API（不加可用性判断时）。

### 冒烟测试（无需屏幕录制权限）

应用支持通过环境变量打开文件并导出窗口各组件截图后退出，便于 CI/无头环境验证：

```bash
WOSM_OPEN_FILE=/path/to/map.geojson \
WOSM_SNAPSHOT_PATH=/tmp/wosm.png \
WOSM_SNAPSHOT_DELAY=6 \
build/WOSM.app/Contents/MacOS/WOSM
# 生成 /tmp/wosm.png 与 /tmp/wosm/{canvas,panel,toolbar,status}.png、/tmp/wosm/info.txt
# 其他调试开关：WOSM_SELECT_FIRST=1（选中首个要素）、WOSM_DOWNLOAD_PREVIEW=1（打开 OSM 下载窗口）
# WOSM_DOWNLOAD_SELECT="minLon,minLat,maxLon,maxLat"（预设选区）、WOSM_DOWNLOAD_AUTO=1（自动点击下载）
```

测试用二进制样本（PBF、Shapefile、DBF）由 `scripts/gen_test_fixtures.py` 生成到
`Tests/WOSMCoreTests/Fixtures/`。

## 键盘快捷键（macOS 用 ⌘ 对应原项目的 Ctrl）

| 快捷键 | 功能 |
| --- | --- |
| ⌘O / ⇧⌘N | 打开地图文件 / 新建 |
| ⌘S / ⇧⌘S / ⌘E | 保存 / 另存为 / 导出 GPX |
| ⇧⌘↓ | 下载 OSM 数据 |
| ⌘Z / ⇧⌘Z（或 ⌃⌘Z 同菜单） | 撤销 / 重做 |
| ⌘C / ⌘X / ⌘V / ⇧⌘V / ⌘D | 复制 / 剪切 / 粘贴 / 粘贴标签 / 创建副本 |
| ⌘A / ⌘, / ⇧⌘B | 全选 / 设置 / 预设浏览器 |
| ⌘+ / ⌘- / ⌘0 / + / - / PgUp / PgDn | 缩放 / 适配数据 |
| ⌥⌘P | 显示/隐藏右侧面板 |
| S / V / A | 选择 / 框选 / 绘制线 |
| R / M | 旋转模式 / 移动模式 |
| Q / O / L / ⇧O / ⇧B / ⇧M | 直角化 / 对齐成圆 / 对齐成线 / 创建圆 / 均匀分布 / 镜像 |
| W / P / C / J / H | （魔棒、拓扑工具部分未实现）/ 隐藏所选 |
| Delete / Backspace | 删除悬停顶点，否则删除所选要素（绘制中为回退顶点） |
| Esc / Enter | 取消绘制并回到选择模式 / 完成草稿或执行输入命令 |
| F1 或 ⇧⌘? | 帮助 |
| 输入 `r20`、`mx10`、`mx10y-5` 后回车 | 旋转 20°；向东 1 m；向东 1 m 并向南 0.5 m（单位：分米） |
| 右键拖动 / 中键拖动 / 滚轮 | 平移 / 平移 / 以鼠标位置缩放 |

## 目录结构

```text
Package.swift              SwiftPM 清单（可执行 WOSM；库 WOSMCore、WOSMNative）
Sources/
  WOSMNative/              Objective-C/C 底层：摘要(SHA256/MD5)、ZIP 读取、gzip/zlib 解压、ImageIO 解码
  WOSMCore/                Swift 业务与数据层（不依赖 AppKit）
    Models/                GeoPoint/GeoBounds、MapFeature、OsmDataset、MapDocument、SpatialIndex、TagPreset、校验模型
    Geo/                   坐标换算、投影与 WKT 解析、显示变换、测距/面积、局部米制坐标
    Services/              设置、主题、瓦片、导入导出（GeoJSON/OSM XML/PBF/Shapefile/GML/KML/KMZ/GPX）、
                           编辑会话与命令栈、几何工具、校验、样式表、本地化
    Resources/             本地化 JSON（10 种语言）、defaultpresets.xml、PresetNames.*.xml、内置主题、启动图
  WOSMApp/                 AppKit 界面与入口：主窗口、地图画布、右侧面板、设置/校验/帮助/OSM 下载窗口、CLI
Tests/WOSMCoreTests/       单元测试与 Fixtures
docs/PORTING.md            移植指南（约束、架构、实现状态、与原项目的差异）
docs/port-specs/           各子系统从原 C# 源码整理的移植规格（01–09）
scripts/                   build-app.sh、Info.plist、convert_localization.py、gen_test_fixtures.py
Assets/AppIcon.icns        应用图标（由启动图生成）
```

## 运行时文件位置

| 用途 | 路径 |
| --- | --- |
| 设置 / 图层列表 / 面板宽度 | `~/Library/Application Support/WOSM/settings.json` |
| 瓦片缓存 | `~/Library/Caches/WOSM/Tiles/` |
| 日志（瓦片/网络/启动） | `~/Library/Logs/WOSM/tile_requests.log`、`startup.log` |
| 旧版 Windows 名称目录（只读兼容） | `~/Library/Application Support/WPF-OpenStreetmap-Editor/` |

`settings.json` 沿用原项目的 PascalCase 字段结构，可直接读取原版配置（影像访问令牌不会写入磁盘，
加载时发现会被清除）。

## 许可

GNU General Public License v3.0，详见 `LICENSE.txt`。地图数据 © OpenStreetMap 贡献者（ODbL）；
内置影像源归各自提供商所有，请遵守其使用条款。
