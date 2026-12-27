# 交接记录

倒序时间线，最新在最上面。

## 2026-12-27 · 双端橙线重做（进行中）
- 双端界面全面换橙线设计：陶土橙双线不规律游荡串联内容、奶油纸/暖黑深浅双版、衬线大标题、大留白、字删到只剩短名。
- 安卓用最新两个库：Mochi Compose 0.7.0 管主题令牌与正文实色卡/列表/设置、G2 连续圆角；Glasmio 0.1.7 管玻璃按钮、底栏、分段、开关滑杆透镜、菜单与 Sheet。同屏只留一套玻璃采样，不双库打架；不用 glasmio-icons，图标走自有集。
- iOS 用原生 Liquid Glass（glassEffect）对位，同布局同语言，不引第三方 UI 库。
- 安卓最低版本升到 12（minSdk 31，Glasmio 硬要求），安卓 8–11 不再支持；kotiya 本人设备安卓 16 以上，不受影响。
- 新增开屏引导：首次只看一遍，设置里可重看，绝不每次放。
- 版本 v2.0.1：安卓 versionCode 19、iOS build 20。功能一项不少，旧 UI 残留清干净。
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
