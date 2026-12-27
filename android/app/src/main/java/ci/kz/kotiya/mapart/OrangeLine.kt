package ci.kz.kotiya.mapart

import android.provider.Settings
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.LinearEasing
import androidx.compose.animation.core.RepeatMode
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.rememberInfiniteTransition
import androidx.compose.animation.core.tween
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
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
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import io.github.neoruaa.glasmio.glass.GlassEmphasis
import io.github.neoruaa.glasmio.ui.GlasmioButton
import io.github.neoruaa.glasmio.ui.GlasmioButtonSize
import ui.feice.mochi.basic.MochiSurface
import ui.feice.mochi.shape.MochiCapsule
import ui.feice.mochi.shape.MochiRoundedRectangle
import kotlin.math.sin

/** 橙线设计令牌：双库（Mochi 主题种子 / Glasmio accent）共用这一套。 */
internal object Orange {
    val Line = Color(0xFFD97757)          // 陶土橙
    val LineSoft = Color(0xFFE8A87C)      // 细线
    val Deep = Color(0xFFB9552F)          // 按钮深橙（白字 4.77:1）
    val Cream = Color(0xFFFAF9F5)         // 浅奶油纸
    val WarmBlack = Color(0xFF1C1917)     // 深暖黑
    val Serif = FontFamily.Serif
}

@Composable
internal fun rememberReducedMotion(): Boolean {
    val ctx = LocalContext.current
    return remember {
        Settings.Global.getFloat(
            ctx.contentResolver,
            Settings.Global.ANIMATOR_DURATION_SCALE, 1f
        ) == 0f
    }
}

/** 内容逐项浮现：错峰淡入上移，减少动态时直接显示。 */
@Composable
internal fun Modifier.orangeRise(index: Int): Modifier {
    val reduced = rememberReducedMotion()
    val progress = remember { Animatable(if (reduced) 1f else 0f) }
    LaunchedEffect(Unit) {
        if (!reduced) {
            progress.animateTo(
                1f,
                tween(650, delayMillis = index * 110)
            )
        }
    }
    return this.graphicsLayer {
        alpha = progress.value
        translationY = (1f - progress.value) * 36f
    }
}

/**
 * 多根橙线完全动态游荡：每根线由一组控制点牵引，控制点各自做
 * 不同频率/相位的李萨如式随机游走——一会儿左一会儿右、打圈、
 * 横穿全屏，永远在动，没有固定轨迹、不是描完就静止。
 * 三根线粗细/透明度分层，线本身就是全部，不加任何点缀。
 * 性能：单 Canvas、三条约 9 点的平滑曲线逐帧重绘，无分配热点
 * （点表复用 FloatArray），中端机无压力；减少动态时静止一帧。
 * 纯绘制层无 pointerInput，放在 GlasmioBackdropHost 的
 * sampledContent 里：玻璃面折射到线，且绝不吞触摸。
 */
