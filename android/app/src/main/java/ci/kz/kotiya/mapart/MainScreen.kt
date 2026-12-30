package ci.kz.kotiya.mapart

import android.app.Activity
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.net.Uri
import android.provider.OpenableColumns
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.ScrollState
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.gestures.detectTransformGestures
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.ime
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeContent
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.RadioButton
import androidx.compose.material3.RadioButtonDefaults
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.key
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawWithCache
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.FilterQuality
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.PointerEventType
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.semantics.CustomAccessibilityAction
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.customActions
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
import ci.kz.kotiya.mapart.engine.MapArtEngine
import ci.kz.kotiya.mapart.engine.SaveCryptoEngine
import io.github.neoruaa.glasmio.core.GlassColors
import io.github.neoruaa.glasmio.core.GlasmioTheme
import io.github.neoruaa.glasmio.core.glasmioColorScheme
import io.github.neoruaa.glasmio.glass.GlassEmphasis
import io.github.neoruaa.glasmio.glass.GlassSurface
import io.github.neoruaa.glasmio.glass.GlasmioBackdropHost
import io.github.neoruaa.glasmio.glass.GlasmioBackdropProvider
import io.github.neoruaa.glasmio.glass.render.backdrops.emptyBackdrop
import io.github.neoruaa.glasmio.ui.GlasmioSwitch
import java.io.BufferedOutputStream
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.io.IOException
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicLong
import kotlin.math.roundToInt
import kotlin.math.sqrt
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import ui.feice.mochi.basic.MochiProgressBar
import ui.feice.mochi.basic.MochiTextField
import ui.feice.mochi.shape.MochiCapsule
import ui.feice.mochi.shape.MochiRoundedRectangle
import ui.feice.mochi.theme.ColorSchemeMode
import ui.feice.mochi.theme.MochiTheme
import ui.feice.mochi.theme.ThemeController

/**
 * 主屏编排（2026-12-28 重建）：App 双库主题桥接 + MainScreen 全部状态机。
 * 组件在 Theme.kt，工作逻辑在 Work.kt，文件浏览器在 FileBrowser.kt，
 * 引擎 engine/ 原样。行为基线 FEATURES.md 安卓 A–J，丢失 0：
 * 手机（<600dp 或矮屏）模块化单栏四页；medium 600–1099dp 右栏内嵌
 * +左抽屉；wide ≥1100dp 且高 ≥540dp 三栏。桌面主列限宽 1600 居中。
 */

@Composable
internal fun App(externalUri: Uri? = null, onExternalConsumed: () -> Unit = {}) {
    // 主题模式 0 跟随系统 / 1 浅色 / 2 深色，prefs 冷启动保留
    val appCtx = LocalContext.current
    var themeMode by remember {
        // prefs 旧值类型对不上会抛 ClassCastException，首屏绝不崩
        mutableIntStateOf(
            runCatching { mapArtPrefs(appCtx).getInt("theme_mode", 0) }
                .getOrDefault(0).coerceIn(0, 2)
        )
    }
    val dark = when (themeMode) {
        1 -> false
        2 -> true
        else -> isSystemInDarkTheme()
    }
    // 系统栏图标明暗随主题（edge-to-edge 下栏透明，图标色不对就看不见）
    val view = LocalView.current
    SideEffect {
        val window = (view.context as? Activity)?.window ?: return@SideEffect
        val controller = WindowCompat.getInsetsController(window, view)
        controller.isAppearanceLightStatusBars = !dark
        controller.isAppearanceLightNavigationBars = !dark
    }
    // 主题色（与深浅正交）：预设 id + 自定义色相/饱和度，prefs 冷启动保留
    var themeId by remember {
        mutableStateOf(
            runCatching { mapArtPrefs(appCtx).getString("theme_id", "orange") }
                .getOrNull() ?: "orange"
        )
    }
    var customHue by remember {
        mutableFloatStateOf(
            runCatching { mapArtPrefs(appCtx).getFloat("custom_hue", 16f) }
                .getOrDefault(16f)
                .let { if (it.isFinite()) it.coerceIn(0f, 360f) else 16f }
        )
    }
    var customSat by remember {
        mutableFloatStateOf(
            runCatching { mapArtPrefs(appCtx).getFloat("custom_sat", 0.55f) }
                .getOrDefault(0.55f)
                .let { if (it.isFinite()) it.coerceIn(0f, 1f) else 0.55f }
        )
    }
    // 主题修订号：预设切换/自定义松手时递增，强制玻璃采样 host
    // 重建重捕获——采样层停在旧主题、非切深浅不刷新的根治（vc33）。
    // 拖滑杆不递增（每 tick 重建会打断拖动），松手才递增一次。
    var themeRevision by remember { mutableIntStateOf(0) }
    // 派生计算 remember 缓存：只在主题/深浅变化时重算，不进每帧路径
    val pal = remember(themeId, customHue, customSat, dark) {
        themePalette(themeId, customHue, customSat, dark)
    }
    // 双库桥接同一套主题色：Glasmio 玻璃面 accent/tint 随主题，
    // Mochi 正文令牌种子随主题线色（静态配色不取壁纸色）。
    // 玻璃采样 host 下沉到 MainScreen 外壳层（真实内容进
    // sampledContent、底栏玻璃进 overlayContent）；以前 host 在这里
    // sampled 只有纯色底、整页在 overlay，玻璃采到永远是纯色，
    // 模糊等于没生效。tint alpha 0.72 让采样内容透得出来。
    CompositionLocalProvider(LocalPalette provides pal) {
    GlasmioTheme(
        isDark = dark,
        colorScheme = glasmioColorScheme(dark, pal.accent),
        colors = GlassColors(
            isDark = dark,
            accent = pal.accent,
            content = pal.text,
            secondaryContent = pal.muted,
            container = pal.panelBg.copy(alpha = 0.72f),
            prominentContainer = pal.accent.copy(alpha = 1.0f),
            subtleStroke = pal.border,
            groupedBackground = pal.appBg,
            elevatedBackground = pal.panelBg,
            separator = pal.border,
            tertiaryContent = pal.muted,
            destructive = pal.closeRed
        )
    ) {
        val mochiController = remember(themeMode, pal.line) {
            ThemeController(
                when (themeMode) {
                    1 -> ColorSchemeMode.Light
                    2 -> ColorSchemeMode.Dark
                    else -> ColorSchemeMode.System
                },
                keyColor = pal.line
            )
        }
        MochiTheme(controller = mochiController, systemBarAppearance = false) {
            MainScreen(
                dark, themeMode, pal, themeId, customHue, customSat,
                themeRevision,
                externalUri, onExternalConsumed,
                onThemeMode = { mode ->
                    themeMode = mode
                    mapArtPrefs(appCtx).edit()
                        .putInt("theme_mode", mode).apply()
                },
                onThemeSelect = { id ->
                    themeId = id
                    themeRevision++
                    mapArtPrefs(appCtx).edit()
                        .putString("theme_id", id).apply()
                },
                onThemeCustom = { hue, sat ->
                    // 拖滑杆即切自定义即时预览，只改内存态；
                    // 松手（onThemeCustomFinished）才落盘，不每 tick 写 prefs
                    themeId = CustomThemeId
                    customHue = hue.coerceIn(0f, 360f)
                    customSat = sat.coerceIn(0f, 1f)
                },
                onThemeCustomFinished = {
                    themeRevision++
                    mapArtPrefs(appCtx).edit()
                        .putString("theme_id", CustomThemeId)
                        .putFloat("custom_hue", customHue)
                        .putFloat("custom_sat", customSat)
                        .apply()
                }
            )
        }
    }
    }
}

