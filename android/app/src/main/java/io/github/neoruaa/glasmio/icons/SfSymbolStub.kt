@file:JvmName("SfSymbolKt")

package io.github.neoruaa.glasmio.icons

import androidx.compose.runtime.ProvidableCompositionLocal
import androidx.compose.runtime.staticCompositionLocalOf

/**
 * glasmio-icons 传递依赖已排除（SF 字形 72MiB + Apple 版权），但
 * glasmio-glass 的 GlassSurface 首帧无条件读取
 * SfSymbolKt.getLocalSfToolbarSymbols()，缺类即 NoClassDefFoundError
 * 打开闪退（vc23 实锤：dex 引用该类、包内无此类）。
 * 本应用不用任何 SF 图标，提供同签名空桩：恒 false，玻璃面走
 * 非 SF 工具栏分支，其余行为不变。
 */
val LocalSfToolbarSymbols: ProvidableCompositionLocal<Boolean> =
    staticCompositionLocalOf { false }
