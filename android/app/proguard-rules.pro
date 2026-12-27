# 地图画导入 release R8 规则。
# engine 为纯 Java 计算、无反射/序列化入口；仍整体保留防误裁，
# 体积影响可忽略，换取导入/注入核心路径零风险。
-keep class ci.kz.kotiya.mapart.engine.** { *; }
# 崩溃栈可读
-keepattributes SourceFile,LineNumberTable
-renamesourcefileattribute SourceFile