@OptIn(ExperimentalFoundationApi::class, ExperimentalLayoutApi::class)
@Composable
private fun MainScreen(
    dark: Boolean, themeMode: Int, pal: OrangePalette,
    themeId: String, customHue: Float, customSat: Float,
    themeRevision: Int,
    externalUri: Uri?, onExternalConsumed: () -> Unit,
    onThemeMode: (Int) -> Unit,
    onThemeSelect: (String) -> Unit,
    onThemeCustom: (Float, Float) -> Unit,
    onThemeCustomFinished: () -> Unit
) {
    val ctx = LocalContext.current
    val scope = rememberCoroutineScope()
    val activity = ctx as? Activity

    // ---- 进程被杀恢复：步骤/存档副本/结果快照/设置全走 rememberSaveable ----
    val work = rememberSaveable(saver = WorkStateSaver) { WorkState() }
    var step by rememberSaveable { mutableIntStateOf(0) } // 0 主界面 2 完成页
    var saveLabel by rememberSaveable { mutableStateOf<String?>(null) }
    var templateNames by rememberSaveable { mutableStateOf<List<String>>(emptyList()) }
    var image by remember { mutableStateOf<Bitmap?>(null) }
    var imageName by rememberSaveable { mutableStateOf<String?>(null) }
    var imageLabel by rememberSaveable { mutableStateOf<String?>(null) }
    var imagePathString by rememberSaveable { mutableStateOf<String?>(null) }
    var imageRotation by rememberSaveable { mutableIntStateOf(0) }
    // 图片代次：换图/旋转 +1，预览与 pending 一致性靠代次不靠 Bitmap 身份
    var imageGen by rememberSaveable { mutableIntStateOf(0) }
    var destinationInject by rememberSaveable { mutableStateOf(false) }

    // 设置 prefs 冷启动保留（与 iOS 对齐）：宽高/画质/适配/背板/边色/命名
    var gridW by rememberSaveable {
        mutableIntStateOf(mapArtPrefs(ctx).getInt("grid_w", 4).coerceIn(1, 16))
    }
    var gridH by rememberSaveable {
        mutableIntStateOf(mapArtPrefs(ctx).getInt("grid_h", 4).coerceIn(1, 16))
    }
    var quantBits by rememberSaveable {
        mutableIntStateOf(mapArtPrefs(ctx).getInt("quant_bits", 5))
    }
    var adapt by rememberSaveable(stateSaver = AdaptSaver) {
        mutableStateOf(
            Adapt.entries.getOrElse(mapArtPrefs(ctx).getInt("adapt", 0)) {
                Adapt.CROP
            }
        )
    }
    var backing by rememberSaveable(stateSaver = BackingSaver) {
        mutableStateOf(
            MapArtEngine.Backing.values().getOrElse(
                mapArtPrefs(ctx).getInt("backing", 0)
            ) { MapArtEngine.Backing.SMOOTH_STONE }
        )
    }
    var borderChoice by rememberSaveable {
        mutableIntStateOf(mapArtPrefs(ctx).getInt("border_choice", 0).coerceIn(0, 2))
    } // 0 平均 1 黑 2 白
    var templateName by rememberSaveable {
        mutableStateOf(
            mapArtPrefs(ctx).getString("template_name", null)
                ?.takeIf { it.isNotBlank() } ?: "mapart:海报1"
        )
    }
    var artName by rememberSaveable {
        mutableStateOf(
            mapArtPrefs(ctx).getString("art_name", null)
                ?.takeIf { it.isNotBlank() } ?: "海报1"
        )
    }
    var sizeManuallySet by rememberSaveable { mutableStateOf(false) }
    var imageHasTransparency by rememberSaveable { mutableStateOf(false) }
    LaunchedEffect(
        gridW, gridH, quantBits, adapt, backing, borderChoice,
        templateName, artName
    ) {
        mapArtPrefs(ctx).edit()
            .putInt("grid_w", gridW).putInt("grid_h", gridH)
            .putInt("quant_bits", quantBits).putInt("adapt", adapt.ordinal)
            .putInt("backing", backing.ordinal)
            .putInt("border_choice", borderChoice)
            .putString("template_name", templateName)
            .putString("art_name", artName)
            .apply()
    }

    // ---- 背包预置：prefs 冷启动保留（开关/方块/格/数量/结构名跟随） ----
    var presetEnabled by remember {
        mutableStateOf(mapArtPrefs(ctx).getBoolean("preset_enabled", false))
    }
    var presetBlockId by remember {
        mutableStateOf(
            mapArtPrefs(ctx).getString("preset_block", null)
                ?.takeIf { id -> PRESET_BLOCKS.any { it.first == id } }
                ?: "minecraft:structure_block"
        )
    }
    var presetSlot by remember {
        mutableIntStateOf(mapArtPrefs(ctx).getInt("preset_slot", 0).coerceIn(0, 35))
    }
    var presetCount by remember {
        mutableIntStateOf(mapArtPrefs(ctx).getInt("preset_count", 1).coerceIn(1, 64))
    }
    var presetStructureFollow by remember {
        mutableStateOf(mapArtPrefs(ctx).getBoolean("preset_structure_follow", true))
    }
    var presetStructureName by remember {
        mutableStateOf(mapArtPrefs(ctx).getString("preset_structure_name", "") ?: "")
    }
    fun setPresetEnabled(v: Boolean) {
        presetEnabled = v
        mapArtPrefs(ctx).edit().putBoolean("preset_enabled", v).apply()
    }
    fun setPresetBlockId(v: String) {
        presetBlockId = v
        mapArtPrefs(ctx).edit().putString("preset_block", v).apply()
    }
    fun setPresetSlot(v: Int) {
        presetSlot = v.coerceIn(0, 35)
        mapArtPrefs(ctx).edit().putInt("preset_slot", presetSlot).apply()
    }
    fun setPresetCount(v: Int) {
        presetCount = v.coerceIn(1, 64)
        mapArtPrefs(ctx).edit().putInt("preset_count", presetCount).apply()
    }
    fun setPresetStructure(v: String, follow: Boolean) {
        presetStructureName = v
        presetStructureFollow = follow
        mapArtPrefs(ctx).edit()
            .putString("preset_structure_name", v)
            .putBoolean("preset_structure_follow", follow)
            .apply()
    }

    // ---- 忙碌/错误/完成/选择器闸门 ----
    var busy by remember { mutableStateOf<String?>(null) }
    var busyCanCancel by remember { mutableStateOf(true) }
    var cancelRequested by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }
    var notice by remember { mutableStateOf<String?>(null) }
    var copied by remember { mutableStateOf(false) }
    var copiedUsage by remember { mutableStateOf(false) }
    var exportSaved by rememberSaveable { mutableStateOf(false) }
    var sharedOpened by rememberSaveable { mutableStateOf(false) }
    var restoredFlag by rememberSaveable { mutableStateOf(false) }
    var rotating by remember { mutableStateOf(false) }
    val cancelled = remember { AtomicBoolean(false) }
    // 离开组合（退出/销毁）即置取消：IO 循环逐块查此标记停工，
    // rememberCoroutineScope 随组合取消，不留后台任务继续烧电。
    DisposableEffect(Unit) { onDispose { cancelled.set(true) } }
    var activeOp by remember { mutableIntStateOf(0) } // 过期进度回调不复活弹窗
    var pickerOpen by remember { mutableStateOf(false) }
    var fileDialog by remember { mutableStateOf<FileDialogRequest?>(null) }
    var dialogMinimized by remember { mutableStateOf(false) }
    var lastShareAt by remember { mutableLongStateOf(0L) }
    var showSaveSource by remember { mutableStateOf(false) }
    var showImageSource by remember { mutableStateOf(false) }
    var showBatchSource by remember { mutableStateOf(false) }
    var showInjectConfirm by remember { mutableStateOf(false) }
    var showRestoreConfirm by remember { mutableStateOf(false) }
    // 来源偏好 0 未选 / 1 本应用对话框 / 2 系统选择器，prefs 保留
    var savePickerPref by remember {
        mutableIntStateOf(mapArtPrefs(ctx).getInt("save_picker", 0).coerceIn(0, 2))
    }
    var imagePickerPref by remember {
        mutableIntStateOf(mapArtPrefs(ctx).getInt("image_picker", 0).coerceIn(0, 2))
    }

    // ---- 预览/预计（key 一致性：旧图绝不冒充当前设置） ----
    var estimate by remember { mutableLongStateOf(-1L) }
    var estimateFailed by remember { mutableStateOf(false) }
    var processed by remember { mutableStateOf<Bitmap?>(null) }
    var processedKey by remember { mutableStateOf<String?>(null) }
    var preview by remember { mutableStateOf<Bitmap?>(null) }
    var previewKey by remember { mutableStateOf<String?>(null) }
    // 预览失败标记：missingHint 明说失败，不一直假装「生成中」
    var processedFailed by remember { mutableStateOf(false) }
    var quantPreviewFailed by remember { mutableStateOf(false) }
    // 拼图预设收藏 / 导入历史（prefs JSON，重置设置不删这两样）
    var puzzlePresets by remember {
        mutableStateOf(loadPuzzlePresets(ctx))
    }
    var importHistory by remember {
        mutableStateOf(loadImportHistory(ctx))
    }
    var showHistory by remember { mutableStateOf(false) }
    // 当前完成页对应的历史条目 id：改格式重打包更新它，不新增
    var currentHistoryId by rememberSaveable { mutableLongStateOf(0L) }
    // 批量队列（上限 20）：图片拷贝进缓存后入队，进程被杀不恢复
    // 队列（缓存孤儿冷启动清掉）；batchOutcomes 是当前完成页的
    // 批量清单（空=单图完成页）；batchPending 是已写副本待打包；
    // batchHistoryIds 供改格式重打包同步更新本轮全部历史条目。
    var batchQueue by remember { mutableStateOf<List<BatchQueueItem>>(emptyList()) }
    var batchOutcomes by remember { mutableStateOf<List<BatchOutcome>>(emptyList()) }
    var batchPending by remember { mutableStateOf<BatchPendingState?>(null) }
    var batchHistoryIds by remember { mutableStateOf<List<Long>>(emptyList()) }
    // 面板滚动状态提升 saveable：切页/跨档/进程恢复不丢位置
    val leftScroll = rememberSaveable(saver = ScrollState.Saver) {
        ScrollState(0)
    }
    val rightScroll = rememberSaveable(saver = ScrollState.Saver) {
        ScrollState(0)
    }
    val settingsScroll = rememberSaveable(saver = ScrollState.Saver) {
        ScrollState(0)
    }

    fun beginOp(canCancel: Boolean): Int {
        activeOp++
        cancelled.set(false)
        cancelRequested = false
        busyCanCancel = canCancel
        return activeOp
    }
    fun endOp(op: Int) {
        if (activeOp == op) {
            busy = null
            activeOp++
        }
    }
    fun progress(op: Int): MapArtEngine.Progress = object : MapArtEngine.Progress {
        override fun onProgress(s: String, done: Long, total: Long) {
            scope.launch {
                if (activeOp == op && busy != null && !cancelRequested) {
                    busy = if (total > 0) "$s（已处理 $done / 共 $total）" else s
                }
            }
        }
        override fun isCancelled(): Boolean = cancelled.get()
    }

    // 提示只显文件名+所在文件夹，完整路径只留手动恢复指引
    fun shortPath(path: String?): String {
        if (path.isNullOrBlank()) return ""
        val f = File(path)
        val parent = f.parentFile?.name
        return if (parent.isNullOrBlank()) f.name else "$parent/${f.name}"
    }

    val currentPreviewKey = listOf(
        imageGen, gridW, gridH, adapt.ordinal, borderChoice
    ).joinToString("-")
    val previewMatches = processed != null && processedKey == currentPreviewKey
    val currentQuantPreviewKey = "$currentPreviewKey-$quantBits-$imageRotation"
    val normalizedTemplate = normalizeTemplateName(templateName)
    val templateError = templateNameError(templateName)
    val artError = artNameError(artName)
    // 撞名按规范化名比：存档已有 MapArt:x 时输入 mapart:x 也算撞
    val templateTaken = templateNames.any { normalizeTemplateName(it) == normalizedTemplate }
    val effectiveArt = artName.trim().ifBlank {
        normalizedTemplate.substringAfter(':', normalizedTemplate)
    }
    val effectivePresetStructure = if (presetStructureFollow) normalizedTemplate
        else presetStructureName.trim().ifBlank { normalizedTemplate }
    val presetStructureError = if (presetEnabled &&
        presetBlockId == "minecraft:structure_block" &&
        !presetStructureFollow && presetStructureName.isNotBlank()
    ) {
        templateNameError(presetStructureName)?.replace("模板名", "结构名")
    } else null
    // importKey 用 processedKey：打包失败改设置再改回来仍认得出 pending
    val importKey = listOf(
        normalizedTemplate, effectiveArt, gridW, gridH, quantBits,
        backing.name, processedKey ?: "",
        if (presetEnabled) "preset|$presetBlockId|$presetSlot|$presetCount|" +
            effectivePresetStructure else "preset-off"
    ).joinToString("|")
    val pendingMatches = work.pendingResult != null && work.pendingKey == importKey

    // ---- UI 状态（布局层，进程恢复） ----
    var showLeft by rememberSaveable { mutableStateOf(true) }
    var showRight by rememberSaveable { mutableStateOf(true) }
    // 手机模块 Tab：0 项目 / 1 画布 / 2 属性 / 3 设置（平板三栏不用）
    var phoneTab by rememberSaveable { mutableIntStateOf(1) }
    var layoutWide by remember { mutableStateOf(false) }
    var layoutMedium by remember { mutableStateOf(false) }
    var showDrawer by rememberSaveable { mutableStateOf(false) }
    var debugRevealed by remember { mutableStateOf(false) }
    var fullscreen by rememberSaveable { mutableStateOf(false) }
    var zoom by rememberSaveable { mutableFloatStateOf(1f) }
    var panX by rememberSaveable { mutableFloatStateOf(0f) }
    var panY by rememberSaveable { mutableFloatStateOf(0f) }
    var selRow by rememberSaveable { mutableIntStateOf(-1) }
    var selCol by rememberSaveable { mutableIntStateOf(-1) }
    var confirmKind by remember { mutableStateOf<String?>(null) }
    var infoTitle by remember { mutableStateOf<String?>(null) }
    var infoBody by remember { mutableStateOf("") }
    var showSettings by remember { mutableStateOf(false) }
    var showOnboarding by remember {
        mutableStateOf(!mapArtPrefs(ctx).getBoolean("onboarding_seen", false))
    }
    // 换图回 100% 居中，但进程恢复重解码不算换图（别冲掉恢复的缩放/平移）
    var zoomGenSeen by rememberSaveable { mutableIntStateOf(-1) }

    // ---- 进程恢复校验：副本/图片不在就清对应侧提示重选，不崩 ----
    LaunchedEffect(Unit) {
        // step 只认 0 主界面 / 2 完成页，其余恢复值一律归零
        if (step != 0 && step != 2) step = 0
        phoneTab = phoneTab.coerceIn(0, 3)
        // 批量队列不做进程恢复：冷启动队列必空，缓存里上轮队列
        // 图片是孤儿，清掉不堆积（本轮新加的图在此之后才入队）。
        if (batchQueue.isEmpty()) {
            scope.launch(Dispatchers.IO) {
                File(ctx.cacheDir, "batch-images").listFiles()
                    ?.forEach { it.delete() }
            }
        }
        gridW = gridW.coerceIn(1, 16)
        gridH = gridH.coerceIn(1, 16)
        if (quantBits != 8 && quantBits != 5 && quantBits != 4) quantBits = 5
        borderChoice = borderChoice.coerceIn(0, 2)
        imageRotation = ((imageRotation % 4) + 4) % 4
        zoom = zoom.coerceIn(0.25f, 4f)
        fun clearSaveSide() {
            work.unzippedDir = null
            work.worldDir = null
            work.savePath = null
            work.saveUri = null
            work.saveUriWritable = false
            work.backupPath = null
            work.injected = false
            work.saveName = ""
            work.saveSize = 0
            work.mapCount = -1
            work.pendingResult = null
            work.pendingKey = null
            saveLabel = null
            templateNames = emptyList()
            // 完成页且导出还在就保留完成页（还能保存/分享）
            if (step == 1 || (step == 2 && work.outputFile?.isFile != true)) step = 0
        }
        if (work.restoredLegacySave) {
            work.restoredLegacySave = false
            clearSaveSide()
            if (step < 2) error = "旧版本选的存档位置新版用不了，重新打开一次存档"
        }
        val world = work.worldDir
        if (world != null && !File(world, "db").isDirectory) clearSaveSide()
        val pathStr = imagePathString
        if (image == null && pathStr != null) {
            if (pathStr.startsWith("content://") ||
                pathStr.startsWith("file://") || !File(pathStr).isFile
            ) {
                imagePathString = null; imageName = null; imageLabel = null
                if (step == 1) step = 0
                if (step < 2) error = "之前选的图片找不到了，重新选一张（存档和设置还在）"
            } else {
                val op = beginOp(canCancel = false)
                busy = "正在恢复图片…"
                try {
                    val rotations = imageRotation
                    val bmp = withContext(Dispatchers.IO) {
                        var b = decodeBitmap(
                            File(pathStr),
                            maxOf(2048, maxOf(gridW, gridH) * 256)
                        )
                        repeat(rotations) {
                            val next = rotate90(b)
                            if (next !== b) b.recycle()
                            b = next
                        }
                        b
                    }
                    if (image == null) {
                        image = bmp
                        imageGen++
                        zoomGenSeen = imageGen // 恢复不重置缩放
                    }
                } catch (e: CancellationException) {
                    throw e
                } catch (e: OutOfMemoryError) {
                    imagePathString = null; imageName = null; imageLabel = null
                    if (step == 1) step = 0
                    if (step < 2) error = "之前选的图片恢复不出来了，重新选一张（存档和设置还在）"
                } catch (e: Exception) {
                    imagePathString = null; imageName = null; imageLabel = null
                    if (step == 1) step = 0
                    if (step < 2) error = "之前选的图片恢复不出来了，重新选一张（存档和设置还在）"
                } finally {
                    endOp(op)
                }
            }
        }
        if (step == 1 && (work.worldDir == null || image == null)) step = 0
    }

    // ---- 打开存档：解压副本→定位根→魔数识别/解密→扫描，成功才换旧副本 ----
    fun openSaveFile(
        file: File,
        sourceUri: String? = null,
        uriWritable: Boolean = false,
        displayName: String = file.name
    ) {
        if (busy != null) return
        val op = beginOp(canCancel = true)
        busy = "正在解压存档…"
        scope.launch {
            val staging = File(ctx.filesDir, "work/world-${System.currentTimeMillis()}")
            var adopted = false
            try {
                val name = displayName.ifBlank { "存档.zip" }
                val size = file.length()
                val lastProgressAt = AtomicLong(0)
                val opened = withContext(Dispatchers.IO) {
                    unzipWorld(file, staging, cancelled) { count ->
                        val now = System.currentTimeMillis()
                        if (now - lastProgressAt.get() >= 200) {
                            lastProgressAt.set(now)
                            scope.launch {
                                if (activeOp == op && busy != null && !cancelRequested) {
                                    busy = "正在解压存档…（已处理 $count 个文件）"
                                }
                            }
                        }
                    }
                    val rootDir = locateWorldRoot(staging)
                    val detection = SaveCryptoEngine.detectDb(File(rootDir, "db"))
                    if (detection.encrypted) {
                        SaveCryptoEngine.decryptDbInPlace(
                            File(rootDir, "db"), detection
                        ) { cancelled.get() }
                    }
                    val detectedFormat = when {
                        detection.encrypted -> SaveFormat.NETEASE
                        name.lowercase(Locale.ROOT).endsWith(".mcworld") ->
                            SaveFormat.MCWORLD
                        else -> SaveFormat.PLAIN_ZIP
                    }
                    Triple(rootDir, detectedFormat, detection.keyText)
                }
                val root = opened.first
                busy = "正在扫描存档…"
                val info = withContext(Dispatchers.IO) {
                    MapArtEngine.scanDb(File(root, "db"), progress(op))
                }
                val oldDir = work.unzippedDir
                work.unzippedDir = staging
                work.worldDir = root
                work.savePath = if (sourceUri != null) null else try {
                    file.canonicalPath
                } catch (e: Exception) {
                    file.absolutePath
                }
                work.saveUri = sourceUri
                work.saveUriWritable = uriWritable
                work.sourceFormat = opened.second
                work.outputFormat = opened.second
                work.cryptoKeyText = opened.third
                // 重开存档探测同目录 .bak / 应用内 backups 回填恢复入口，
                // 不再无条件置空；探不到才清（旧存档备份不能恢复到新存档）
                val probedBackup = listOfNotNull(
                    if (sourceUri == null) {
                        file.parentFile?.let { File(it, file.name + ".bak") }
                    } else {
                        null
                    },
                    File(
                        File(ctx.filesDir, "backups"),
                        sanitizeArtBase(name) + ".bak"
                    )
                ).firstOrNull { it.isFile }
                work.backupPath = probedBackup?.absolutePath
                work.injected = false
                restoredFlag = false
                exportSaved = false
                sharedOpened = false
                copied = false
                destinationInject = false
                work.saveName = name
                work.saveSize = size
                work.mapCount = info.mapCount
                work.outputFile = null
                work.result = null
                work.resultEstimate = -1L
                work.pendingResult = null
                work.pendingKey = null
                // 换了存档副本：批量待打包/完成清单属于旧副本作废；
                // 队列图片与存档无关保留，失败项可对新存档重试。
                batchPending = null
                batchOutcomes = emptyList()
                batchHistoryIds = emptyList()
                adopted = true
                templateNames = info.templateNames.toList()
                saveLabel = if (size > 0) {
                    "$name · ${saveFormatLabel(opened.second)} · " +
                        "${fmtBytes(size)} · 地图记录 ${info.mapCount} 条"
                } else {
                    "$name · ${saveFormatLabel(opened.second)} · " +
                        "地图记录 ${info.mapCount} 条"
                }
                withContext(Dispatchers.IO) {
                    if (oldDir != null && oldDir != staging) oldDir.deleteRecursively()
                    File(ctx.filesDir, "work").listFiles()?.forEach { f ->
                        if (f != staging) f.deleteRecursively()
                    }
                }
            } catch (e: CancellationException) {
                throw e
            } catch (e: OutOfMemoryError) {
                error = "存档太大了，手机内存不够，关掉其他应用再试"
            } catch (e: Exception) {
                if (!isCancelError(e)) error = friendlyError(e, "存档读取失败")
            } finally {
                if (!adopted) {
                    withContext(Dispatchers.IO) { staging.deleteRecursively() }
                }
                endOp(op)
            }
        }
    }

    fun recommendedSizeFor(bmp: Bitmap) {
        // 总块约 16 按比例：h=√(16/aspect)，w=h×aspect，各夹 1–16
        val aspect = bmp.width.toFloat() / bmp.height
        val hh = sqrt(16f / aspect).roundToInt().coerceIn(1, 16)
        gridH = hh
        gridW = (hh * aspect).roundToInt().coerceIn(1, 16)
    }

    fun openImageFile(file: File, displayName: String = file.name) {
        if (busy != null) return
        val op = beginOp(canCancel = true)
        busy = "正在读取图片…"
        scope.launch {
            try {
                val cap = maxOf(2048, maxOf(gridW, gridH) * 256)
                val bmp = withContext(Dispatchers.IO) {
                    decodeBitmap(file, cap)
                }
                if (!cancelled.get()) {
                    val oldImage = image
                    image = bmp
                    if (oldImage != null && oldImage !== bmp) oldImage.recycle()
                    imageGen++
                    imagePathString = file.absolutePath
                    imageRotation = 0
                    val name = displayName.ifBlank { "图片" }
                    imageName = name
                    imageLabel = "$name · ${bmp.width}×${bmp.height}"
                    // 换新图旧结果作废（旧导出文件保留可保存/分享）
                    work.result = null
                    work.resultEstimate = -1L
                    batchOutcomes = emptyList()
                    batchHistoryIds = emptyList()
                    exportSaved = false
                    sharedOpened = false
                    // 透明通道检测（采样）：透明处写入会变黑，画布说明提示
                    imageHasTransparency = bmp.hasAlpha() && run {
                        val sw = minOf(bmp.width, 64)
                        val sh = minOf(bmp.height, 64)
                        var found = false
                        var y = 0
                        while (y < sh && !found) {
                            var x = 0
                            while (x < sw && !found) {
                                val px = bmp.getPixel(
                                    x * bmp.width / sw, y * bmp.height / sh
                                )
                                if (android.graphics.Color.alpha(px) < 255) {
                                    found = true
                                }
                                x++
                            }
                            y++
                        }
                        found
                    }
                    // 只首次/未手动改过尺寸时自动推荐，并明说
                    if (!sizeManuallySet) {
                        // 已推荐尺寸在项目页明示，不弹模态打扰
                        recommendedSizeFor(bmp)
                    }
                }
            } catch (e: CancellationException) {
                throw e
            } catch (e: OutOfMemoryError) {
                if (!cancelled.get()) {
                    error = "这张图片太大了，手机内存不够，换一张小一点的试试"
                }
            } catch (e: Exception) {
                if (!cancelled.get()) error = friendlyError(e, "图片读取失败")
            } finally {
                endOp(op)
            }
        }
    }

    // ---- 保存副本：临时文件落位、覆盖先备份旧文件，失败还原，不可取消 ----
    fun writeSaveCopy(target: File) {
        if (busy != null) return
        val out = work.outputFile
        if (out == null || !out.isFile) {
            error = "导出文件不在了，重新导入一次再保存"
            return
        }
        val op = beginOp(canCancel = false)
        busy = "正在保存…"
        scope.launch {
            try {
                withContext(Dispatchers.IO) {
                    val parent = target.parentFile
                        ?: throw IllegalStateException("保存位置打不开")
                    if (!parent.isDirectory) {
                        throw IllegalStateException("保存位置不存在，换个文件夹")
                    }
                    val stamp = System.currentTimeMillis()
                    val tmp = File(parent, ".地图画保存中-$stamp.tmp")
                    var backup: File? = null
                    try {
                        copyFileSync(out, tmp)
                        if (target.exists()) {
                            val bak = File(parent, ".地图画备份-$stamp.tmp")
                            if (!target.renameTo(bak)) {
                                throw IllegalStateException(
                                    "覆盖不了「${target.name}」（可能只读或被占用），换个名字"
                                )
                            }
                            backup = bak
                        }
                        if (!tmp.renameTo(target)) {
                            copyFileSync(tmp, target)
                            tmp.delete()
                        }
                        backup?.delete()
                        backup = null
                    } catch (e: Exception) {
                        tmp.delete()
                        val bak = backup
                        if (bak != null && bak.exists()) {
                            if (target.exists()) target.delete()
                            bak.renameTo(target)
                        }
                        throw e
                    }
                }
                exportSaved = true
                notice = "新存档已保存到 ${shortPath(target.absolutePath)}"
            } catch (e: CancellationException) {
                throw e
            } catch (e: SecurityException) {
                error = "没有权限写这个位置，去授权「所有文件访问」或换个文件夹保存"
            } catch (e: IOException) {
                error = if (e.message?.contains("No space", ignoreCase = true) == true) {
                    "手机空间不够，清出一些空间再试"
                } else {
                    "保存失败：这个位置写不进去（可能只读或无权限），换个文件夹试试"
                }
            } catch (e: Exception) {
                error = friendlyError(e, "保存失败")
            } finally {
                endOp(op)
            }
        }
    }

    fun saveCopyTo(target: File) {
        // 拦覆盖备份 .bak 与当前导出文件本身
        for (protected in listOfNotNull(
            work.backupPath, work.outputFile?.absolutePath
        )) {
            val sameProtected = try {
                target.canonicalPath == File(protected).canonicalPath
            } catch (e: Exception) {
                target.absolutePath == protected
            }
            if (sameProtected) {
                error = "不能覆盖备份或当前导出文件，换个位置或名字保存"
                return
            }
        }
        // 防覆盖原存档第二层（文件对话框内已拦一道）
        val orig = work.savePath
        if (orig != null) {
            val same = try {
                target.canonicalPath == File(orig).canonicalPath
            } catch (e: Exception) {
                target.absolutePath == orig
            }
            if (same) {
                error = "不能覆盖原存档，换个位置或名字保存"
                return
            }
        }
        writeSaveCopy(target)
    }

    // ---- 预览拼图（未量化供导入）+ 量化预览（显示=游戏像素）+ 预计 ----
    LaunchedEffect(image, gridW, gridH, adapt, borderChoice) {
        val src = image
        if (src == null) {
            processed = null
            processedKey = null
            return@LaunchedEffect
        }
        processedFailed = false
        val key = currentPreviewKey
        val w = gridW
        val h = gridH
        val ad = adapt
        val bc = borderChoice
        delay(100) // 防抖，连点选项不反复算大图
        try {
            val p = withContext(Dispatchers.Default) {
                val border = when (bc) {
                    1 -> android.graphics.Color.BLACK
                    2 -> android.graphics.Color.WHITE
                    else -> averageEdgeColor(src)
                }
                processImage(src, w, h, ad, border)
            }
            processed = p
            processedKey = key
        } catch (e: CancellationException) {
            throw e
        } catch (e: OutOfMemoryError) {
            processedFailed = true
            error = "预览生成时内存不够，减小宽高再试"
        } catch (e: Exception) {
            processedFailed = true
            error = friendlyError(e, "预览生成失败")
        }
    }
    LaunchedEffect(processed, quantBits) {
        val p = processed
        if (p == null) {
            preview = null
            previewKey = null
            return@LaunchedEffect
        }
        quantPreviewFailed = false
        val q = quantBits
        // key 按这张拼图实际设置算：拼图过期则 key 必对不上，不会显示
        val keyForThis = processedKey?.let { "$it-$q-$imageRotation" }
        try {
            val bmp = withContext(Dispatchers.Default) { quantizedPreview(p, q) }
            preview = bmp
            previewKey = keyForThis
        } catch (e: CancellationException) {
            throw e
        } catch (e: OutOfMemoryError) {
            previewKey = null
            quantPreviewFailed = true
            error = "预览生成时内存不够，减小宽高再试"
        } catch (e: Exception) {
            previewKey = null
            quantPreviewFailed = true
            error = friendlyError(e, "预览生成失败")
        }
    }
    // 预计增量：真实模板名+画名+预置全项计入；切块缓存复用，
    // 改名/改预置只重估算不全量切块
    var cachedTilesFor by remember { mutableStateOf<Bitmap?>(null) }
    var cachedTiles by remember { mutableStateOf<List<ByteArray>?>(null) }
    LaunchedEffect(
        processed, quantBits, backing, effectiveArt, normalizedTemplate,
        presetEnabled, presetBlockId, presetSlot, presetCount,
        effectivePresetStructure
    ) {
        val p = processed
        if (p == null) {
            estimate = -1L
            estimateFailed = false
            return@LaunchedEffect
        }
        estimate = -1L
        estimateFailed = false
        val q = if (quantBits == 8 || quantBits == 4) quantBits else 5
        val bk = backing
        val artForEstimate = effectiveArt
        val tplForEstimate = if (templateError == null) {
            normalizedTemplate
        } else {
            "mapart:x"
        }
        val presetOn = presetEnabled
        val presetBlockEst = presetBlockId
        val presetSlotEst = presetSlot
        val presetCountEst = presetCount
        val presetStructureEst = effectivePresetStructure
        delay(200)
        try {
            val job = currentCoroutineContext()[Job]
            estimate = withContext(Dispatchers.Default) {
                val w = p.width / 128
                val h = p.height / 128
                val tiles = if (cachedTilesFor === p && cachedTiles != null) {
                    cachedTiles!!
                } else {
                    tilesOf(p, w, h) { job?.isActive != true }.also {
                        cachedTilesFor = p
                        cachedTiles = it
                    }
                }
                // 显式 o.xxx 赋值防同名状态变量遮蔽 Options 字段
                val o = MapArtEngine.Options()
                o.width = w
                o.height = h
                o.quantBits = q
                o.templateName = tplForEstimate
                o.artName = artForEstimate
                o.backing = bk
                o.presetEnabled = presetOn
                o.presetBlockId = presetBlockEst
                o.presetSlot = presetSlotEst
                o.presetCount = presetCountEst
                o.presetStructureName = presetStructureEst
                val delta = MapArtEngine.estimateDelta(
                    tiles, o, object : MapArtEngine.Progress {
                        override fun onProgress(s: String, done: Long, total: Long) {}
                        override fun isCancelled(): Boolean = job?.isActive != true
                    }
                )
                if (delta < 0) -1L else (delta * 1.15).toLong()
            }
            if (estimate < 0) estimateFailed = true
        } catch (e: CancellationException) {
            throw e
        } catch (e: OutOfMemoryError) {
            estimateFailed = true
            error = "估算体积时内存不够，减小宽高再试"
        } catch (e: Exception) {
            estimateFailed = true
            error = friendlyError(e, "估算体积失败")
        }
    }

    fun rotateImage() {
        val src = image ?: return
        if (rotating || busy != null || pickerOpen) return
        rotating = true
        val w0 = gridW
        val h0 = gridH
        scope.launch {
            try {
                val rotated = withContext(Dispatchers.Default) { rotate90(src) }
                if (image === src) { // 途中换图丢弃
                    image = rotated
                    imageGen++
                    imageRotation = (imageRotation + 1) % 4
                    if (gridW == w0 && gridH == h0) { // 途中改过宽高保留用户值
                        gridW = h0
                        gridH = w0
                    }
                    imageName?.let { imageLabel = "$it · ${rotated.width}×${rotated.height}" }
                    if (rotated !== src) src.recycle()
                    work.result = null
                    work.resultEstimate = -1L
                    exportSaved = false
                    sharedOpened = false
                }
            } catch (e: CancellationException) {
                throw e
            } catch (e: OutOfMemoryError) {
                error = "图片太大了，旋转时内存不够"
            } catch (e: Exception) {
                error = friendlyError(e, "旋转失败")
            } finally {
                rotating = false
            }
        }
    }

    // ---- 导入生成：定格设置→引擎写副本（pending 只重打包）→打包导出 ----
    fun doImport() {
        if (busy != null || rotating || pickerOpen) return
        // 批量已写副本待打包时先重打包批量：单图导入会把批量
        // 模板一起打包却丢了批量清单/历史，明说拦下不静默吞。
        if (batchPending != null) {
            error = "批量导入的地图画已写入存档副本、还没打包成功。" +
                "先到属性页「批量队列」点重新打包，再做单图导入"
            return
        }
        val root = work.worldDir ?: return
        val unzipped = work.unzippedDir ?: return
        val p = processed ?: return
        if (!previewMatches || templateError != null || artError != null) return
        if (presetStructureError != null) return
        if (templateTaken && !pendingMatches) return
        val w = gridW
        val h = gridH
        val q = if (quantBits == 8 || quantBits == 4) quantBits else 5
        val bk = backing
        val adaptSnapshot = adapt
        val borderSnapshot = borderChoice
        val tpl = normalizedTemplate
        val art = effectiveArt
        val presetOn = presetEnabled
        val presetBlock = presetBlockId
        val presetSlotSnapshot = presetSlot
        val presetCountSnapshot = presetCount
        val presetStructureSnapshot = effectivePresetStructure
        val key = importKey
        val estimateSnapshot = if (estimate >= 0 && !estimateFailed) estimate else -1L
        val formatSnapshot = work.sourceFormat // 导出默认跟随导入格式
        val cryptoKeySnapshot = work.cryptoKeyText
        val artBaseSnapshot = sanitizeArtBase(art)
        // 空间预检：打包副本约一份存档体积，不够明说还差多少
        val usable = ctx.filesDir.usableSpace
        val needBytes = work.saveSize + maxOf(estimate, 0L)
        if (usable in 1 until needBytes) {
            error = "手机空间不够打包新存档，还差约 " +
                fmtBytes(needBytes - usable) + "，清出一些空间再试"
            return
        }
        work.outputFormat = formatSnapshot
        work.injected = false
        restoredFlag = false
        exportSaved = false
        sharedOpened = false
        destinationInject = false // 默认另外导出
        val op = beginOp(canCancel = true)
        busy = "正在导入…"
        scope.launch {
            work.outputFile = null
            var engineDone = pendingMatches
            try {
                val result = withContext(Dispatchers.IO) {
                    val r = if (pendingMatches) {
                        work.pendingResult!!
                    } else {
                        val tiles = tilesOf(p, w, h) { cancelled.get() }
                        val o = MapArtEngine.Options()
                        o.width = w
                        o.height = h
                        o.quantBits = q
                        o.templateName = tpl
                        o.artName = art
                        o.backing = bk
                        o.presetEnabled = presetOn
                        o.presetBlockId = presetBlock
                        o.presetSlot = presetSlotSnapshot
                        o.presetCount = presetCountSnapshot
                        o.presetStructureName = presetStructureSnapshot
                        val imported = MapArtEngine.importTiles(
                            File(root, "db"), tiles, o, progress(op)
                        )
                        work.pendingResult = imported
                        work.pendingKey = key
                        imported
                    }
                    engineDone = true
                    val lastProgressAt = AtomicLong(0)
                    val out = packWorldExport(
                        unzipped, root, File(ctx.filesDir, "exports"),
                        formatSnapshot, artBaseSnapshot, cryptoKeySnapshot, cancelled
                    ) { done, total ->
                        val now = System.currentTimeMillis()
                        if (done == total || now - lastProgressAt.get() >= 200) {
                            lastProgressAt.set(now)
                            scope.launch {
                                if (activeOp == op && busy != null && !cancelRequested) {
                                    busy = "正在打包新存档…（已处理 $done / 共 $total）"
                                }
                            }
                        }
                    }
                    work.outputFile = out
                    r
                }
                work.result = result
                work.resultTemplate = tpl
                work.resultArt = art
                work.resultGridW = w
                work.resultGridH = h
                work.resultBacking = bk
                work.resultEstimate = estimateSnapshot
                work.pendingResult = null
                work.pendingKey = null
                templateNames = (templateNames + tpl).distinct()
                copied = false
                copiedUsage = false
                // 导入历史：成功才写，上限 50，不存路径/Uri/密钥
                val historyTime = System.currentTimeMillis()
                val historyEntry = ImportHistoryEntry(
                    id = historyTime,
                    time = historyTime,
                    templateName = tpl,
                    artName = art,
                    gridW = w,
                    gridH = h,
                    quantBits = q,
                    adapt = adaptSnapshot,
                    borderChoice = borderSnapshot,
                    backing = bk,
                    saveName = work.saveName,
                    format = formatSnapshot,
                    exportFileName = work.outputFile?.name ?: "",
                    deltaBytes = result.dbDeltaBytes,
                    newCount = result.newMapCount,
                    reusedCount = result.reusedMapCount
                )
                importHistory = (listOf(historyEntry) + importHistory)
                    .take(IMPORT_HISTORY_MAX)
                saveImportHistory(ctx, importHistory)
                currentHistoryId = historyEntry.id
                // 单图完成页不带批量清单
                batchOutcomes = emptyList()
                batchHistoryIds = emptyList()
                step = 2
            } catch (e: CancellationException) {
                throw e
            } catch (e: OutOfMemoryError) {
                error = if (engineDone) {
                    "打包时内存不够。地图画已经写入存档副本，不要改设置，" +
                        "再点一次「导入生成」只会重新打包"
                } else {
                    "拼图太大了，导入时内存不够，减小宽高或换省体积再试"
                }
                if (engineDone) templateNames = (templateNames + tpl).distinct()
            } catch (e: Exception) {
                if (engineDone) {
                    templateNames = (templateNames + tpl).distinct()
                    error = friendlyError(e, "打包新存档失败") +
                        "。地图画已经写入存档副本，不要改设置，" +
                        "再点一次「导入生成」只会重新打包"
                } else if (!isCancelError(e)) {
                    error = friendlyError(e, "导入失败，原存档没有被修改")
                }
            } finally {
                endOp(op)
            }
        }
    }

    // ---- 批量导入：共用设置快照逐张写同一副本，只打包一次 ----
    fun batchOutcomeLines(outcomes: List<BatchOutcome>): String =
        outcomes.joinToString("\n") { o ->
            if (o.success) {
                "✓ ${o.artName}（${o.templateName}）"
            } else {
                "✗ ${o.artName}（${o.templateName}）：${o.reason}"
            }
        }

    /** 批量打包成功后落完成页状态：聚合结果/清单/每张一条历史。 */
    fun applyBatchPackSuccess(pending: BatchPendingState, out: File) {
        val successes = pending.outcomes.filter { it.success }
        val aggregate = MapArtEngine.Result()
        aggregate.dbDeltaBytes = successes.sumOf { it.deltaBytes }
        aggregate.newMapCount = successes.sumOf { it.newCount }
        aggregate.reusedMapCount = successes.sumOf { it.reusedCount }
        aggregate.templateName = successes.firstOrNull()?.templateName ?: ""
        aggregate.presetApplied = successes.any { it.presetApplied }
        aggregate.presetReport = successes
            .mapNotNull { o ->
                o.presetReport?.takeIf { it.isNotBlank() }
                    ?.let { "${o.artName}：$it" }
            }
            .joinToString("\n").takeIf { it.isNotBlank() }
        work.outputFile = out
        work.outputFormat = pending.format
        work.result = aggregate
        work.resultTemplate = aggregate.templateName
        // resultArt 存导出基底「批量N张」：改格式重打包文件名一致
        work.resultArt = pending.exportBase
        work.resultGridW = pending.gridW
        work.resultGridH = pending.gridH
        work.resultBacking = pending.backing
        work.resultEstimate = -1L // 批量无单图预计，不冒充
        // 单图 pending 若存在，其模板已随本次打包进导出，清掉
        work.pendingResult = null
        work.pendingKey = null
        work.injected = false
        restoredFlag = false
        exportSaved = false
        sharedOpened = false
        destinationInject = false
        copied = false
        copiedUsage = false
        batchPending = null
        batchOutcomes = pending.outcomes
        // 历史每张成功各一条（上限 50），id 逐张错开防同毫秒撞 id
        val historyTime = System.currentTimeMillis()
        val entries = successes.mapIndexed { idx, o ->
            ImportHistoryEntry(
                id = historyTime + idx,
                time = historyTime,
                templateName = o.templateName,
                artName = o.artName,
                gridW = pending.gridW,
                gridH = pending.gridH,
                quantBits = pending.quantBits,
                adapt = pending.adapt,
                borderChoice = pending.borderChoice,
                backing = pending.backing,
                saveName = work.saveName,
                format = pending.format,
                exportFileName = out.name,
                deltaBytes = o.deltaBytes,
                newCount = o.newCount,
                reusedCount = o.reusedCount
            )
        }
        importHistory = (entries + importHistory).take(IMPORT_HISTORY_MAX)
        saveImportHistory(ctx, importHistory)
        batchHistoryIds = entries.map { it.id }
        currentHistoryId = entries.firstOrNull()?.id ?: 0L
        step = 2
    }

    /** 成功项移出队列并删缓存；失败/已取消项留队列重试。 */
    fun removeBatchSuccessItems(outcomes: List<BatchOutcome>) {
        val successIds = outcomes.filter { it.success }
            .map { it.itemId }.toSet()
        if (successIds.isEmpty()) return
        val removedFiles = batchQueue
            .filter { it.id in successIds }.map { it.filePath }
        batchQueue = batchQueue.filterNot { it.id in successIds }
        scope.launch(Dispatchers.IO) {
            removedFiles.forEach { File(it).delete() }
        }
    }

    /** 批量待打包重试：只 packWorldExport 一次，不重复写引擎。 */
    fun repackBatchPending() {
        if (busy != null || pickerOpen) return
        val pending = batchPending ?: return
        val root = work.worldDir
        val unzipped = work.unzippedDir
        if (root == null || unzipped == null) {
            error = "存档副本不在了，重新打开存档后再批量导入"
            return
        }
        val usable = ctx.filesDir.usableSpace
        if (usable in 1 until work.saveSize) {
            error = "手机空间不够打包新存档，还差约 " +
                fmtBytes(work.saveSize - usable) + "，清出一些空间再试"
            return
        }
        val cryptoKeySnapshot = work.cryptoKeyText
        val op = beginOp(canCancel = true)
        busy = "正在重新打包批量结果（成功 ${pending.successCount} 张）…"
        scope.launch {
            try {
                val out = withContext(Dispatchers.IO) {
                    val lastProgressAt = AtomicLong(0)
                    packWorldExport(
                        unzipped, root, File(ctx.filesDir, "exports"),
                        pending.format,
                        sanitizeArtBase(pending.exportBase),
                        cryptoKeySnapshot, cancelled
                    ) { done, total ->
                        val now = System.currentTimeMillis()
                        if (done == total ||
                            now - lastProgressAt.get() >= 200
                        ) {
                            lastProgressAt.set(now)
                            scope.launch {
                                if (activeOp == op && busy != null &&
                                    !cancelRequested
                                ) {
                                    busy = "正在重新打包批量结果…" +
                                        "（已处理 $done / 共 $total）"
                                }
                            }
                        }
                    }
                }
                applyBatchPackSuccess(pending, out)
            } catch (e: CancellationException) {
                throw e
            } catch (e: OutOfMemoryError) {
                error = "打包时内存不够。批量地图画已写入存档副本，" +
                    "再点重新打包即可，不会重复写"
            } catch (e: Exception) {
                error = if (isCancelError(e)) {
                    "已取消打包。批量地图画已写入存档副本，" +
                        "再点重新打包即可，不会重复写"
                } else {
                    friendlyError(e, "打包新存档失败") +
                        "。批量地图画已写入存档副本，" +
                        "再点重新打包即可，不会重复写"
                }
            } finally {
                endOp(op)
            }
        }
    }

    fun doBatchImport() {
        if (busy != null || rotating || pickerOpen) return
        // 已有批量待打包：批量按钮只重新打包，不重复写引擎
        if (batchPending != null) {
            repackBatchPending()
            return
        }
        val root = work.worldDir
        val unzipped = work.unzippedDir
        if (root == null || unzipped == null) {
            error = "批量导入需先打开存档，再点「批量导入生成」"
            return
        }
        val items = batchQueue
        if (items.isEmpty()) {
            error = "批量队列是空的，先点「添加多张图片」选图"
            return
        }
        if (presetStructureError != null) {
            error = presetStructureError
            return
        }
        // 共用设置快照：全队列同一套宽高/画质/适配/边色/背板/预置
        val w = gridW
        val h = gridH
        val q = if (quantBits == 8 || quantBits == 4) quantBits else 5
        val bk = backing
        val adaptSnapshot = adapt
        val borderSnapshot = borderChoice
        val presetOn = presetEnabled
        val presetBlock = presetBlockId
        val presetSlotSnapshot = presetSlot
        val presetCountSnapshot = presetCount
        val presetFollowSnapshot = presetStructureFollow
        val presetCustomSnapshot = presetStructureName
        val formatSnapshot = work.sourceFormat
        val cryptoKeySnapshot = work.cryptoKeyText
        // 空间预检沿用单图口径：打包副本约一份存档 + 每张预计增量
        val usable = ctx.filesDir.usableSpace
        val needBytes = work.saveSize + maxOf(estimate, 0L) * items.size
        if (usable in 1 until needBytes) {
            error = "手机空间不够打包新存档，还差约 " +
                fmtBytes(needBytes - usable) + "，清出一些空间再试"
            return
        }
        // 每图画名取文件名清洗截断，模板 mapart:<画名>；与存档
        // 已有模板及队列内撞名加 -2/-3，运行开始一次定格。
        val takenArts = templateNames
            .map { normalizeTemplateName(it) }
            .filter { it.startsWith("mapart:") }
            .map { it.removePrefix("mapart:") }
            .toMutableSet()
        val assignedArts = items.map { item ->
            val art = dedupeWithSuffix(
                batchArtName(item.displayName), takenArts
            )
            takenArts.add(art)
            art
        }
        val assignedTemplates = assignedArts.map { "mapart:$it" }
        // 预置结构名：跟随则随各模板；自定义则队列内撞名加后缀
        // （也不与本轮其他模板同名，免得结构方块加载错墙）。
        val assignedPresetNames = mutableSetOf<String>()
        val presetNames = assignedTemplates.map { tpl ->
            when {
                !presetOn || presetFollowSnapshot ||
                    presetCustomSnapshot.isBlank() -> tpl
                else -> {
                    val base = normalizeTemplateName(
                        presetCustomSnapshot.trim()
                    )
                    val taken = assignedPresetNames +
                        (assignedTemplates.toSet() - tpl)
                    val name = dedupeWithSuffix(base, taken, maxLen = 128)
                    assignedPresetNames.add(name)
                    name
                }
            }
        }
        batchQueue = batchQueue.map { item ->
            val idx = items.indexOfFirst { it.id == item.id }
            if (idx >= 0) {
                item.copy(
                    status = BatchItemStatus.PENDING,
                    artName = assignedArts[idx],
                    templateName = assignedTemplates[idx],
                    failure = ""
                )
            } else {
                item
            }
        }
        val op = beginOp(canCancel = true)
        busy = "批量导入第 1/${items.size} 张「${assignedArts.first()}」…"
        scope.launch {
            val outcomes = mutableListOf<BatchOutcome>()
            var cancelledRun = false
            var packFile: File? = null
            var packFailure: String? = null
            var pendingState: BatchPendingState? = null
            fun setItem(id: Long, update: (BatchQueueItem) -> BatchQueueItem) {
                batchQueue = batchQueue.map {
                    if (it.id == id) update(it) else it
                }
            }
            try {
                withContext(Dispatchers.IO) {
                    for ((index, item) in items.withIndex()) {
                        val art = assignedArts[index]
                        val tpl = assignedTemplates[index]
                        if (cancelled.get()) {
                            cancelledRun = true
                            outcomes.add(
                                BatchOutcome(
                                    itemId = item.id, artName = art,
                                    templateName = tpl, success = false,
                                    reason = "已取消"
                                )
                            )
                            setItem(item.id) {
                                it.copy(
                                    status = BatchItemStatus.CANCELLED,
                                    failure = "已取消"
                                )
                            }
                            continue
                        }
                        scope.launch {
                            if (activeOp == op && busy != null &&
                                !cancelRequested
                            ) {
                                busy = "批量导入第 ${index + 1}/${items.size} 张" +
                                    "「$art」…"
                            }
                        }
                        setItem(item.id) {
                            it.copy(
                                status = BatchItemStatus.PROCESSING,
                                failure = ""
                            )
                        }
                        var decoded: Bitmap? = null
                        var processedBmp: Bitmap? = null
                        try {
                            val cap = maxOf(2048, maxOf(w, h) * 256)
                            val src = decodeBitmap(File(item.filePath), cap)
                            decoded = src
                            val border = when (borderSnapshot) {
                                1 -> android.graphics.Color.BLACK
                                2 -> android.graphics.Color.WHITE
                                else -> averageEdgeColor(src)
                            }
                            val p = processImage(
                                src, w, h, adaptSnapshot, border
                            )
                            processedBmp = p
                            val tiles = tilesOf(p, w, h) { cancelled.get() }
                            val o = MapArtEngine.Options()
                            o.width = w
                            o.height = h
                            o.quantBits = q
                            o.templateName = tpl
                            o.artName = art
                            o.backing = bk
                            o.presetEnabled = presetOn
                            o.presetBlockId = presetBlock
                            o.presetSlot = presetSlotSnapshot
                            o.presetCount = presetCountSnapshot
                            o.presetStructureName = presetNames[index]
                            val r = MapArtEngine.importTiles(
                                File(root, "db"), tiles, o,
                                object : MapArtEngine.Progress {
                                    override fun onProgress(
                                        s: String, done: Long, total: Long
                                    ) {
                                        scope.launch {
                                            if (activeOp == op &&
                                                busy != null &&
                                                !cancelRequested
                                            ) {
                                                busy = "批量导入第 " +
                                                    "${index + 1}/${items.size} 张" +
                                                    "「$art」：$s" +
                                                    if (total > 0) {
                                                        "（已处理 $done / 共 $total）"
                                                    } else {
                                                        ""
                                                    }
                                            }
                                        }
                                    }
                                    override fun isCancelled(): Boolean =
                                        cancelled.get()
                                }
                            )
                            outcomes.add(
                                BatchOutcome(
                                    itemId = item.id, artName = art,
                                    templateName = tpl, success = true,
                                    deltaBytes = r.dbDeltaBytes,
                                    newCount = r.newMapCount,
                                    reusedCount = r.reusedMapCount,
                                    presetReport = r.presetReport,
                                    presetApplied = r.presetApplied
                                )
                            )
                            setItem(item.id) {
                                it.copy(status = BatchItemStatus.SUCCESS)
                            }
                            // 已写入副本即登记模板名：后续单图撞名、
                            // 失败重试命名都以它为准，不重复写。
                            templateNames =
                                (templateNames + tpl).distinct()
                        } catch (e: OutOfMemoryError) {
                            val reason = "图片太大了，导入时内存不够，" +
                                "减小宽高或换省体积再试"
                            outcomes.add(
                                BatchOutcome(
                                    itemId = item.id, artName = art,
                                    templateName = tpl, success = false,
                                    reason = reason
                                )
                            )
                            setItem(item.id) {
                                it.copy(
                                    status = BatchItemStatus.FAILED,
                                    failure = reason
                                )
                            }
                        } catch (e: Exception) {
                            if (isCancelError(e) || cancelled.get()) {
                                // 引擎取消前未落 MANIFEST 会回滚，
                                // 本张没写进副本，标已取消留队列。
                                cancelledRun = true
                                outcomes.add(
                                    BatchOutcome(
                                        itemId = item.id, artName = art,
                                        templateName = tpl, success = false,
                                        reason = "已取消"
                                    )
                                )
                                setItem(item.id) {
                                    it.copy(
                                        status = BatchItemStatus.CANCELLED,
                                        failure = "已取消"
                                    )
                                }
                            } else {
                                val reason = friendlyError(
                                    e, "导入失败，原存档没有被修改"
                                )
                                outcomes.add(
                                    BatchOutcome(
                                        itemId = item.id, artName = art,
                                        templateName = tpl, success = false,
                                        reason = reason
                                    )
                                )
                                setItem(item.id) {
                                    it.copy(
                                        status = BatchItemStatus.FAILED,
                                        failure = reason
                                    )
                                }
                            }
                        } finally {
                            processedBmp?.recycle()
                            decoded?.recycle()
                        }
                    }
                    val successCount = outcomes.count { it.success }
                    if (successCount >= 1) {
                        val pending = BatchPendingState(
                            outcomes = outcomes.toList(),
                            gridW = w, gridH = h, quantBits = q,
                            adapt = adaptSnapshot,
                            borderChoice = borderSnapshot,
                            backing = bk, format = formatSnapshot,
                            // 与 iOS 同口径：多张「批量N张」，只成功一张用该画名
                            exportBase = if (successCount == 1) {
                                outcomes.first { it.success }.artName
                            } else {
                                "批量${successCount}张"
                            }
                        )
                        pendingState = pending
                        // 取消停剩余：成功已写副本但先不打包，
                        // 转待打包由用户点重新打包，不违背取消。
                        if (!cancelledRun) {
                            try {
                                val lastProgressAt = AtomicLong(0)
                                packFile = packWorldExport(
                                    unzipped, root,
                                    File(ctx.filesDir, "exports"),
                                    formatSnapshot,
                                    sanitizeArtBase(pending.exportBase),
                                    cryptoKeySnapshot, cancelled
                                ) { done, total ->
                                    val now = System.currentTimeMillis()
                                    if (done == total ||
                                        now - lastProgressAt.get() >= 200
                                    ) {
                                        lastProgressAt.set(now)
                                        scope.launch {
                                            if (activeOp == op &&
                                                busy != null &&
                                                !cancelRequested
                                            ) {
                                                busy = "批量打包新存档…" +
                                                    "（成功 $successCount 张，" +
                                                    "已处理 $done / 共 $total）"
                                            }
                                        }
                                    }
                                }
                            } catch (e: Exception) {
                                packFailure = if (isCancelError(e)) {
                                    "已取消打包"
                                } else {
                                    friendlyError(e, "打包新存档失败")
                                }
                            }
                        }
                    }
                }
                val pending = pendingState
                val successCount = outcomes.count { it.success }
                val failCount = outcomes.size - successCount
                when {
                    packFile != null && pending != null -> {
                        removeBatchSuccessItems(outcomes)
                        applyBatchPackSuccess(pending, packFile!!)
                    }
                    pending != null -> {
                        // 已写副本未打包：成功项移出防重复写，
                        // 待打包状态留着只重打包；失败项留队列。
                        batchPending = pending
                        removeBatchSuccessItems(outcomes)
                        error = (if (cancelledRun) {
                            "已取消，剩余图片没有处理。"
                        } else {
                            "批量打包失败：${packFailure ?: "打包失败"}。"
                        }) + "成功 $successCount 张已写入存档副本，" +
                            "不要重新导入这几张；到属性页「批量队列」" +
                            "点重新打包即可（不会重复写）。\n" +
                            batchOutcomeLines(outcomes)
                    }
                    cancelledRun -> {
                        notice = "已取消批量导入，没有图片写入存档。" +
                            "队列里的图片都还在，可再点批量导入。\n" +
                            batchOutcomeLines(outcomes)
                    }
                    else -> {
                        error = "批量导入全部失败（$failCount 张），" +
                            "没有打包，失败项留在队列里可重试。\n" +
                            batchOutcomeLines(outcomes)
                    }
                }
            } catch (e: CancellationException) {
                throw e
            } catch (e: OutOfMemoryError) {
                error = "批量导入时内存不够，减小宽高或换省体积再试"
            } catch (e: Exception) {
                if (!isCancelError(e)) {
                    error = friendlyError(e, "批量导入失败，原存档没有被修改")
                }
            } finally {
                endOp(op)
            }
        }
    }

    // ---- 完成页切导出格式：按新格式重打包，失败保留旧导出 ----
    fun repackExport(format: SaveFormat) {
        if (busy != null || pickerOpen) return
        val root = work.worldDir ?: return
        val unzipped = work.unzippedDir ?: return
        if (format == work.outputFormat && work.outputFile?.isFile == true) return
        val artBase = sanitizeArtBase(
            work.resultArt.ifBlank { work.resultTemplate.substringAfter(':', "海报1") }
        )
        val cryptoKeySnapshot = work.cryptoKeyText
        val op = beginOp(canCancel = true)
        busy = "正在按${saveFormatLabel(format)}打包…"
        scope.launch {
            try {
                val out = withContext(Dispatchers.IO) {
                    packWorldExport(
                        unzipped, root, File(ctx.filesDir, "exports"),
                        format, artBase, cryptoKeySnapshot, cancelled
                    ) { _, _ -> }
                }
                work.outputFile = out
                work.outputFormat = format
                // 改格式重打包：更新当前历史条目的格式/文件名，不新增；
                // 批量完成页则同步更新本轮全部成功条目。
                val historyIdsToUpdate = batchHistoryIds.toSet() +
                    currentHistoryId
                if (historyIdsToUpdate.any { id ->
                        id != 0L && importHistory.any { it.id == id }
                    }
                ) {
                    importHistory = importHistory.map { entry ->
                        if (entry.id in historyIdsToUpdate) {
                            entry.copy(
                                format = format,
                                exportFileName = out.name
                            )
                        } else {
                            entry
                        }
                    }
                    saveImportHistory(ctx, importHistory)
                }
                // 改格式后旧注入/保存/分享标记清零，状态行即时刷新
                work.injected = false
                restoredFlag = false
                exportSaved = false
                sharedOpened = false
                copied = false
                copiedUsage = false
            } catch (e: CancellationException) {
                throw e
            } catch (e: OutOfMemoryError) {
                error = "打包时内存不够，关掉其他应用再试（旧导出还在）"
            } catch (e: Exception) {
                if (!isCancelError(e)) {
                    error = friendlyError(e, "按${saveFormatLabel(format)}打包失败") +
                        "（旧导出还在）"
                }
            } finally {
                endOp(op)
            }
        }
    }

    // ---- 直接注入：前置检查→二次确认→双路径（真实路径 / 系统 Uri） ----
    fun requestInject() {
        if (busy != null || pickerOpen) return
        val out = work.outputFile
        if (out == null || !out.isFile) {
            error = "导出文件不在了，重新导入一次再注入"
            return
        }
        when {
            work.saveUri != null && !work.saveUriWritable -> error =
                "这个存档是系统选择器选的，但没拿到写回授权，注入不了。" +
                    "改用「另外导出」保存副本，或重新用系统选择器选这个文件并允许写入"
            work.saveUri == null && work.savePath == null -> error =
                "找不到原存档位置，改用「另外导出」保存副本"
            else -> showInjectConfirm = true
        }
    }

    fun writeUriContent(uri: Uri, source: File) {
        val os = ctx.contentResolver.openOutputStream(uri, "wt")
            ?: throw IllegalStateException(
                "原存档写不进去（授权可能已失效），重新用系统选择器选一次并允许写入，" +
                    "或改用另外导出"
            )
        os.use { out ->
            FileInputStream(source).use { ins -> ins.copyTo(out) }
            out.flush()
        }
    }

    fun validateUriContent(uri: Uri, format: SaveFormat?) {
        val dir = File(ctx.cacheDir, "inject-check").apply { mkdirs() }
        val tmp = File(dir, ".校验中-${System.currentTimeMillis()}.tmp")
        try {
            val input = ctx.contentResolver.openInputStream(uri)
                ?: throw IllegalStateException("写回后读不回原存档校验")
            input.use { ins ->
                BufferedOutputStream(FileOutputStream(tmp)).use { os -> ins.copyTo(os) }
            }
            SaveCryptoEngine.validateWorldZip(
                tmp, format?.let { it == SaveFormat.NETEASE }, true
            )
        } finally {
            tmp.delete()
        }
    }

    /** 系统选择器注入：备份进应用文件区 backups/（只留最近一份），
     *  先备份再校验导出再写回，写一半失败用备份恢复。 */
    fun injectToUri(output: File, uri: Uri, format: SaveFormat, saveName: String): File {
        val backupDir = File(ctx.filesDir, "backups").apply { mkdirs() }
        val backup = File(backupDir, sanitizeArtBase(saveName) + ".bak")
        val backupTmp = File(backupDir, ".地图画备份中-${System.currentTimeMillis()}.tmp")
        var writeStarted = false
        try {
            val input = ctx.contentResolver.openInputStream(uri)
                ?: throw IllegalStateException(
                    "原存档打不开了（授权可能已失效），重新用系统选择器选一次，或改用另外导出"
                )
            input.use { ins ->
                FileOutputStream(backupTmp).use { fos ->
                    val os = BufferedOutputStream(fos)
                    ins.copyTo(os)
                    os.flush()
                    fos.channel.force(true)
                }
            }
            atomicReplace(backupTmp, backup)
            SaveCryptoEngine.validateWorldZip(output, format == SaveFormat.NETEASE, true)
            writeStarted = true
            writeUriContent(uri, output)
            validateUriContent(uri, format)
            return backup
        } catch (e: SecurityException) {
            backupTmp.delete()
            throw e
        } catch (e: Exception) {
            backupTmp.delete()
            if (writeStarted && backup.isFile) {
                try {
                    writeUriContent(uri, backup)
                    validateUriContent(uri, null)
                    throw IllegalStateException(
                        "直接注入失败，已自动用备份恢复原存档" +
                            "（备份保留在 ${backup.name}）。" +
                            "原因：${e.message ?: "写入失败"}"
                    )
                } catch (restoreError: IllegalStateException) {
                    if (restoreError.message?.contains("已自动用备份恢复") == true) {
                        throw restoreError
                    }
                    throw IllegalStateException(
                        "直接注入失败，自动恢复也失败了：备份在 " +
                            "应用文件区 backups/${backup.name}，手动用它覆盖原存档即可恢复。" +
                            "原因：${e.message ?: "写入失败"}"
                    )
                }
            }
            throw IllegalStateException(
                "直接注入失败，原存档没有被修改。原因：${e.message ?: "写入失败"}"
            )
        }
    }

    fun doInject() {
        if (busy != null) return
        val out = work.outputFile ?: return
        val format = work.outputFormat
        val savePathSnapshot = work.savePath
        val saveUriSnapshot = work.saveUri
        val saveNameSnapshot = work.saveName
        val op = beginOp(canCancel = false) // 注入不可取消，一口气走完
        busy = "正在直接注入原存档…"
        scope.launch {
            try {
                val backup = withContext(Dispatchers.IO) {
                    if (saveUriSnapshot != null) {
                        injectToUri(out, Uri.parse(saveUriSnapshot), format, saveNameSnapshot)
                    } else {
                        injectToFile(out, File(savePathSnapshot!!), format)
                    }
                }
                work.backupPath = backup.absolutePath
                work.injected = true
                restoredFlag = false
                notice = "已直接注入原存档「$saveNameSnapshot」" +
                    "（${saveFormatLabel(format)}）。原文件备份在 " +
                    "${shortPath(backup.absolutePath)}，完成页可恢复备份"
            } catch (e: CancellationException) {
                throw e
            } catch (e: SecurityException) {
                error = "没有权限写回原存档：去授权「所有文件访问」，" +
                    "或重新用系统选择器选这个文件并允许写入，或改用另外导出"
            } catch (e: Exception) {
                error = friendlyError(e, "直接注入失败")
            } finally {
                endOp(op)
            }
        }
    }

    fun requestRestore() {
        if (busy != null || pickerOpen) return
        val backup = work.backupPath?.let { File(it) }
        if (backup == null || !backup.isFile) {
            error = "备份文件不在了，恢复不了"
            return
        }
        showRestoreConfirm = true
    }

    fun doRestore() {
        if (busy != null) return
        val backup = work.backupPath?.let { File(it) } ?: return
        val savePathSnapshot = work.savePath
        val saveUriSnapshot = work.saveUri
        val saveNameSnapshot = work.saveName
        val op = beginOp(canCancel = false)
        busy = "正在恢复备份…"
        scope.launch {
            try {
                withContext(Dispatchers.IO) {
                    if (saveUriSnapshot != null) {
                        if (!work.saveUriWritable) {
                            throw IllegalStateException(
                                "没拿到这个文件的写回授权，恢复不了：" +
                                    "重新用系统选择器选这个文件并允许写入，" +
                                    "备份在 backups/${backup.name}"
                            )
                        }
                        SaveCryptoEngine.validateWorldZip(backup, null, true)
                        writeUriContent(Uri.parse(saveUriSnapshot), backup)
                        validateUriContent(Uri.parse(saveUriSnapshot), null)
                    } else if (savePathSnapshot != null) {
                        restoreBackupToFile(backup, File(savePathSnapshot))
                    } else {
                        throw IllegalStateException("找不到原存档位置，恢复不了")
                    }
                }
                work.injected = false
                restoredFlag = true
                notice = "已用备份恢复原存档「$saveNameSnapshot」" +
                    "（备份 .bak 仍保留，可再次恢复）"
            } catch (e: CancellationException) {
                throw e
            } catch (e: SecurityException) {
                error = "没有权限写回原存档：去授权「所有文件访问」，" +
                    "或重新用系统选择器选这个文件并允许写入"
            } catch (e: Exception) {
                error = friendlyError(e, "恢复备份失败")
            } finally {
                endOp(op)
            }
        }
    }

    // ---- 文件对话框开/关（最小化恢复不叠开） ----
    fun openFileDialog(request: FileDialogRequest) {
        if (pickerOpen) {
            // 恢复最小化/换模式都替换请求不叠开：同模式也要更新
            // defaultName（改过导出格式后旧扩展名不能留），
            // 对话框内部状态按 mode 保留不重置
            if (fileDialog != null) {
                fileDialog = request
                dialogMinimized = false
            }
            return
        }
        if (busy != null) return
        pickerOpen = true
        dialogMinimized = false
        fileDialog = request
    }
    fun closeFileDialog() {
        fileDialog = null
        dialogMinimized = false
        pickerOpen = false
    }

    // ---- 来源选择双路 + 系统选择器（SAF 存档 / PhotoPicker 图片） ----
    fun showInfo(title: String, body: String) {
        infoTitle = title
        infoBody = body
    }
    fun openSaveInApp() {
        savePickerPref = 1
        mapArtPrefs(ctx).edit().putInt("save_picker", 1).apply()
        openFileDialog(
            FileDialogRequest(
                FileDialogMode.OPEN_SAVE,
                lastDirFor(ctx, FileDialogMode.OPEN_SAVE).absolutePath
            )
        )
    }
    fun openSave() {
        if (busy != null || pickerOpen) return
        showSaveSource = true
    }
    fun openImageInApp() {
        imagePickerPref = 1
        mapArtPrefs(ctx).edit().putInt("image_picker", 1).apply()
        openFileDialog(
            FileDialogRequest(
                FileDialogMode.OPEN_IMAGE,
                lastDirFor(ctx, FileDialogMode.OPEN_IMAGE).absolutePath
            )
        )
    }
    fun openImage() {
        if (busy != null || pickerOpen) return
        showImageSource = true
    }

    /**
     * 系统 Uri 拷贝到缓存（大小校验、取消检查）后走原链路。
     * keepOthers=false（单图/存档）新文件落位后清同目录旧缓存；
     * 批量队列 keepOthers=true 多文件互不删，生命周期由队列管
     * （删项/清空/成功移出删文件），文件名带纳秒防同毫秒撞名。
     */
    fun copyUriToCache(
        uri: Uri, subDir: String, fallbackName: String,
        keepOthers: Boolean = false
    ): Pair<File, String> {
        var name = fallbackName
        var expectedSize = -1L
        ctx.contentResolver.query(
            uri,
            arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE),
            null, null, null
        )?.use { c ->
            if (c.moveToFirst()) {
                val ni = c.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                if (ni >= 0 && !c.isNull(ni)) {
                    name = c.getString(ni)?.ifBlank { fallbackName } ?: fallbackName
                }
                val si = c.getColumnIndex(OpenableColumns.SIZE)
                if (si >= 0 && !c.isNull(si)) expectedSize = c.getLong(si)
            }
        }
        val dir = File(ctx.cacheDir, subDir)
        if (!dir.isDirectory) dir.mkdirs()
        // 新文件落位成功后才删旧缓存，失败不毁当前在用的文件
        val safeName = name.replace(Regex("[\\\\/:*?\"<>|]"), "_").ifBlank { fallbackName }
        val stamp = System.currentTimeMillis()
        val unique = if (keepOthers) "-${System.nanoTime()}" else ""
        val tmp = File(dir, ".拷贝中-$stamp$unique.tmp")
        val dest = File(dir, "$stamp$unique-$safeName")
        try {
            val input = ctx.contentResolver.openInputStream(uri)
                ?: throw IllegalStateException("这个文件打不开，重新选一次试试")
            input.use { ins ->
                BufferedOutputStream(FileOutputStream(tmp)).use { os ->
                    val buf = ByteArray(64 * 1024)
                    while (true) {
                        if (cancelled.get()) throw IllegalStateException("已取消")
                        val n = ins.read(buf)
                        if (n < 0) break
                        os.write(buf, 0, n)
                    }
                }
            }
            if (expectedSize > 0 && tmp.length() != expectedSize) {
                throw IllegalStateException("拷贝不完整，重新选一次试试")
            }
            if (!tmp.renameTo(dest)) {
                tmp.copyTo(dest, overwrite = true)
                tmp.delete()
            }
        } catch (e: Exception) {
            tmp.delete()
            throw e
        }
        if (!keepOthers) {
            dir.listFiles()?.forEach { f ->
                if (f != dest && f.absolutePath != imagePathString) f.delete()
            }
        }
        return dest to name
    }

    fun openSystemImage(uri: Uri) {
        if (busy != null) return
        val op = beginOp(canCancel = true)
        busy = "正在读取图片…"
        scope.launch {
            try {
                val (copiedFile, displayName) = withContext(Dispatchers.IO) {
                    copyUriToCache(uri, "system-images", "图片")
                }
                endOp(op)
                if (!cancelled.get()) openImageFile(copiedFile, displayName)
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                if (!cancelled.get() && !isCancelError(e)) {
                    error = friendlyError(e, "图片读取失败")
                }
            } finally {
                endOp(op)
            }
        }
    }
    val systemImageLauncher = rememberLauncherForActivityResult(
        ActivityResultContracts.PickVisualMedia()
    ) { uri ->
        pickerOpen = false
        if (uri != null) openSystemImage(uri)
    }
    fun openImageSystem() {
        if (busy != null || pickerOpen) return
        imagePickerPref = 2
        mapArtPrefs(ctx).edit().putInt("image_picker", 2).apply()
        pickerOpen = true
        try {
            systemImageLauncher.launch(
                PickVisualMediaRequest(ActivityResultContracts.PickVisualMedia.ImageOnly)
            )
        } catch (e: Exception) {
            pickerOpen = false
            error = "这台设备打不开系统图片选择器，用「本应用文件对话框」选图"
        }
    }

    // ---- 批量队列增删：多选拷贝入缓存，上限 20 自己数自己截 ----
    fun openBatchSource() {
        if (busy != null || pickerOpen) return
        if (batchQueue.size >= BATCH_QUEUE_MAX) {
            error = "批量队列已满（上限 $BATCH_QUEUE_MAX 张），" +
                "先删掉几张或清空队列再添加"
            return
        }
        showBatchSource = true
    }

    fun addBatchUris(uris: List<Uri>) {
        if (busy != null || uris.isEmpty()) return
        // 无照片选择器的设备 PickMultipleVisualMedia 上限会被
        // 忽略、OpenMultipleDocuments 本就无上限：回调自己数
        // URI，超队列容量截断并明说，不静默丢。
        val capacity = (BATCH_QUEUE_MAX - batchQueue.size)
            .coerceAtLeast(0)
        if (capacity == 0) {
            error = "批量队列已满（上限 $BATCH_QUEUE_MAX 张），" +
                "这次选的 ${uris.size} 张没有添加；" +
                "先删掉几张或清空队列再添加"
            return
        }
        val accepted = uris.take(capacity)
        val truncated = uris.size - accepted.size
        val op = beginOp(canCancel = true)
        busy = "正在添加图片到批量队列…（0 / ${accepted.size}）"
        scope.launch {
            val added = mutableListOf<BatchQueueItem>()
            val copyFailures = mutableListOf<String>()
            var cancelledAdd = false
            var nextId = maxOf(
                System.currentTimeMillis(),
                (batchQueue.maxOfOrNull { it.id } ?: 0L) + 1
            )
            try {
                for ((index, uri) in accepted.withIndex()) {
                    if (cancelled.get()) {
                        cancelledAdd = true
                        break
                    }
                    busy = "正在添加图片到批量队列…" +
                        "（${index + 1} / ${accepted.size}）"
                    try {
                        val (copiedFile, displayName) =
                            withContext(Dispatchers.IO) {
                                copyUriToCache(
                                    uri, "batch-images", "图片",
                                    keepOthers = true
                                )
                            }
                        added.add(
                            BatchQueueItem(
                                id = nextId++,
                                filePath = copiedFile.absolutePath,
                                displayName = displayName
                            )
                        )
                    } catch (e: CancellationException) {
                        throw e
                    } catch (e: Exception) {
                        if (isCancelError(e) || cancelled.get()) {
                            cancelledAdd = true
                            break
                        }
                        copyFailures.add(
                            friendlyError(e, "有一张图片读取失败")
                        )
                    }
                }
                if (added.isNotEmpty()) {
                    batchQueue = (batchQueue + added)
                        .take(BATCH_QUEUE_MAX)
                    // 添加完带到队列所在页：手机属性页/平板右栏
                    if (!layoutWide && !layoutMedium) {
                        phoneTab = 2
                    } else {
                        showRight = true
                    }
                }
                val notes = mutableListOf<String>()
                if (cancelledAdd) {
                    notes.add(
                        "已取消添加，已添加 ${added.size} 张进批量队列，" +
                            "其余没有添加。"
                    )
                } else if (added.isNotEmpty()) {
                    notes.add(
                        "已添加 ${added.size} 张进批量队列" +
                            "（共 ${batchQueue.size}/$BATCH_QUEUE_MAX 张），" +
                            "在属性页「批量队列」查看和批量导入。"
                    )
                }
                if (truncated > 0) {
                    notes.add(
                        "队列上限 $BATCH_QUEUE_MAX 张，这次选了 " +
                            "${uris.size} 张，超出的 $truncated 张" +
                            "没有添加。"
                    )
                }
                if (copyFailures.isNotEmpty()) {
                    notes.add(
                        "${copyFailures.size} 张读取失败没有添加：" +
                            copyFailures.distinct().joinToString("；")
                    )
                }
                if (notes.isNotEmpty()) {
                    if (added.isEmpty() && !cancelledAdd) {
                        error = notes.joinToString("\n")
                    } else {
                        notice = notes.joinToString("\n")
                    }
                }
            } catch (e: CancellationException) {
                // 组合销毁等真取消：已拷贝未入队的文件清掉不留孤儿
                val orphans = added.map { it.filePath }
                scope.launch(Dispatchers.IO) {
                    orphans.forEach { File(it).delete() }
                }
                throw e
            } catch (e: Exception) {
                if (!isCancelError(e)) {
                    error = friendlyError(e, "添加图片失败")
                }
            } finally {
                endOp(op)
            }
        }
    }

    val systemBatchImageLauncher = rememberLauncherForActivityResult(
        ActivityResultContracts.PickMultipleVisualMedia(BATCH_QUEUE_MAX)
    ) { uris ->
        pickerOpen = false
        if (uris.isNotEmpty()) addBatchUris(uris)
    }
    fun openBatchImagesSystem() {
        if (busy != null || pickerOpen) return
        pickerOpen = true
        try {
            systemBatchImageLauncher.launch(
                PickVisualMediaRequest(
                    ActivityResultContracts.PickVisualMedia.ImageOnly
                )
            )
        } catch (e: Exception) {
            pickerOpen = false
            error = "这台设备打不开系统图片选择器，用「系统文件多选」添加"
        }
    }

    val systemBatchFileLauncher = rememberLauncherForActivityResult(
        ActivityResultContracts.OpenMultipleDocuments()
    ) { uris ->
        pickerOpen = false
        if (uris.isNotEmpty()) addBatchUris(uris)
    }
    fun openBatchFilesSystem() {
        if (busy != null || pickerOpen) return
        pickerOpen = true
        try {
            systemBatchFileLauncher.launch(arrayOf("image/*"))
        } catch (e: Exception) {
            pickerOpen = false
            error = "这台设备打不开系统文件选择器，用「系统相册多选」添加"
        }
    }

    fun removeBatchItem(item: BatchQueueItem) {
        if (busy != null) return
        batchQueue = batchQueue.filterNot { it.id == item.id }
        scope.launch(Dispatchers.IO) { File(item.filePath).delete() }
    }

    fun clearBatchQueue() {
        if (busy != null || batchQueue.isEmpty()) return
        val files = batchQueue.map { it.filePath }
        batchQueue = emptyList()
        scope.launch(Dispatchers.IO) {
            files.forEach { File(it).delete() }
        }
        notice = "批量队列已清空（${files.size} 张），缓存图片已删除"
    }

    fun openSystemSave(uri: Uri) {
        if (busy != null) return
        val op = beginOp(canCancel = true)
        busy = "正在读取存档…"
        scope.launch {
            try {
                // 持久授权先试读写、被拒退只读（注入写回靠写授权）
                var writable = false
                try {
                    ctx.contentResolver.takePersistableUriPermission(
                        uri,
                        Intent.FLAG_GRANT_READ_URI_PERMISSION or
                            Intent.FLAG_GRANT_WRITE_URI_PERMISSION
                    )
                    writable = true
                } catch (e: SecurityException) {
                    try {
                        ctx.contentResolver.takePersistableUriPermission(
                            uri, Intent.FLAG_GRANT_READ_URI_PERMISSION
                        )
                    } catch (e2: SecurityException) {
                        // 临时授权还在，本次读取照常
                    }
                }
                val (copiedFile, displayName) = withContext(Dispatchers.IO) {
                    copyUriToCache(uri, "system-saves", "存档.zip")
                }
                endOp(op)
                if (!cancelled.get()) {
                    openSaveFile(copiedFile, uri.toString(), writable, displayName)
                }
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                if (!cancelled.get() && !isCancelError(e)) {
                    error = friendlyError(e, "存档读取失败")
                }
            } finally {
                endOp(op)
            }
        }
    }
    val systemSaveLauncher = rememberLauncherForActivityResult(
        ActivityResultContracts.OpenDocument()
    ) { uri ->
        pickerOpen = false
        if (uri != null) openSystemSave(uri)
    }
    fun openSaveSystem() {
        if (busy != null || pickerOpen) return
        savePickerPref = 2
        mapArtPrefs(ctx).edit().putInt("save_picker", 2).apply()
        pickerOpen = true
        try {
            systemSaveLauncher.launch(arrayOf("*/*")) // MIME 各家不一，靠魔数识别
        } catch (e: Exception) {
            pickerOpen = false
            error = "这台设备打不开系统文件选择器，用「本应用文件对话框」选存档"
        }
    }

    fun doSave() {
        if (busy != null) return
        val out = work.outputFile
        if (out == null || !out.isFile) {
            error = "导出文件不在了，重新导入一次再保存"
        } else {
            step = 0 // 先关完成页再开文件对话框，防叠盖
            openFileDialog(
                FileDialogRequest(
                    FileDialogMode.SAVE_COPY,
                    lastDirFor(ctx, FileDialogMode.SAVE_COPY).absolutePath,
                    out.name
                )
            )
        }
    }

    /**
     * 分享/复制共用的使用说明：按完成快照拼（画名/块数/模板名/
     * 结构方块加载/朝向警告/格式）。没注入就明说没注入，
     * 绝不把另外导出的文件说成已注入原存档。无快照返回 null。
     */
    fun shareUsageText(): String? {
        val r = work.result ?: return null
        // 批量完成页：列全部成功模板，失败逐项写明，未注入明说
        val batchSuccesses = batchOutcomes.filter { it.success }
        if (batchSuccesses.isNotEmpty()) {
            val batchFailures = batchOutcomes.filter { !it.success }
            val blocks = work.resultGridW * work.resultGridH
            return "批量地图画 ${batchSuccesses.size} 张" +
                "（每张 ${work.resultGridW}×${work.resultGridH}，" +
                "共 $blocks 块）\n" +
                batchSuccesses.joinToString("\n") { o ->
                    "「${o.artName}」模板名：${o.templateName}"
                } + "\n" +
                if (batchFailures.isNotEmpty()) {
                    "未成功 ${batchFailures.size} 张：" +
                        batchFailures.joinToString("；") { o ->
                            "「${o.artName}」${o.reason}"
                        } + "\n"
                } else {
                    ""
                } +
                "格式：${saveFormatLabel(work.outputFormat)}" +
                (work.outputFile?.name?.let { "（$it）" } ?: "") + "\n" +
                "背板：${backingLabel(work.resultBacking)}\n" +
                if (work.injected) {
                    "状态：已直接注入原存档，进游戏即可加载。\n"
                } else {
                    "状态：这是另外导出的新存档文件，还没注入原存档；" +
                        "先把这个文件导入游戏，再进存档加载。\n"
                } +
                "用法：进游戏用结构方块（需要创造 / OP）逐张填" +
                "上面模板名加载整面墙。\n" +
                "⚠ 先在空地试加载确认朝向，再正式放；生成位置错了" +
                "会覆盖那里的方块，游戏里没有撤销。"
        }
        val tpl = work.resultTemplate.ifBlank { r.templateName ?: "" }
        if (tpl.isBlank()) return null
        val art = work.resultArt.ifBlank { "地图画" }
        val blocks = work.resultGridW * work.resultGridH
        val sizeText = if (work.resultGridW > 0 && work.resultGridH > 0) {
            "${work.resultGridW}×${work.resultGridH}，共 $blocks 块"
        } else {
            "共 $blocks 块"
        }
        return "地图画「$art」（$sizeText）\n" +
            "模板名：$tpl\n" +
            "格式：${saveFormatLabel(work.outputFormat)}" +
            (work.outputFile?.name?.let { "（$it）" } ?: "") + "\n" +
            "背板：${backingLabel(work.resultBacking)}\n" +
            if (work.injected) {
                "状态：已直接注入原存档，进游戏即可加载。\n"
            } else {
                "状态：这是另外导出的新存档文件，还没注入原存档；" +
                    "先把这个文件导入游戏，再进存档加载。\n"
            } +
            "用法：进游戏用结构方块（需要创造 / OP）填模板名" +
            "「$tpl」加载整面墙。\n" +
            "⚠ 先在空地试加载确认朝向，再正式放；生成位置错了" +
            "会覆盖那里的方块，游戏里没有撤销。"
    }

    /** 历史条目的使用说明：注入状态未知，不声称已注入。 */
    fun historyUsageText(entry: ImportHistoryEntry): String =
        "地图画「${entry.artName.ifBlank { "地图画" }}」" +
            "（${entry.gridW}×${entry.gridH}，共 " +
            "${entry.gridW * entry.gridH} 块）\n" +
            "模板名：${entry.templateName}\n" +
            "格式：${saveFormatLabel(entry.format)}" +
            "（${entry.exportFileName}）\n" +
            "背板：${backingLabel(entry.backing)}\n" +
            "状态：导入历史里的导出文件；先把这个文件导入游戏，" +
            "再进存档加载。\n" +
            "用法：进游戏用结构方块（需要创造 / OP）填模板名" +
            "「${entry.templateName}」加载整面墙。\n" +
            "⚠ 先在空地试加载确认朝向，再正式放；生成位置错了" +
            "会覆盖那里的方块，游戏里没有撤销。"

    fun doShare(
        file: File? = work.outputFile,
        usageText: String? = shareUsageText(),
        subject: String? = null
    ) {
        val now = System.currentTimeMillis()
        if (now - lastShareAt < 1000) return // 连点防叠开分享面板
        lastShareAt = now
        val out = file
        if (out == null || !out.isFile) {
            error = "导出文件不在了，重新导入一次再分享"
            return
        }
        try {
            val uri = FileProvider.getUriForFile(
                ctx, "${ctx.packageName}.fileprovider", out
            )
            val intent = Intent(Intent.ACTION_SEND)
            intent.type = if (out.name.lowercase(Locale.ROOT).endsWith(".mcworld")) {
                "application/octet-stream"
            } else {
                "application/zip"
            }
            intent.putExtra(Intent.EXTRA_STREAM, uri)
            // 附带使用说明：接收方不用猜模板名和加载方式
            if (!usageText.isNullOrBlank()) {
                intent.putExtra(Intent.EXTRA_TEXT, usageText)
                intent.putExtra(
                    Intent.EXTRA_SUBJECT,
                    subject ?: if (batchOutcomes.any { it.success }) {
                        "批量地图画 ${batchOutcomes.count { it.success }} 张 · " +
                            batchOutcomes.filter { it.success }
                                .joinToString("、") { it.templateName }
                    } else {
                        "地图画「" +
                            work.resultArt.ifBlank { out.name } +
                            "」 · ${work.resultTemplate}"
                    }
                )
            }
            intent.clipData = ClipData.newUri(ctx.contentResolver, out.name, uri)
            intent.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            ctx.startActivity(Intent.createChooser(intent, "分享新存档"))
            if (out == work.outputFile) sharedOpened = true
        } catch (e: Exception) {
            error = "分享面板打不开，改用「保存副本」保存后再分享"
        }
    }

    fun copyText(label: String, text: String) {
        if (text.isBlank()) return
        val cm = ctx.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
        cm.setPrimaryClip(ClipData.newPlainText(label, text))
    }

    fun copyTemplateName(
        text: String, announce: Boolean, note: String = ""
    ) {
        if (text.isBlank()) return
        copyText("模板名", text)
        copied = true
        if (announce) notice = "模板名已复制：$text" + note
    }

    // ---- 拼图预设收藏（20）：套用/收藏/删除，重置不删 ----
    fun applyPuzzleSettings(
        w: Int, h: Int, q: Int, ad: Adapt, border: Int,
        bk: MapArtEngine.Backing
    ) {
        if (busy != null) return
        gridW = w.coerceIn(1, 16)
        gridH = h.coerceIn(1, 16)
        quantBits = if (q == 8 || q == 4) q else 5
        adapt = ad
        borderChoice = border.coerceIn(0, 2)
        backing = bk
        sizeManuallySet = true
    }

    fun collectCurrentPreset() {
        if (busy != null) return
        val baseName = autoPresetName(
            gridW, gridH, quantBits, adapt, borderChoice, backing
        )
        val candidate = PuzzlePreset(
            baseName, gridW, gridH, quantBits, adapt, borderChoice, backing
        )
        when {
            puzzlePresets.any { it.sameSettingsAs(candidate) } ->
                notice = "这套拼图设置已经收藏过了，不重复收藏"
            puzzlePresets.size >= PUZZLE_PRESET_MAX ->
                error = "拼图预设最多收藏 $PUZZLE_PRESET_MAX 个，" +
                    "长按一个旧预设删掉再收藏"
            else -> {
                // 自动命名撞名（设置不同但摘要相同）加序号区分
                var name = baseName
                var suffix = 2
                while (puzzlePresets.any { it.name == name }) {
                    name = "$baseName · ${suffix++}"
                }
                puzzlePresets = puzzlePresets + candidate.copy(name = name)
                savePuzzlePresets(ctx, puzzlePresets)
                notice = "已收藏拼图预设「$name」，点胶囊套用、长按删除"
            }
        }
    }

    fun deletePreset(preset: PuzzlePreset) {
        if (busy != null) return
        puzzlePresets = puzzlePresets.filterNot { it == preset }
        savePuzzlePresets(ctx, puzzlePresets)
        notice = "已删除拼图预设「${preset.name}」"
    }

    /** 再导入自动换名：模板名尾数 +1（无数字加 2，撞名续 +1，≤128 字），
     *  画名同步尾数。 */
    fun bumpNamesForReimport() {
        fun bump(raw: String, taken: Set<String>): String {
            val colon = raw.indexOf(':')
            val prefix = if (colon >= 0) raw.substring(0, colon + 1) else ""
            val body = if (colon >= 0) raw.substring(colon + 1) else raw
            val m = Regex("^(.*?)(\\d+)$").find(body)
            val base = m?.groupValues?.get(1) ?: body
            var n = (m?.groupValues?.get(2)?.toIntOrNull() ?: 1) + 1
            while (true) {
                val candidate = (prefix + base + n).take(128)
                if (candidate !in taken) return candidate
                n++
            }
        }
        val taken = templateNames.map { normalizeTemplateName(it) }.toSet()
        val newTemplate = bump(normalizedTemplate, taken)
        val newTail = Regex("(\\d+)$").find(
            newTemplate.substringAfter(':')
        )?.groupValues?.get(1) ?: "2"
        templateName = newTemplate
        val artBody = artName.trim().ifBlank { effectiveArt }
        val artBase = Regex("^(.*?)(\\d+)$").find(artBody)
            ?.groupValues?.get(1) ?: artBody
        artName = (artBase + newTail).take(128)
        copied = false
    }

    // 重置只回默认设置：拼图预设收藏与导入历史保留不删
    fun resetSettings() {
        quantBits = 5
        adapt = Adapt.CROP
        backing = MapArtEngine.Backing.SMOOTH_STONE
        borderChoice = 0
        templateName = "mapart:海报1"
        artName = "海报1"
        setPresetEnabled(false)
        setPresetBlockId("minecraft:structure_block")
        setPresetSlot(0)
        setPresetCount(1)
        setPresetStructure("", follow = true)
        sizeManuallySet = false
        val img = image
        if (img != null) recommendedSizeFor(img) else { gridW = 4; gridH = 4 }
        zoom = 1f
        panX = 0f
        panY = 0f
        selRow = -1
        selCol = -1
    }

    fun clearSelections() {
        if (busy != null || pickerOpen || rotating) return
        val oldUnzipped = work.unzippedDir
        // 导出文件保留不清，只作废引用（冷启动保留口径一致）
        work.unzippedDir = null
        work.worldDir = null
        work.savePath = null
        work.saveUri = null
        work.saveUriWritable = false
        work.backupPath = null
        work.injected = false
        destinationInject = false
        work.saveName = ""
        work.saveSize = 0
        work.mapCount = -1
        work.outputFile = null
        work.result = null
        work.resultEstimate = -1L
        work.pendingResult = null
        work.pendingKey = null
        saveLabel = null
        templateNames = emptyList()
        image = null
        imageGen++
        imageName = null
        imageLabel = null
        imagePathString = null
        imageRotation = 0
        estimate = -1L
        selRow = -1
        selCol = -1
        step = 0
        exportSaved = false
        sharedOpened = false
        restoredFlag = false
        imageHasTransparency = false
        // 批量队列/待打包/清单一并清，缓存图片删掉
        val batchFiles = batchQueue.map { it.filePath }
        batchQueue = emptyList()
        batchPending = null
        batchOutcomes = emptyList()
        batchHistoryIds = emptyList()
        scope.launch(Dispatchers.IO) {
            oldUnzipped?.deleteRecursively()
            batchFiles.forEach { File(it).delete() }
        }
    }

    // ---- 派生状态 ----
    val selValid = selRow in 0 until gridH && selCol in 0 until gridW
    val importReady = busy == null && !rotating && !pickerOpen &&
        batchPending == null &&
        work.worldDir != null && previewMatches &&
        previewKey == currentQuantPreviewKey &&
        templateError == null && artError == null &&
        presetStructureError == null && (!templateTaken || pendingMatches)
    // 批量就绪：已打开存档 + 队列非空（或有待打包只重打包）；
    // 不要求单图预览/单图模板名，设置快照全队列共用。
    val batchReady = busy == null && !rotating && !pickerOpen &&
        work.worldDir != null &&
        (batchQueue.isNotEmpty() || batchPending != null) &&
        presetStructureError == null
    val batchButtonLabel = if (batchPending != null) {
        "重新打包批量结果（成功 ${batchPending!!.successCount} 张）"
    } else {
        "批量导入生成（${batchQueue.size} 张）"
    }
    val hasOutputFile = work.outputFile?.isFile == true
    val missingHint: String? = when {
        batchPending != null ->
            "批量结果已写入副本待打包，先到属性页重新打包"
        work.worldDir == null && image == null -> "先打开存档并选择图片"
        work.worldDir == null -> "还差打开存档"
        image == null -> "还差选择图片"
        !previewMatches && processedFailed ->
            "预览生成失败，改一下宽高或重新选图再试"
        !previewMatches -> "预览生成中…"
        previewKey != currentQuantPreviewKey && quantPreviewFailed ->
            "量化预览生成失败，减小宽高或换画质再试"
        previewKey != currentQuantPreviewKey -> "量化预览生成中…"
        templateTaken && !pendingMatches -> "模板名撞名，换个名字"
        templateError != null -> templateError
        artError != null -> artError
        presetStructureError != null -> presetStructureError
        else -> null
    }
    val quantLabel = when (quantBits) {
        8 -> "原图 · 8bit"
        4 -> "省体积 · 4bit"
        else -> "均衡 · 5bit"
    }
    val adaptLabel = when (adapt) {
        Adapt.CROP -> "裁剪填满"
        Adapt.FIT -> "留边适配"
        Adapt.STRETCH -> "拉伸填满"
    }
    val borderLabel = when (borderChoice) {
        1 -> "黑"
        2 -> "白"
        else -> "平均色"
    }
    val estimateText = when {
        image == null -> "—"
        estimateFailed && previewMatches -> "估算失败"
        estimate < 0 || !previewMatches -> "计算中…"
        else -> fmtDelta(estimate)
    }

    // 全屏沉浸：隐藏系统栏，边缘滑动临时唤出
    val uiView = LocalView.current
    SideEffect {
        val window = (uiView.context as? Activity)?.window ?: return@SideEffect
        val controller = WindowCompat.getInsetsController(window, uiView)
        controller.systemBarsBehavior =
            WindowInsetsControllerCompat.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
        if (fullscreen) {
            controller.hide(WindowInsetsCompat.Type.systemBars())
        } else {
            controller.show(WindowInsetsCompat.Type.systemBars())
        }
    }
    // 换图/旋转回 100% 居中（恢复重解码已在上面标记，不冲缩放）
    LaunchedEffect(imageGen) {
        if (zoomGenSeen == -1) {
            zoomGenSeen = imageGen
        } else if (zoomGenSeen != imageGen) {
            zoomGenSeen = imageGen
            zoom = 1f
            panX = 0f
            panY = 0f
        }
    }

    // ---- 快捷键 Ctrl+O/S/R/Enter（MainActivity.shortcutHandler 桥） ----
    val shortcutState = rememberUpdatedState<(Int) -> Boolean> { keyCode ->
        when (keyCode) {
            android.view.KeyEvent.KEYCODE_O -> { openSave(); true }
            android.view.KeyEvent.KEYCODE_S -> { doSave(); true }
            android.view.KeyEvent.KEYCODE_R -> { rotateImage(); true }
            android.view.KeyEvent.KEYCODE_ENTER,
            android.view.KeyEvent.KEYCODE_NUMPAD_ENTER -> { doImport(); true }
            else -> false
        }
    }
    DisposableEffect(activity) {
        val act = activity as? MainActivity
        val handler: (android.view.KeyEvent) -> Boolean = { event ->
            event.action == android.view.KeyEvent.ACTION_DOWN &&
                event.isCtrlPressed && event.repeatCount == 0 &&
                shortcutState.value(event.keyCode)
        }
        act?.shortcutHandler = handler
        onDispose {
            if (act?.shortcutHandler === handler) act.shortcutHandler = null
        }
    }

    // ---- 外部打开 .mcworld/.zip：忙碌时排队等空闲再开，不丢上下文 ----
    LaunchedEffect(externalUri, busy) {
        val uri = externalUri ?: return@LaunchedEffect
        if (busy != null) {
            // 排队等空闲自动打开，不弹模态叠在忙碌框上
            return@LaunchedEffect
        }
        onExternalConsumed()
        step = 0
        openSystemSave(uri)
    }

    // ---- 返回键分层：对话框 > 文件对话框 > 忙碌 > 完成页 > 全屏 > 切页 ----
    // 引导返回由 OnboardingOverlay 自行拦截（不退出应用）
    BackHandler(
        enabled = step > 0 || busy != null || fullscreen ||
            (fileDialog != null && !dialogMinimized) ||
            error != null || notice != null || confirmKind != null ||
            showInjectConfirm || showRestoreConfirm || showSaveSource ||
            showImageSource || showBatchSource || infoTitle != null ||
            showSettings || showHistory ||
            (!layoutWide && !layoutMedium && phoneTab != 1)
    ) {
        when {
            error != null -> error = null
            notice != null -> notice = null
            confirmKind != null -> confirmKind = null
            showInjectConfirm -> showInjectConfirm = false
            showRestoreConfirm -> showRestoreConfirm = false
            showSaveSource -> showSaveSource = false
            showImageSource -> showImageSource = false
            showBatchSource -> showBatchSource = false
            infoTitle != null -> infoTitle = null
            showSettings -> showSettings = false
            showHistory -> showHistory = false
            fileDialog != null && !dialogMinimized -> closeFileDialog()
            busy != null -> Unit
            step > 0 -> step = 0
            fullscreen -> fullscreen = false
            !layoutWide && !layoutMedium && phoneTab != 1 -> phoneTab = 1
        }
    }

    // ================= 布局：wide≥1100且高≥540 三栏 / medium 600–1099
    // 右栏内嵌+左抽屉 / 其余手机单栏。用窗口原始宽高判档，±24dp 迟滞
    // 防拖宽时在断点反复横跳丢状态。 =================
    BoxWithConstraints(Modifier.fillMaxSize()) {
        val boxMaxW = maxWidth
        val density = LocalDensity.current
        val imeBottomDp = with(density) { WindowInsets.ime.getBottom(density).toDp() }
        val layoutHeight = maxHeight + imeBottomDp // 键盘弹起不算矮屏
        val compactH = layoutHeight < 540.dp
        val imeVisible = imeBottomDp > 0.dp
        var tierState by remember { mutableIntStateOf(-1) } // 0手机 1medium 2wide
        // 手机单栏、平板多栏，均无窗口外壳。判档不能只看
        // smallestScreenWidthDp：平板开大显示缩放时它会跌破 600，
        // 整台平板被误判手机、窗口消失（真机反馈实锤方向）。
        // 双判据：最小边 ≥600，或窗口本身够大（宽 ≥840 且短边 ≥540，
        // 手机横屏高只有约 393 进不来）。
        val swDp = LocalConfiguration.current.smallestScreenWidthDp
        val isTablet = swDp >= 600 ||
            (maxWidth >= 840.dp && layoutHeight >= 540.dp)
        val rawTier = when {
            !isTablet -> 0
            maxWidth >= 1100.dp && layoutHeight >= 540.dp -> 2
            maxWidth >= 600.dp && layoutHeight >= 540.dp -> 1
            else -> 0
        }
        val tier = when {
            !isTablet -> 0
            tierState == 2 && maxWidth >= 1076.dp &&
                layoutHeight >= 516.dp -> 2
            tierState == 1 && maxWidth >= 576.dp &&
                maxWidth < 1124.dp && layoutHeight >= 516.dp -> 1
            tierState == 0 && maxWidth < 624.dp -> 0
            else -> rawTier
        }
        SideEffect { tierState = tier }
        val wide = tier == 2
        val medium = tier == 1
        val leftPanelW = (maxWidth.value * 0.22f).dp.coerceIn(216.dp, 296.dp)
        val rightPanelW = (maxWidth.value * 0.25f).dp.coerceIn(260.dp, 336.dp)
        val windowKeyW = if (maxWidth < 420.dp) 48.dp else 52.dp
        SideEffect {
            layoutWide = wide
            layoutMedium = medium
        }
        // 跨档到手机时设置对话框转设置页，不留看不见的开着状态
        LaunchedEffect(wide, medium) {
            if (!wide && !medium && showSettings) {
                showSettings = false
                phoneTab = 3
            }
            if (wide) showDrawer = false
        }
        val cardShape = MochiRoundedRectangle(24.dp)
        // 手机悬浮玻璃底栏在 overlay 层：内容全幅延到胶囊底下供采样
        // 模糊，滚动末尾/画布按钮按此留白不被胶囊盖住。键盘弹起藏栏
        // 留白收回；文件对话框最小化时状态栏叠在胶囊上方，留白加大。
        val phoneOverlayInset = when {
            wide || medium || imeVisible -> 16.dp
            dialogMinimized -> 144.dp
            else -> 88.dp
        }

        // ---------- 页眉：双档统一左对齐标题，无窗口三键/窗口栏 ----------
        val titleBar: @Composable () -> Unit = {
            val compactTitle = compactH || imeVisible
            Row(
                // 页边对齐线统一 24（外层 padding），标题不再额外内缩
                Modifier.fillMaxWidth()
                    .heightIn(min = UiSize.ButtonH),
                verticalAlignment = Alignment.CenterVertically
            ) {
                Column(Modifier.weight(1f).orangeRise(0)) {
                    Text(
                        "地图画导入", color = pal.text,
                        fontSize = UiSize.Title,
                        fontFamily = Orange.Serif,
                        fontWeight = FontWeight.Bold, maxLines = 1
                    )
                    if (!compactTitle) {
                        Text(
                            "$effectiveArt · v" + BuildConfig.VERSION_NAME,
                            color = pal.muted, fontSize = UiSize.Small, maxLines = 1,
                            overflow = TextOverflow.Ellipsis
                        )
                    }
                }
            }
        }

        // ---------- 菜单栏 7 菜单（永不隐藏，矮屏兜底全部入口） ----------
        val menuBar: @Composable () -> Unit = {
            val canPick = busy == null && !pickerOpen
            val hasOutput = hasOutputFile && busy == null
            Row(
                Modifier.fillMaxWidth().heightIn(min = UiSize.ButtonH)
                    .horizontalScroll(rememberScrollState()),
                verticalAlignment = Alignment.CenterVertically
            ) {
                OrangeMenu("文件", pal, listOf(
                    MenuEntry("打开存档…（Ctrl+O）", enabled = canPick) { openSave() },
                    MenuEntry("系统选择存档…", enabled = canPick) { openSaveSystem() },
                    MenuEntry("选择图片…", enabled = canPick) { openImage() },
                    MenuEntry("系统选择图片…", enabled = canPick) { openImageSystem() },
                    MenuEntry("添加多张图片…", enabled = canPick) {
                        openBatchSource()
                    },
                    MenuEntry("保存副本…（Ctrl+S）", enabled = hasOutput) { doSave() },
                    MenuEntry("分享…", enabled = hasOutput) { doShare() },
                    MenuEntry(""),
                    MenuEntry("退出") {
                        if (busy != null) {
                            error = "正在处理中，先取消或等它完成再退出"
                        } else {
                            confirmKind = "exit"
                        }
                    }
                ))
                OrangeMenu("编辑", pal, listOf(
                    MenuEntry(
                        "旋转 90°（Ctrl+R）",
                        enabled = image != null && busy == null && !rotating
                    ) { rotateImage() },
                    MenuEntry("复制模板名", enabled = templateError == null) {
                        copyTemplateName(normalizedTemplate, announce = true)
                    },
                    MenuEntry("重置设置") { confirmKind = "reset" }
                ))
                OrangeMenu("导入", pal, listOf(
                    MenuEntry("导入生成（Ctrl+Enter）", enabled = importReady) { doImport() },
                    MenuEntry(batchButtonLabel, enabled = batchReady) {
                        doBatchImport()
                    },
                    MenuEntry("查看导入结果", enabled = work.result != null) { step = 2 },
                    MenuEntry("预计增量说明") {
                        showInfo(
                            "预计增量说明",
                            "预计增量 = 去重后真正要新写的地图记录 + 结构模板" +
                                "（含背板时还有背板方块，开启背包预置时含预置写入）" +
                                "的大致体积，导入前先算账。\n\n" +
                                "• 画面相同的地图块只写一份，其余复用，不重复占体积。\n" +
                                "• 画质越低（省体积 4bit）像素种类越少、去重率越高，" +
                                "增量越小；原图 8bit 增量最大。\n" +
                                "• 背板选「无」能省一点，但墙面背后没有支撑方块。\n\n" +
                                "预计是估算值，上次实际增量以导入完成后的结果为准。"
                        )
                    }
                ))
                OrangeMenu("导出", pal, listOf(
                    MenuEntry("保存副本…（Ctrl+S）", enabled = hasOutput) { doSave() },
                    MenuEntry("分享…", enabled = hasOutput) { doShare() },
                    MenuEntry("直接注入原存档…", enabled = hasOutput) { requestInject() },
                    MenuEntry(
                        "恢复备份（.bak）…",
                        enabled = busy == null &&
                            work.backupPath?.let { File(it).isFile } == true
                    ) { requestRestore() },
                    MenuEntry(
                        "复制模板名",
                        enabled = templateError == null || work.result != null
                    ) {
                        if (work.result != null) {
                            val tpl = work.resultTemplate.ifBlank {
                                work.result?.templateName ?: normalizedTemplate
                            }
                            copyTemplateName(tpl, announce = true)
                        } else {
                            copyTemplateName(
                                normalizedTemplate, announce = true,
                                note = "（尚未导入，复制的是输入名）"
                            )
                        }
                    }
                ))
                OrangeMenu("视图", pal, listOf(
                    MenuEntry(
                        when {
                            wide -> "左面板（项目）"
                            medium -> "项目抽屉"
                            else -> "项目页"
                        },
                        checked = when {
                            wide -> showLeft
                            medium -> showDrawer
                            else -> phoneTab == 0
                        }
                    ) {
                        when {
                            wide -> showLeft = !showLeft
                            medium -> showDrawer = !showDrawer
                            else -> phoneTab = 0
                        }
                    },
                    MenuEntry(
                        if (wide || medium) "右面板（属性）" else "属性页",
                        checked = if (wide || medium) {
                            showRight
                        } else {
                            phoneTab == 2
                        }
                    ) {
                        if (wide || medium) {
                            showRight = !showRight
                        } else {
                            phoneTab = 2
                        }
                    },
                    MenuEntry(""),
                    MenuEntry("放大画布") { zoom = (zoom * 1.25f).coerceIn(0.25f, 4f) },
                    MenuEntry("缩小画布") { zoom = (zoom / 1.25f).coerceIn(0.25f, 4f) },
                    MenuEntry("缩放 100%") { zoom = 1f; panX = 0f; panY = 0f },
                    MenuEntry(""),
                    MenuEntry("全屏沉浸", checked = fullscreen) { fullscreen = !fullscreen },
                    MenuEntry("最小化") { activity?.moveTaskToBack(true) },
                    MenuEntry(""),
                    MenuEntry("深浅：跟随系统", checked = themeMode == 0) { onThemeMode(0) },
                    MenuEntry("深浅：浅色", checked = themeMode == 1) { onThemeMode(1) },
                    MenuEntry("深浅：深色", checked = themeMode == 2) { onThemeMode(2) }
                ))
                OrangeMenu("工具", pal, listOf(
                    MenuEntry("按图片比例推荐尺寸", enabled = image != null && busy == null) {
                        image?.let { recommendedSizeFor(it) }
                    },
                    MenuEntry(""),
                    MenuEntry(
                        "留边边色：平均色", enabled = adapt == Adapt.FIT && busy == null,
                        checked = borderChoice == 0
                    ) { borderChoice = 0 },
                    MenuEntry(
                        "留边边色：黑", enabled = adapt == Adapt.FIT && busy == null,
                        checked = borderChoice == 1
                    ) { borderChoice = 1 },
                    MenuEntry(
                        "留边边色：白", enabled = adapt == Adapt.FIT && busy == null,
                        checked = borderChoice == 2
                    ) { borderChoice = 2 },
                    MenuEntry(""),
                    MenuEntry("引擎去重说明") {
                        showInfo(
                            "引擎去重说明",
                            "导入时引擎逐块比对画面：与存档里已有地图、或本次拼图里" +
                                "其他块画面完全相同的地图块，不再新写记录，" +
                                "模板直接引用已有的那张。\n\n" +
                                "所以纯色/重复图案多的图增量很小，照片类图增量接近" +
                                "块数上限。降低画质（均衡 5bit / 省体积 4bit）会让" +
                                "相近颜色合并、重复率上升，体积明显变小，" +
                                "代价是颜色略有损失——预览里看到的就是游戏里的像素。\n\n" +
                                "导入完成后状态栏会显示去重后真正新增的块数。"
                        )
                    },
                    MenuEntry(
                        "清空已选（存档 + 图片）",
                        enabled = busy == null && !rotating &&
                            (work.worldDir != null || image != null)
                    ) { confirmKind = "clear" }
                ))
                OrangeMenu("帮助", pal, listOf(
                    MenuEntry("设置…") {
                        if (wide || medium) showSettings = true else phoneTab = 3
                    },
                    MenuEntry("导入历史") { showHistory = true },
                    MenuEntry("重看开屏引导") { showOnboarding = true },
                    MenuEntry(""),
                    MenuEntry("使用说明") { showInfo("使用说明", usageText()) },
                    MenuEntry("关于") { showInfo("关于", aboutText()) }
                ))
            }
        }

        // ---------- 工具栏（矮屏隐藏，菜单兜底；导入固定右侧） ----------
        val toolBar: @Composable () -> Unit = {
            Row(
                Modifier.fillMaxWidth().heightIn(min = UiSize.ButtonH),
                verticalAlignment = Alignment.CenterVertically
            ) {
                Row(
                    Modifier.weight(1f).horizontalScroll(rememberScrollState()),
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    if (dialogMinimized) {
                        ToolBtn("恢复文件对话框", pal, primary = true, enabled = true) {
                            dialogMinimized = false
                        }
                    }
                    if (medium) {
                        ToolBtn("项目", pal, primary = showDrawer) {
                            showDrawer = !showDrawer
                        }
                        ToolBtn("属性", pal, primary = showRight) {
                            showRight = !showRight
                        }
                    }
                    ToolBtn(
                        "打开存档", pal, primary = work.worldDir == null,
                        enabled = busy == null && !pickerOpen
                    ) { openSave() }
                    ToolBtn(
                        "选择图片", pal, primary = false,
                        enabled = busy == null && !pickerOpen
                    ) { openImage() }
                    ToolBtn(
                        "添加多张图片", pal, primary = false,
                        enabled = busy == null && !pickerOpen
                    ) { openBatchSource() }
                    ToolBtn(
                        if (rotating) "旋转中…" else "旋转 90°", pal, primary = false,
                        enabled = image != null && busy == null && !rotating
                    ) { rotateImage() }
                    ToolBtn(
                        "保存副本", pal, primary = false,
                        enabled = hasOutputFile && busy == null && !pickerOpen
                    ) { doSave() }
                    ToolBtn(
                        "分享", pal, primary = false,
                        enabled = hasOutputFile && busy == null
                    ) { doShare() }
                }
                Spacer(Modifier.width(8.dp))
                ToolBtn("导入生成", pal, primary = true, enabled = importReady) {
                    doImport()
                }
            }
        }

        // ---------- 左面板：项目树 + 图层格 ----------
        val leftPanel: @Composable (Modifier) -> Unit = { modifier ->
            Column(
                modifier.clip(MochiRoundedRectangle(24.dp))
                    .background(pal.panelBg)
                    .border(1.dp, pal.border, MochiRoundedRectangle(24.dp))
                    .verticalScroll(leftScroll)
                    .padding(
                        start = 16.dp, end = 16.dp, top = 16.dp,
                        bottom = phoneOverlayInset
                    ),
                verticalArrangement = Arrangement.spacedBy(4.dp)
            ) {
                SectionTitle("项目", pal)
                SectionTitle("存档与图片", pal)
                TreeRow(
                    pal, "▣",
                    if (work.worldDir != null) {
                        "存档  ${work.saveName.ifBlank { saveLabel ?: "" }}"
                    } else {
                        "存档  未打开（点这里打开）"
                    },
                    selected = work.worldDir != null,
                    muted = work.worldDir == null
                ) {
                    if (busy == null && !pickerOpen) openSave()
                }
                if (work.worldDir != null) {
                    val spec = listOfNotNull(
                        saveFormatLabel(work.sourceFormat),
                        if (work.saveSize > 0) fmtBytes(work.saveSize) else null,
                        if (work.mapCount >= 0) "地图记录 ${work.mapCount} 条" else null
                    ).joinToString(" · ")
                    if (spec.isNotEmpty()) {
                        Text(
                            spec, Modifier.padding(start = 36.dp),
                            color = pal.muted, fontSize = UiSize.Small
                        )
                    }
                } else {
                    Text(
                        "网易加密 / 解密 zip / .mcworld 自动识别 · 默认另外导出",
                        Modifier.padding(start = 36.dp),
                        color = pal.muted, fontSize = UiSize.Small
                    )
                }
                TreeRow(
                    pal, "▧",
                    if (image != null) {
                        "图片  ${imageLabel ?: imageName ?: ""}"
                    } else {
                        "图片  未选择（点这里选择）"
                    },
                    selected = false, muted = image == null
                ) {
                    if (busy == null && !pickerOpen) openImage()
                }
                val imgNow = image
                if (imgNow != null) {
                    val aspectNow = imgNow.width.toFloat() / imgNow.height
                    val recH = sqrt(16f / aspectNow).roundToInt().coerceIn(1, 16)
                    val recW = (recH * aspectNow).roundToInt().coerceIn(1, 16)
                    Text(
                        "推荐 $recW × $recH 块（工具菜单可一键应用）",
                        Modifier.padding(start = 36.dp),
                        color = pal.muted, fontSize = UiSize.Small
                    )
                }
                TreeRow(
                    pal, "▤",
                    when {
                        batchPending != null ->
                            "批量队列  成功 ${batchPending!!.successCount} 张待打包" +
                                if (batchQueue.isNotEmpty()) {
                                    " · 队列 ${batchQueue.size} 张"
                                } else {
                                    ""
                                }
                        batchQueue.isNotEmpty() ->
                            "批量队列  ${batchQueue.size}/$BATCH_QUEUE_MAX 张" +
                                "（点这里查看）"
                        else -> "批量队列  未添加（点这里添加多张图片）"
                    },
                    selected = batchQueue.isNotEmpty() ||
                        batchPending != null,
                    muted = batchQueue.isEmpty() && batchPending == null
                ) {
                    if (batchQueue.isEmpty() && batchPending == null) {
                        if (busy == null && !pickerOpen) openBatchSource()
                    } else if (wide || medium) {
                        showRight = true
                    } else {
                        phoneTab = 2
                    }
                }
                if (batchQueue.isNotEmpty() || batchPending != null) {
                    Text(
                        "添加多张图片",
                        Modifier.padding(start = 36.dp)
                            .clip(MochiCapsule)
                            .clickable(
                                role = Role.Button,
                                enabled = busy == null && !pickerOpen
                            ) { openBatchSource() }
                            .heightIn(min = UiSize.Touch)
                            .padding(horizontal = 12.dp, vertical = 12.dp)
                            .semantics {
                                contentDescription = "添加多张图片到批量队列"
                            },
                        color = if (busy == null && !pickerOpen) {
                            pal.accentText
                        } else {
                            pal.muted
                        },
                        fontSize = UiSize.Body,
                        fontWeight = FontWeight.Bold
                    )
                }
                Spacer(Modifier.height(8.dp))
                SectionTitle("拼图与命名概览", pal)
                TreeRow(pal, "▦", "拼图设置", selected = false, muted = false) {
                    if (wide || medium) showRight = true else phoneTab = 2
                }
                TreeChild(pal, "尺寸  $gridW × $gridH")
                TreeChild(pal, "画质  $quantLabel")
                TreeChild(
                    pal, "适配  $adaptLabel" +
                        if (adapt == Adapt.FIT) "（边色 $borderLabel）" else ""
                )
                TreeChild(pal, "背板  ${backingLabel(backing)}")
                TreeChild(
                    pal, if (presetEnabled) {
                        "背包预置  ${presetBlockLabel(presetBlockId)} · " +
                            presetSlotLabel(presetSlot)
                    } else {
                        "背包预置  关"
                    }
                )
                Spacer(Modifier.height(8.dp))
                TreeRow(pal, "✎", "命名", selected = false, muted = false) {
                    if (wide || medium) showRight = true else phoneTab = 2
                }
                TreeChild(pal, "模板  $normalizedTemplate")
                TreeChild(
                    pal,
                    if (gridW == 1 && gridH == 1) {
                        "画名  $effectiveArt 1-1"
                    } else {
                        "画名  $effectiveArt 1-1…$gridH-$gridW"
                    }
                )
                Spacer(Modifier.height(8.dp))
                SectionTitle("图层 / 地图块", pal)
                Text(
                    "点格子选中，画布上同步高亮；编号为行-列",
                    color = pal.muted, fontSize = UiSize.Small
                )
                Spacer(Modifier.height(4.dp))
                // 图层格 48dp 横滑（不压缩），选中自动滚入；W>6 格内只显列号
                val haptics = LocalHapticFeedback.current
                for (r in 0 until gridH) {
                    val rowScroll = rememberScrollState()
                    LaunchedEffect(selRow, selCol, gridW) {
                        if (selValid && selRow == r) {
                            rowScroll.animateScrollTo(
                                with(density) {
                                    (selCol * 52).dp.roundToPx()
                                }
                            )
                        }
                    }
                    Row(
                        Modifier.horizontalScroll(rowScroll),
                        horizontalArrangement = Arrangement.spacedBy(4.dp)
                    ) {
                        for (c in 0 until gridW) {
                            val sel = selValid && selRow == r && selCol == c
                            Box(
                                Modifier.size(48.dp)
                                    .clip(MochiRoundedRectangle(12.dp))
                                    .hoverHighlight(
                                        if (sel) pal.accent else pal.tileBg,
                                        if (sel) pal.accent else pal.selBg
                                    )
                                    .semantics {
                                        selected = sel
                                        contentDescription =
                                            "第${r + 1}行第${c + 1}列地图块" +
                                                if (sel) "，已选中" else ""
                                    }
                                    .clickable(role = Role.Button) {
                                        selRow = r
                                        selCol = c
                                        haptics.performHapticFeedback(
                                            HapticFeedbackType.TextHandleMove
                                        )
                                    },
                                contentAlignment = Alignment.Center
                            ) {
                                Text(
                                    when {
                                        sel && gridW > 6 -> "✓${c + 1}"
                                        gridW > 6 -> "${c + 1}"
                                        sel -> "✓${r + 1}-${c + 1}"
                                        else -> "${r + 1}-${c + 1}"
                                    },
                                    color = if (sel) Color.White else pal.text,
                                    fontSize = UiSize.Small,
                                    fontWeight = if (sel) {
                                        FontWeight.Bold
                                    } else {
                                        FontWeight.Normal
                                    },
                                    maxLines = 1
                                )
                            }
                        }
                    }
                    Spacer(Modifier.height(4.dp))
                }
                if (selValid) {
                    // 方向微调选中块（读屏/键盘用户的等价操作）
                    Row(
                        Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.spacedBy(4.dp),
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        Text(
                            "行${selRow + 1} 列${selCol + 1}",
                            color = pal.text, fontSize = UiSize.Small,
                            modifier = Modifier.weight(1f)
                        )
                        WindowKey("←", if (selCol > 0) pal.text else pal.muted, width = 48.dp,
                            hoverColor = pal.selBg,
                            enabled = selCol > 0) { selCol-- }
                        WindowKey("↑", if (selRow > 0) pal.text else pal.muted, width = 48.dp,
                            hoverColor = pal.selBg,
                            enabled = selRow > 0) { selRow-- }
                        WindowKey("↓", if (selRow < gridH - 1) pal.text else pal.muted, width = 48.dp,
                            hoverColor = pal.selBg,
                            enabled = selRow < gridH - 1) { selRow++ }
                        WindowKey("→", if (selCol < gridW - 1) pal.text else pal.muted, width = 48.dp,
                            hoverColor = pal.selBg,
                            enabled = selCol < gridW - 1) { selCol++ }
                    }
                }
            }
        }

        // ---------- 画布：底纹/标尺/量化预览/网格/缩放平移/滚轮/空状态 ----------
        val canvasArea: @Composable (Modifier, androidx.compose.ui.unit.Dp) -> Unit =
            { modifier, bottomReserve ->
            BoxWithConstraints(
                modifier.background(pal.canvasBg)
                    .border(1.dp, pal.controlBorder, MochiRoundedRectangle(24.dp))
                    .semantics {
                        contentDescription = "拼图预览 $gridW 列 $gridH 行" +
                            if (selValid) {
                                "，已选第${selRow + 1}行第${selCol + 1}列"
                            } else {
                                ""
                            }
                        customActions = listOf(
                            CustomAccessibilityAction("放大") {
                                zoom = (zoom * 1.25f).coerceIn(0.25f, 4f)
                                true
                            },
                            CustomAccessibilityAction("缩小") {
                                zoom = (zoom / 1.25f).coerceIn(0.25f, 4f)
                                true
                            },
                            CustomAccessibilityAction("缩放复位") {
                                zoom = 1f; panX = 0f; panY = 0f
                                true
                            }
                        )
                    }
            ) {
                // 底纹缓存绘制，静止页不持续重绘
                Box(
                    Modifier.fillMaxSize().drawWithCache {
                        val stepPx = 32.dp.toPx()
                        onDrawBehind {
                            var gx = stepPx
                            while (gx < size.width) {
                                drawLine(
                                    pal.gridLine, Offset(gx, 0f),
                                    Offset(gx, size.height), 1f
                                )
                                gx += stepPx
                            }
                            var gy = stepPx
                            while (gy < size.height) {
                                drawLine(
                                    pal.gridLine, Offset(0f, gy),
                                    Offset(size.width, gy), 1f
                                )
                                gy += stepPx
                            }
                        }
                    }
                )
                // 几何按已算好拼图格数，改宽高未算好前旧图不拉变形
                val p = processed
                val dispW = if (p != null) p.width / 128 else gridW
                val dispH = if (p != null) p.height / 128 else gridH
                val canvasMaxW = maxWidth
                val compactCanvas = maxHeight < 340.dp
                val rulerTop = if (compactCanvas) 0.dp else 26.dp
                val rulerLeft = if (compactCanvas) 0.dp else 30.dp
                val captionH = if (compactCanvas) 0.dp else 28.dp
                val availW = (maxWidth - rulerLeft - 20.dp).coerceAtLeast(80.dp)
                val availH = (maxHeight - rulerTop - captionH - 16.dp -
                    bottomReserve).coerceAtLeast(80.dp)
                val ratio = dispW.toFloat() / dispH.toFloat()
                var imgW = availW
                var imgH = availW / ratio
                if (imgH > availH) {
                    imgH = availH
                    imgW = availH * ratio
                }
                val canvasDensity = LocalDensity.current
                LaunchedEffect(imgW, imgH, zoom, dispW, dispH) {
                    val limitX = with(canvasDensity) { imgW.toPx() } * zoom / 2f + 80f
                    val limitY = with(canvasDensity) { imgH.toPx() } * zoom / 2f + 80f
                    panX = panX.coerceIn(-limitX, limitX)
                    panY = panY.coerceIn(-limitY, limitY)
                }
                Column(
                    Modifier.align(Alignment.Center)
                        .padding(bottom = bottomReserve),
                    horizontalAlignment = Alignment.CenterHorizontally
                ) {
                    if (!compactCanvas) {
                        Row {
                            Spacer(Modifier.width(rulerLeft))
                            RulerH(pal, dispW, imgW)
                        }
                    }
                    Row {
                        if (!compactCanvas) RulerV(pal, dispH, imgH)
                        Box(
                            Modifier.size(imgW, imgH)
                                .clip(MochiRoundedRectangle(8.dp))
                                .background(pal.panelBg)
                                .border(1.dp, pal.border, MochiRoundedRectangle(8.dp))
                                .pointerInput(imgW, imgH) {
                                    val imgWpx = imgW.toPx()
                                    val imgHpx = imgH.toPx()
                                    detectTransformGestures { _, pan, zoomChange, _ ->
                                        zoom = (zoom * zoomChange).coerceIn(0.25f, 4f)
                                        val limitX = imgWpx * zoom / 2f + 80f
                                        val limitY = imgHpx * zoom / 2f + 80f
                                        panX = (panX + pan.x).coerceIn(-limitX, limitX)
                                        panY = (panY + pan.y).coerceIn(-limitY, limitY)
                                    }
                                }
                                .pointerInput(imgW, imgH, dispW, dispH) {
                                    // 点选地图块（逆缩放/平移换算）
                                    detectTapGestures { offset ->
                                        val cx = size.width / 2f
                                        val cy = size.height / 2f
                                        val lx = (offset.x - cx - panX) / zoom + cx
                                        val ly = (offset.y - cy - panY) / zoom + cy
                                        val col = (lx / size.width * dispW)
                                            .toInt().coerceIn(0, dispW - 1)
                                        val row = (ly / size.height * dispH)
                                            .toInt().coerceIn(0, dispH - 1)
                                        selCol = col
                                        selRow = row
                                    }
                                }
                                .pointerInput(Unit) { // 鼠标滚轮缩放
                                    awaitPointerEventScope {
                                        while (true) {
                                            val event = awaitPointerEvent()
                                            if (event.type == PointerEventType.Scroll) {
                                                val delta = event.changes.firstOrNull()
                                                    ?.scrollDelta?.y ?: 0f
                                                if (delta != 0f) {
                                                    zoom = (zoom *
                                                        if (delta < 0f) 1.1f else 0.9f)
                                                        .coerceIn(0.25f, 4f)
                                                    event.changes.forEach { it.consume() }
                                                }
                                            }
                                        }
                                    }
                                }
                        ) {
                            if (p != null && previewMatches) {
                                Box(
                                    Modifier.fillMaxSize().graphicsLayer {
                                        scaleX = zoom
                                        scaleY = zoom
                                        translationX = panX
                                        translationY = panY
                                    }
                                ) {
                                    // 量化预览 key 全对才显示，否则未量化占位+角标
                                    val shown = preview?.takeIf {
                                        previewKey == currentQuantPreviewKey &&
                                            it.width == p.width && it.height == p.height
                                    } ?: p
                                    Image(
                                        shown.asImageBitmap(),
                                        contentDescription = null,
                                        Modifier.fillMaxSize(),
                                        contentScale = ContentScale.FillBounds,
                                        filterQuality = FilterQuality.None
                                    )
                                    Canvas(Modifier.fillMaxSize()) {
                                        val cols = p.width / 128
                                        val rows = p.height / 128
                                        val cw = size.width / cols
                                        val ch = size.height / rows
                                        for (i in 1 until cols) {
                                            drawLine(
                                                Color.Black.copy(alpha = 0.45f),
                                                Offset(i * cw, 0f),
                                                Offset(i * cw, size.height), 3f
                                            )
                                            drawLine(
                                                Color.White.copy(alpha = 0.65f),
                                                Offset(i * cw, 0f),
                                                Offset(i * cw, size.height), 1.2f
                                            )
                                        }
                                        for (i in 1 until rows) {
                                            drawLine(
                                                Color.Black.copy(alpha = 0.45f),
                                                Offset(0f, i * ch),
                                                Offset(size.width, i * ch), 3f
                                            )
                                            drawLine(
                                                Color.White.copy(alpha = 0.65f),
                                                Offset(0f, i * ch),
                                                Offset(size.width, i * ch), 1.2f
                                            )
                                        }
                                        if (selValid && selRow < rows && selCol < cols) {
                                            val left = selCol * cw
                                            val top = selRow * ch
                                            drawRect(
                                                pal.accent.copy(alpha = 0.18f),
                                                topLeft = Offset(left, top),
                                                size = Size(cw, ch)
                                            )
                                            // 选中框三层描边：黑外/白中/橙内
                                            drawRect(
                                                Color.Black,
                                                topLeft = Offset(left, top),
                                                size = Size(cw, ch),
                                                style = Stroke(5f)
                                            )
                                            drawRect(
                                                Color.White,
                                                topLeft = Offset(left, top),
                                                size = Size(cw, ch),
                                                style = Stroke(3f)
                                            )
                                            drawRect(
                                                pal.accent,
                                                topLeft = Offset(left, top),
                                                size = Size(cw, ch),
                                                style = Stroke(1.8f)
                                            )
                                        }
                                    }
                                }
                            }
                        }
                    }
                    if (!compactCanvas) {
                        Text(
                            when {
                                image == null -> "打开存档并选择图片后开始拼图"
                                !previewMatches ||
                                    previewKey != currentQuantPreviewKey ->
                                    "预览更新中…（目标 $gridW × $gridH 块）"
                                else -> "$gridW × $gridH 块 · 每块 128×128 · " +
                                    "预览就是游戏里的样子 · 缩放 " +
                                    "${(zoom * 100).roundToInt()}% · " +
                                    "双指缩放/拖动平移" +
                                    if (imageHasTransparency) {
                                        " · 透明处会变黑"
                                    } else {
                                        ""
                                    }
                            },
                            Modifier.padding(top = 8.dp, start = rulerLeft),
                            color = pal.muted, fontSize = UiSize.Small, maxLines = 1,
                            overflow = TextOverflow.Ellipsis
                        )
                    }
                }
                // 画布级覆盖层：空状态/生成中不受极端比例裁切
                if (p == null || !previewMatches) {
                    Column(
                        Modifier.align(Alignment.Center)
                            .padding(
                                start = 16.dp, end = 16.dp,
                                bottom = bottomReserve
                            )
                            .widthIn(max = 440.dp)
                            .clip(MochiRoundedRectangle(24.dp))
                            .background(pal.panelBg.copy(alpha = 0.96f))
                            .border(1.dp, pal.border, MochiRoundedRectangle(24.dp))
                            .padding(horizontal = 24.dp, vertical = 20.dp),
                        horizontalAlignment = Alignment.CenterHorizontally,
                        verticalArrangement = Arrangement.Center
                    ) {
                        if (p == null && image == null) {
                            Text(
                                "尚未选择图片", color = pal.text, fontSize = UiSize.Body,
                                fontWeight = FontWeight.Bold
                            )
                            Spacer(Modifier.height(8.dp))
                            Text(
                                if (work.worldDir == null) {
                                    "1 打开存档 · 2 选择图片，这里显示拼图预览"
                                } else {
                                    "存档已打开，再选择图片，这里显示拼图预览"
                                },
                                color = pal.muted, fontSize = UiSize.Small,
                                textAlign = TextAlign.Center
                            )
                            Spacer(Modifier.height(16.dp))
                            if (canvasMaxW < 340.dp) {
                                Column(
                                    verticalArrangement = Arrangement.spacedBy(8.dp),
                                    horizontalAlignment = Alignment.CenterHorizontally
                                ) {
                                    ToolBtn(
                                        "打开存档", pal,
                                        primary = work.worldDir == null,
                                        enabled = busy == null && !pickerOpen
                                    ) { openSave() }
                                    ToolBtn(
                                        "选择图片", pal,
                                        primary = work.worldDir != null,
                                        enabled = busy == null && !pickerOpen
                                    ) { openImage() }
                                }
                            } else {
                                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                                    ToolBtn(
                                        "打开存档", pal,
                                        primary = work.worldDir == null,
                                        enabled = busy == null && !pickerOpen
                                    ) { openSave() }
                                    ToolBtn(
                                        "选择图片", pal,
                                        primary = work.worldDir != null,
                                        enabled = busy == null && !pickerOpen
                                    ) { openImage() }
                                }
                            }
                        } else {
                            MochiProgressBar(Modifier.width(160.dp), color = pal.accentText)
                            Spacer(Modifier.height(8.dp))
                            Text(
                                if (p == null) {
                                    "预览生成中…"
                                } else {
                                    "预览更新中…（目标 $gridW × $gridH 块）"
                                },
                                color = pal.muted, fontSize = UiSize.Small,
                                textAlign = TextAlign.Center
                            )
                        }
                    }
                } else if (compactCanvas &&
                    previewKey != currentQuantPreviewKey) {
                    Text(
                        "预览更新中…",
                        Modifier.align(Alignment.TopCenter)
                            .padding(top = 10.dp)
                            .clip(MochiCapsule)
                            .background(pal.panelBg.copy(alpha = 0.96f))
                            .border(1.dp, pal.border, MochiCapsule)
                            .heightIn(min = UiSize.ButtonH)
                            .padding(horizontal = 12.dp, vertical = 8.dp),
                        color = pal.muted, fontSize = UiSize.Small, maxLines = 1
                    )
                }
            }
        }

        // ---------- 批量队列区（属性页/右栏，手机平板共用） ----------
        val batchQueueSection: @Composable () -> Unit = {
            SectionTitle(
                "批量队列（${batchQueue.size}/$BATCH_QUEUE_MAX）", pal
            )
            Text(
                "多张图片共用上面的宽高/画质/适配/边色/背板/背包预置；" +
                    "每张画名取文件名，模板 mapart:画名，撞名自动加后缀。" +
                    "逐张写入同一存档副本，只打包一次。",
                color = pal.muted, fontSize = UiSize.Small
            )
            if (batchPending != null) {
                Text(
                    "成功 ${batchPending!!.successCount} 张已写入存档副本、" +
                        "还没打包成功。点下面重新打包即可，不会重复写；" +
                        "打包成功前单图导入先暂停。",
                    color = pal.warnText, fontSize = UiSize.Small,
                    fontWeight = FontWeight.Bold
                )
            }
            if (batchQueue.isEmpty() && batchPending == null) {
                Text(
                    "队列是空的。点「添加多张图片」从相册或文件多选，" +
                        "最多 $BATCH_QUEUE_MAX 张。",
                    color = pal.muted, fontSize = UiSize.Small
                )
            }
            batchQueue.forEach { item ->
                Row(
                    Modifier.fillMaxWidth()
                        .clip(MochiRoundedRectangle(16.dp))
                        .background(pal.btnBg)
                        .padding(start = 12.dp, end = 4.dp, top = 4.dp, bottom = 4.dp),
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    Column(
                        Modifier.weight(1f),
                        verticalArrangement = Arrangement.spacedBy(2.dp)
                    ) {
                        Text(
                            item.displayName, color = pal.text,
                            fontSize = UiSize.Body, maxLines = 1,
                            overflow = TextOverflow.Ellipsis
                        )
                        Text(
                            when (item.status) {
                                BatchItemStatus.FAILED ->
                                    "失败：${item.failure}"
                                BatchItemStatus.CANCELLED ->
                                    "已取消，可重试"
                                else -> batchStatusLabel(item.status)
                            } + if (item.templateName.isNotBlank()) {
                                " · ${item.templateName}"
                            } else {
                                ""
                            },
                            color = when (item.status) {
                                BatchItemStatus.FAILED -> pal.closeRed
                                BatchItemStatus.CANCELLED -> pal.warnText
                                BatchItemStatus.SUCCESS -> pal.accentText
                                BatchItemStatus.PROCESSING -> pal.accentText
                                BatchItemStatus.PENDING -> pal.muted
                            },
                            fontSize = UiSize.Small
                        )
                    }
                    // 忙碌禁用增删：处理中删项会让结果对不上队列
                    Text(
                        "删除",
                        Modifier.clip(MochiCapsule)
                            .clickable(
                                role = Role.Button,
                                enabled = busy == null
                            ) { removeBatchItem(item) }
                            .heightIn(min = UiSize.Touch)
                            .padding(horizontal = 12.dp, vertical = 12.dp)
                            .semantics {
                                contentDescription =
                                    "从批量队列删除 ${item.displayName}"
                            },
                        color = if (busy == null) {
                            pal.closeRed
                        } else {
                            pal.muted
                        },
                        fontSize = UiSize.Body,
                        fontWeight = FontWeight.Bold
                    )
                }
            }
            Row(
                Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(8.dp)
            ) {
                GlassGhostButton(
                    "添加多张图片", pal,
                    enabled = busy == null && !pickerOpen &&
                        batchQueue.size < BATCH_QUEUE_MAX,
                    modifier = Modifier.weight(1f)
                ) { openBatchSource() }
                GlassGhostButton(
                    "清空队列", pal,
                    enabled = busy == null && batchQueue.isNotEmpty(),
                    modifier = Modifier.weight(1f)
                ) { clearBatchQueue() }
            }
            if (work.worldDir == null &&
                (batchQueue.isNotEmpty() || batchPending != null)
            ) {
                Text(
                    "批量导入需先打开存档",
                    color = pal.muted, fontSize = UiSize.Small
                )
            }
            if (presetStructureError != null && batchQueue.isNotEmpty()) {
                Text(
                    presetStructureError, color = pal.closeRed,
                    fontSize = UiSize.Small
                )
            }
            GlassPrimaryButton(
                batchButtonLabel, enabled = batchReady,
                modifier = Modifier.fillMaxWidth()
            ) { doBatchImport() }
        }

        // ---------- 右面板：全部设置 ----------
        val rightPanel: @Composable (Modifier) -> Unit = { modifier ->
            Column(
                modifier.clip(MochiRoundedRectangle(24.dp))
                    .background(pal.panelBg)
                    .border(1.dp, pal.border, MochiRoundedRectangle(24.dp))
                    .verticalScroll(rightScroll)
                    .padding(
                        start = 16.dp, end = 16.dp, top = 16.dp,
                        bottom = phoneOverlayInset
                    ),
                verticalArrangement = Arrangement.spacedBy(8.dp)
            ) {
                SectionTitle("属性", pal)
                SectionTitle("拼图设置", pal)
                StepperRow(pal, "宽（块）", gridW, enabled = busy == null) {
                    gridW = it.coerceIn(1, 16)
                    sizeManuallySet = true
                }
                StepperRow(pal, "高（块）", gridH, enabled = busy == null) {
                    gridH = it.coerceIn(1, 16)
                    sizeManuallySet = true
                }
                SegmentedRow(
                    pal, "画质", listOf("原图", "均衡", "省体积"),
                    listOf(8, 5, 4).indexOf(quantBits).takeIf { it >= 0 } ?: 1,
                    enabled = busy == null
                ) { quantBits = listOf(8, 5, 4)[it] }
                SegmentedRow(
                    pal, "适配", listOf("裁剪", "留边", "拉伸"), adapt.ordinal,
                    enabled = busy == null
                ) { adapt = Adapt.entries[it] }
                if (adapt == Adapt.FIT) {
                    SegmentedRow(
                        pal, "边色", listOf("平均色", "黑", "白"), borderChoice,
                        enabled = busy == null
                    ) { borderChoice = it }
                }
                val backingOptions = listOf(
                    MapArtEngine.Backing.SMOOTH_STONE,
                    MapArtEngine.Backing.QUARTZ,
                    MapArtEngine.Backing.NONE
                )
                SegmentedRow(
                    pal, "背板", listOf("平滑石", "石英", "无"),
                    backingOptions.indexOf(backing).takeIf { it >= 0 } ?: 0,
                    enabled = busy == null
                ) { backing = backingOptions[it] }
                // 拼图预设收藏：胶囊点套用、长按删；不含名字/背包/格式
                Text(
                    "拼图预设（点套用 · 长按删除）",
                    color = pal.muted, fontSize = UiSize.Small,
                    fontWeight = FontWeight.Bold
                )
                FlowRow(
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                    verticalArrangement = Arrangement.spacedBy(8.dp)
                ) {
                    puzzlePresets.forEach { preset ->
                        val isCurrent = preset.sameSettingsAs(
                            PuzzlePreset(
                                preset.name, gridW, gridH, quantBits,
                                adapt, borderChoice, backing
                            )
                        )
                        Box(
                            Modifier.heightIn(min = UiSize.ButtonH)
                                .clip(MochiCapsule)
                                .background(
                                    if (isCurrent) pal.selBg else pal.btnBg
                                )
                                .border(
                                    1.dp,
                                    if (isCurrent) pal.accentText else pal.border,
                                    MochiCapsule
                                )
                                .semantics {
                                    selected = isCurrent
                                    contentDescription =
                                        "拼图预设 ${preset.name}，点按套用，长按删除"
                                }
                                .combinedClickable(
                                    enabled = busy == null,
                                    role = Role.Button,
                                    onClick = {
                                        applyPuzzleSettings(
                                            preset.gridW, preset.gridH,
                                            preset.quantBits, preset.adapt,
                                            preset.borderChoice, preset.backing
                                        )
                                    },
                                    onLongClick = { deletePreset(preset) }
                                )
                                .padding(horizontal = 16.dp, vertical = 12.dp),
                            contentAlignment = Alignment.Center
                        ) {
                            Text(
                                preset.name, fontSize = UiSize.Body,
                                color = if (busy == null) {
                                    if (isCurrent) pal.accentText else pal.text
                                } else {
                                    pal.muted
                                },
                                fontWeight = if (isCurrent) {
                                    FontWeight.Bold
                                } else {
                                    FontWeight.Normal
                                },
                                maxLines = 1
                            )
                        }
                    }
                    Box(
                        Modifier.heightIn(min = UiSize.ButtonH)
                            .clip(MochiCapsule)
                            .background(pal.btnBg)
                            .border(1.dp, pal.border, MochiCapsule)
                            .semantics {
                                contentDescription = "收藏当前拼图设置"
                            }
                            .clickable(
                                role = Role.Button, enabled = busy == null
                            ) { collectCurrentPreset() }
                            .padding(horizontal = 16.dp, vertical = 12.dp),
                        contentAlignment = Alignment.Center
                    ) {
                        Text(
                            "＋ 收藏当前", fontSize = UiSize.Body,
                            color = if (busy == null) pal.accentText
                                else pal.muted,
                            fontWeight = FontWeight.Bold, maxLines = 1
                        )
                    }
                }
                HLine(pal)
                SectionTitle("命名", pal)
                Text("模板名（可中文）", color = pal.muted, fontSize = UiSize.Small)
                MochiTextField(
                    value = templateName,
                    onValueChange = { templateName = it.take(256) },
                    modifier = Modifier.fillMaxWidth(),
                    placeholder = "mapart:海报1",
                    enabled = busy == null,
                    singleLine = true,
                    error = if ((templateError != null && templateName.isNotBlank()) ||
                        (templateTaken && !pendingMatches)
                    ) {
                        ""
                    } else {
                        null
                    }
                )
                when {
                    pendingMatches -> Text(
                        "地图画已生成到副本，点导入只会重新打包",
                        color = pal.accentText, fontSize = UiSize.Small
                    )
                    work.pendingResult != null -> Text(
                        "副本里已有一张之前写入的地图画：换名导入会把它一起带上，" +
                            "想只要这一张就重新选原存档",
                        color = pal.closeRed, fontSize = UiSize.Small
                    )
                    templateTaken -> Text(
                        "存档里已有同名模板，换个名字",
                        color = pal.closeRed, fontSize = UiSize.Small
                    )
                    templateError != null && templateName.isNotBlank() -> Text(
                        templateError, color = pal.closeRed, fontSize = UiSize.Small
                    )
                }
                Text("地图画名（可中文）", color = pal.muted, fontSize = UiSize.Small)
                MochiTextField(
                    value = artName,
                    onValueChange = { artName = it.take(256) },
                    modifier = Modifier.fillMaxWidth(),
                    placeholder = "海报1",
                    enabled = busy == null,
                    singleLine = true,
                    error = if (artError != null) "" else null
                )
                if (artError != null) {
                    Text(artError, color = pal.closeRed, fontSize = UiSize.Small)
                }
                Text(
                    if (gridW == 1 && gridH == 1) {
                        "只有一张，编号 1-1"
                    } else {
                        "每张自动编号 1-1…$gridH-$gridW（行-列）"
                    },
                    color = pal.muted, fontSize = UiSize.Small
                )
                HLine(pal)
                SectionTitle("背包预置", pal)
                // 背包预置（可选）：开关默认关，展开 10 方块/结构名/数量/36 格
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Column(Modifier.weight(1f)) {
                        Text(
                            "背包预置方块", color = pal.text, fontSize = UiSize.Body,
                            fontWeight = FontWeight.Bold
                        )
                        Text(
                            "可选。开启后导入时写入玩家背包，默认关",
                            color = pal.muted, fontSize = UiSize.Small
                        )
                    }
                    GlasmioSwitch(
                        checked = presetEnabled,
                        onCheckedChange = { setPresetEnabled(it) },
                        enabled = busy == null,
                        onTintColor = pal.accent,
                        modifier = Modifier.semantics {
                            contentDescription = "背包预置方块开关"
                        }
                    )
                }
                if (presetEnabled) {
                    Text(
                        "方块类型", color = pal.muted, fontSize = UiSize.Small,
                        fontWeight = FontWeight.Bold
                    )
                    PRESET_BLOCKS.chunked(3).forEach { rowBlocks ->
                        Row(
                            Modifier.fillMaxWidth(),
                            horizontalArrangement = Arrangement.spacedBy(8.dp)
                        ) {
                            rowBlocks.forEach { block ->
                                val sel = block.first == presetBlockId
                                Box(
                                    Modifier.weight(1f).heightIn(min = UiSize.ButtonH)
                                        .clip(MochiCapsule)
                                        .hoverHighlight(
                                            if (sel) pal.accent else pal.btnBg,
                                            if (sel) pal.accent else pal.selBg
                                        )
                                        .semantics {
                                            selected = sel
                                            contentDescription = block.second
                                        }
                                        .clickable(
                                            role = Role.RadioButton,
                                            enabled = busy == null
                                        ) {
                                            setPresetBlockId(block.first)
                                        }
                                        .padding(horizontal = 4.dp),
                                    contentAlignment = Alignment.Center
                                ) {
                                    Text(
                                        block.second, maxLines = 1,
                                        overflow = TextOverflow.Ellipsis,
                                        fontSize = UiSize.Body,
                                        color = if (sel) Color.White else pal.text,
                                        fontWeight = if (sel) {
                                            FontWeight.Bold
                                        } else {
                                            FontWeight.Normal
                                        }
                                    )
                                }
                            }
                            repeat(3 - rowBlocks.size) { Spacer(Modifier.weight(1f)) }
                        }
                    }
                    if (presetBlockId == "minecraft:structure_block") {
                        Text(
                            "结构名（默认填本次模板名）",
                            color = pal.muted, fontSize = UiSize.Small
                        )
                        MochiTextField(
                            value = if (presetStructureFollow) {
                                normalizedTemplate
                            } else {
                                presetStructureName
                            },
                            onValueChange = {
                                if (it.isBlank()) {
                                    setPresetStructure("", follow = true)
                                } else {
                                    setPresetStructure(it.take(256), follow = false)
                                }
                            },
                            modifier = Modifier.fillMaxWidth(),
                            placeholder = normalizedTemplate,
                            enabled = busy == null,
                            singleLine = true,
                            error = if (presetStructureError != null) "" else null
                        )
                        when {
                            presetStructureError != null -> Text(
                                presetStructureError,
                                color = pal.closeRed, fontSize = UiSize.Small
                            )
                            presetStructureFollow -> Text(
                                "已预设为加载模式并填好尺寸，跟随本次模板名；改了就用改的",
                                color = pal.muted, fontSize = UiSize.Small
                            )
                            else -> Row(verticalAlignment = Alignment.CenterVertically) {
                                Text(
                                    "用上面填的结构名（留空跟随模板名）",
                                    color = pal.muted, fontSize = UiSize.Small,
                                    modifier = Modifier.weight(1f)
                                )
                                GlassGhostButton(
                                    "恢复跟随", pal, enabled = busy == null
                                ) {
                                    setPresetStructure("", follow = true)
                                }
                            }
                        }
                    }
                    StepperRow(
                        pal, "数量", presetCount, minValue = 1, maxValue = 64,
                        enabled = busy == null
                    ) {
                        setPresetCount(it)
                    }
                    Text(
                        "放进哪一格（点选，背包满也替换该格）",
                        color = pal.muted, fontSize = UiSize.Small,
                        fontWeight = FontWeight.Bold
                    )
                    val presetShort = PRESET_BLOCKS
                        .firstOrNull { it.first == presetBlockId }?.third ?: "结"
                    listOf(9..17, 18..26, 27..35, 0..8)
                        .forEachIndexed { rowIdx, slots ->
                            if (rowIdx == 3) Spacer(Modifier.height(4.dp))
                            Row(
                                Modifier.fillMaxWidth()
                                    .horizontalScroll(rememberScrollState()),
                                horizontalArrangement = Arrangement.spacedBy(4.dp)
                            ) {
                                slots.forEach { slot ->
                                    val sel = slot == presetSlot
                                    Box(
                                        Modifier.size(48.dp)
                                            .clip(MochiRoundedRectangle(12.dp))
                                            .hoverHighlight(
                                                if (sel) pal.accent else pal.btnBg,
                                                if (sel) pal.accent else pal.selBg
                                            )
                                            .semantics {
                                                selected = sel
                                                contentDescription =
                                                    presetSlotLabel(slot)
                                            }
                                            .clickable(
                                                role = Role.RadioButton,
                                                enabled = busy == null
                                            ) {
                                                setPresetSlot(slot)
                                            },
                                        contentAlignment = Alignment.Center
                                    ) {
                                        Text(
                                            if (sel) {
                                                presetShort
                                            } else if (slot < 9) {
                                                "${slot + 1}"
                                            } else {
                                                "${slot - 8}"
                                            },
                                            maxLines = 1,
                                            fontSize = UiSize.Small,
                                            color = if (sel) Color.White else pal.muted,
                                            fontWeight = if (sel) {
                                                FontWeight.Bold
                                            } else {
                                                FontWeight.Normal
                                            }
                                        )
                                    }
                                }
                            }
                        }
                    Text(
                        "${presetSlotLabel(presetSlot)} · " +
                            "该格原物品会被替换丢失",
                        color = pal.warnText, fontSize = UiSize.Small,
                        fontWeight = FontWeight.Bold
                    )
                    Text(
                        "生存模式下隐藏方块需要创造 / OP 才能拿出使用；" +
                            "存档没有玩家记录时会自动跳过预置、导入照常。",
                        color = pal.muted, fontSize = UiSize.Small
                    )
                }
                HLine(pal)
                batchQueueSection()
                HLine(pal)
                SectionTitle("导入生成与完成导出", pal)
                PropValueRow(
                    pal, "预计增量",
                    if (backing == MapArtEngine.Backing.NONE) {
                        "$estimateText（无背板）"
                    } else {
                        "$estimateText（含背板）"
                    }
                )
                PropValueRow(
                    pal, "上次实际增量",
                    work.result?.let { fmtDelta(it.dbDeltaBytes) } ?: "—"
                )
                Text(
                    "改了图或设置，重新导入生成才会更新",
                    color = pal.muted, fontSize = UiSize.Small
                )
                // 预留提示行高，出现/消失不顶动主按钮
                Box(Modifier.fillMaxWidth().heightIn(min = 20.dp)) {
                    if (missingHint != null && busy == null) {
                        Text(missingHint, color = pal.muted, fontSize = UiSize.Small)
                    }
                }
                GlassPrimaryButton(
                    "导入生成", enabled = importReady,
                    modifier = Modifier.fillMaxWidth()
                ) { doImport() }
                GlassGhostButton(
                    "保存副本", pal,
                    enabled = hasOutputFile && busy == null && !pickerOpen,
                    modifier = Modifier.fillMaxWidth()
                ) { doSave() }
                GlassGhostButton(
                    "分享", pal,
                    enabled = hasOutputFile && busy == null,
                    modifier = Modifier.fillMaxWidth()
                ) { doShare() }
                if (work.backupPath?.let { File(it).isFile } == true) {
                    GlassGhostButton(
                        "恢复备份（.bak）", pal,
                        enabled = busy == null && !pickerOpen,
                        modifier = Modifier.fillMaxWidth()
                    ) { requestRestore() }
                }
                if (work.result != null) {
                    GlassGhostButton(
                        "查看导入结果", pal,
                        modifier = Modifier.align(Alignment.CenterHorizontally)
                    ) { step = 2 }
                }
                Text(
                    "完成页可选导出格式；默认另外导出，直接注入带 .bak 备份",
                    color = pal.muted, fontSize = UiSize.Small
                )
                Spacer(Modifier.height(16.dp))
            }
        }

        // ---------- 状态栏（全档含手机：状态/预计/缩放百分比/选中/版本） ----------
        val statusBar: @Composable () -> Unit = {
            val r = work.result
            val statusText = when {
                busy != null -> "忙碌 · $busy"
                missingHint != null -> missingHint +
                    " · ${gridW * gridH} 块 · 预计 $estimateText"
                wide || medium ->
                    (if (work.worldDir != null) "存档已载入" else "存档未载入") +
                        " · ${gridW * gridH} 块地图 · " +
                        if (r != null) {
                            "去重后新增 ${r.newMapCount} 块（复用 ${r.reusedMapCount}）"
                        } else {
                            "预计增量 $estimateText"
                        }
                else -> "${gridW * gridH} 块 · " +
                    if (r != null) "新增 ${r.newMapCount} 块" else "预计 $estimateText"
            }
            Row(
                Modifier.fillMaxWidth().heightIn(min = UiSize.ButtonH),
                verticalAlignment = Alignment.CenterVertically
            ) {
                Text(
                    statusText, Modifier.weight(1f), color = pal.text,
                    fontSize = UiSize.Small, maxLines = 1, overflow = TextOverflow.Ellipsis
                )
                if (dialogMinimized) {
                    Text(
                        "恢复文件对话框",
                        Modifier.clip(MochiRoundedRectangle(12.dp))
                            .hoverHighlight(pal.selBg, pal.dialogSelBg)
                            .clickable(role = Role.Button) { dialogMinimized = false }
                            .heightIn(min = UiSize.Touch)
                            .padding(horizontal = 12.dp, vertical = 12.dp),
                        color = pal.accentText, fontSize = UiSize.Small,
                        fontWeight = FontWeight.Bold, maxLines = 1
                    )
                    Spacer(Modifier.width(8.dp))
                }
                WindowKey(
                    "−", if (zoom > 0.25f) pal.text else pal.muted,
                    width = 48.dp, hoverColor = pal.selBg,
                    label = "缩小画布", enabled = zoom > 0.25f
                ) {
                    zoom = (zoom / 1.25f).coerceIn(0.25f, 4f)
                }
                Text(
                    if (wide || medium) {
                        "缩放 ${(zoom * 100).roundToInt()}%"
                    } else {
                        "${(zoom * 100).roundToInt()}%"
                    },
                    color = pal.text, fontSize = UiSize.Small, maxLines = 1,
                    modifier = Modifier
                        .clip(MochiCapsule)
                        .clickable(role = Role.Button) {
                            zoom = 1f; panX = 0f; panY = 0f
                        }
                        .heightIn(min = UiSize.Touch)
                        .padding(horizontal = 8.dp, vertical = 12.dp)
                        .semantics { contentDescription = "缩放复位" }
                )
                WindowKey(
                    "＋", if (zoom < 4f) pal.text else pal.muted,
                    width = 48.dp, hoverColor = pal.selBg,
                    label = "放大画布", enabled = zoom < 4f
                ) {
                    zoom = (zoom * 1.25f).coerceIn(0.25f, 4f)
                }
                if (selValid && boxMaxW >= 460.dp) {
                    Spacer(Modifier.width(8.dp))
                    Text(
                        "行${selRow + 1} 列${selCol + 1}", color = pal.text,
                        fontSize = UiSize.Small, maxLines = 1
                    )
                }
                if (boxMaxW >= 420.dp) {
                    Spacer(Modifier.width(10.dp))
                    Text(
                        "v" + BuildConfig.VERSION_NAME, color = pal.muted,
                        fontSize = UiSize.Small, maxLines = 1
                    )
                }
            }
        }

        // ---------- 手机设置页：设置/帮助/更多操作模块（菜单栏入口全收这里） ----------
        val phoneSettingsPage: @Composable (Modifier) -> Unit = { modifier ->
            val canPick = busy == null && !pickerOpen
            val hasOutput = hasOutputFile && busy == null
            Column(
                modifier.clip(cardShape)
                    .background(pal.panelBg)
                    .border(1.dp, pal.border, cardShape)
                    .verticalScroll(settingsScroll)
                    .padding(
                        start = 16.dp, end = 16.dp, top = 16.dp,
                        bottom = phoneOverlayInset
                    ),
                verticalArrangement = Arrangement.spacedBy(8.dp)
            ) {
                SectionTitle("设置", pal)
                SegmentedRow(
                    pal, "深浅", listOf("跟随系统", "浅色", "深色"), themeMode,
                    enabled = busy == null
                ) { onThemeMode(it) }
                ThemePicker(
                    pal, themeId, customHue, customSat,
                    onSelect = onThemeSelect, onCustom = onThemeCustom,
                    onCustomFinished = onThemeCustomFinished,
                    enabled = busy == null
                )
                HLine(pal)
                SectionTitle("帮助", pal)
                GlassGhostButton("导入历史", pal, modifier = Modifier.fillMaxWidth()) {
                    showHistory = true
                }
                GlassGhostButton("重看开屏引导", pal, modifier = Modifier.fillMaxWidth()) {
                    showOnboarding = true
                }
                GlassGhostButton("使用说明", pal, modifier = Modifier.fillMaxWidth()) {
                    showInfo("使用说明", usageText())
                }
                GlassGhostButton("关于", pal, modifier = Modifier.fillMaxWidth()) {
                    showInfo("关于", aboutText())
                }
                HLine(pal)
                SectionTitle("更多操作", pal)
                GlassGhostButton(
                    "系统选择存档…", pal, enabled = canPick,
                    modifier = Modifier.fillMaxWidth()
                ) { openSaveSystem() }
                GlassGhostButton(
                    "系统选择图片…", pal, enabled = canPick,
                    modifier = Modifier.fillMaxWidth()
                ) { openImageSystem() }
                GlassGhostButton(
                    "添加多张图片…", pal, enabled = canPick,
                    modifier = Modifier.fillMaxWidth()
                ) { openBatchSource() }
                GlassGhostButton(
                    if (rotating) "旋转中…" else "旋转 90°", pal,
                    enabled = image != null && busy == null && !rotating,
                    modifier = Modifier.fillMaxWidth()
                ) { rotateImage() }
                GlassGhostButton(
                    "按图片比例推荐尺寸", pal, enabled = image != null,
                    modifier = Modifier.fillMaxWidth()
                ) { image?.let { recommendedSizeFor(it) } }
                GlassGhostButton(
                    "复制模板名", pal,
                    enabled = templateError == null || work.result != null,
                    modifier = Modifier.fillMaxWidth()
                ) {
                    if (work.result != null) {
                        val tpl = work.resultTemplate.ifBlank {
                            work.result?.templateName ?: normalizedTemplate
                        }
                        copyTemplateName(tpl, announce = true)
                    } else {
                        copyTemplateName(
                            normalizedTemplate, announce = true,
                            note = "（尚未导入，复制的是输入名）"
                        )
                    }
                }
                GlassGhostButton(
                    "保存副本…", pal, enabled = hasOutput,
                    modifier = Modifier.fillMaxWidth()
                ) { doSave() }
                GlassGhostButton(
                    "分享…", pal, enabled = hasOutput,
                    modifier = Modifier.fillMaxWidth()
                ) { doShare() }
                GlassGhostButton(
                    "直接注入原存档…", pal, enabled = hasOutput,
                    modifier = Modifier.fillMaxWidth()
                ) { requestInject() }
                GlassGhostButton(
                    "恢复备份（.bak）…", pal,
                    enabled = busy == null &&
                        work.backupPath?.let { File(it).isFile } == true,
                    modifier = Modifier.fillMaxWidth()
                ) { requestRestore() }
                GlassGhostButton(
                    "查看导入结果", pal, enabled = work.result != null,
                    modifier = Modifier.fillMaxWidth()
                ) { step = 2 }
                GlassGhostButton(
                    "预计增量说明", pal, modifier = Modifier.fillMaxWidth()
                ) {
                    showInfo(
                        "预计增量说明",
                        "预计增量 = 去重后真正要新写的地图记录 + 结构模板" +
                            "（含背板时还有背板方块，开启背包预置时含预置写入）" +
                            "的大致体积，导入前先算账。\n\n" +
                            "• 画面相同的地图块只写一份，其余复用，不重复占体积。\n" +
                            "• 画质越低（省体积 4bit）像素种类越少、去重率越高，" +
                            "增量越小；原图 8bit 增量最大。\n" +
                            "• 背板选「无」能省一点，但墙面背后没有支撑方块。\n\n" +
                            "预计是估算值，上次实际增量以导入完成后的结果为准。"
                    )
                }
                GlassGhostButton(
                    "引擎去重说明", pal, modifier = Modifier.fillMaxWidth()
                ) {
                    showInfo(
                        "引擎去重说明",
                        "导入时引擎逐块比对画面：与存档里已有地图、或本次拼图里" +
                            "其他块画面完全相同的地图块，不再新写记录，" +
                            "模板直接引用已有的那张。\n\n" +
                            "所以纯色/重复图案多的图增量很小，照片类图增量接近" +
                            "块数上限。降低画质（均衡 5bit / 省体积 4bit）会让" +
                            "相近颜色合并、重复率上升，体积明显变小，" +
                            "代价是颜色略有损失——预览里看到的就是游戏里的像素。\n\n" +
                            "导入完成后状态栏会显示去重后真正新增的块数。"
                    )
                }
                GlassGhostButton(
                    if (fullscreen) "退出全屏沉浸" else "全屏沉浸", pal,
                    modifier = Modifier.fillMaxWidth()
                ) { fullscreen = !fullscreen }
                GlassGhostButton(
                    "清空已选（存档 + 图片）", pal,
                    enabled = busy == null && !rotating &&
                        (work.worldDir != null || image != null),
                    modifier = Modifier.fillMaxWidth()
                ) { confirmKind = "clear" }
                GlassGhostButton(
                    "重置设置", pal, modifier = Modifier.fillMaxWidth()
                ) { confirmKind = "reset" }
                GlassGhostButton(
                    "退出", pal, modifier = Modifier.fillMaxWidth()
                ) {
                    if (busy != null) {
                        error = "正在处理中，先取消或等它完成再退出"
                    } else {
                        confirmKind = "exit"
                    }
                }
                // 正式版隐藏调试信息：长按版本号露出
                Text(
                    "地图画导入 v" + BuildConfig.VERSION_NAME +
                        " · 三格式自动识别 · 默认另外导出",
                    color = pal.muted, fontSize = UiSize.Small,
                    modifier = Modifier.combinedClickable(
                        onClick = {},
                        onLongClick = { debugRevealed = !debugRevealed }
                    )
                )
                if (debugRevealed) {
                    Text(
                        "调试信息：版本 " + BuildConfig.VERSION_NAME +
                            " · 导出目录 exports/ · 备份目录 backups/",
                        color = pal.muted, fontSize = UiSize.Small
                    )
                }
            }
        }

        // ---------- 外壳层玻璃采样：真实内容进 sampledContent，
        // 手机底栏玻璃/抽屉/文件对话框进 overlayContent。静态页无
        // 常驻动画，host 只在内容变化时捕获，不常驻烧 GPU。
        // 主列组装：wide 三栏 / medium 右栏+左抽屉 / 手机单栏，
        // 桌面主列限宽 1600 居中；安全区在此让位（判档用窗口原始尺寸） ----------
        // key 强制采样 host 随主题修订重建：sampled 层是捕获的
        // GraphicsLayer，主题切换后不重捕获就停在旧色（vc33）。
        key(themeRevision, dark) {
        GlasmioBackdropHost(
            modifier = Modifier.fillMaxSize(),
            sampledContent = {
        // vc30 点开闪退根治：sampled 层本身被 host 的 LayerBackdrop
        // 捕获，层内玻璃控件（按钮/开关/滑杆/分段）若再读同一
        // backdrop 绘制，就是 GraphicsLayer 自采样递归，真机原生
        // 崩、仿真台 segfault。层内玻璃改走 emptyBackdrop 只画
        // tint/描边不断递归；overlay 底栏仍采下方真实内容模糊。
        GlasmioBackdropProvider(emptyBackdrop()) {
        Box(Modifier.fillMaxSize().background(pal.appBg)) {
        Column(
            Modifier.align(Alignment.Center)
                .widthIn(max = 1600.dp)
                .fillMaxWidth().fillMaxHeight()
                .windowInsetsPadding(WindowInsets.safeContent)
                .padding(
                    horizontal = UiSize.PageMargin,
                    vertical = if (compactH) 8.dp else 16.dp
                ),
            verticalArrangement = Arrangement.spacedBy(
                if (compactH) 8.dp else 16.dp
            )
        ) {
            titleBar()
            if (wide || medium) {
                Column(
                    Modifier.fillMaxWidth().orangeRise(1)
                        .clip(cardShape)
                        .background(pal.menuBg.copy(alpha = 0.92f))
                        .border(1.dp, pal.border, cardShape)
                ) {
                    menuBar() // 菜单永不藏，矮屏只藏工具栏
                    if (!compactH && !imeVisible) {
                        HLine(pal)
                        toolBar()
                    }
                }
                Row(
                    Modifier.weight(1f).fillMaxWidth().orangeRise(2),
                    horizontalArrangement = Arrangement.spacedBy(16.dp)
                ) {
                    if (wide && showLeft) {
                        leftPanel(
                            Modifier.width(leftPanelW).fillMaxHeight()
                                .clip(cardShape)
                        )
                    }
                    canvasArea(
                        Modifier.weight(1f).fillMaxHeight().clip(cardShape),
                        0.dp
                    )
                    if (showRight) {
                        rightPanel(
                            Modifier.width(rightPanelW).fillMaxHeight()
                                .clip(cardShape)
                        )
                    }
                }
            } else {
                // 手机：单栏纵向模块流，四页全屏切换
                Box(Modifier.weight(1f).fillMaxWidth().orangeRise(1)) {
                    when (phoneTab) {
                        0 -> leftPanel(Modifier.fillMaxSize())
                        2 -> rightPanel(Modifier.fillMaxSize())
                        3 -> phoneSettingsPage(Modifier.fillMaxSize())
                        else -> Box(Modifier.fillMaxSize()) {
                            // 画布卡全幅延到悬浮胶囊底下，玻璃采样到
                            // 底纹/预览而不是纯色；几何按按钮行+胶囊
                            // 预留上移，预览不被按钮行盖住。
                            canvasArea(
                                Modifier.fillMaxSize().clip(cardShape),
                                phoneOverlayInset + 116.dp
                            )
                            Column(
                                Modifier.align(Alignment.BottomCenter)
                                    .fillMaxWidth()
                                    .padding(
                                        start = 12.dp, end = 12.dp,
                                        bottom = phoneOverlayInset
                                    )
                                    .clip(cardShape)
                                    .background(
                                        pal.menuBg.copy(alpha = 0.92f)
                                    )
                                    .border(1.dp, pal.border, cardShape)
                                    .padding(12.dp),
                                verticalArrangement =
                                    Arrangement.spacedBy(8.dp)
                            ) {
                            // 缺项提示在按钮行上方，预留高不顶动按钮
                            Box(
                                Modifier.fillMaxWidth()
                                    .heightIn(min = 20.dp)
                            ) {
                                if (missingHint != null && busy == null) {
                                    Text(
                                        missingHint, color = pal.muted,
                                        fontSize = UiSize.Small
                                    )
                                }
                            }
                            Row(
                                Modifier.fillMaxWidth(),
                                horizontalArrangement =
                                    Arrangement.spacedBy(16.dp)
                            ) {
                                GlassGhostButton(
                                    "打开存档", pal,
                                    enabled = busy == null && !pickerOpen,
                                    modifier = Modifier.weight(1f)
                                ) { openSave() }
                                GlassGhostButton(
                                    "选择图片", pal,
                                    enabled = busy == null && !pickerOpen,
                                    modifier = Modifier.weight(1f)
                                ) { openImage() }
                                GlassPrimaryButton(
                                    "导入生成", enabled = importReady,
                                    modifier = Modifier.weight(1f)
                                ) { doImport() }
                            }
                            }
                        }
                    }
                }
            }
            // 状态栏 wide/medium 常显；手机藏栏（缩放%并入画布说明），
            // 文件对话框最小化时手机状态栏叠在 overlay 胶囊上方给恢复入口
            if ((wide || medium) && !imeVisible) {
                Box(
                    Modifier.fillMaxWidth().clip(cardShape)
                        .background(pal.menuBg.copy(alpha = 0.92f))
                        .border(1.dp, pal.border, cardShape)
                ) { statusBar() }
            }
        }
        }
        }
            },
            overlayContent = {
                // 玻璃层：手机悬浮底栏采样下方真实滚动内容/画布；
                // 键盘弹起藏栏不盖输入区。只占自身高度，不吞顶部触摸。
                if (!wide && !medium && !imeVisible) {
                    Column(
                        Modifier.align(Alignment.BottomCenter)
                            .widthIn(max = 1600.dp)
                            .fillMaxWidth()
                            .windowInsetsPadding(WindowInsets.safeContent)
                            .padding(horizontal = UiSize.PageMargin, vertical = 16.dp),
                        verticalArrangement = Arrangement.spacedBy(8.dp)
                    ) {
                        if (dialogMinimized) {
                            Box(
                                Modifier.fillMaxWidth().clip(cardShape)
                                    .background(
                                        pal.menuBg.copy(alpha = 0.92f)
                                    )
                                    .border(1.dp, pal.border, cardShape)
                            ) { statusBar() }
                        }
                // 手机悬浮玻璃底栏 Tab：只占自身高度，不吞顶部触摸。
                // 底栏保留 56 高（48 Tab + 上下 4 内边距），
                // 其余主按钮统一 48；选中只改色+粗体，不套内胶囊
                GlassSurface(
                    modifier = Modifier.fillMaxWidth().heightIn(min = 56.dp),
                    shape = MochiCapsule,
                    emphasis = GlassEmphasis.Regular
                ) {
                    Row(
                        Modifier.fillMaxWidth().padding(4.dp),
                        horizontalArrangement = Arrangement.spacedBy(4.dp)
                    ) {
                        val haptics = LocalHapticFeedback.current
                        listOf("项目", "画布", "属性", "设置")
                            .forEachIndexed { i, label ->
                                val sel = i == phoneTab
                                Box(
                                    Modifier.weight(1f)
                                        .heightIn(min = UiSize.ButtonH)
                                        .clip(MochiCapsule)
                                        .semantics {
                                            selected = sel
                                            contentDescription = label
                                        }
                                        .clickable(role = Role.Tab) {
                                            phoneTab = i
                                            haptics.performHapticFeedback(
                                                HapticFeedbackType.TextHandleMove
                                            )
                                        },
                                    contentAlignment = Alignment.Center
                                ) {
                                    Text(
                                        label, fontSize = UiSize.Body,
                                        color = if (sel) {
                                            pal.accentText
                                        } else {
                                            pal.text
                                        },
                                        fontWeight = if (sel) {
                                            FontWeight.Bold
                                        } else {
                                            FontWeight.Normal
                                        }
                                    )
                                }
                            }
                    }
                }
                    }
                }
        // ---------- medium 左抽屉：遮罩 + 项目面板 + 关闭钮 ----------
        if (medium && showDrawer) {
            Box(
                Modifier.fillMaxSize()
                    .background(Color.Black.copy(alpha = 0.45f))
                    .clickable(
                        interactionSource = remember {
                            androidx.compose.foundation.interaction
                                .MutableInteractionSource()
                        },
                        indication = null
                    ) { showDrawer = false }
            ) {
                Box(
                    Modifier.align(Alignment.CenterStart)
                        .windowInsetsPadding(WindowInsets.safeContent)
                        .padding(16.dp)
                        .widthIn(max = 340.dp)
                        .fillMaxWidth(0.86f)
                        .fillMaxHeight()
                ) {
                    leftPanel(Modifier.fillMaxSize().clip(cardShape))
                    Box(
                        Modifier.align(Alignment.TopEnd).padding(8.dp)
                    ) {
                        WindowKey(
                            "✕", pal.closeRed, width = 48.dp,
                            hoverColor = pal.selBg, label = "关闭项目抽屉"
                        ) { showDrawer = false }
                    }
                }
            }
        }

        // ---------- 文件对话框（最小化保留状态，工具栏/状态栏恢复） ----------
        fileDialog?.let { request ->
            MapArtFileDialog(
                request = request,
                pal = pal,
                minimized = dialogMinimized,
                onMinimize = { dialogMinimized = true },
                onClose = { closeFileDialog() },
                onConfirm = { file ->
                    val mode = request.mode
                    closeFileDialog()
                    when (mode) {
                        FileDialogMode.OPEN_SAVE -> openSaveFile(file)
                        FileDialogMode.OPEN_IMAGE -> openImageFile(file)
                        FileDialogMode.SAVE_COPY -> saveCopyTo(file)
                    }
                },
                originalSavePath = work.savePath,
                originalSaveName = work.saveName,
                originalSaveSize = work.saveSize,
                backupPath = work.backupPath,
                outputPath = work.outputFile?.absolutePath
            )
        }
    // ================= 对话框层 =================
    if (showSettings && (layoutWide || layoutMedium)) {
        OrangeDialog(pal = pal, title = "设置", onDismiss = { showSettings = false }) {
            Column(verticalArrangement = Arrangement.spacedBy(16.dp)) {
                SegmentedRow(
                    pal, "深浅", listOf("跟随系统", "浅色", "深色"), themeMode,
                    enabled = busy == null
                ) { onThemeMode(it) }
                // 平板设置与手机共用 ThemePicker（预设色块+自定义滑杆）
                ThemePicker(
                    pal, themeId, customHue, customSat,
                    onSelect = onThemeSelect, onCustom = onThemeCustom,
                    onCustomFinished = onThemeCustomFinished,
                    enabled = busy == null
                )
                GlassGhostButton(
                    "导入历史", pal, modifier = Modifier.fillMaxWidth()
                ) {
                    showSettings = false
                    showHistory = true
                }
                GlassGhostButton(
                    "重看开屏引导", pal, modifier = Modifier.fillMaxWidth()
                ) {
                    showSettings = false
                    showOnboarding = true
                }
                GlassGhostButton(
                    "使用说明", pal, modifier = Modifier.fillMaxWidth()
                ) {
                    showSettings = false
                    showInfo("使用说明", usageText())
                }
                GlassGhostButton(
                    "关于", pal, modifier = Modifier.fillMaxWidth()
                ) {
                    showSettings = false
                    showInfo("关于", aboutText())
                }
                // 正式版隐藏调试信息：长按版本号露出
                Text(
                    "地图画导入 v" + BuildConfig.VERSION_NAME +
                        " · 三格式自动识别 · 默认另外导出",
                    color = pal.muted, fontSize = UiSize.Small,
                    modifier = Modifier.combinedClickable(
                        onClick = {},
                        onLongClick = { debugRevealed = !debugRevealed }
                    )
                )
                if (debugRevealed) {
                    Text(
                        "调试信息：版本 " + BuildConfig.VERSION_NAME +
                            " · 导出目录 exports/ · 备份目录 backups/",
                        color = pal.muted, fontSize = UiSize.Small
                    )
                }
            }
        }
    }


    // ---------- 导入历史：复制模板名/套用设置/再分享/删单条/清空 ----------
    if (showHistory) {
        // 文件在不在打开时查一次，不在重组里反复 stat
        val historyFileExists = remember(showHistory, importHistory) {
            importHistory.associate { entry ->
                entry.id to (entry.exportFileName.isNotBlank() &&
                    File(File(ctx.filesDir, "exports"), entry.exportFileName)
                        .isFile)
            }
        }
        OrangeDialog(
            pal = pal, title = "导入历史",
            onDismiss = { showHistory = false },
            dismissLabel = "关闭"
        ) {
            Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
                if (importHistory.isEmpty()) {
                    Text(
                        "还没有导入记录。成功导入一次后，这里会记下" +
                            "模板名、拼图设置和导出文件，最多保留 50 条。",
                        color = pal.muted, fontSize = UiSize.Body
                    )
                } else {
                    Text(
                        "共 ${importHistory.size} 条 · 套用设置只套宽高/" +
                            "画质/适配/边色/背板，不改模板名和画名",
                        color = pal.muted, fontSize = UiSize.Small
                    )
                    importHistory.forEach { entry ->
                        val fileExists = historyFileExists[entry.id] == true
                        Column(
                            Modifier.fillMaxWidth()
                                .clip(MochiRoundedRectangle(16.dp))
                                .background(pal.btnBg)
                                .padding(16.dp),
                            verticalArrangement = Arrangement.spacedBy(4.dp)
                        ) {
                            Text(
                                "${entry.artName.ifBlank { "地图画" }} · " +
                                    "${entry.gridW}×${entry.gridH} 块",
                                color = pal.text, fontSize = UiSize.Body,
                                fontWeight = FontWeight.Bold
                            )
                            Text(
                                SimpleDateFormat(
                                    "yyyy-MM-dd HH:mm", Locale.ROOT
                                ).format(Date(entry.time)) +
                                    " · 原存档 ${entry.saveName.ifBlank { "—" }}",
                                color = pal.muted, fontSize = UiSize.Small
                            )
                            Text(
                                "模板名 ${entry.templateName}",
                                color = pal.accentText,
                                fontSize = UiSize.Small,
                                fontWeight = FontWeight.Bold
                            )
                            Text(
                                autoPresetName(
                                    entry.gridW, entry.gridH,
                                    entry.quantBits, entry.adapt,
                                    entry.borderChoice, entry.backing
                                ) + " · 背板 ${backingLabel(entry.backing)}",
                                color = pal.muted, fontSize = UiSize.Small
                            )
                            Text(
                                "${saveFormatLabel(entry.format)} · " +
                                    entry.exportFileName.ifBlank { "—" } +
                                    " · 增量 ${fmtDelta(entry.deltaBytes)}" +
                                    " · 新建 ${entry.newCount} 复用 " +
                                    "${entry.reusedCount}",
                                color = pal.muted, fontSize = UiSize.Small
                            )
                            if (!fileExists) {
                                Text(
                                    "导出文件不在了，不能再分享" +
                                        "（模板名和设置还能用）",
                                    color = pal.warnText,
                                    fontSize = UiSize.Small,
                                    fontWeight = FontWeight.Bold
                                )
                            }
                            Row(
                                Modifier.fillMaxWidth(),
                                horizontalArrangement =
                                    Arrangement.spacedBy(8.dp)
                            ) {
                                GlassGhostButton(
                                    "复制模板名", pal,
                                    enabled = busy == null,
                                    modifier = Modifier.weight(1f)
                                ) {
                                    copyTemplateName(
                                        entry.templateName, announce = true
                                    )
                                }
                                GlassGhostButton(
                                    "套用设置", pal,
                                    enabled = busy == null,
                                    modifier = Modifier.weight(1f)
                                ) {
                                    applyPuzzleSettings(
                                        entry.gridW, entry.gridH,
                                        entry.quantBits, entry.adapt,
                                        entry.borderChoice, entry.backing
                                    )
                                    showHistory = false
                                    if (!layoutWide && !layoutMedium) {
                                        phoneTab = 2
                                    } else {
                                        showRight = true
                                    }
                                }
                            }
                            Row(
                                Modifier.fillMaxWidth(),
                                horizontalArrangement =
                                    Arrangement.spacedBy(8.dp)
                            ) {
                                GlassGhostButton(
                                    "再分享", pal,
                                    enabled = busy == null && fileExists,
                                    modifier = Modifier.weight(1f)
                                ) {
                                    doShare(
                                        File(
                                            File(ctx.filesDir, "exports"),
                                            entry.exportFileName
                                        ),
                                        historyUsageText(entry),
                                        "地图画「${entry.artName}」" +
                                            " · ${entry.templateName}"
                                    )
                                }
                                GlassGhostButton(
                                    "删除", pal,
                                    enabled = busy == null,
                                    modifier = Modifier.weight(1f)
                                ) {
                                    importHistory = importHistory
                                        .filterNot { it.id == entry.id }
                                    saveImportHistory(ctx, importHistory)
                                }
                            }
                        }
                    }
                    GlassGhostButton(
                        "清空导入历史", pal,
                        enabled = busy == null,
                        modifier = Modifier.fillMaxWidth()
                    ) { confirmKind = "clearHistory" }
                }
            }
        }
    }

    if (showOnboarding) {
        OnboardingOverlay(pal) {
            mapArtPrefs(ctx).edit().putBoolean("onboarding_seen", true).apply()
            showOnboarding = false
        }
    }

    // ---------- 完成对话框：三格式/另外导出vs注入/保存/分享/恢复/复制 ----------
    if (step == 2 && work.result != null) {
        val tpl = work.resultTemplate.ifBlank { work.result?.templateName ?: "" }
        val r = work.result
        val batchSuccesses = batchOutcomes.filter { it.success }
        val batchFailures = batchOutcomes.filter { !it.success }
        val isBatchResult = batchSuccesses.isNotEmpty()
        OrangeDialog(
            pal = pal,
            title = if (work.injected) "已直接注入原存档" else "新存档已生成",
            onDismiss = { if (busy == null) step = 0 },
            dismissLabel = "关闭"
        ) {
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Text(
                    when {
                        work.injected ->
                            "地图画已写回原存档；保存副本和分享仍可分别做"
                        restoredFlag ->
                            "已用备份恢复原存档；新存档文件还在，可保存或分享"
                        else ->
                            "新存档文件已生成，还没保存到你选的位置、" +
                                "也没注入原存档"
                    },
                    color = pal.muted, fontSize = UiSize.Small
                )
                Text(
                    saveFormatLabel(work.outputFormat) + " · " +
                        (if (exportSaved) "已保存副本" else "未保存副本") +
                        " · " + when {
                            work.injected -> "已注入"
                            restoredFlag -> "已恢复"
                            else -> "未注入"
                        } +
                        if (sharedOpened) " · 已打开分享" else "",
                    color = pal.accentText, fontSize = UiSize.Small,
                    fontWeight = FontWeight.Bold
                )
                Column(
                    Modifier.fillMaxWidth()
                        .clip(MochiRoundedRectangle(24.dp))
                        .background(pal.selBg)
                        .padding(horizontal = 16.dp, vertical = 18.dp),
                    horizontalAlignment = Alignment.CenterHorizontally,
                    verticalArrangement = Arrangement.spacedBy(4.dp)
                ) {
                    Text(
                        if (work.injected) "✓ 已直接注入原存档" else "✓ 新存档已生成",
                        fontSize = UiSize.Title,
                        fontWeight = FontWeight.Bold, color = pal.text
                    )
                    if (isBatchResult) {
                        Text(
                            "批量导入结果：成功 ${batchSuccesses.size} · " +
                                "失败 ${batchFailures.size}",
                            fontSize = UiSize.Body,
                            fontWeight = FontWeight.Bold,
                            color = pal.accentText,
                            textAlign = TextAlign.Center
                        )
                        batchOutcomes.forEach { o ->
                            Text(
                                if (o.success) {
                                    "✓ ${o.artName} · ${o.templateName}"
                                } else {
                                    "✗ ${o.artName} · ${o.templateName}：" +
                                        o.reason
                                },
                                fontSize = UiSize.Small,
                                color = if (o.success) {
                                    pal.text
                                } else {
                                    pal.closeRed
                                },
                                textAlign = TextAlign.Center
                            )
                        }
                        if (batchFailures.isNotEmpty()) {
                            Text(
                                "失败项还留在批量队列里，可修正后重试；" +
                                    "成功项已移出队列。",
                                fontSize = UiSize.Small, color = pal.muted,
                                textAlign = TextAlign.Center
                            )
                        }
                    } else {
                        Text("模板名（进游戏填这个）", fontSize = UiSize.Small, color = pal.muted)
                        Text(
                            tpl,
                            fontSize = UiSize.Title,
                            fontWeight = FontWeight.Bold,
                            color = pal.accentText,
                            textAlign = TextAlign.Center
                        )
                    }
                }
                GlassGhostButton(
                    when {
                        copied && isBatchResult -> "已复制全部模板名"
                        copied -> "已复制模板名"
                        isBatchResult -> "复制全部模板名"
                        else -> "复制模板名"
                    }, pal,
                    enabled = busy == null,
                    modifier = Modifier.fillMaxWidth()
                ) {
                    if (isBatchResult) {
                        copyText(
                            "模板名",
                            batchSuccesses.joinToString("\n") {
                                it.templateName
                            }
                        )
                        copied = true
                    } else {
                        copyTemplateName(tpl, announce = false)
                    }
                }
                GlassGhostButton(
                    if (copiedUsage) "已复制使用说明" else "复制使用说明", pal,
                    enabled = busy == null,
                    modifier = Modifier.fillMaxWidth()
                ) {
                    shareUsageText()?.let { usage ->
                        copyText("使用说明", usage)
                        copiedUsage = true
                    }
                }
                InfoRow(
                    pal, "地图画",
                    if (isBatchResult) {
                        "批量 ${batchSuccesses.size} 张 · 每张 " +
                            "${work.resultGridW}×${work.resultGridH} 块"
                    } else {
                        "${work.resultArt} · " +
                            "${work.resultGridW * work.resultGridH} 张" +
                            if (work.resultGridW > 0 && work.resultGridH > 0 &&
                                !(work.resultGridW == 1 && work.resultGridH == 1)
                            ) {
                                "（1-1…${work.resultGridH}-${work.resultGridW}）"
                            } else {
                                ""
                            }
                    }
                )
                InfoRow(pal, "背板", backingLabel(work.resultBacking))
                InfoRow(
                    pal, "体积增量", r?.let {
                        fmtDelta(it.dbDeltaBytes) +
                            if (work.resultEstimate >= 0) {
                                "（预计 ${fmtDelta(work.resultEstimate)}）"
                            } else {
                                ""
                            }
                    } ?: "—"
                )
                if (r != null) {
                    InfoRow(
                        pal, "地图记录",
                        "新建 ${r.newMapCount} 条 · 复用 ${r.reusedMapCount} 条"
                    )
                }
                r?.presetReport?.takeIf { it.isNotBlank() }?.let { report ->
                    InfoRow(pal, "背包预置", report)
                }
                work.outputFile?.name?.takeIf { it.isNotBlank() }?.let {
                    InfoRow(pal, "将生成文件", it)
                }
                InfoRow(pal, "导入格式", saveFormatLabel(work.sourceFormat))
                InfoRow(pal, "用法", "结构方块填模板名加载")
                Text(
                    "导出格式（默认跟随导入格式）",
                    fontWeight = FontWeight.Bold, color = pal.text,
                    fontSize = UiSize.Body
                )
                val artBaseForName = sanitizeArtBase(
                    work.resultArt.ifBlank { tpl.substringAfter(':', "海报1") }
                )
                SaveFormat.entries.forEach { fmtOption ->
                    val sel = work.outputFormat == fmtOption
                    Row(
                        Modifier.fillMaxWidth()
                            .clip(MochiRoundedRectangle(16.dp))
                            .background(if (sel) pal.selBg else pal.btnBg)
                            .semantics {
                                selected = sel
                                contentDescription = saveFormatLabel(fmtOption)
                            }
                            .clickable(
                                role = Role.RadioButton,
                                enabled = busy == null && !pickerOpen && hasOutputFile
                            ) { repackExport(fmtOption) }
                            .heightIn(min = UiSize.ButtonH)
                            .padding(horizontal = 12.dp, vertical = 8.dp),
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        RadioButton(
                            selected = sel,
                            onClick = null,
                            colors = RadioButtonDefaults.colors(
                                selectedColor = pal.accentText,
                                unselectedColor = pal.muted
                            )
                        )
                        Column(Modifier.weight(1f)) {
                            Text(
                                saveFormatLabel(fmtOption),
                                fontWeight = FontWeight.Bold, color = pal.text,
                                fontSize = UiSize.Body
                            )
                            Text(
                                saveFormatDesc(fmtOption) + " · " +
                                    exportFileName(fmtOption, artBaseForName),
                                color = pal.muted, fontSize = UiSize.Small
                            )
                        }
                    }
                }
                Text("写到哪里", fontWeight = FontWeight.Bold, color = pal.text,
                    fontSize = UiSize.Body)
                listOf(false, true).forEach { inject ->
                    val sel = destinationInject == inject
                    Row(
                        Modifier.fillMaxWidth()
                            .clip(MochiRoundedRectangle(16.dp))
                            .background(if (sel) pal.selBg else pal.btnBg)
                            .semantics {
                                selected = sel
                                contentDescription =
                                    if (inject) "直接注入原存档" else "另外导出"
                            }
                            .clickable(role = Role.RadioButton, enabled = busy == null) {
                                destinationInject = inject
                            }
                            .heightIn(min = UiSize.ButtonH)
                            .padding(horizontal = 12.dp, vertical = 8.dp),
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        RadioButton(
                            selected = sel,
                            onClick = null,
                            colors = RadioButtonDefaults.colors(
                                selectedColor = pal.accentText,
                                unselectedColor = pal.muted
                            )
                        )
                        Column(Modifier.weight(1f)) {
                            Text(
                                if (inject) "直接注入原存档" else "另外导出（默认）",
                                fontWeight = FontWeight.Bold, color = pal.text,
                                fontSize = UiSize.Body
                            )
                            Text(
                                if (inject) {
                                    "写回原存档位置，注入前自动备份 .bak，需二次确认"
                                } else {
                                    "原存档不动，另存副本到所选位置"
                                },
                                color = pal.muted, fontSize = UiSize.Small
                            )
                        }
                    }
                }
                Text(
                    "选哪个只是决定大按钮做什么；保存、分享、注入都可以分别做",
                    color = pal.muted, fontSize = UiSize.Small
                )
                if (destinationInject &&
                    work.outputFormat != work.sourceFormat
                ) {
                    Text(
                        "注意：所选格式与导入格式（" +
                            saveFormatLabel(work.sourceFormat) +
                            "）不同，注入后原文件内容格式会随之改变" +
                            "（文件名不变）",
                        color = pal.warnText, fontSize = UiSize.Small,
                        fontWeight = FontWeight.Bold
                    )
                }
                if (work.injected) {
                    Text(
                        "✓ 已直接注入原存档",
                        color = pal.accentText, fontWeight = FontWeight.Bold,
                        fontSize = UiSize.Body
                    )
                }
                work.backupPath?.takeIf { File(it).isFile }?.let { bakPath ->
                    Text(
                        "上次备份：${shortPath(bakPath)}（保留最近一份 .bak）",
                        color = pal.muted, fontSize = UiSize.Small
                    )
                    GlassGhostButton(
                        "恢复备份（.bak）", pal,
                        enabled = busy == null && !pickerOpen,
                        modifier = Modifier.fillMaxWidth()
                    ) { requestRestore() }
                }
                Column(
                    Modifier.fillMaxWidth()
                        .clip(MochiRoundedRectangle(24.dp))
                        .background(pal.warnBg)
                        .padding(16.dp),
                    verticalArrangement = Arrangement.spacedBy(4.dp)
                ) {
                    Text(
                        "⚠ 先在空地试加载确认朝向，再正式放。",
                        color = pal.warnText, fontWeight = FontWeight.Bold,
                        fontSize = UiSize.Body
                    )
                    Text(
                        "生成位置错了会覆盖那里的方块，游戏里没有撤销；" +
                            "结构方块需要创造 / OP 才能拿。",
                        color = pal.warnText, fontSize = UiSize.Body
                    )
                }
                GlassPrimaryButton(
                    if (destinationInject) "直接注入原存档…" else "保存副本",
                    enabled = busy == null && !pickerOpen && hasOutputFile,
                    modifier = Modifier.fillMaxWidth()
                ) {
                    if (destinationInject) requestInject() else doSave()
                }
                Row(
                    Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.spacedBy(8.dp)
                ) {
                    GlassGhostButton(
                        "分享副本", pal,
                        enabled = busy == null && hasOutputFile,
                        modifier = Modifier.weight(1f)
                    ) { doShare() }
                    GlassGhostButton(
                        "再导入一张（自动换新模板名）", pal,
                        enabled = busy == null,
                        modifier = Modifier.weight(1f)
                    ) {
                        bumpNamesForReimport()
                        step = 0
                    }
                }
                Text(
                    "另外导出默认名：" + (work.outputFile?.name ?: "—") +
                        "；直接注入会先备份原文件为 .bak，失败自动恢复",
                    color = pal.muted, fontSize = UiSize.Small
                )
            }
        }
    }

    // ---------- 二次确认：退出/重置/清空 ----------
    confirmKind?.let { kind ->
        OrangeDialog(
            pal = pal,
            title = when (kind) {
                "exit" -> "退出地图画导入？"
                "reset" -> "重置设置？"
                "clearHistory" -> "清空导入历史？"
                else -> "清空已选？"
            },
            onDismiss = { confirmKind = null },
            confirmLabel = when (kind) {
                "exit" -> "退出"
                "reset" -> "重置"
                else -> "清空"
            },
            onConfirm = {
                confirmKind = null
                when (kind) {
                    // 退出清任务：不留后台/最近任务，无服务无唤醒锁
                    "exit" -> activity?.finishAndRemoveTask()
                    "reset" -> resetSettings()
                    "clearHistory" -> {
                        importHistory = emptyList()
                        saveImportHistory(ctx, importHistory)
                    }
                    else -> clearSelections()
                }
            }
        ) {
            Text(
                when (kind) {
                    "exit" -> "退出后已选的存档和图片不会保留，下次打开要重新选；" +
                        "拼图设置（宽高/画质/适配/背板/命名/背包预置）、" +
                        "主题和上次打开的文件夹位置会保留，" +
                        "已生成的导出文件也保留。"
                    "reset" -> "宽高（有图按图片比例、无图 4×4）、画质、适配、" +
                        "背板、命名和背包预置恢复默认，" +
                        "已选的存档和图片不动；拼图预设收藏和" +
                        "导入历史保留不删。"
                    "clearHistory" -> "清空全部导入历史记录？" +
                        "已生成的导出文件本身不会被删除。"
                    else -> "清空已选：已选的存档副本和图片都会清掉" +
                        "（原存档不动），导入结果也一并清除，需要重新选择；" +
                        "已生成的导出文件保留。" +
                        if (work.injected) {
                            "\n\n注意：地图画已直接注入原存档，清空已选" +
                                "不会恢复原存档；想恢复先点「恢复备份」" +
                                "再清空。"
                        } else {
                            ""
                        }
                },
                color = pal.text, fontSize = UiSize.Body
            )
        }
    }

    if (showInjectConfirm) {
        val targetLabel = shortPath(work.savePath).ifBlank { work.saveName }
        val backupLabel = if (work.saveUri != null) {
            "应用文件区 backups/${sanitizeArtBase(work.saveName)}.bak" +
                "（系统选择器单文件授权建不了同目录备份）"
        } else {
            "${work.saveName}.bak（与原存档同目录）"
        }
        OrangeDialog(
            pal = pal, title = "直接注入原存档？",
            onDismiss = { showInjectConfirm = false },
            confirmLabel = "直接注入",
            onConfirm = {
                showInjectConfirm = false
                doInject()
            }
        ) {
            Text(
                "将把地图画写回原存档「$targetLabel」" +
                    "（${saveFormatLabel(work.outputFormat)}），原文件会被替换。\n\n" +
                    "注入前自动备份到 $backupLabel；先写临时文件全量校验" +
                    "（zip/db/level.dat）再原子替换，失败自动恢复备份。" +
                    if (work.backupPath?.let { File(it).isFile } == true) {
                        "\n\n注意：已有上次备份 " +
                            shortPath(work.backupPath) +
                            "，注入会用当前原文件替换这份备份。"
                    } else {
                        ""
                    } +
                    if (work.outputFormat != work.sourceFormat) {
                        "\n\n注意：所选格式与导入格式（" +
                            saveFormatLabel(work.sourceFormat) +
                            "）不同，注入后原文件内容格式会随之改变（文件名不变）。"
                    } else {
                        ""
                    },
                color = pal.text, fontSize = UiSize.Body
            )
        }
    }

    if (showRestoreConfirm) {
        OrangeDialog(
            pal = pal, title = "恢复备份？",
            onDismiss = { showRestoreConfirm = false },
            confirmLabel = "恢复备份",
            onConfirm = {
                showRestoreConfirm = false
                doRestore()
            }
        ) {
            Text(
                "将用备份 ${shortPath(work.backupPath)} 覆盖原存档" +
                    "「${work.saveName}」，原存档当前内容会被备份内容" +
                    "替换，注入的地图画会随之消失。" +
                    "备份 .bak 本身保留，可再次恢复。",
                color = pal.text, fontSize = UiSize.Body
            )
        }
    }

    // ---------- 来源选择（上次用的排前 + 主按钮） ----------
    if (showSaveSource) {
        OrangeDialog(
            pal = pal, title = "打开存档",
            onDismiss = { showSaveSource = false }
        ) {
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                val options = if (savePickerPref == 2) listOf(2, 1) else listOf(1, 2)
                options.forEach { pref ->
                    val isSystem = pref == 2
                    val label = (if (isSystem) "系统文件选择器" else "本应用文件对话框") +
                        if (savePickerPref == pref) " · 上次用的" else ""
                    if (savePickerPref == pref) {
                        GlassPrimaryButton(label, modifier = Modifier.fillMaxWidth()) {
                            showSaveSource = false
                            if (isSystem) openSaveSystem() else openSaveInApp()
                        }
                    } else {
                        GlassGhostButton(label, pal, modifier = Modifier.fillMaxWidth()) {
                            showSaveSource = false
                            if (isSystem) openSaveSystem() else openSaveInApp()
                        }
                    }
                }
                Text(
                    "网易加密 zip / 解密 zip / .mcworld 都能选，三格式" +
                        "自动识别、加密自动解密；系统选择器免所有文件" +
                        "访问，直接注入靠选文件时拿到的写回授权。",
                    color = pal.muted, fontSize = UiSize.Small
                )
            }
        }
    }
    if (showImageSource) {
        OrangeDialog(
            pal = pal, title = "选择图片",
            onDismiss = { showImageSource = false }
        ) {
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                val options = if (imagePickerPref == 2) listOf(2, 1) else listOf(1, 2)
                options.forEach { pref ->
                    val isSystem = pref == 2
                    val label = (if (isSystem) {
                        "系统图片选择器（相册）"
                    } else {
                        "本应用文件对话框"
                    }) + if (imagePickerPref == pref) " · 上次用的" else ""
                    if (imagePickerPref == pref) {
                        GlassPrimaryButton(label, modifier = Modifier.fillMaxWidth()) {
                            showImageSource = false
                            if (isSystem) openImageSystem() else openImageInApp()
                        }
                    } else {
                        GlassGhostButton(label, pal, modifier = Modifier.fillMaxWidth()) {
                            showImageSource = false
                            if (isSystem) openImageSystem() else openImageInApp()
                        }
                    }
                }
                Text(
                    "系统选择器免授权、直接从相册选；" +
                        "本应用对话框可浏览任意文件夹里的图片。",
                    color = pal.muted, fontSize = UiSize.Small
                )
                HLine(pal)
                GlassGhostButton(
                    "添加多张图片（批量队列）", pal,
                    enabled = busy == null && !pickerOpen,
                    modifier = Modifier.fillMaxWidth()
                ) {
                    showImageSource = false
                    openBatchSource()
                }
                Text(
                    "多选最多 $BATCH_QUEUE_MAX 张进批量队列，" +
                        "共用同一套拼图设置逐张导入、只打包一次；" +
                        "当前队列 ${batchQueue.size} 张。",
                    color = pal.muted, fontSize = UiSize.Small
                )
            }
        }
    }
    if (showBatchSource) {
        OrangeDialog(
            pal = pal, title = "添加多张图片",
            onDismiss = { showBatchSource = false }
        ) {
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                GlassPrimaryButton(
                    "系统相册多选", modifier = Modifier.fillMaxWidth()
                ) {
                    showBatchSource = false
                    openBatchImagesSystem()
                }
                GlassGhostButton(
                    "系统文件多选", pal,
                    modifier = Modifier.fillMaxWidth()
                ) {
                    showBatchSource = false
                    openBatchFilesSystem()
                }
                Text(
                    "选中的图片拷贝进批量队列（当前 ${batchQueue.size}/" +
                        "$BATCH_QUEUE_MAX 张），队列上限 $BATCH_QUEUE_MAX 张，" +
                        "超出的不会添加并会明说。添加后到属性页" +
                        "「批量队列」查看、删除和批量导入。",
                    color = pal.muted, fontSize = UiSize.Small
                )
            }
        }
    }

    infoTitle?.let { title ->
        OrangeDialog(
            pal = pal, title = title,
            onDismiss = { infoTitle = null },
            confirmLabel = "知道了",
            onConfirm = { infoTitle = null },
            dismissLabel = null
        ) { Text(infoBody, color = pal.text, fontSize = UiSize.Body) }
    }

    // 对话框单队列：忙碌最高、错误次之、通知最后，不叠盖
    if (busy != null) {
        val msg = busy!!
        OrangeDialog(
            pal = pal, title = "处理中",
            onDismiss = {}, // 点外/返回不可关
            confirmLabel = if (busyCanCancel) {
                if (cancelRequested) "正在取消…" else "取消"
            } else {
                null
            },
            onConfirm = if (busyCanCancel) {
                {
                    cancelled.set(true)
                    cancelRequested = true
                    busy = "正在取消…"
                }
            } else {
                null
            },
            confirmEnabled = !cancelRequested,
            dismissLabel = null
        ) {
            Column(verticalArrangement = Arrangement.spacedBy(16.dp)) {
                MochiProgressBar(Modifier.fillMaxWidth(), color = pal.accentText)
                Text(msg, color = pal.text, fontSize = UiSize.Body)
            }
        }
    } else if (error != null) {
        val msg = error!!
        OrangeDialog(
            pal = pal, title = "出问题了",
            onDismiss = { error = null },
            confirmLabel = "知道了",
            onConfirm = { error = null },
            dismissLabel = null
        ) { Text(msg, color = pal.text, fontSize = UiSize.Body) }
    } else if (notice != null) {
        val msg = notice!!
        OrangeDialog(
            pal = pal, title = "完成",
            onDismiss = { notice = null },
            confirmLabel = "知道了",
            onConfirm = { notice = null },
            dismissLabel = null
        ) { Text(msg, color = pal.text, fontSize = UiSize.Body) }
    }
            }
        )
        } // key(themeRevision, dark)
    }
}

