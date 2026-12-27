package ci.kz.kotiya.mapart

import android.app.Activity
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Matrix
import android.graphics.Paint
import android.media.ExifInterface
import android.net.Uri
import android.provider.OpenableColumns
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.activity.compose.setContent
import androidx.compose.foundation.gestures.detectTransformGestures
import androidx.compose.foundation.hoverable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsHoveredAsState
import androidx.compose.foundation.Image
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.background
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.Saver
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.FilterQuality
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.nativeCanvas
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.input.pointer.PointerEventType
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.core.content.FileProvider
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.WindowInsetsControllerCompat
import io.github.neoruaa.glasmio.core.GlassColors
import io.github.neoruaa.glasmio.core.GlasmioTheme
import io.github.neoruaa.glasmio.core.glasmioColorScheme
import io.github.neoruaa.glasmio.glass.GlassEmphasis
import io.github.neoruaa.glasmio.glass.GlassSurface
import io.github.neoruaa.glasmio.glass.GlasmioBackdropHost
import io.github.neoruaa.glasmio.ui.GlasmioButton
import io.github.neoruaa.glasmio.ui.GlasmioButtonSize
import io.github.neoruaa.glasmio.ui.GlasmioMenu
import io.github.neoruaa.glasmio.ui.GlasmioMenuItem
import io.github.neoruaa.glasmio.ui.GlasmioSegmentedControl
import io.github.neoruaa.glasmio.ui.GlasmioSlider
import io.github.neoruaa.glasmio.ui.GlasmioSliderTrackConfiguration
import io.github.neoruaa.glasmio.ui.GlasmioSwitch
import ui.feice.mochi.basic.MochiProgressBar
import ui.feice.mochi.basic.MochiSurface
import ui.feice.mochi.basic.MochiTextField
import ui.feice.mochi.shape.MochiCapsule
import ui.feice.mochi.shape.MochiRoundedRectangle
import ui.feice.mochi.theme.ColorSchemeMode
import ui.feice.mochi.theme.MochiTheme
import ui.feice.mochi.theme.ThemeController
import ci.kz.kotiya.mapart.engine.MapArtEngine
import ci.kz.kotiya.mapart.engine.SaveCryptoEngine
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Job
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.BufferedInputStream
import java.io.BufferedOutputStream
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.io.IOException
import java.nio.file.AtomicMoveNotSupportedException
import java.nio.file.Files
import java.nio.file.StandardCopyOption
import java.util.Locale
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicLong
import java.util.zip.ZipEntry
import java.util.zip.ZipException
import java.util.zip.ZipInputStream
import java.util.zip.ZipOutputStream
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt
import kotlin.math.sqrt


// 面板组件层：菜单/工具钮/步进滑杆/分段/标尺/行组件（自 MainActivity 机械拆分，逻辑零改动）。
internal fun backingLabel(b: MapArtEngine.Backing): String = when (b) {
    MapArtEngine.Backing.SMOOTH_STONE -> "平滑石头"
    MapArtEngine.Backing.QUARTZ -> "石英块"
    MapArtEngine.Backing.NONE -> "无"
}

/** 背包预置隐藏方块清单（与 MC 音乐工坊一致）：id / 胶囊名 / 格子简称。 */
internal val PRESET_BLOCKS: List<Triple<String, String, String>> = listOf(
    Triple("minecraft:structure_block", "结构方块", "结"),
    Triple("minecraft:command_block", "命令方块", "命"),
    Triple("minecraft:chain_command_block", "连锁命令", "连"),
    Triple("minecraft:repeating_command_block", "循环命令", "循"),
    Triple("minecraft:barrier", "屏障", "障"),
    Triple("minecraft:light_block", "光源方块", "光"),
    Triple("minecraft:structure_void", "结构空位", "空"),
    Triple("minecraft:deny", "拒绝方块", "拒"),
    Triple("minecraft:allow", "允许方块", "允"),
    Triple("minecraft:border_block", "边界方块", "界")
)

internal fun presetBlockLabel(blockId: String): String =
    PRESET_BLOCKS.firstOrNull { it.first == blockId }?.second ?: blockId

/** 格子位置文案：0..8 快捷栏第 1..9 格，9..35 背包第 1..27 格。 */
internal fun presetSlotLabel(slot: Int): String =
    if (slot < 9) "快捷栏第 ${slot + 1} 格" else "背包第 ${slot - 8} 格"

/** 橙线配色：浅奶油纸 / 深暖黑、正文实色卡、陶土橙强调。
 *  与 Mochi 主题种子色、Glasmio accent 同源（见 Orange 令牌）。 */
