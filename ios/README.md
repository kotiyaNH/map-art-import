# 地图画导入（iOS）

把图片导入网易 / 基岩版存档为地图画（filled_map），以结构方块模板交付：
进游戏放结构方块、填模板名，整面展示框墙一次加载。功能与安卓版逐项一致。

- 三格式导入/导出：导入按 db 文件魔数自动识别（不看后缀）——网易加密
  存档内置解密（魔数 0x801D3001 + 8 字节密钥循环 XOR，默认密钥
  "88329851"、自定义密钥用 CURRENT 明文反推，核心移植自存档解密
  kotiyaNH/save-decrypt，`App/Engine/SaveCrypto.swift` 文件头 GPL-3.0 声明）、
  解密 zip、国际版 .mcworld 明文直读；旧版 AES 加密明确报错。
  完成页导出三选一（网易加密版 / 解密 zip / 国际版 .mcworld，
  默认跟随导入格式，导出默认文件名以地图画名为基底，命名 海报1-地图画-加密.zip / 海报1-地图画.zip /
  海报1-地图画.mcworld，改选后重新打包；回加密用导入时同一把密钥，
  明文导入导出加密用默认密钥）。写到哪里默认另外导出（原存档不动）；
  直接注入仅应用文件区内文件（显式选择 + 二次确认、注入前 .bak 备份
  只留最近一份、临时文件校验、原子替换、失败回滚、完成页可恢复备份），
  外部文件注入置灰、只能另外导出。外部打开：可从文件 App 等外部入口
  打开 .mcworld / .zip 存档进入导入。
- 三屏流程：选存档（三种格式，解压到副本、加密的在副本里解密）+ 选图片
  （相册 / 文件）→ 设置拼图（宽高 1–16、画质 原图/均衡/省体积、适配
  裁剪/留边/拉伸、边色、背板 平滑石头/石英块/无、模板名与地图画名可中文、
  背包预置方块（默认关，见下）、预计增量实时算）→ 导入完成（复制模板名、
  选导出格式与写到哪里、
  保存 / 分享 / 直接注入）。
- 界面：橙线风格（陶土橙双线、无圆点；内容页橙线停动态、只作静态点缀，
  开屏引导保留双线游荡，减少动态时全静态；奶油纸 #FAF9F5 / 暖黑 #1C1917 底、卡白 / #292524、
  陶土橙 #D97757、深橙 #B9552F 主钮，配色真源 `App/Design/Palette.swift`；
  正文卡实色、原生 Liquid Glass 全 App 只两处：主按钮 + 悬浮底栏
  （`App/Design/Components.swift`），分段 / 步进 / 开关滑杆一律实色；
  iPhone 模块化原生单栏：原生 TabView（系统 Liquid Glass 底栏）
  四页（项目/画布/属性/设置）+ NavigationStack + List/Form/Section
  模块流（打开存档/选择图片/拼图设置/命名/背包预置/导入生成/
  完成导出各成模块，共享同一 store），菜单收进各页「更多」，
  不保留电脑样（无标题栏/菜单栏/工具栏/抽屉），
  开屏引导三帧首次只看一遍、设置可重看，正式版调试开关默认隐藏、
  长按版本号露出）、SF Symbols、触感反馈、
  深浅模式持久化，拼图设置与
  命名自动记住（进程被杀重开还在；已选存档/图片需重新选）。
  按窗口宽高分档（不按设备名写死）：宽窗 ≥1024pt 原生 NavigationSplitView 三栏、
  中宽 700–1023pt 右面板内嵌左面板抽屉、窄窗（iPhone/Split View 窄分屏）
  走手机模块化单栏，画布优先不被挤没；iPad 为单场景，不支持多窗口；
  工具栏「导入生成」与右面板钮固定在滚动区外，窄屏不用横滑找；
  矮窗口自动收状态栏。文件浏览器（沙盒版：面包屑/搜索/快速访问/
  详细信息排序/文件名+类型；iPhone 窄屏只整屏 detent、窗口化按钮隐藏，
  iPad 宽屏半屏/整屏两档），浏览应用文件区
  （Documents：导入的存档、导入的图片、导出）+ 临时区。外部存档/图片
  经系统选择器导入一次后副本存入应用文件区，导出落在 Documents/导出；
  沙盒限制不能浏览整个设备。
- 背包预置方块（与 MC 音乐工坊同款，移植自其 iOS
  `MusicExporter.swift` 背包预置实现）：设置区卡片默认关，开启后选
  10 种隐藏方块（结构/命令/连锁命令方块/循环命令方块/屏障/光源/结构空位/拒绝/
  允许/边界）胶囊、数量 1–64、36 格点选（上 27 背包 + 下 9 快捷栏，
  44pt 格横向滚动），导入时把方块替换塞进玩家背包指定格（该格原
  物品被替换）；结构方块结构名默认跟随本次模板名（可改、跟随状态
  持久化），预填加载模式与尺寸（厚=带背板 2/无背板 1、行、列），
  进游戏拿出来放下就能加载。引擎按 seq 取 `~local_player` 最新
  记录（表 + .log）字节级 patch（未知字段原样保留、无 Inventory
  插入、不足 36 补空、快捷栏格同步 SelectedInventorySlot），patch
  记录进同一张新 SSTable；无玩家/删除标记/解析失败跳过预置、导入
  照常（不合成默认玩家），完成页显示预置结果或跳过原因。生存模式
  需创造 / OP 才能使用这些方块。开关/方块/格子/数量/结构名跟随
  全部持久化。
- 引擎：`App/Engine/MapArtEngine.swift`（扫描 / 去重 / 量化 / 写 SSTable +
  结构模板 + 背包预置 patch）。
- zip 解压 / 打包：`App/Engine/ZipArchive.swift`，无第三方库，中央目录解析 +
  Compression 框架流式 inflate/deflate，CRC32 校验，路径穿越防护。
- 工程：XcodeGen（`project.yml`），包名 `ci.kz.kotiya.mapart`，最低 iOS 26，
  版本 2.0.1 (25)。源码分四层：`App/Core`（模型 / 文件 / 选择器）、
  `App/Screens`（界面）、`App/Design`（配色 / 橙线 / 通用组件）、
  `App/Engine`（引擎）；入口 `App/MapArtImportApp.swift` 只挂 ContentView、
  陶土橙 tint、深浅选择（schemeChoice）与 onOpenURL 通知转发
  （`.mapArtOpenURL`，object 为 URL）。`xcodegen generate` 后用 Xcode
  打开 `MapArtImport.xcodeproj`。
- 构建：`.github/workflows/ios.yml`（仓库根目录），Groundbox macOS runner + Xcode 26，未签名 IPA
  （需自签名安装），产物名 `map-art-import-ios`；改动 `ios/**` 推送时触发。
- 许可证分清：存档加解密引擎核心按 GPL-3.0（移植自 kotiyaNH/save-decrypt，
  见 `App/Engine/SaveCrypto.swift` 文件头），仓库整体按 PolyForm Noncommercial
  1.0.0 并附带排除 Anthropic 条款，见根目录 `LICENSE` 与 `THIRD_PARTY_NOTICES.md`。
- 图标：`scripts/make_icon.py` 生成（奶油纸底 + 双根橙线游荡 + 地图块拼图）。
