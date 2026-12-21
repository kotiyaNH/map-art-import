# 地图画导入（安卓 + iOS）

把图片导入网易/基岩版解密存档为地图画：直写锁定 scale 0 地图记录 +
结构模板（默认带背板），不生成父级链、块去重、颜色量化，存档体积增量小。
游戏内放结构方块、填模板名加载整面展示框墙。

双端功能逐项一致，包名同为 `ci.kz.kotiya.mapart`。

- `android/`：安卓版（Kotlin + Jetpack Compose Material 3 原生，无 WebView），
  见 `android/README.md`。构建工作流 `.github/workflows/android.yml`，
  改动 `android/**` 时触发，产物 `map-art-import-android`（debug APK，覆盖安装）。
- `ios/`：iOS 版（SwiftUI 原生，最低 iOS 26），见 `ios/README.md`。
  构建工作流 `.github/workflows/ios.yml`，改动 `ios/**` 时触发，
  产物 `map-art-import-ios`（未签名 IPA，需自签名安装）。

输入输出均为解密后的存档 zip / .mcworld（配合存档解密工具使用），
原存档不修改，输出副本。画质（原图/均衡/省体积）、适配（裁剪/留边/拉伸）、
背板（平滑石头/石英块/无）均为选项；结构模板名与地图画名称可单独自定义（可中文）。

## 签名说明

本仓库为公开仓库。安卓固定签名的 keystore 文件本身有 32 位强随机密码保护，
以 base64 公开存放在 `android/signing/keystore.b64`；密码与 alias 只经
GitHub Secrets 以环境变量注入构建（`STORE_PASSWORD` / `KEY_ALIAS` /
`KEY_PASSWORD`），绝不进仓库。密码等环境变量缺失时回退默认 debug 签名
（本地/fork 构建可用，但与正式包签名不同、不能覆盖安装）。

注意：2026-12-21 起安卓签名已更换，旧签名作废。装过旧签名版本的用户，
安装新签名版本前需先卸载旧版一次，之后恢复覆盖安装。