internal class OrangePalette(
    val appBg: Color, val menuBg: Color,
    val panelBg: Color, val canvasBg: Color, val btnBg: Color,
    val border: Color, val text: Color, val muted: Color,
    val accent: Color, val accentText: Color, val selBg: Color,
    val tileBg: Color, val inputBg: Color, val gridLine: Color,
    val warnBg: Color, val warnText: Color, val closeRed: Color,
    val navBg: Color, val dialogBg: Color, val dialogSelBg: Color
)

internal fun orangePalette(dark: Boolean): OrangePalette = if (dark) OrangePalette(
    appBg = Orange.WarmBlack,
    menuBg = Orange.WarmBlack, panelBg = Color(0xFF292524),
    canvasBg = Color(0xFF211D1B), btnBg = Color(0xFF3A332E),
    border = Color(0xFF453C35), text = Color(0xFFF5F0E8),
    muted = Color(0xFFB8A99A), accent = Orange.Deep,
    accentText = Color(0xFFF0B48E), selBg = Color(0xFF4A2E20),
    tileBg = Color(0xFF3A2A20), inputBg = Color(0xFF332C27),
    gridLine = Color(0x1FFFFFFF), warnBg = Color(0xFF4A3A12),
    warnText = Color(0xFFF2D38A), closeRed = Color(0xFFFF6961),
    navBg = Color(0xFF292524), dialogBg = Color(0xFF292524),
    dialogSelBg = Color(0xFF4A2E20)
) else OrangePalette(
    appBg = Orange.Cream,
    menuBg = Orange.Cream, panelBg = Color(0xFFFFFFFF),
    canvasBg = Color(0xFFF3EFE6), btnBg = Color(0xFFF0E9DE),
    border = Color(0xFFE3D9CB), text = Color(0xFF292524),
    muted = Color(0xFF7A6F63), accent = Orange.Deep,
    accentText = Orange.Deep, selBg = Color(0xFFF7E3D3),
    tileBg = Color(0xFFF3E7D8), inputBg = Color(0xFFFFFFFF),
    gridLine = Color(0x14000000), warnBg = Color(0xFFFDF3D6),
    warnText = Color(0xFF7A4D00), closeRed = Color(0xFFD64541),
    navBg = Color(0xFFFFFFFF), dialogBg = Color(0xFFFFFFFF),
    dialogSelBg = Color(0xFFF7E3D3)
)

internal class MenuEntry(
    val label: String,
    val enabled: Boolean = true,
    val checked: Boolean = false,
    val action: () -> Unit = {}
)

/** 菜单栏一项：Glasmio 玻璃菜单，空 label 是分隔线。 */
@Composable
internal fun OrangeMenu(label: String, pal: OrangePalette, items: List<MenuEntry>) {
    var expanded by remember { mutableStateOf(false) }
    val separators = items.count { it.label.isEmpty() }
    GlasmioMenu(
        expanded = expanded,
        onExpandedChange = { expanded = it },
        itemCount = items.size - separators,
        separatorCount = separators,
        reserveCheckmarkSpace = true,
        anchor = { onClick ->
            Box(
                Modifier.heightIn(min = 48.dp).clip(MochiCapsule)
                    .hoverHighlight(pal.btnBg, pal.selBg)
                    .clickable { onClick() }
                    .padding(horizontal = 16.dp),
                contentAlignment = Alignment.Center
            ) {
                Text(label, color = pal.text, fontSize = 15.sp)
            }
        }
    ) { _, close ->
        items.forEach { item ->
            if (item.label.isEmpty()) {
                Box(
                    Modifier.fillMaxWidth().height(1.dp)
                        .padding(horizontal = 16.dp)
                        .background(pal.border)
                )
            } else {
                GlasmioMenuItem(
                    title = item.label,
                    onClick = {
                        close()
                        item.action()
                    },
                    checked = if (item.checked) true else null,
                    enabled = item.enabled
                )
            }
        }
    }
}

/** 鼠标 hover 高亮（平板接鼠标/触控板）：悬停时背景切 hover 色。
 *  触摸设备没有 hover，行为与普通 background 一致。调用处先 clip
 *  再接这个，背景才会被圆角裁住。 */
@Composable
internal fun Modifier.hoverHighlight(base: Color, hover: Color): Modifier {
    val interaction = remember { MutableInteractionSource() }
    val hovered by interaction.collectIsHoveredAsState()
    return this.background(if (hovered) hover else base)
        .hoverable(interaction)
}