@Composable
internal fun OrangeLines(dark: Boolean, modifier: Modifier = Modifier) {
    val reduced = rememberReducedMotion()
    val phase = if (reduced) 1.7f else {
        val transition = rememberInfiniteTransition(label = "orangeWander")
        val value by transition.animateFloat(
            initialValue = 0f, targetValue = (Math.PI * 2).toFloat(),
            animationSpec = infiniteRepeatable(
                tween(47000, easing = LinearEasing), RepeatMode.Restart
            ),
            label = "orangeWanderPhase"
        )
        value
    }
    // 每根线 9 个控制点的游走参数（种子固定、轨迹不固定）：
    // 基准位置 + 两组不同频正弦叠加，幅度大到横穿/打圈
    val lines = remember {
        listOf(
            LineSpec(widthDp = 2.6f, alpha = 0.9f, seed = 0f, speed = 1f),
            LineSpec(widthDp = 1.4f, alpha = 0.75f, seed = 2.3f, speed = 1.37f),
            LineSpec(widthDp = 1f, alpha = 0.45f, seed = 4.1f, speed = 0.73f)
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
    GlasmioButton(
        onClick = onClick,
        modifier = modifier.heightIn(min = 56.dp),
        emphasis = GlassEmphasis.Prominent,
        size = GlasmioButtonSize.Large,
        enabled = enabled
    ) {
        Text(label, fontSize = 16.sp, fontWeight = FontWeight.Bold,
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
 * 通用对话框：Mochi 实色卡（G2 圆角）承载内容，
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
        MochiSurface(
            modifier = Modifier
                .padding(horizontal = 24.dp)
                .widthIn(max = 560.dp)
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
                    title, fontFamily = Orange.Serif, fontSize = 21.sp,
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

/** 像素地图块墙：引导与空状态共用的地图画特色意象（编号=行-列）。 */
@Composable
internal fun PixelWall(pal: OrangePalette, modifier: Modifier = Modifier) {
    val tileColors = listOf(
        Color(0xFF93B294), Color(0xFFA8BFA8), Color(0xFFE8B04B),
        Color(0xFF7FA184), Color(0xFF5F7263), Color(0xFF8A9B6E),
        Color(0xFF4A5D4F), Color(0xFF66754E), Color(0xFF3A4A3E),
        Color(0xFF77875C), Color(0xFF5F7263), Color(0xFF8A9B6E)
    )
    Column(
        modifier,
        verticalArrangement = Arrangement.spacedBy(3.dp)
    ) {
        for (r in 0 until 3) {
            Row(horizontalArrangement = Arrangement.spacedBy(3.dp)) {
                for (c in 0 until 4) {
                    Box(
                        Modifier.size(52.dp)
                            .clip(MochiRoundedRectangle(10.dp))
                            .background(tileColors[r * 4 + c])
                            .padding(5.dp),
                        contentAlignment = Alignment.BottomStart
                    ) {
                        Text(
                            "${r + 1}-${c + 1}", fontSize = 10.sp,
                            color = Color.White.copy(alpha = 0.92f),
                            fontWeight = FontWeight.Bold
                        )
                    }
                }
            }
        }
    }
}

@Composable
private fun FeatureChips(pal: OrangePalette, labels: List<String>) {
    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        labels.chunked(2).forEach { row ->
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                row.forEach { label ->
                    Box(
                        Modifier.clip(MochiCapsule)
                            .background(Orange.Line.copy(alpha = 0.14f))
                            .padding(horizontal = 16.dp, vertical = 10.dp)
                    ) {
                        Text(label, fontSize = 13.sp, color = pal.text)
                    }
                }
            }
        }
    }
}

/**
 * 开屏引导三帧，讲地图画自己的功能特色，不是通用欢迎页：
 * 存档三格式自动识别 → 图片拼图去重 → 挂墙导出/注入。
 * 首次只自动看一遍（调用方记 prefs），设置里可重看，绝不每次放。
 */
@Composable
internal fun OnboardingOverlay(
    dark: Boolean,
    pal: OrangePalette,
    onDone: () -> Unit
) {
    var frame by remember { mutableIntStateOf(0) }
    Box(
        Modifier.fillMaxSize()
            .background(if (dark) Orange.WarmBlack else Orange.Cream)
    ) {
        OrangeLines(dark)
        Column(
            Modifier.fillMaxSize()
                .verticalScroll(rememberScrollState())
                .padding(horizontal = 32.dp, vertical = 48.dp),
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
                    Spacer(Modifier.height(28.dp))
                    PixelWall(pal, Modifier.orangeRise(2))
                    Spacer(Modifier.height(28.dp))
                    Text(
                        "三格式自动识别", fontFamily = Orange.Serif,
                        fontSize = 24.sp, fontWeight = FontWeight.Bold,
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
                    PixelWall(pal, Modifier.orangeRise(1))
                    Spacer(Modifier.height(24.dp))
                    Box(Modifier.orangeRise(2)) {
                        FeatureChips(
                            pal,
                            listOf(
                                "相同地图块只写一次",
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
                    PixelWall(pal, Modifier.orangeRise(1))
                    Spacer(Modifier.height(24.dp))
                    Box(Modifier.orangeRise(2)) {
                        FeatureChips(
                            pal,
                            listOf(
                                "另外导出不碰原存档",
                                "直接注入自动备份",
                                "背包预置结构方块",
                                "模板名与画名可中文"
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
            Spacer(Modifier.height(40.dp))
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
                    Text("跳过", fontSize = 14.sp, color = pal.muted)
                }
            }
        }
    }
}
