# 地图画导入（iOS）

把图片导入网易 / 基岩版解密存档为地图画（filled_map），以结构方块模板交付：
进游戏放结构方块、填模板名，整面展示框墙一次加载。功能与安卓版逐项一致。

- 三屏流程：选存档（zip / .mcworld，解压到副本、原存档不修改）+ 选图片
  （相册 / 文件）→ 设置拼图（宽高 1–16、画质 原图/均衡/省体积、适配
  裁剪/留边/拉伸、边色、背板 平滑石头/石英块/无、模板名与地图画名可中文、
  预计增量实时算）→ 导入完成（复制模板名、保存 / 分享新存档）。
- 界面：iOS 26 原生风（实色分层：栏 systemBackground 纯实色+发丝描边、
  按钮 secondarySystemBackground 胶囊，两层色差分开；v0.2.1 闪退修复后
  不用材质玻璃/hover/数字动画）、SF Symbols、系统分段控件/Menu、触感
  反馈、硬件键盘快捷键 ⌘O/⌘S/⌘↩/⌘R 等，深浅模式持久化，拼图设置与
  命名自动记住（进程被杀重开还在；已选存档/图片需重新选）。
  iPad 按宽度三档布局：≥1024pt 双面板内嵌三栏、700–1023pt 右面板内嵌
  左面板抽屉、窄宽（iPhone/Split View）双抽屉，画布优先不被挤没；
  工具栏「导入生成」与右面板钮固定在滚动区外，窄屏不用横滑找；
  矮窗口自动收状态栏。文件浏览器（沙盒版：面包屑/搜索/快速访问/
  详细信息排序/文件名+类型；iPhone 窄屏只整屏 detent、窗口化按钮隐藏，
  iPad 宽屏半屏/整屏两档），浏览应用文件区
  （Documents：导入的存档、导入的图片、导出）+ 临时区。外部存档/图片
  经系统选择器导入一次后副本存入应用文件区，导出落在 Documents/导出；
  沙盒限制不能浏览整个设备。
- 引擎：`App/MapArtEngine.swift`（扫描 / 去重 / 量化 / 写 SSTable + 结构模板）。
- zip 解压 / 打包：`App/ZipArchive.swift`，无第三方库，中央目录解析 +
  Compression 框架流式 inflate/deflate，CRC32 校验，路径穿越防护。
- 工程：XcodeGen（`project.yml`），包名 `ci.kz.kotiya.mapart`，最低 iOS 26，
  版本 0.2.2 (13)。`xcodegen generate` 后用 Xcode 打开 `MapArtImport.xcodeproj`。
- 构建：`.github/workflows/ios.yml`（仓库根目录），macos + Xcode 26，未签名 IPA
  （需自签名安装），产物名 `map-art-import-ios`。
- 图标：`scripts/make_icon.py` 生成（深绿底 + 展示框地图画 + 网格线）。