/** 标题栏窗口键 / 状态栏缩放键：圆形按钮，热区至少 48dp。 */
@Composable
internal fun WindowKey(
    symbol: String, color: Color, width: androidx.compose.ui.unit.Dp = 52.dp,
    hoverColor: Color = Color.Transparent,
    onClick: () -> Unit
) {
    Box(
        Modifier.size(width = width, height = 48.dp)
            .semantics { contentDescription = symbol }
            .clickable(role = Role.Button) { onClick() },
        contentAlignment = Alignment.Center
    ) {
        Box(
            Modifier.size(38.dp).clip(CircleShape)
                .hoverHighlight(hoverColor, hoverColor),
            contentAlignment = Alignment.Center
        ) {
            Text(symbol, color = color, fontSize = 15.sp)
        }
    }
}

/** 工具栏按钮：Glasmio 玻璃，主操作 Prominent 深橙。 */
@Composable
internal fun ToolBtn(
    label: String, pal: OrangePalette, primary: Boolean, enabled: Boolean,
    onClick: () -> Unit
) {
    GlasmioButton(
        onClick = onClick,
        modifier = Modifier.heightIn(min = if (primary) 56.dp else 48.dp),
        emphasis = if (primary) GlassEmphasis.Prominent
            else GlassEmphasis.Regular,
        size = GlasmioButtonSize.Large,
        enabled = enabled
    ) {
        Text(
            label, fontSize = 15.sp, maxLines = 1,
            color = when {
                !enabled -> pal.muted
                primary -> Color.White
                else -> pal.text
            },
            fontWeight = if (primary) FontWeight.Bold else FontWeight.Normal
        )
    }
}

@Composable
internal fun HLine(pal: OrangePalette) {
    Box(Modifier.fillMaxWidth().height(1.dp).background(pal.border))
}

@Composable
internal fun SectionTitle(
    text: String, pal: OrangePalette, modifier: Modifier = Modifier
) {
    Text(text, modifier, color = pal.muted, fontSize = 13.sp,
        fontWeight = FontWeight.Bold)
}

/** 项目行：图标 + 文字，选中橙底，热区至少 48dp。 */
@Composable
internal fun TreeRow(
    pal: OrangePalette, icon: String, text: String, selected: Boolean,
    muted: Boolean, onClick: () -> Unit
) {
    Row(
        Modifier.fillMaxWidth().heightIn(min = 48.dp)
            .clip(MochiRoundedRectangle(16.dp))
            .hoverHighlight(
                if (selected) pal.selBg else Color.Transparent, pal.selBg)
            .clickable(role = Role.Button) { onClick() }
            .padding(horizontal = 8.dp, vertical = 6.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        Text(icon, color = if (muted) pal.muted else pal.accentText,
            fontSize = 14.sp)
        Spacer(Modifier.width(8.dp))
        Text(text, color = if (muted) pal.muted else pal.text,
            fontSize = 14.sp, maxLines = 2,
            overflow = TextOverflow.Ellipsis)
    }
}

@Composable
internal fun TreeChild(pal: OrangePalette, text: String) {
    Text(text, Modifier.padding(start = 28.dp, top = 2.dp, bottom = 2.dp),
        color = pal.text, fontSize = 14.sp, maxLines = 1,
        overflow = TextOverflow.Ellipsis)
}

/** 属性只读值行：标签 + 实色值框（Mochi 正文面）。 */
@Composable
internal fun PropValueRow(pal: OrangePalette, label: String, value: String) {
    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
        Text(label, color = pal.muted, fontSize = 14.sp,
            modifier = Modifier.width(76.dp))
        MochiSurface(
            modifier = Modifier.weight(1f).heightIn(min = 44.dp),
            shape = MochiRoundedRectangle(14.dp),
            color = pal.inputBg,
            contentColor = pal.text
        ) {
            Box(
                Modifier.padding(horizontal = 12.dp, vertical = 10.dp),
                contentAlignment = Alignment.CenterStart
            ) {
                Text(value, color = pal.text, fontSize = 14.sp, maxLines = 1,
                    overflow = TextOverflow.Ellipsis)
            }
        }
    }
}

