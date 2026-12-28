package ci.kz.kotiya.mapart

import android.graphics.Paint
import android.provider.Settings
import androidx.activity.compose.BackHandler
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.tween
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.hoverable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsHoveredAsState
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.safeContent
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.runtime.withFrameMillis
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.MenuDefaults
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.nativeCanvas
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import ci.kz.kotiya.mapart.engine.MapArtEngine
import io.github.neoruaa.glasmio.glass.GlassEmphasis
import io.github.neoruaa.glasmio.ui.GlasmioButton
import io.github.neoruaa.glasmio.ui.GlasmioButtonSize
import io.github.neoruaa.glasmio.ui.GlasmioSegmentedControl
import io.github.neoruaa.glasmio.ui.GlasmioSlider
import io.github.neoruaa.glasmio.ui.GlasmioSliderTrackConfiguration
import ui.feice.mochi.basic.MochiSurface
import ui.feice.mochi.shape.MochiCapsule
import ui.feice.mochi.shape.MochiRoundedRectangle
import kotlin.math.roundToInt
import kotlin.math.sin

// 主题与面板组件层（安卓重写一线）：橙线令牌/配色/玻璃按钮/对话框/
// 引导/自研菜单/行组件。签名与旧 OrangeLine.kt + Panels.kt 一致，
// 差异见文件内注释（菜单自研、预置方块 10 种含边界方块、引导返回键拦截）。

/** 橙线设计令牌：双库（Mochi 主题种子 / Glasmio accent）共用这一套。 */
internal object Orange {
    val Line = Color(0xFFD97757)          // 陶土橙
    val LineSoft = Color(0xFFE8A87C)      // 细线
    val Deep = Color(0xFFB9552F)          // 按钮深橙（白字 4.77:1）
    val DeepText = Color(0xFFA84A28)      // 小字深橙（定版，对比度达标）
    val Cream = Color(0xFFFAF9F5)         // 浅奶油纸
    val WarmBlack = Color(0xFF1C1917)     // 深暖黑
    val Serif = FontFamily.Serif
}

/**
 * 统一尺寸体系（2026-12-28 真机反馈「元素又大又小」定版）：
 * 字三档 标题20/正文15/小字13（开屏大字34/40 为展示例外）；
 * 按钮高48、卡片间距16、页边24、图标24。同层同档，不再各写各的。
 */
internal object UiSize {
    val Title = 20.sp
    val Body = 15.sp
    val Small = 13.sp
    val ButtonH = 48.dp
    val CardGap = 16.dp
    val PageMargin = 24.dp
    val Icon = 24.dp
    val Touch = 48.dp
}

/** 橙线配色：浅奶油纸 / 深暖黑、正文实色卡、陶土橙强调。 */
internal class OrangePalette(
    val appBg: Color, val menuBg: Color,
    val panelBg: Color, val canvasBg: Color, val btnBg: Color,
    val border: Color, val text: Color, val muted: Color,
    val accent: Color, val accentText: Color, val selBg: Color,
    val tileBg: Color, val inputBg: Color, val gridLine: Color,
    val warnBg: Color, val warnText: Color, val closeRed: Color,
    val navBg: Color, val dialogBg: Color, val dialogSelBg: Color,
    val controlBorder: Color, val inputBorder: Color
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
    warnText = Color(0xFFF2D38A), closeRed = Color(0xFFFF8A80),
    navBg = Color(0xFF292524), dialogBg = Color(0xFF292524),
    dialogSelBg = Color(0xFF4A2E20),
    controlBorder = Color(0xFF8A7A6B), inputBorder = Color(0xFF8A7A6B)
) else OrangePalette(
    appBg = Orange.Cream,
    menuBg = Orange.Cream, panelBg = Color(0xFFFFFFFF),
    canvasBg = Color(0xFFF3EFE6), btnBg = Color(0xFFF0E9DE),
    border = Color(0xFFE3D9CB), text = Color(0xFF292524),
    muted = Color(0xFF6B5D52), accent = Orange.Deep,
    accentText = Orange.DeepText, selBg = Color(0xFFF7E3D3),
    tileBg = Color(0xFFF3E7D8), inputBg = Color(0xFFF6F1E8),
    gridLine = Color(0x14000000), warnBg = Color(0xFFFDF3D6),
    warnText = Color(0xFF7A4D00), closeRed = Color(0xFFB03A2E),
    navBg = Color(0xFFFFFFFF), dialogBg = Color(0xFFFFFFFF),
    dialogSelBg = Color(0xFFF7E3D3),
    controlBorder = Color(0xFFC97B54), inputBorder = Orange.Deep
)

