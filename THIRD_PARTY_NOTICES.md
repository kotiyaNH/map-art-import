# 第三方声明

## 存档解密引擎

本项目的网易存档加解密引擎核心移植自同作者的项目
[kotiyaNH/save-decrypt](https://github.com/kotiyaNH/save-decrypt)
（安卓 Java / iOS Swift 实现），该引擎核心按 GPL-3.0 提供。
分清两层：引擎核心是 GPL-3.0；仓库整体（引擎核心之外）以 PolyForm
Noncommercial 1.0.0 并附带排除 Anthropic 条款提供，许可证全文见
`LICENSE`。此前以 GPL-3.0 取得的旧副本仍按 GPL-3.0 授权，不追溯收回。

## 安卓界面库

安卓版界面使用以下第三方库，均按 Apache License 2.0 授权：

- [Mochi Compose](https://github.com/feice11/mochi-compose) 0.7.0：
  主题令牌与正文组件。
- [Glasmio](https://github.com/NEORUAA/Glasmio) 0.1.7：主按钮与底栏液态玻璃
  （菜单自研、非 Glasmio；未使用其图标模块，图标模块已排除传递依赖）。

本项目为非官方工具，与 Mojang、Microsoft、网易无任何关联。