/** 宽/高/数量：−/+ 精确步进（恢复旧版）+ Glasmio 滑杆透镜刻度吸附，值在右侧。 */
@Composable
internal fun StepperRow(
    pal: OrangePalette, label: String, value: Int,
    minValue: Int = 1, maxValue: Int = 16, onChange: (Int) -> Unit
) {
    Row(
        Modifier.fillMaxWidth().heightIn(min = 56.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        Text(label, color = pal.muted, fontSize = 14.sp,
            modifier = Modifier.width(64.dp))
        WindowKey("−", if (value > minValue) pal.text else pal.muted,
            width = 40.dp, hoverColor = pal.selBg) {
            onChange((value - 1).coerceIn(minValue, maxValue))
        }
        GlasmioSlider(
            value = value.toFloat(),
            onValueChange = { onChange(it.roundToInt().coerceIn(minValue, maxValue)) },
            modifier = Modifier.weight(1f)
                .semantics { contentDescription = label },
            valueRange = minValue.toFloat()..maxValue.toFloat(),
            trackConfiguration = GlasmioSliderTrackConfiguration(
                numberOfTicks = maxValue - minValue + 1,
                allowsTickValuesOnly = true
            ),
            minimumTrackTintColor = Orange.Deep
        )
        WindowKey("＋", if (value < maxValue) pal.text else pal.muted,
            width = 40.dp, hoverColor = pal.selBg) {
            onChange((value + 1).coerceIn(minValue, maxValue))
        }
        Spacer(Modifier.width(4.dp))
        Text(
            "$value", color = pal.text, fontSize = 17.sp,
            fontWeight = FontWeight.Bold,
            modifier = Modifier.width(36.dp),
            textAlign = TextAlign.End
        )
    }
}

/** 分段：Glasmio 玻璃分段透镜。 */
@Composable
internal fun SegmentedRow(
    pal: OrangePalette, label: String, options: List<String>, selected: Int,
    onSelect: (Int) -> Unit
) {
    Row(
        Modifier.fillMaxWidth().heightIn(min = 56.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        Text(label, color = pal.muted, fontSize = 14.sp,
            modifier = Modifier.width(64.dp))
        GlasmioSegmentedControl(
            items = options.mapIndexed { i, text -> i to text },
            selected = selected,
            onSelected = onSelect,
            modifier = Modifier.weight(1f),
            height = 48.dp
        )
    }
}

/** 画布顶部标尺：每块一刻度，隔几块标块号（0 起）。 */
@Composable
internal fun RulerH(pal: OrangePalette, blocks: Int, width: androidx.compose.ui.unit.Dp) {
    androidx.compose.foundation.Canvas(Modifier.width(width).height(22.dp)) {
        val labelStep = when { blocks > 8 -> 4; blocks > 4 -> 2; else -> 1 }
        val paint = Paint()
        paint.textSize = 11.sp.toPx()
        paint.color = pal.muted.toArgb()
        paint.isAntiAlias = true
        paint.textAlign = Paint.Align.CENTER
        for (i in 0..blocks) {
            val x = size.width * i / blocks
            val major = i % labelStep == 0 || i == blocks
            val tickH = if (major) 9.dp.toPx() else 5.dp.toPx()
            drawLine(pal.muted.copy(alpha = 0.6f),
                Offset(x, size.height - tickH), Offset(x, size.height), 1f)
            if (major) {
                val label = i.toString()
                val half = paint.measureText(label) / 2f
                val labelX = if (size.width > half * 2) {
                    x.coerceIn(half, size.width - half)
                } else {
                    size.width / 2f
                }
                drawContext.canvas.nativeCanvas.drawText(
                    label, labelX, size.height - 11.dp.toPx(), paint)
            }
        }
    }
}

/** 画布左侧标尺。 */
@Composable
internal fun RulerV(pal: OrangePalette, blocks: Int, height: androidx.compose.ui.unit.Dp) {
    androidx.compose.foundation.Canvas(Modifier.width(30.dp).height(height)) {
        val labelStep = when { blocks > 8 -> 4; blocks > 4 -> 2; else -> 1 }
        val paint = Paint()
        paint.textSize = 11.sp.toPx()
        paint.color = pal.muted.toArgb()
        paint.isAntiAlias = true
        paint.textAlign = Paint.Align.RIGHT
        for (i in 0..blocks) {
            val y = size.height * i / blocks
            val major = i % labelStep == 0 || i == blocks
            val tickW = if (major) 9.dp.toPx() else 5.dp.toPx()
            drawLine(pal.muted.copy(alpha = 0.6f),
                Offset(size.width - tickW, y), Offset(size.width, y), 1f)
            if (major) {
                val fm = paint.fontMetrics
                val baseline = (y + 4.dp.toPx()).coerceIn(
                    -fm.ascent,
                    maxOf(-fm.ascent, size.height - fm.descent))
                drawContext.canvas.nativeCanvas.drawText(
                    i.toString(), size.width - 12.dp.toPx(),
                    baseline, paint)
            }
        }
    }
}

@Composable
internal fun InfoRow(pal: OrangePalette, k: String, v: String) {
    Row(Modifier.fillMaxWidth()) {
        Text(k, color = pal.muted)
        Spacer(Modifier.width(16.dp))
        Text(v, fontWeight = FontWeight.Medium, color = pal.text,
            modifier = Modifier.weight(1f), textAlign = TextAlign.End)
    }
}