@Composable
internal fun rememberReducedMotion(): Boolean {
    val ctx = LocalContext.current
    // 不缓存：系统里改了减动效，回到应用重组时即时生效
    return Settings.Global.getFloat(
        ctx.contentResolver,
        Settings.Global.ANIMATOR_DURATION_SCALE, 1f
    ) == 0f
}

/** 内容逐项浮现：错峰淡入上移，减少动态时直接显示。 */
private var orangeRisePlayed = false

@Composable
internal fun Modifier.orangeRise(index: Int): Modifier {
    val reduced = rememberReducedMotion()
    // 只首屏播一次：切页/跨档重组不再重播
    val progress = remember {
        Animatable(if (reduced || orangeRisePlayed) 1f else 0f)
    }
    LaunchedEffect(Unit) {
        if (!reduced && !orangeRisePlayed) {
            progress.animateTo(
                1f,
                tween(400, delayMillis = index * 60)
            )
            if (index == 0) orangeRisePlayed = true
        }
    }
    return this.graphicsLayer {
        alpha = progress.value
        translationY = (1f - progress.value) * 36f
    }
}

/**
 * 两根橙线完全动态全屏游荡（只开屏引导用，内容页停常驻线）：每根线由一组控制点牵引，控制点各自做
 * 不同频率/相位的李萨如式游走——横穿、打圈、永动，无固定轨迹。
 * 线本身就是全部，无任何圆点/光点点缀；减少动态时静止一帧。
 * 纯 Canvas 绘制、无 pointerInput，绝不吞触摸。只开屏引导用，
 * 内容页不常驻，避免玻璃采样层被动态线持续唤醒捕获。
 */
@Composable
internal fun OrangeLines(dark: Boolean, modifier: Modifier = Modifier) {
    val reduced = rememberReducedMotion()
    // 相位连续累加（不按周期重启），两根线不同速度也不会跳变
    var phase by remember { mutableStateOf(1.7f) }
    LaunchedEffect(reduced) {
        if (!reduced) {
            var last = withFrameMillis { it }
            val start = last
            // 常驻量化：约 20fps（delay 40+帧间隔）、最多跑 60 秒
            // 约 1200 帧后停在静止帧；引导关掉即取消。以前 30fps
            // 无上限，停在引导页会一直烧 GPU 发烫。
            while (last - start < 60_000L) {
                val now = withFrameMillis { it }
                phase += (now - last) / 47000f * (Math.PI * 2).toFloat()
                last = now
                kotlinx.coroutines.delay(40)
            }
        }
    }
    // 每根线 9 个控制点的游走参数（种子固定、轨迹不固定）：
    // 基准位置 + 两组不同频正弦叠加，幅度大到横穿/打圈
    val lines = remember {
        listOf(
            LineSpec(widthDp = 2.6f, alpha = 0.9f, seed = 0f, speed = 1f),
            LineSpec(widthDp = 1.4f, alpha = 0.75f, seed = 2.3f, speed = 1.37f)
        )
    }
    Canvas(modifier.fillMaxSize()) {
        val w = size.width
        val h = size.height
        lines.forEachIndexed { lineIndex, spec ->
            val t = phase * spec.speed + spec.seed
            val pts = Array(9) { i ->
                val fi = i / 8f
                // 控制点基准沿对角散布，游走幅度 ±45% 屏宽/高：
                // 点会越过中线、绕圈、整线横穿，不是原地抖动
                val bx = fi
                val by = 0.12f + fi * 0.76f
                val x = bx + 0.42f * sin(t * 1.31f + i * 1.93f) *
                    sin(t * 0.47f + i * 0.71f)
                val y = by + 0.34f * sin(t * 1.73f + i * 2.41f) *
                    sin(t * 0.59f + i * 1.13f)
                Offset(x * w, y * h)
            }
            val path = Path()
            path.moveTo(pts[0].x, pts[0].y)
            for (i in 1 until pts.size) {
                val prev = pts[i - 1]
                val cur = pts[i]
                val mid = Offset((prev.x + cur.x) / 2f, (prev.y + cur.y) / 2f)
                path.quadraticBezierTo(prev.x, prev.y, mid.x, mid.y)
            }
            path.lineTo(pts.last().x, pts.last().y)
            val color = when (lineIndex) {
                0 -> Orange.Line
                1 -> if (dark) Color(0xFFC97B54) else Orange.LineSoft
                else -> Orange.LineSoft
            }
            drawPath(
                path, color = color,
                style = Stroke(
                    width = spec.widthDp.dp.toPx(), cap = StrokeCap.Round
                ),
                alpha = spec.alpha
            )
        }
    }
}

