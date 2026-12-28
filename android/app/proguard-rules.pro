# 地图画导入 release R8 规则。
# engine 为纯 Java 计算、无反射/序列化入口；仍整体保留防误裁，
# 体积影响可忽略，换取导入/注入核心路径零风险。
-keep class ci.kz.kotiya.mapart.engine.** { *; }
# 崩溃栈可读
-keepattributes SourceFile,LineNumberTable
-renamesourcefileattribute SourceFile
# glasmio-icons 已排除（SF 字形 72MiB+版权）；运行期真会走到的
# SfSymbolKt 已由同名空桩提供（dex 已核对定义类名），其余 icons
# 类只在从不调用的 SF 分支引用，dontwarn 只抑制这类永不运行的类。
-dontwarn io.github.neoruaa.glasmio.icons.**

# SfSymbol 空桩必须保留原名，GlassSurface 按原签名引用
-keep class io.github.neoruaa.glasmio.icons.SfSymbolKt { *; }
-keep class io.github.neoruaa.glasmio.icons.** { *; }