private fun usageText(): String =
    "1）打开存档：网易加密 zip / 解密 zip / .mcworld 都能选，" +
        "自动识别格式、加密的自动解密（本应用对话框需" +
        "「所有文件访问」浏览内部存储，系统选择器免授权）。" +
        "导入只写副本，原存档默认不动。\n" +
        "2）选择图片：在属性页/右栏调宽高（块）、画质、适配、背板，" +
        "预览像素与游戏内一致。也可以点「添加多张图片」多选最多 " +
        "20 张进批量队列，共用同一套设置逐张导入、只打包一次，" +
        "每张画名取文件名、模板 mapart:画名。\n" +
        "3）起名字：模板名带命名空间（如 mapart:海报1），" +
        "撞名会提示换名；地图画每张自动编号（行-列）。" +
        "属性页/右栏可开「背包预置方块」（可选），导入时把结构方块等" +
        "隐藏方块放进背包指定格（替换该格原物品），" +
        "进游戏拿出放下即可加载。\n" +
        "4）导入生成：完成页选导出格式（网易加密 / 解密 zip /" +
        " .mcworld，默认跟随导入格式，文件名如" +
        "「海报1-地图画-加密.zip」），默认另外导出保存副本；" +
        "也可显式选直接注入写回原存档（二次确认、注入前" +
        "自动 .bak 备份、失败自动恢复）。\n" +
        "5）进游戏用结构方块填模板名加载整面墙。" +
        "先在空地试加载确认朝向再正式放——生成位置错了会" +
        "覆盖那里的方块，游戏里没有撤销；" +
        "结构方块需要创造 / OP 才能拿。\n" +
        "6）平板外接键盘：Ctrl+O 打开存档、" +
        "Ctrl+S 保存副本、Ctrl+R 旋转、" +
        "Ctrl+Enter 导入生成；鼠标悬停有高亮。"

private fun aboutText(): String =
    "地图画导入 v" + BuildConfig.VERSION_NAME + "\n\n" +
        "把图片拼成地图画墙，写入 Minecraft 存档副本" +
        "（网易加密 / 解密 zip / .mcworld 自动识别），" +
        "生成结构模板，进游戏用结构方块一次加载整面墙。\n\n" +
        "默认另外导出、原存档不修改；直接注入带 .bak 备份；" +
        "相同画面地图块自动去重。"