private data class LineSpec(
    val widthDp: Float,
    val alpha: Float,
    val seed: Float,
    val speed: Float
)

/** Glasmio 玻璃主按钮（Prominent 深橙白字），热区高 56dp。 */
@Composable
internal fun GlassPrimaryButton(
    label: String,
    enabled: Boolean = true,
    modifier: Modifier = Modifier,
    onClick: () -> Unit
) {
    if (!enabled) {
        // 禁用态不用玻璃：实色浅底+次级字（对比浅5.10/深5.39），
        // 避免 Glasmio 禁用底上白字看不见（vc25 旧伤）。
        val dark = androidx.compose.foundation.isSystemInDarkTheme()
        Box(
            modifier.heightIn(min = 48.dp)
                .clip(MochiRoundedRectangle(24.dp))
                .background(if (dark) Color(0xFF4A2E20) else Color(0xFFF7E3D3))
                .padding(horizontal = 24.dp, vertical = 12.dp),
            contentAlignment = Alignment.Center
        ) {
            Text(label, fontSize = 15.sp, fontWeight = FontWeight.Bold,
                color = if (dark) Color(0xFFB8A99A) else Color(0xFF6B5D52),
                maxLines = 1)
        }
        return
    }
    GlasmioButton(
        onClick = onClick,
        // 实色深橙垫底：玻璃透亮底时白字对比不跌破 4.5
        modifier = modifier.heightIn(min = 48.dp)
            .background(Orange.Deep, MochiRoundedRectangle(24.dp)),
        emphasis = GlassEmphasis.Prominent,
        size = GlasmioButtonSize.Large,
        enabled = true
    ) {
        Text(label, fontSize = 15.sp, fontWeight = FontWeight.Bold,
            color = Color.White, maxLines = 1)
    }
}

/** Glasmio 玻璃次按钮（Regular），热区高至少 48dp。 */
@Composable
internal fun GlassGhostButton(
    label: String,
    pal: OrangePalette,
    enabled: Boolean = true,
    modifier: Modifier = Modifier,
    onClick: () -> Unit
) {
    GlasmioButton(
        onClick = onClick,
        modifier = modifier.heightIn(min = 48.dp),
        emphasis = GlassEmphasis.Regular,
        size = GlasmioButtonSize.Large,
        enabled = enabled
    ) {
        Text(label, fontSize = 15.sp,
            color = if (enabled) pal.text else pal.muted, maxLines = 1)
    }
}

/**
 * 通用对话框：Mochi 实色卡（G2 圆角）承载内容，长内容可滚，
 * 按钮走 Glasmio 玻璃。替代旧 Material 对话框。
 */
@Composable
internal fun OrangeDialog(
    pal: OrangePalette,
    title: String,
    onDismiss: () -> Unit,
    confirmLabel: String? = null,
    onConfirm: (() -> Unit)? = null,
    confirmEnabled: Boolean = true,
    dismissLabel: String? = "取消",
    content: @Composable () -> Unit
) {
    Dialog(
        onDismissRequest = onDismiss,
        properties = DialogProperties(usePlatformDefaultWidth = false)
    ) {
        val maxDialogH = (LocalConfiguration.current.screenHeightDp * 0.92f).dp
        MochiSurface(
            modifier = Modifier
                .padding(horizontal = 24.dp)
                .widthIn(max = 560.dp)
                .heightIn(max = maxDialogH)
                .fillMaxWidth(),
            shape = MochiRoundedRectangle(28.dp),
            color = pal.panelBg,
            contentColor = pal.text
        ) {
            Column(
                Modifier.padding(24.dp),
                verticalArrangement = Arrangement.spacedBy(16.dp)
            ) {
                Text(
                    title, fontFamily = Orange.Serif, fontSize = 20.sp,
                    fontWeight = FontWeight.Bold, color = pal.text
                )
                Box(
                    Modifier.weight(1f, fill = false)
                        .verticalScroll(rememberScrollState())
                ) { content() }
                if (confirmLabel != null || dismissLabel != null) {
                    Row(
                        Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.spacedBy(12.dp)
                    ) {
                        if (dismissLabel != null) {
                            GlassGhostButton(
                                dismissLabel, pal,
                                modifier = Modifier.weight(1f)
                            ) { onDismiss() }
                        }
                        if (confirmLabel != null && onConfirm != null) {
                            GlassPrimaryButton(
                                confirmLabel,
                                enabled = confirmEnabled,
                                modifier = Modifier.weight(1f)
                            ) { onConfirm() }
                        }
                    }
                }
            }
        }
    }
}

