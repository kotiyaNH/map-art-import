# 交接记录

倒序时间线，最新在最上面。

## 2026-12-30 · 安卓编译错修复 vc35（本地，未推送）
- `MainScreen.kt:1391 Unresolved repackBatchPending`：与 `doBatchImport` 同为 MainScreen 内局部函数，Kotlin 局部函数不能前向引用，定义原在 1760 行调用之后。整函数（65 行）前移到 `doBatchImport` 之前，逻辑零改动；升 vc35。
- 同类全仓扫（android/**/*.kt 局部函数定义前调用）：仅此一处；另两处命中是类成员函数（MainActivity.handleViewIntent、PathIteratorImpl.next 抽象成员），成员可前向引用，非同类。

## 2026-12-30 · 批量多图队列 vc34/build32（本地，未推送未构建）
- 双端同步：队列上限20（相册/文件多选，超限截断明说）、共用设置快照、画名取文件名清洗、模板 mapart:画名撞名加 -2/-3、逐张顺序写同一副本、单张失败记原因继续、取消停剩余标已取消、成功≥1 只打包一次（多张导出名「批量N张」、只成功一张用画名）、全失败不打包失败项留队列、打包失败独立批量 pending 只重打包、完成页成功/失败逐项清单、分享说明列全部成功模板、历史每张一条。单图 pending 与批量 pending 互斥拦截防静默吞成果。
- 手机单栏/平板多栏均有队列入口；主题即时与玻璃 emptyBackdrop 未动；引擎零改动。实时预览页同批加批量队列/批量结果模拟。
- 验证静态：双端括号配平、git diff --check、iOS verify_port 151 PASS 后因缺 prototype-db 中止（build32 断言等价脚本全过）；安卓编译限时未跑成（Gradle 启动超时），iOS 本机无 Xcode。待批准推送双端构建+真机验多选/批量全流程。

## 2026-12-29 · 主题即时重绘 vc33/build31（本地，未推送）
- bug：切主题要再切深浅才生效。iOS 根因 Ink 只带 scheme、主题变值不变 SwiftUI 跳过子视图 body；修 Ink 带 themeId/customHex + themeRevision 环境键叶子组件全读 + FileBrowser 自监听。
- 安卓：LocalPalette 改动态 compositionLocalOf；themeRevision（预设切换/自定义松手递增）key 强制玻璃采样 host 重建重捕获，拖滑杆不重建。
- 升 vc33/build31，verify_port 断言同步。实时预览 HTML 同批（切页/主题/深浅/手机平板即时变）。

## 2026-12-29 · 全面升级批 vc32/build30（本地，未推送）
- 三路审计后双端落码：逻辑困死/删文件夹保护/sheet竞态/忙碌禁用/主题配套缺项全修；对比度（iOS选中底、安卓语义色黑白灰保留）、字号令牌、页边24、命中48、去套娃、动画一次+减动效、橙线20fps/60s静止。
- 新功能双端：分享附带使用说明+复制说明、拼图预设收藏（上限8）、导入历史（上限50）。批量多图队列单独下一批。
- 引擎零改动。安卓本地编译因内存不足 daemon 死亡未跑成（日志 ~/workspace/map-art-rebuild/simrig-vc32/），iOS verify_port 静态 243 checks PASS。待批准推送双端构建。

## 2026-12-28 · 最终落码 A–U（本地，未推送未构建）
- 按四轮补丁包 A–U 最终落码清单落码，版本升 v2.0.1、iOS build25 / 安卓 vc23 全同步点（工程文件、README×3、HANDOFF、发布说明、横幅删圆点、Verification 校验）。
- 文档口径统一：预置 10 种、玻璃实述（主按钮与底栏液态玻璃，正文实色卡）、签名句、引擎 GPL-3.0 与仓库整体 PolyForm 分清、档位按窗口宽高、arm64 / iOS 26+ / 安卓 12+ / 旧签名先卸载 / 未签名自签、iPad 不多窗口、橙线内容页停动态开屏保留、导出以画名为基底、安卓设置持久化且保留导出、外部打开入口、调试开关正式版隐藏。
- 本批只落码，未推送、未构建、未发包；推送另批（iOS push 改 `ios/**` 会自动触发构建）。

## 2026-12-27 · 双端橙线重做（进行中）
- 双端界面全面换橙线设计：陶土橙双线不规律游荡串联内容、奶油纸/暖黑深浅双版、衬线大标题、大留白、字删到只剩短名。
- 安卓用最新两个库：Mochi Compose 0.7.0 管主题令牌与正文实色卡/列表/设置、G2 连续圆角；Glasmio 0.1.7 管玻璃按钮、底栏、分段、开关滑杆透镜、菜单与 Sheet。同屏只留一套玻璃采样，不双库打架；不用 glasmio-icons，图标走自有集。
- iOS 用原生 Liquid Glass（glassEffect）对位，同布局同语言，不引第三方 UI 库。
- 安卓最低版本升到 12（minSdk 31，Glasmio 硬要求），安卓 8–11 不再支持；kotiya 本人设备安卓 16 以上，不受影响。
- 新增开屏引导：首次只看一遍，设置里可重看，绝不每次放。
- 版本 v2.0.1：安卓 versionCode 23、iOS build 25。功能一项不少，旧 UI 残留清干净。
- 构建路线：安卓走 Colab（GitHub 安卓 workflow 只留手动兜底，push 不再自动触发，避免重复烧额度），iOS 走 Groundbox。
- 正式发布：双包合并一个 v2.0.1 Release，构建验包后经 kotiya 同意才发；Release 说明草稿在 `docs/release-notes-v2.0.1.md`。

## 2026-12-26 · 许可证更换
- 换 PolyForm Noncommercial 1.0.0 并附带排除 Anthropic 条款：非商用可以、商用不行。此前以 GPL-3.0 取得的旧副本仍按 GPL 授权，不追溯收回。

## 2026-12-25 · iOS 打磨
- iOS 显示、深色对比、布局与图标打磨，v2.0.1 build 19。未发正式版。

## 2026-12-23 · iOS 构建切 Groundbox
- 正式 iOS workflow 的 runner 切到 groundbox-macos-6vcpu；试跑 workflow 后续已删除。

## 2026-12-21 · v2.0.1 统一与签名更换
- 双端版本号统一为 v2.0.1（此前安卓 v0.1.16、iOS v0.2.6 已发布，为当前 Latest），下次真构建双包合并发一个 Release。
- 安卓签名更换，旧签名作废：装过旧签名版的用户装新版前先卸载旧版一次，之后恢复覆盖安装。
