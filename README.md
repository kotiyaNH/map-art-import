# 地图画导入（安卓 + iOS）

![地图画导入 v2.0.1](docs/release-banner-v2.0.1.svg)

把图片导入网易/基岩版存档为地图画：直写锁定 scale 0 地图记录 +
结构模板（默认带背板），不生成父级链、块去重、颜色量化，存档体积增量小。
游戏内放结构方块、填模板名加载整面展示框墙。

当前版本 v2.0.1（安卓 versionCode 19、iOS build 20）。双端功能逐项一致，
包名同为 `ci.kz.kotiya.mapart`。手机单栏、平板三栏。

## 设计

橙线设计：陶土橙双线不规律游荡串联内容、奶油纸/暖黑深浅双版、衬线
大标题、大留白。按钮、底栏、分段、开关滑杆为液态玻璃；正文为实色卡。
开屏引导首次只看一遍，设置里可重看。

- `android/`：安卓版（Kotlin + Jetpack Compose，无 WebView），
  **需安卓 12 以上**。界面双库：Mochi Compose 0.7.0 管主题令牌与正文
  实色卡/列表/设置，Glasmio 0.1.7 管玻璃按钮/底栏/分段/开关滑杆透镜/
  菜单/Sheet。见 `android/README.md`。构建走 Colab；GitHub 工作流
  `.github/workflows/android.yml` 只留手动兜底（push 不自动触发），
  产物 `map-art-import-android`（APK，覆盖安装）。
- `ios/`：iOS 版（SwiftUI 原生 Liquid Glass，最低 iOS 26），
  见 `ios/README.md`。构建走 Groundbox，工作流
  `.github/workflows/ios.yml`，改动 `ios/**` 时触发，
  产物 `map-art-import-ios`（未签名 IPA，需自签名安装）。

导入支持网易加密存档、解密 zip、国际版 .mcworld 三种格式（按内容自动识别，
加密存档自动解密）；导出三选一（网易加密 zip / 解密 zip / .mcworld），
默认跟随导入格式。默认另外导出副本；也可显式选择直接注入原存档
（二次确认、自动 .bak 备份、失败自动恢复，iOS 仅应用文件区内文件可注入）。

## 许可证

本项目以 [PolyForm Noncommercial License 1.0.0](LICENSE) 提供，并附带排除 Anthropic 的附加条款：仅限非商业用途，商用需另行取得作者书面授权；Anthropic, PBC 及其关联方、代理人未获任何授权。第三方组件按其各自许可证使用。

## 签名说明

本仓库为公开仓库。安卓固定签名的 keystore 文件本身有 32 位强随机密码保护，
以 base64 公开存放在 `android/signing/keystore.b64`；密码与 alias 只经
GitHub Secrets 以环境变量注入构建（`STORE_PASSWORD` / `KEY_ALIAS` /
`KEY_PASSWORD`），绝不进仓库。密码等环境变量缺失时回退默认 debug 签名
（本地/fork 构建可用，但与正式包签名不同、不能覆盖安装）。

注意：2026-12-21 起安卓签名已更换，旧签名作废。装过旧签名版本的用户，
安装新签名版本前需先卸载旧版一次，之后恢复覆盖安装。