/** 像素地图块墙：引导与空状态共用的地图画特色意象（3x4 编号格，编号=行-列）。 */
@Composable
internal fun PixelWall(pal: OrangePalette, modifier: Modifier = Modifier, frame: Int = 0) {
    val tileColors = listOf(
        Color(0xFF93B294), Color(0xFFA8BFA8), Color(0xFFE8B04B),
        Color(0xFF7FA184), Color(0xFF5F7263), Color(0xFF8A9B6E),
        Color(0xFF4A5D4F), Color(0xFF66754E), Color(0xFF3A4A3E),
        Color(0xFF62755A), Color(0xFF5F7263), Color(0xFF8A9B6E)
    )
    Column(
        modifier,
        verticalArrangement = Arrangement.spacedBy(4.dp)
    ) {
        for (r in 0 until 3) {
            Row(horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                for (c in 0 until 4) {
                    Box(
                        Modifier.size(52.dp)
                            .clip(MochiRoundedRectangle(12.dp))
                            .background(
                                tileColors[(r * 4 + c + frame * 3) %
                                    tileColors.size]
                            )
                            .padding(4.dp),
                        contentAlignment = Alignment.BottomStart
                    ) {
                        val tile = tileColors[(r * 4 + c + frame * 3) %
                            tileColors.size]
                        // 按格底色明暗选字色，浅格深字、深格白字
                        val lum = 0.299f * tile.red + 0.587f * tile.green +
                            0.114f * tile.blue
                        Text(
                            "${r + 1}-${c + 1}", fontSize = 13.sp,
                            color = if (lum > 0.62f) Color(0xFF292524)
                                else Color.White,
                            fontWeight = FontWeight.Bold
                        )
                    }
                }
            }
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun FeatureChips(pal: OrangePalette, labels: List<String>) {
    // 只读说明签（不可点），FlowRow 按宽自然换行不截断
    FlowRow(
        horizontalArrangement = Arrangement.spacedBy(8.dp),
        verticalArrangement = Arrangement.spacedBy(8.dp)
    ) {
        labels.forEach { label ->
            Box(
                Modifier.clip(MochiCapsule)
                    .background(pal.selBg)
                    .padding(horizontal = 16.dp, vertical = 8.dp)
            ) {
                Text(label, fontSize = 13.sp, color = pal.text)
            }
        }
    }
}

/**
 * 开屏引导三帧，讲地图画自己的功能特色，不是通用欢迎页：
 * 三格式自动识别 → 拼成一面墙 → 挂进存档。
 * 首次只自动看一遍（调用方记 prefs），设置里可重看，绝不每次放。
 * 返回键拦截为跳过/完成（前两帧跳过、末帧完成），引导中按返回
 * 不退出应用（修旧边角）。
 */
@Composable
internal fun OnboardingOverlay(
    dark: Boolean,
    pal: OrangePalette,
    onDone: () -> Unit
) {
    var frame by remember { mutableIntStateOf(0) }
    BackHandler { onDone() }
    Box(
        Modifier.fillMaxSize()
            .background(if (dark) Orange.WarmBlack else Orange.Cream)
            .windowInsetsPadding(WindowInsets.safeContent)
    ) {
        OrangeLines(dark)
        Column(
            Modifier.align(Alignment.Center)
                .widthIn(max = 560.dp)
                .fillMaxWidth().fillMaxHeight()
                .verticalScroll(rememberScrollState())
                .padding(horizontal = 32.dp, vertical = 32.dp),
            verticalArrangement = Arrangement.Center
        ) {
            when (frame) {
                0 -> {
                    Text(
                        "地图画导入", fontFamily = Orange.Serif,
                        fontSize = 40.sp, fontWeight = FontWeight.Bold,
                        color = pal.text,
                        modifier = Modifier.orangeRise(0)
                    )
                    Spacer(Modifier.height(24.dp))
                    PixelWall(pal, Modifier.orangeRise(2), frame = frame)
                    Spacer(Modifier.height(24.dp))
                    Text(
                        "三格式自动识别", fontFamily = Orange.Serif,
                        fontSize = 20.sp, fontWeight = FontWeight.Bold,
                        color = pal.text, modifier = Modifier.orangeRise(3)
                    )
                    Spacer(Modifier.height(12.dp))
                    Box(Modifier.orangeRise(4)) {
                        FeatureChips(
                            pal,
                            listOf(
                                "网易加密 zip", "解密 zip",
                                ".mcworld", "加密自动解密"
                            )
                        )
                    }
                }
                1 -> {
                    Text(
                        "拼成一面墙", fontFamily = Orange.Serif,
                        fontSize = 34.sp, fontWeight = FontWeight.Bold,
                        color = pal.text,
                        modifier = Modifier.orangeRise(0)
                    )
                    Spacer(Modifier.height(24.dp))
                    PixelWall(pal, Modifier.orangeRise(1), frame = frame)
                    Spacer(Modifier.height(24.dp))
                    Box(Modifier.orangeRise(2)) {
                        FeatureChips(
                            pal,
                            listOf(
                                "去重：相同地图块只写一次",
                                "省体积",
                                "背板可选 平滑石/石英/无",
                                "画质 原图/均衡/省体积",
                                "适配 裁剪/留边/拉伸",
                                "预计增量先算账"
                            )
                        )
                    }
                    Spacer(Modifier.height(16.dp))
                    Text(
                        "模板名进游戏填，结构方块一次加载整面墙",
                        fontSize = 13.sp, color = pal.muted,
                        lineHeight = 20.sp, modifier = Modifier.orangeRise(3)
                    )
                }
                else -> {
                    Text(
                        "挂进存档", fontFamily = Orange.Serif,
                        fontSize = 34.sp, fontWeight = FontWeight.Bold,
                        color = pal.text,
                        modifier = Modifier.orangeRise(0)
                    )
                    Spacer(Modifier.height(24.dp))
                    PixelWall(pal, Modifier.orangeRise(1), frame = frame)
                    Spacer(Modifier.height(24.dp))
                    Box(Modifier.orangeRise(2)) {
                        FeatureChips(
                            pal,
                            listOf(
                                "另外导出不碰原存档",
                                "直接注入自动备份",
                                "背包预置结构方块（可选）",
                                "中文命名模板与画名"
                            )
                        )
                    }
                    Spacer(Modifier.height(16.dp))
                    Text(
                        "直接注入二次确认，失败自动恢复 .bak",
                        fontSize = 13.sp, color = pal.muted,
                        lineHeight = 20.sp, modifier = Modifier.orangeRise(3)
                    )
                }
            }
            Spacer(Modifier.height(32.dp))
            // 细线进度 + 帧号（不用圆点）
            Row(verticalAlignment = Alignment.CenterVertically) {
                Box(
                    Modifier.weight(1f).height(2.dp)
                        .background(pal.border)
                ) {
                    Box(
                        Modifier.fillMaxWidth((frame + 1) / 3f)
                            .height(2.dp).background(Orange.Deep)
                    )
                }
                Spacer(Modifier.width(12.dp))
                Text("${frame + 1}/3", color = pal.muted, fontSize = 13.sp)
            }
            Spacer(Modifier.height(16.dp))
            GlassPrimaryButton(
                if (frame < 2) "继续" else "开始",
                modifier = Modifier.fillMaxWidth()
            ) {
                if (frame < 2) frame++ else onDone()
            }
            if (frame < 2) {
                Spacer(Modifier.height(8.dp))
                Box(
                    Modifier.fillMaxWidth().heightIn(min = 48.dp)
                        .clip(MochiCapsule)
                        .clickable(role = Role.Button) { onDone() },
                    contentAlignment = Alignment.Center
                ) {
                    Text("跳过", fontSize = 15.sp, color = pal.muted)
                }
            }
        }
    }
}

internal class MenuEntry(
    val label: String,
    val enabled: Boolean = true,
    val checked: Boolean = false,
    val action: () -> Unit = {}
)

/**
 * 菜单栏一项：自研菜单（绝不用玻璃库菜单——其图标传递依赖含
 * Apple 版权几何，见 build.gradle.kts 排除说明）。
 * 锚点胶囊 + material3 DropdownMenu 浮层：勾选 ✓ 自有文本、
 * 空 label 分隔线、禁用灰、hover 高亮。
 */
@Composable
internal fun OrangeMenu(label: String, pal: OrangePalette, items: List<MenuEntry>) {
    var expanded by remember { mutableStateOf(false) }
    Box {
        Box(
            Modifier.heightIn(min = 48.dp).clip(MochiCapsule)
                .hoverHighlight(
                    if (expanded) pal.selBg else pal.btnBg, pal.selBg
                )
                .clickable(role = Role.Button) { expanded = true }
                .padding(horizontal = 16.dp),
            contentAlignment = Alignment.Center
        ) {
            Text(label, color = pal.text, fontSize = 15.sp, maxLines = 1)
        }
        DropdownMenu(
            expanded = expanded,
            onDismissRequest = { expanded = false },
            modifier = Modifier
                .widthIn(min = 248.dp, max = 360.dp)
                .background(pal.dialogBg, MochiRoundedRectangle(20.dp))
        ) {
            items.forEach { item ->
                if (item.label.isEmpty()) {
                    HorizontalDivider(
                        modifier = Modifier.padding(horizontal = 16.dp),
                        color = pal.border
                    )
                } else {
                    DropdownMenuItem(
                        text = {
                            Text(
                                item.label, fontSize = 15.sp, maxLines = 1,
                                overflow = TextOverflow.Ellipsis
                            )
                        },
                        onClick = {
                            expanded = false
                            item.action()
                        },
                        modifier = Modifier
                            .heightIn(min = 48.dp)
                            .hoverHighlight(Color.Transparent, pal.selBg),
                        enabled = item.enabled,
                        leadingIcon = {
                            Box(
                                Modifier.width(20.dp),
                                contentAlignment = Alignment.Center
                            ) {
                                if (item.checked) {
                                    Text(
                                        "✓", fontSize = 15.sp,
                                        fontWeight = FontWeight.Bold,
                                        color = pal.accentText
                                    )
                                }
                            }
                        },
                        colors = MenuDefaults.itemColors(
                            textColor = pal.text,
                            disabledTextColor = pal.muted
                        )
                    )
                }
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
    symbol: String, color: Color, width: Dp = 52.dp,
    hoverColor: Color = Color.Transparent,
    label: String? = null,
    enabled: Boolean = true,
    onClick: () -> Unit
) {
    val humanLabel = label ?: when (symbol) {
        "—" -> "最小化"
        "▢" -> "全屏"
        "❐" -> "还原窗口"
        "✕" -> "关闭"
        "−" -> "减小"
        "＋" -> "增大"
        "←" -> "左移一格"
        "→" -> "右移一格"
        "↑" -> "上移一格"
        "↓" -> "下移一格"
        else -> symbol
    }
    Box(
        Modifier.size(width = width, height = 48.dp)
            .semantics {
                contentDescription = humanLabel
                if (!enabled) stateDescription = "已到界限"
            }
            .clickable(role = Role.Button, enabled = enabled) { onClick() },
        contentAlignment = Alignment.Center
    ) {
        Box(
            Modifier.size(38.dp).clip(CircleShape)
                .hoverHighlight(hoverColor, hoverColor),
            contentAlignment = Alignment.Center
        ) {
            Text(symbol, color = color, fontSize = 20.sp)
        }
    }
}

/** 工具栏按钮：Glasmio 玻璃，主操作 Prominent 深橙。
 *  旧签名 primary/enabled 无默认值；此处加默认值（旧位置/命名调用
 *  均兼容，主屏线可省略）。 */
@Composable
internal fun ToolBtn(
    label: String, pal: OrangePalette,
    primary: Boolean = false, enabled: Boolean = true,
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

/** 旧签名 (text, pal, modifier)。 */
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
            fontSize = 15.sp)
        Spacer(Modifier.width(8.dp))
        Text(text, color = if (muted) pal.muted else pal.text,
            fontSize = 15.sp, maxLines = 2,
            overflow = TextOverflow.Ellipsis)
    }
}

@Composable
internal fun TreeChild(pal: OrangePalette, text: String) {
    Text(text, Modifier.padding(start = 28.dp, top = 2.dp, bottom = 2.dp),
        color = pal.text, fontSize = 15.sp, maxLines = 1,
        overflow = TextOverflow.Ellipsis)
}

/** 属性只读值行：标签 + 实色值框（Mochi 正文面）。 */
@Composable
internal fun PropValueRow(pal: OrangePalette, label: String, value: String) {
    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
        Text(label, color = pal.muted, fontSize = 15.sp,
            modifier = Modifier.widthIn(min = 76.dp, max = 120.dp))
        MochiSurface(
            modifier = Modifier.weight(1f).heightIn(min = 48.dp),
            shape = MochiRoundedRectangle(16.dp),
            color = pal.inputBg,
            contentColor = pal.text
        ) {
            Box(
                Modifier.padding(horizontal = 12.dp, vertical = 10.dp),
                contentAlignment = Alignment.CenterStart
            ) {
                Text(value, color = pal.text, fontSize = 15.sp, maxLines = 1,
                    overflow = TextOverflow.Ellipsis)
            }
        }
    }
}

/** 宽/高/数量：−/＋ 精确步进 + Glasmio 滑杆透镜刻度吸附，值在右侧。
 *  窄面板两行式：标签+值一行，滑杆整宽一行，滑杆不被挤短。 */
@Composable
internal fun StepperRow(
    pal: OrangePalette, label: String, value: Int,
    minValue: Int = 1, maxValue: Int = 16, onChange: (Int) -> Unit
) {
    val slider: @Composable (Modifier) -> Unit = { modifier ->
        GlasmioSlider(
            value = value.toFloat(),
            onValueChange = { onChange(it.roundToInt().coerceIn(minValue, maxValue)) },
            modifier = modifier.semantics {
                contentDescription = label
                stateDescription = "$value"
            },
            valueRange = minValue.toFloat()..maxValue.toFloat(),
            trackConfiguration = GlasmioSliderTrackConfiguration(
                numberOfTicks = maxValue - minValue + 1,
                allowsTickValuesOnly = true
            ),
            minimumTrackTintColor = Orange.Deep
        )
    }
    val minus: @Composable () -> Unit = {
        WindowKey("−", if (value > minValue) pal.text else pal.muted,
            width = 48.dp, hoverColor = pal.selBg,
            label = "$label 减小", enabled = value > minValue) {
            onChange((value - 1).coerceIn(minValue, maxValue))
        }
    }
    val plus: @Composable () -> Unit = {
        WindowKey("＋", if (value < maxValue) pal.text else pal.muted,
            width = 48.dp, hoverColor = pal.selBg,
            label = "$label 增大", enabled = value < maxValue) {
            onChange((value + 1).coerceIn(minValue, maxValue))
        }
    }
    BoxWithConstraints(Modifier.fillMaxWidth()) {
        if (maxWidth < 340.dp) {
            Column(Modifier.fillMaxWidth()) {
                Row(
                    Modifier.fillMaxWidth().heightIn(min = 48.dp),
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    Text(label, color = pal.muted, fontSize = 15.sp,
                        modifier = Modifier.weight(1f))
                    Text(
                        "$value", color = pal.text, fontSize = 15.sp,
                        fontWeight = FontWeight.Bold, textAlign = TextAlign.End
                    )
                }
                Row(
                    Modifier.fillMaxWidth().heightIn(min = 48.dp),
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    minus()
                    slider(Modifier.weight(1f))
                    plus()
                }
            }
        } else {
            Row(
                Modifier.fillMaxWidth().heightIn(min = 56.dp),
                verticalAlignment = Alignment.CenterVertically
            ) {
                Text(label, color = pal.muted, fontSize = 15.sp,
                    modifier = Modifier.width(64.dp))
                minus()
                slider(Modifier.weight(1f))
                plus()
                Spacer(Modifier.width(4.dp))
                Text(
                    "$value", color = pal.text, fontSize = 15.sp,
                    fontWeight = FontWeight.Bold,
                    modifier = Modifier.width(36.dp),
                    textAlign = TextAlign.End
                )
            }
        }
    }
}

/** 分段：Glasmio 玻璃分段透镜。 */
@Composable
internal fun SegmentedRow(
    pal: OrangePalette, label: String, options: List<String>, selected: Int,
    onSelect: (Int) -> Unit
) {
    BoxWithConstraints(Modifier.fillMaxWidth()) {
        if (maxWidth < 340.dp) {
            Column(Modifier.fillMaxWidth()) {
                Text(label, color = pal.muted, fontSize = 15.sp,
                    modifier = Modifier.heightIn(min = 32.dp))
                GlasmioSegmentedControl(
                    items = options.mapIndexed { i, text -> i to text },
                    selected = selected,
                    onSelected = onSelect,
                    modifier = Modifier.fillMaxWidth(),
                    height = 48.dp
                )
            }
        } else {
            Row(
                Modifier.fillMaxWidth().heightIn(min = 56.dp),
                verticalAlignment = Alignment.CenterVertically
            ) {
                Text(label, color = pal.muted, fontSize = 15.sp,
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
    }
}

/** 画布顶部标尺：每块一刻度，标块号 1…N（与编号行-列一致）。 */
@Composable
internal fun RulerH(pal: OrangePalette, blocks: Int, width: Dp) {
    Canvas(Modifier.width(width).height(22.dp)) {
        val labelStep = when { blocks > 8 -> 4; blocks > 4 -> 2; else -> 1 }
        val paint = Paint()
        paint.textSize = 11.sp.toPx()
        paint.color = pal.muted.toArgb()
        paint.isAntiAlias = true
        paint.textAlign = Paint.Align.CENTER
        for (i in 0..blocks) {
            val x = size.width * i / blocks
            val major = i < blocks && i % labelStep == 0
            val tickH = if (major) 9.dp.toPx() else 5.dp.toPx()
            drawLine(pal.muted.copy(alpha = 0.6f),
                Offset(x, size.height - tickH), Offset(x, size.height), 1f)
            if (major) {
                val label = (i + 1).toString()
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
internal fun RulerV(pal: OrangePalette, blocks: Int, height: Dp) {
    Canvas(Modifier.width(30.dp).height(height)) {
        val labelStep = when { blocks > 8 -> 4; blocks > 4 -> 2; else -> 1 }
        val paint = Paint()
        paint.textSize = 11.sp.toPx()
        paint.color = pal.muted.toArgb()
        paint.isAntiAlias = true
        paint.textAlign = Paint.Align.RIGHT
        for (i in 0..blocks) {
            val y = size.height * i / blocks
            val major = i < blocks && i % labelStep == 0
            val tickW = if (major) 9.dp.toPx() else 5.dp.toPx()
            drawLine(pal.muted.copy(alpha = 0.6f),
                Offset(size.width - tickW, y), Offset(size.width, y), 1f)
            if (major) {
                val fm = paint.fontMetrics
                val baseline = (y + 4.dp.toPx()).coerceIn(
                    -fm.ascent,
                    maxOf(-fm.ascent, size.height - fm.descent))
                drawContext.canvas.nativeCanvas.drawText(
                    (i + 1).toString(), size.width - 12.dp.toPx(),
                    baseline, paint)
            }
        }
    }
}

@Composable
internal fun InfoRow(pal: OrangePalette, k: String, v: String) {
    Row(Modifier.fillMaxWidth().heightIn(min = 32.dp),
        verticalAlignment = Alignment.CenterVertically) {
        Text(k, color = pal.muted, modifier = Modifier.widthIn(min = 76.dp, max = 140.dp))
        Spacer(Modifier.width(16.dp))
        Text(v, fontWeight = FontWeight.Medium, color = pal.text,
            modifier = Modifier.weight(1f), textAlign = TextAlign.End)
    }
}

internal fun backingLabel(b: MapArtEngine.Backing): String = when (b) {
    MapArtEngine.Backing.SMOOTH_STONE -> "平滑石头"
    MapArtEngine.Backing.QUARTZ -> "石英块"
    MapArtEngine.Backing.NONE -> "无"
}

/** 背包预置隐藏方块清单（10 种，含边界方块，与 iOS 对齐）：
 *  id / 胶囊名 / 格子简称。 */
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
