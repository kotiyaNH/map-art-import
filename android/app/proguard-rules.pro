# 地图画导入 release R8 规则。
# engine 为纯 Java 计算、无反射/序列化入口；仍整体保留防误裁，
# 体积影响可忽略，换取导入/注入核心路径零风险。
-keep class ci.kz.kotiya.mapart.engine.** { *; }
# 崩溃栈可读
-keepattributes SourceFile,LineNumberTable
-renamesourcefileattribute SourceFile
# glasmio-icons 已在 gradle 排除（SF 字形 72MiB+版权）；GlassSurface
# 字节码引用 SfSymbolKt 仅在传 systemName 的分支，我们从不传。
-dontwarn io.github.neoruaa.glasmio.icons.**

# SfSymbol 空桩必须保留原名，GlassSurface 按原签名引用
-keep class io.github.neoruaa.glasmio.icons.SfSymbolStubKt { *; }
-keep class io.github.neoruaa.glasmio.icons.** { *; }
