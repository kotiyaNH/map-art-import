package ci.kz.kotiya.mapart

import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.net.Uri
import android.os.Environment
import android.provider.Settings
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.safeContent
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.ScrollState
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.RectangleShape
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.window.Popup
import androidx.compose.ui.window.PopupProperties
import java.io.File
import java.text.Collator
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.currentCoroutineContext
import androidx.activity.ComponentActivity
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import kotlinx.coroutines.delay
import kotlinx.coroutines.withContext
import ui.feice.mochi.basic.MochiProgressBar
import ui.feice.mochi.basic.MochiTextField
import ui.feice.mochi.shape.MochiCapsule
import ui.feice.mochi.shape.MochiRoundedRectangle

/**
 * 自研文件浏览器（不走 SAF / 系统选择器）：打开存档 / 选择图片 / 保存副本
 * 三模式共用。面包屑地址栏、搜索、左侧快速访问（最近目录 + 固定项）、
 * 详细信息列表（列头排序、图片缩略图）、文件名框 + 类型下拉（自研菜单）。
 * 依赖「所有文件访问」权限浏览内部存储；未授权时只浏览应用文件区，
 * 对话框内先说清授权原因并给系统选择器免授权替代，不自动跳设置。
 * 本批不加删除功能。
 * 最小化时整棵状态保留（目录/搜索/选中/排序/类型/最大化）只是不画，
 * 由调用方工具栏/状态栏恢复；遮罩点按不关，用 ✕/取消/返回键关。
 */

internal enum class FileDialogMode { OPEN_SAVE, OPEN_IMAGE, SAVE_COPY }

internal data class FileDialogRequest(
    val mode: FileDialogMode,
    val initialDir: String,
    val defaultName: String = ""
)

internal fun mapArtPrefs(ctx: Context) =
    ctx.getSharedPreferences("mapart_prefs", Context.MODE_PRIVATE)

private fun fbDirPrefKey(mode: FileDialogMode): String = when (mode) {
    FileDialogMode.OPEN_SAVE -> "dir_open_save"
    FileDialogMode.OPEN_IMAGE -> "dir_open_image"
    FileDialogMode.SAVE_COPY -> "dir_save_copy"
}

internal fun appFilesDir(ctx: Context): File =
    ctx.getExternalFilesDir(null) ?: ctx.filesDir

/** 上次目录（分模式记）；失效时退下载目录，再退内部存储根，最后应用文件区。 */
internal fun lastDirFor(ctx: Context, mode: FileDialogMode): File {
    val saved = mapArtPrefs(ctx).getString(fbDirPrefKey(mode), null)
    if (!saved.isNullOrBlank()) {
        val f = File(saved)
        if (f.isDirectory) return f
    }
    @Suppress("DEPRECATION")
    val download = Environment.getExternalStoragePublicDirectory(
        Environment.DIRECTORY_DOWNLOADS)
    if (download != null && download.isDirectory) return download
    val root = Environment.getExternalStorageDirectory()
    if (root != null && root.isDirectory) return root
    return appFilesDir(ctx)
}

/** 浏览到哪记到哪（取消/最小化也保留位置，下次打开回到这里）。 */
internal fun rememberLastDir(ctx: Context, mode: FileDialogMode, dir: File) {
    mapArtPrefs(ctx).edit().putString(fbDirPrefKey(mode), dir.absolutePath).apply()
}

/** 最近目录（快速访问）：只在真正打开/保存成功时记，去重，最多 6 个。 */
internal fun addRecentDir(ctx: Context, dir: File) {
    val prefs = mapArtPrefs(ctx)
    val old = prefs.getString("recent_dirs", "") ?: ""
    val list = (listOf(dir.absolutePath) +
        old.split("\n").filter { it.isNotBlank() }).distinct().take(6)
    prefs.edit().putString("recent_dirs", list.joinToString("\n")).apply()
}

internal fun recentDirs(ctx: Context): List<File> {
    val raw = mapArtPrefs(ctx).getString("recent_dirs", "") ?: ""
    return raw.split("\n").filter { it.isNotBlank() }
        .map { File(it) }.filter { it.isDirectory }
        .distinctBy { it.absolutePath }.take(6)
}

/** 是否已有浏览整个内部存储的权限（minSdk 31：所有文件访问）。 */
internal fun hasAllFilesAccess(ctx: Context): Boolean =
    Environment.isExternalStorageManager()

/** 跳系统授权页，三级兜底：应用专属页 → 全局页 → 应用详情页。 */
private fun fbOpenAllFilesSettings(ctx: Context) {
    try {
        // 显式 intent.xxx 赋值，不用 apply，防同名遮蔽类问题
        val intent = Intent(Settings.ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION)
        intent.data = Uri.parse("package:" + ctx.packageName)
        ctx.startActivity(intent)
        return
    } catch (e: Exception) {
        // 个别 ROM 不认这个 action，退到全局页再退应用详情
    }
    try {
        ctx.startActivity(
            Intent(Settings.ACTION_MANAGE_ALL_FILES_ACCESS_PERMISSION))
        return
    } catch (e: Exception) {
        // 继续兜底
    }
    try {
        val intent = Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS)
        intent.data = Uri.parse("package:" + ctx.packageName)
        ctx.startActivity(intent)
    } catch (e: Exception) {
        // 连设置都打不开时保持对话框内提示条，用户可手动去系统设置
    }
}

private data class FbFileEntry(
    val file: File,
    val name: String,
    val isDir: Boolean,
    val size: Long,
    val modified: Long,
    val typeLabel: String
)

private enum class FbSortKey { NAME, DATE, SIZE }

private fun fbExtOf(name: String): String =
    name.substringAfterLast('.', "").lowercase(Locale.ROOT)

private fun fbTypeLabelOf(file: File, isDir: Boolean): String {
    if (isDir) return "文件夹"
    return when (fbExtOf(file.name)) {
        "zip" -> "ZIP 压缩文件"
        "mcworld" -> "MCWORLD 文件"
        "png" -> "PNG 图片"
        "jpg", "jpeg" -> "JPG 图片"
        "webp" -> "WEBP 图片"
        "bmp" -> "BMP 图片"
        "gif" -> "GIF 图片"
        "heic", "heif" -> "HEIC 图片"
        "avif" -> "AVIF 图片"
        "" -> "文件"
        else -> fbExtOf(file.name).uppercase(Locale.ROOT) + " 文件"
    }
}

private fun fbFmtBytes(n: Long): String = fmtBytes(n)

/** 自然序比较：数字段按数值比（海报2 < 海报10），文字段用中文 Collator（拼音序）。 */
private fun fbNaturalCompare(a: String, b: String, collator: Collator): Int {
    var i = 0
    var j = 0
    while (i < a.length && j < b.length) {
        val ca = a[i]
        val cb = b[j]
        if (ca.isDigit() && cb.isDigit()) {
            var i2 = i
            while (i2 < a.length && a[i2].isDigit()) i2++
            var j2 = j
            while (j2 < b.length && b[j2].isDigit()) j2++
            val na = a.substring(i, i2).trimStart('0')
            val nb = b.substring(j, j2).trimStart('0')
            if (na.length != nb.length) return na.length - nb.length
            val cmp = na.compareTo(nb)
            if (cmp != 0) return cmp
            i = i2
            j = j2
        } else {
            // 整段非数字交给 Collator（中文按拼音序）
            var i2 = i
            while (i2 < a.length && !a[i2].isDigit()) i2++
            var j2 = j
            while (j2 < b.length && !b[j2].isDigit()) j2++
            val cmp = collator.compare(a.substring(i, i2), b.substring(j, j2))
            if (cmp != 0) return cmp
            i = i2
            j = j2
        }
    }
    return (a.length - i) - (b.length - j)
}

/** 图片缩略图：只解码小图（约 96–128px），后台调用，失败返回 null 显示占位。 */
private fun fbDecodeThumbnail(file: File): Bitmap? {
    return try {
        val bounds = BitmapFactory.Options()
        bounds.inJustDecodeBounds = true
        BitmapFactory.decodeFile(file.absolutePath, bounds)
        if (bounds.outWidth <= 0 || bounds.outHeight <= 0) return null
        var sample = 1
        while (maxOf(bounds.outWidth, bounds.outHeight) / sample > 128) {
            sample *= 2
        }
        val opts = BitmapFactory.Options()
        opts.inSampleSize = sample
        BitmapFactory.decodeFile(file.absolutePath, opts)
    } catch (e: Exception) {
        null
    } catch (e: OutOfMemoryError) {
        null
    }
}

private val FB_SAVE_EXTS = setOf("zip", "mcworld")
// HEIC/HEIF/AVIF 能否解码看系统版本（BitmapFactory 平台解码器），
// 解不了时解码处给人话报错；先放行扩展名才有机会打开
private val FB_IMAGE_EXTS = setOf(
    "png", "jpg", "jpeg", "webp", "bmp", "gif", "heic", "heif", "avif")

private fun fbSamePath(a: File, b: File): Boolean = try {
    a.canonicalPath == b.canonicalPath
} catch (e: Exception) {
    a.absolutePath == b.absolutePath
}

/** 面包屑：此设备 › 内部存储/应用文件 › …（应用文件区单独标，先判它面包屑才短）。 */
private fun fbBreadcrumbs(ctx: Context, dir: File): List<Pair<String, File>> {
    val extRoot = Environment.getExternalStorageDirectory()
    val appDir = appFilesDir(ctx)
    fun segmentsUnder(base: File, label: String): List<Pair<String, File>>? {
        val basePath = try {
            base.canonicalPath
        } catch (e: Exception) {
            base.absolutePath
        }
        val dirPath = try {
            dir.canonicalPath
        } catch (e: Exception) {
            dir.absolutePath
        }
        if (dirPath != basePath &&
            !dirPath.startsWith(basePath + File.separator)
        ) {
            return null
        }
        val result = mutableListOf("此设备" to base, label to base)
        if (dirPath.length > basePath.length) {
            var cur = base
            dirPath.removePrefix(basePath)
                .split(File.separator)
                .filter { it.isNotBlank() }
                .forEach { seg ->
                    cur = File(cur, seg)
                    result.add(seg to cur)
                }
        }
        return result
    }
    segmentsUnder(appDir, "应用文件")?.let { return it }
    if (extRoot != null) {
        segmentsUnder(extRoot, "内部存储")?.let { return it }
    }
    // 其他位置（/data 等）：按绝对路径逐级
    val result = mutableListOf<Pair<String, File>>()
    val parts = dir.absolutePath.split(File.separator)
        .filter { it.isNotBlank() }
    var cur = File(File.separator)
    result.add("此设备" to cur)
    parts.forEach { seg ->
        cur = File(cur, seg)
        result.add(seg to cur)
    }
    return result
}

@Composable
internal fun MapArtFileDialog(
    request: FileDialogRequest,
    pal: OrangePalette,
    minimized: Boolean,
    onMinimize: () -> Unit,
    onClose: () -> Unit,
    onConfirm: (File) -> Unit,
    originalSavePath: String?,
    originalSaveName: String,
    originalSaveSize: Long,
    backupPath: String? = null,
    outputPath: String? = null
) {
    val ctx = LocalContext.current
    val mode = request.mode
    val title = when (mode) {
        FileDialogMode.OPEN_SAVE -> "打开存档"
        FileDialogMode.OPEN_IMAGE -> "选择图片"
        FileDialogMode.SAVE_COPY -> "保存副本"
    }
    val confirmLabel = if (mode == FileDialogMode.SAVE_COPY) "保存" else "打开"
    // 类型下拉：第二项恒为所有文件；null 表示不过滤
    val typeOptions: List<Pair<String, Set<String>?>> = when (mode) {
        FileDialogMode.OPEN_SAVE -> listOf(
            "存档文件" to FB_SAVE_EXTS,
            "所有文件" to null
        )
        FileDialogMode.OPEN_IMAGE -> listOf(
            "图片" to FB_IMAGE_EXTS,
            "所有文件" to null
        )
        FileDialogMode.SAVE_COPY -> listOf(
            "存档文件" to FB_SAVE_EXTS,
            "所有文件" to null
        )
    }

    var currentDir by remember(mode) {
        mutableStateOf(
            // 未授权时先落在应用文件区（能正常浏览），不一打开就报错空白；
            // 授权后可从左侧导航去下载/内部存储
            if (!hasAllFilesAccess(ctx)) {
                val initial = File(request.initialDir)
                val appDir = appFilesDir(ctx)
                // 前缀判断带分隔符：防 .../files2 被误认成 .../files 里面
                val appPath = appDir.absolutePath
                if (initial.isDirectory &&
                    (initial.absolutePath == appPath ||
                        initial.absolutePath.startsWith(appPath + File.separator))) {
                    initial
                } else {
                    appDir
                }
            } else {
                File(request.initialDir).takeIf { it.isDirectory }
                    ?: lastDirFor(ctx, mode)
            }
        )
    }
    var search by remember(mode) { mutableStateOf("") }
    var fileName by remember(mode) { mutableStateOf(request.defaultName) }
    var selectedPath by remember(mode) { mutableStateOf<String?>(null) }
    var sortKey by remember(mode) { mutableStateOf(FbSortKey.NAME) }
    var sortAsc by remember(mode) { mutableStateOf(true) }
    var typeIndex by remember(mode) { mutableIntStateOf(0) }
    var maximized by remember(mode) { mutableStateOf(false) }
    var entries by remember(mode) { mutableStateOf<List<FbFileEntry>>(emptyList()) }
    var loading by remember(mode) { mutableStateOf(true) }
    var loadError by remember(mode) { mutableStateOf<String?>(null) }
    var inlineError by remember(mode) { mutableStateOf<String?>(null) }
    var overwriteTarget by remember(mode) { mutableStateOf<File?>(null) }
    var reloadTick by remember(mode) { mutableIntStateOf(0) }
    var permissionGranted by remember(mode) {
        mutableStateOf(hasAllFilesAccess(ctx))
    }
    var typeMenuOpen by remember(mode) { mutableStateOf(false) }
    var lastTapPath by remember(mode) { mutableStateOf<String?>(null) }
    var lastTapAt by remember(mode) { mutableLongStateOf(0L) }
    val thumbCache = remember(mode) {
        LinkedHashMap<String, Bitmap?>(16, 0.75f, true)
    }
    // 最小化期间完成页改了导出格式，恢复时 defaultName 变了：
    // 没改过文件名就整名换新；改过只换扩展名，防旧扩展名存错格式
    var lastDefaultName by remember(mode) { mutableStateOf(request.defaultName) }
    LaunchedEffect(request.defaultName) {
        val newDefault = request.defaultName
        if (mode == FileDialogMode.SAVE_COPY && newDefault != lastDefaultName) {
            val oldDefault = lastDefaultName
            val newExt = newDefault.substringAfterLast('.', "")
                .lowercase(Locale.ROOT)
            fileName = when {
                fileName.isBlank() || fileName == oldDefault -> newDefault
                newExt in FB_SAVE_EXTS &&
                    fileName.substringAfterLast('.', "")
                        .lowercase(Locale.ROOT) in FB_SAVE_EXTS &&
                    fileName.substringAfterLast('.', "")
                        .lowercase(Locale.ROOT) != newExt ->
                    fileName.substringBeforeLast('.') + "." + newExt
                else -> fileName
            }
        }
        lastDefaultName = newDefault
    }
    // 列表滚动状态 saveable，换目录回顶（7）
    val listState = rememberSaveable(saver = LazyListState.Saver) {
        LazyListState()
    }
    LaunchedEffect(currentDir) { listState.scrollToItem(0) }
    val navScroll = rememberSaveable(saver = ScrollState.Saver) {
        ScrollState(0)
    }

    // 授权状态在回到前台（onResume）时查一次，不轮询；
    // 首次打开不自动跳设置，先在对话框内说清原因（见提示条）
    androidx.compose.runtime.DisposableEffect(mode) {
        val activity = ctx as? ComponentActivity
        val observer = LifecycleEventObserver { _, event ->
            if (event == Lifecycle.Event.ON_RESUME) {
                val now = hasAllFilesAccess(ctx)
                if (now != permissionGranted) {
                    permissionGranted = now
                    reloadTick++
                }
            }
        }
        activity?.lifecycle?.addObserver(observer)
        onDispose { activity?.lifecycle?.removeObserver(observer) }
    }
    // 列目录（IO 线程）：搜索/类型/排序变化都重列；大目录不卡 UI。
    // 120ms 防抖：搜索连打时旧请求被真取消（每扫 500 个查活）。
    LaunchedEffect(currentDir, search, typeIndex, sortKey, sortAsc, reloadTick) {
        loading = true
        loadError = null
        delay(120)
        try {
            val dir = currentDir
            val query = search.trim().lowercase(Locale.ROOT)
            val exts = typeOptions.getOrNull(typeIndex)?.second
            val sk = sortKey
            val asc = sortAsc
            val listJob = currentCoroutineContext()[Job]
            val result = withContext(Dispatchers.IO) {
                val children = dir.listFiles()
                    ?: throw IllegalStateException("no-permission")
                val collator = Collator.getInstance(Locale.CHINA)
                var scanned = 0
                val mapped = children.mapNotNull { f ->
                    if (++scanned % 500 == 0 && listJob?.isActive != true) {
                        throw CancellationException("listing superseded")
                    }
                    val isDir = f.isDirectory
                    if (!isDir && exts != null && fbExtOf(f.name) !in exts) {
                        return@mapNotNull null
                    }
                    if (query.isNotEmpty() &&
                        !f.name.lowercase(Locale.ROOT).contains(query)
                    ) {
                        return@mapNotNull null
                    }
                    FbFileEntry(
                        file = f, name = f.name, isDir = isDir,
                        size = if (isDir) 0L else f.length(),
                        modified = f.lastModified(),
                        typeLabel = fbTypeLabelOf(f, isDir)
                    )
                }
                val comparator = Comparator<FbFileEntry> { x, y ->
                    // 文件夹恒在前，组内再按列排序
                    if (x.isDir != y.isDir) {
                        if (x.isDir) -1 else 1
                    } else {
                        val c = when (sk) {
                            FbSortKey.NAME ->
                                fbNaturalCompare(x.name, y.name, collator)
                            FbSortKey.DATE -> x.modified.compareTo(y.modified)
                            FbSortKey.SIZE -> x.size.compareTo(y.size)
                        }
                        if (asc) c else -c
                    }
                }
                mapped.sortedWith(comparator)
            }
            entries = result
            // 搜索/类型变化后选中项不可见就清掉，不留幽灵选中
            val sel = selectedPath
            if (sel != null && result.none { it.file.absolutePath == sel }) {
                selectedPath = null
                if (mode != FileDialogMode.SAVE_COPY) fileName = ""
            }
            loading = false
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            entries = emptyList()
            loading = false
            loadError = if (permissionGranted) {
                "这个文件夹打不开（可能已被删除或无权限），换一个位置试试"
            } else {
                "还没有所有文件访问权限，只能浏览应用文件区；授权后可浏览整个内部存储"
            }
        }
    }

    fun navigate(dir: File) {
        if (!dir.isDirectory) {
            inlineError = "「${dir.name}」不存在或打不开（可能需要先授权所有文件访问）"
            return
        }
        currentDir = dir
        selectedPath = null
        // 打开模式换目录必须清文件名框：不然框里留着上个目录点选的
        // 名字，在新目录点「打开」会开错同名文件（或报找不到）。
        // 保存模式保留默认名，换目录保存不用重打。
        if (mode != FileDialogMode.SAVE_COPY) fileName = ""
        lastTapPath = null
        search = ""
        inlineError = null
        typeMenuOpen = false
        rememberLastDir(ctx, mode, dir)
    }

    fun finish(target: File) {
        val parent = target.parentFile
        if (parent != null) {
            rememberLastDir(ctx, mode, parent)
            addRecentDir(ctx, parent)
        }
        onConfirm(target)
    }

    fun tryConfirm() {
        inlineError = null
        val typed = fileName.trim()
        if (mode == FileDialogMode.SAVE_COPY) {
            if (typed.isBlank()) {
                inlineError = "先填文件名"
                return
            }
            if (typed.contains('/') || typed.contains('\\')) {
                inlineError = "文件名里不能带路径分隔符，换个名字"
                return
            }
            // 非法字符提前拦：等写文件时才失败太晚，报错还看不懂
            if (typed.any { it in "*?<>|:\"" }) {
                inlineError = "文件名里不能有 * ? < > | : \"，换个名字"
                return
            }
            if (typed.any { it.isISOControl() }) {
                inlineError = "文件名里有不能用的字符，换个名字"
                return
            }
            if (!currentDir.canWrite()) {
                inlineError = "这个文件夹写不进去（只读或无权限），换个位置保存"
                return
            }
            // 后缀规则：无扩展名补默认名的扩展名（.mcworld 导出不被
            // 补成 .zip），尾点补扩展名，有扩展名原样（不乱加、不改名）
            val defaultExt = request.defaultName
                .substringAfterLast('.', "zip").lowercase(Locale.ROOT)
                .takeIf { it == "zip" || it == "mcworld" } ?: "zip"
            val typedExt = typed.substringAfterLast('.', "")
                .lowercase(Locale.ROOT)
            if (typed.contains('.') && typedExt.isNotEmpty() &&
                typedExt !in FB_SAVE_EXTS
            ) {
                // 非 zip/mcworld 后缀：提示并改回当前格式扩展名
                fileName = typed.substringBeforeLast('.') + "." + defaultExt
                inlineError = "后缀只能是 .zip 或 .mcworld，已改回 " +
                    ".$defaultExt，确认名字后再点保存"
                return
            }
            if (typedExt in FB_SAVE_EXTS && typedExt != defaultExt) {
                // zip↔mcworld 互改阻止：只改后缀不改内容格式
                fileName = typed.substringBeforeLast('.') + "." + defaultExt
                inlineError = "改后缀不会改变内容格式（当前是 " +
                    ".$defaultExt），已改回，确认后再点保存"
                return
            }
            val name = when {
                !typed.contains('.') -> "$typed.$defaultExt"
                typed.endsWith(".") -> typed + defaultExt
                else -> typed
            }
            // 文件名按字节算上限（中文 3 字节/字）：超长保存时才失败太晚
            if (name.toByteArray(Charsets.UTF_8).size > 240) {
                inlineError = "文件名太长了，缩短一点再保存"
                return
            }
            val target = File(currentDir, name)
            // 防覆盖原存档：真实路径相同直接拦截（对话框不关，换名继续）
            val orig = originalSavePath
            if (orig != null) {
                val same = try {
                    target.canonicalPath == File(orig).canonicalPath
                } catch (e: Exception) {
                    target.absolutePath == orig
                }
                if (same) {
                    inlineError = "不能覆盖原存档，换个位置或名字保存"
                    return
                }
            }
            // 拦覆盖备份 .bak / 当前导出文件
            for (protected in listOfNotNull(backupPath, outputPath)) {
                val sameProtected = try {
                    target.canonicalPath == File(protected).canonicalPath
                } catch (e: Exception) {
                    target.absolutePath == protected
                }
                if (sameProtected) {
                    inlineError = "不能覆盖备份或当前导出文件，换个名字"
                    return
                }
            }
            if (target.isDirectory) {
                inlineError = "已经有同名文件夹了，换个名字"
                return
            }
            if (target.exists()) {
                overwriteTarget = target
            } else {
                finish(target)
            }
            return
        }
        // 打开模式：优先用文件名框（点选文件时已填入），框空了用选中项
        val candidate = when {
            typed.isNotBlank() -> File(currentDir, typed)
            selectedPath != null -> File(selectedPath!!)
            else -> null
        }
        if (candidate == null) {
            inlineError = "先选一个文件"
            return
        }
        if (candidate.isDirectory) {
            navigate(candidate)
            return
        }
        if (!candidate.isFile) {
            inlineError = "找不到「${candidate.name}」，确认名字或重新点选"
            return
        }
        if (!candidate.canRead()) {
            inlineError = "「${candidate.name}」读不了（无权限），授权所有文件访问再试"
            return
        }
        val ext = fbExtOf(candidate.name)
        if (mode == FileDialogMode.OPEN_SAVE && ext !in FB_SAVE_EXTS) {
            inlineError = "请选择存档文件（网易加密 zip / 解密 zip / .mcworld）"
            return
        }
        if (mode == FileDialogMode.OPEN_IMAGE && ext !in FB_IMAGE_EXTS) {
            inlineError = "请选择 png / jpg / webp / heic 等图片文件"
            return
        }
        finish(candidate)
    }

    // 返回键：覆盖确认开着先关它，否则关对话框；最小化时不拦截（调用方处理）
    BackHandler(enabled = !minimized) {
        when {
            overwriteTarget != null -> overwriteTarget = null
            typeMenuOpen -> typeMenuOpen = false
            else -> onClose()
        }
    }

    // 最小化：整棵状态保留（目录/搜索/选中/排序/类型/最大化都在），只是不画
    if (minimized) return

    BoxWithConstraints(
        Modifier.fillMaxSize().background(Color.Black.copy(alpha = 0.45f))
            .windowInsetsPadding(WindowInsets.safeContent)
            .imePadding()
            .clickable(
                interactionSource = remember { MutableInteractionSource() },
                indication = null
            ) { /* 点遮罩不关（桌面对话框习惯），用 ✕/取消/返回关 */ }
    ) {
        val boxMaxW = maxWidth
        val narrow = maxWidth < 680.dp
        // 极窄分屏保文件名可读；矮窗口（横屏分屏/键盘）地址/搜索、
        // 文件名/类型改同行，列表高度不被上下栏吃光
        val veryNarrow = maxWidth < 520.dp
        val compactH = maxHeight < 560.dp
        val cardShape = if (maximized) RectangleShape else MochiRoundedRectangle(28.dp)
        // 默认窗口尺寸按屏宽分档（≤980/1120/1320dp 且 ≤96–97% 宽，
        // 高 ≤740/920 且 ≤94–96%）；最大化全屏
        val dialogW = when {
            maxWidth >= 1100.dp -> minOf(1320.dp, maxWidth * 0.97f)
            maxWidth >= 840.dp -> minOf(1120.dp, maxWidth * 0.97f)
            else -> minOf(980.dp, maxWidth * 0.96f)
        }
        val dialogH = when {
            maxHeight >= 800.dp -> minOf(920.dp, maxHeight * 0.96f)
            else -> minOf(740.dp, maxHeight * 0.94f)
        }
        val cardModifier = if (maximized) {
            Modifier.fillMaxSize()
        } else {
            Modifier.width(dialogW)
                .height(dialogH)
                .align(Alignment.Center)
        }
        Column(
            cardModifier
                .clip(cardShape)
                .background(pal.dialogBg)
                .border(1.dp, pal.border, cardShape)
                // 对话框本体吞掉点击，不透到遮罩/主界面
                .clickable(
                    interactionSource = remember { MutableInteractionSource() },
                    indication = null
                ) {}
        ) {
            // ---------- 标题栏：文字按钮（收起/全屏/关闭，真功能） ----------
            Row(
                Modifier.fillMaxWidth().heightIn(min = UiSize.ButtonH)
                    .background(pal.menuBg)
                    .padding(start = 16.dp),
                verticalAlignment = Alignment.CenterVertically
            ) {
                Text(
                    title, Modifier.weight(1f), color = pal.text,
                    fontSize = UiSize.Body, fontWeight = FontWeight.Bold,
                    maxLines = 1, overflow = TextOverflow.Ellipsis
                )
                WindowKey("收起", pal.text, width = 64.dp, hoverColor = pal.selBg) {
                    onMinimize()
                }
                WindowKey(if (maximized) "还原" else "全屏", pal.text, width = 64.dp,
                    hoverColor = pal.selBg) {
                    maximized = !maximized
                }
                WindowKey("关闭", pal.closeRed, width = 64.dp, hoverColor = pal.selBg) {
                    onClose()
                }
            }

            // ---------- 未授权提示条 ----------
            if (!permissionGranted) {
                Row(
                    Modifier.fillMaxWidth().background(pal.warnBg)
                        .padding(horizontal = 16.dp, vertical = 8.dp),
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    Text(
                        "还没授权「所有文件访问」：授权是为了在本对话框里" +
                            "浏览下载/文档里的存档和图片；不授权也能用，" +
                            "现在只能浏览应用文件区，或取消后改用" +
                            "系统选择器打开（免授权）。",
                        Modifier.weight(1f), color = pal.warnText,
                        fontSize = UiSize.Small
                    )
                    Spacer(Modifier.width(8.dp))
                    GlassPrimaryButton("去授权") {
                        fbOpenAllFilesSettings(ctx)
                    }
                }
            }

            // ---------- 地址栏：上级↑ / 面包屑 / 刷新↻ + 搜索 ----------
            val addressBar: @Composable (Modifier) -> Unit = { modifier ->
                Row(
                    modifier.height(48.dp).clip(MochiCapsule)
                        .background(pal.inputBg)
                        .border(1.dp, pal.border, MochiCapsule)
                        .padding(horizontal = 6.dp),
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    val parent = currentDir.parentFile
                    Text(
                        "↑",
                        Modifier.clip(MochiRoundedRectangle(12.dp))
                            .hoverHighlight(
                                Color.Transparent,
                                if (parent != null) pal.selBg
                                else Color.Transparent)
                            .clickable(enabled = parent != null) {
                                if (parent != null) navigate(parent)
                            }
                            .heightIn(min = UiSize.ButtonH)
                            .padding(horizontal = 8.dp, vertical = 12.dp),
                        color = if (parent != null) pal.text else pal.muted,
                        fontSize = UiSize.Body
                    )
                    val crumbScroll = rememberScrollState()
                    // 深层目录面包屑很长：自动滚到最右，当前文件夹可见
                    LaunchedEffect(currentDir) {
                        crumbScroll.scrollTo(crumbScroll.maxValue)
                    }
                    Row(
                        Modifier.weight(1f)
                            .horizontalScroll(crumbScroll),
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        val crumbs = fbBreadcrumbs(ctx, currentDir)
                        crumbs.forEachIndexed { idx, (label, dir) ->
                            if (idx > 0) {
                                Text("  ›  ", color = pal.muted, fontSize = UiSize.Body)
                            }
                            Text(
                                label,
                                Modifier.clip(MochiRoundedRectangle(12.dp))
                                    .hoverHighlight(Color.Transparent, pal.selBg)
                                    .clickable { navigate(dir) }
                                    .heightIn(min = UiSize.ButtonH)
                                    .padding(horizontal = 8.dp, vertical = 12.dp),
                                color = if (idx == crumbs.lastIndex) {
                                    pal.text
                                } else {
                                    pal.muted
                                },
                                fontSize = UiSize.Body,
                                fontWeight = if (idx == crumbs.lastIndex) {
                                    FontWeight.Bold
                                } else {
                                    FontWeight.Normal
                                },
                                maxLines = 1
                            )
                        }
                    }
                    Text(
                        "↻",
                        Modifier.clip(MochiRoundedRectangle(12.dp))
                            .hoverHighlight(Color.Transparent, pal.selBg)
                            .clickable { reloadTick++ }
                            .heightIn(min = UiSize.ButtonH)
                            .padding(horizontal = 8.dp, vertical = 12.dp),
                        color = pal.text, fontSize = UiSize.Body
                    )
                }
            }
            if (narrow && !compactH) {
                Column(
                    Modifier.fillMaxWidth()
                        .padding(horizontal = 12.dp, vertical = 8.dp),
                    verticalArrangement = Arrangement.spacedBy(8.dp)
                ) {
                    addressBar(Modifier.fillMaxWidth())
                    MochiTextField(
                        search, { search = it.take(256) },
                        placeholder = "搜索当前文件夹",
                        modifier = Modifier.fillMaxWidth(),
                        singleLine = true
                    )
                }
            } else {
                val searchW = when {
                    boxMaxW >= 1100.dp -> 300.dp
                    narrow -> 150.dp
                    else -> 230.dp
                }
                Row(
                    Modifier.fillMaxWidth()
                        .padding(horizontal = 12.dp, vertical = 8.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp)
                ) {
                    addressBar(Modifier.weight(1f))
                    MochiTextField(
                        search, { search = it.take(256) },
                        placeholder = "搜索当前文件夹",
                        modifier = Modifier.width(searchW),
                        singleLine = true
                    )
                }
            }

            // ---------- 快速访问 + 详细信息列表 ----------
            // narrow<680 导航收成横滑 chips，文件名列回宽；宽屏左侧列
            Column(
                Modifier.weight(1f).fillMaxWidth()
                    .padding(horizontal = 12.dp),
                verticalArrangement = Arrangement.spacedBy(8.dp)
            ) {
                if (narrow) {
                    Row(
                        Modifier.fillMaxWidth()
                            .horizontalScroll(rememberScrollState()),
                        horizontalArrangement = Arrangement.spacedBy(8.dp)
                    ) {
                        recentDirs(ctx).forEach { dir ->
                            FbChip(
                                pal,
                                dir.name.ifBlank { dir.absolutePath },
                                selected = fbSamePath(dir, currentDir)
                            ) { navigate(dir) }
                        }
                        @Suppress("DEPRECATION")
                        val chipDirs = listOf(
                            "下载" to Environment
                                .getExternalStoragePublicDirectory(
                                    Environment.DIRECTORY_DOWNLOADS),
                            "文档" to Environment
                                .getExternalStoragePublicDirectory(
                                    Environment.DIRECTORY_DOCUMENTS),
                            "图片" to Environment
                                .getExternalStoragePublicDirectory(
                                    Environment.DIRECTORY_PICTURES),
                            "内部存储" to
                                Environment.getExternalStorageDirectory(),
                            "应用文件" to appFilesDir(ctx)
                        )
                        chipDirs.forEach { (label, dir) ->
                            if (dir != null) {
                                FbChip(
                                    pal, label,
                                    selected = fbSamePath(dir, currentDir)
                                ) { navigate(dir) }
                            }
                        }
                    }
                }
            Row(
                Modifier.weight(1f).fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(8.dp)
            ) {
                val navW = when {
                    narrow -> 0.dp
                    boxMaxW >= 1100.dp -> 220.dp
                    else -> 184.dp
                }
                if (!narrow) Column(
                    Modifier.width(navW)
                        .fillMaxHeight()
                        .clip(MochiRoundedRectangle(20.dp))
                        .background(pal.navBg)
                        .border(1.dp, pal.border, MochiRoundedRectangle(20.dp))
                        .verticalScroll(navScroll)
                        .padding(8.dp),
                    verticalArrangement = Arrangement.spacedBy(2.dp)
                ) {
                    Text(
                        "快速访问", color = pal.muted, fontSize = UiSize.Small,
                        fontWeight = FontWeight.Bold,
                        modifier = Modifier.padding(
                            start = 8.dp, top = 4.dp, bottom = 4.dp)
                    )
                    val recents = recentDirs(ctx)
                    if (recents.isEmpty()) {
                        Text(
                            "（暂无最近目录）", color = pal.muted,
                            fontSize = UiSize.Small,
                            modifier = Modifier.padding(start = 8.dp)
                        )
                    }
                    recents.forEach { dir ->
                        FbNavItem(
                            pal, "◷",
                            dir.name.ifBlank { dir.absolutePath },
                            selected = fbSamePath(dir, currentDir)
                        ) { navigate(dir) }
                    }
                    Spacer(Modifier.height(8.dp))
                    @Suppress("DEPRECATION")
                    val downloadDir = Environment
                        .getExternalStoragePublicDirectory(
                            Environment.DIRECTORY_DOWNLOADS)
                    @Suppress("DEPRECATION")
                    val documentsDir = Environment
                        .getExternalStoragePublicDirectory(
                            Environment.DIRECTORY_DOCUMENTS)
                    @Suppress("DEPRECATION")
                    val picturesDir = Environment
                        .getExternalStoragePublicDirectory(
                            Environment.DIRECTORY_PICTURES)
                    @Suppress("DEPRECATION")
                    val dcimDir = Environment
                        .getExternalStoragePublicDirectory(
                            Environment.DIRECTORY_DCIM)
                    val rootDir = Environment.getExternalStorageDirectory()
                    listOf(
                        Triple("下载", downloadDir, "⬇"),
                        Triple("文档", documentsDir, "▤"),
                        Triple("图片", picturesDir, "▧"),
                        Triple("DCIM", dcimDir, "▣"),
                        Triple("内部存储", rootDir, "▦"),
                        Triple("应用文件", appFilesDir(ctx), "✎")
                    ).forEach { (label, dir, icon) ->
                        if (dir != null) {
                            FbNavItem(
                                pal, icon, label,
                                selected = fbSamePath(dir, currentDir)
                            ) { navigate(dir) }
                        }
                    }
                }

                // 文件列表（详细信息：图标/缩略图、名称、修改日期、类型、大小）
                Column(
                    Modifier.weight(1f).fillMaxHeight()
                        .clip(MochiRoundedRectangle(20.dp))
                        .background(pal.panelBg)
                        .border(1.dp, pal.border, MochiRoundedRectangle(20.dp))
                        .padding(horizontal = 8.dp, vertical = 4.dp)
                ) {
                    val dateW = if (narrow) 92.dp else 118.dp
                    val sizeW = if (veryNarrow) 60.dp
                        else if (narrow) 66.dp else 80.dp
                    // 列显隐按文件名剩余宽算：先扣导航/间距/内边距/图标/大小列，
                    // 文件名至少留 140dp 才依次显示日期、类型列
                    val effectiveDialogW =
                        if (maximized) boxMaxW else dialogW
                    val listContentW = effectiveDialogW - 24.dp - navW -
                        10.dp - 16.dp
                    val nameFixedW = 38.dp + 10.dp + 16.dp + sizeW
                    val showDate = listContentW - nameFixedW - dateW >=
                        140.dp
                    val showType = listContentW - nameFixedW -
                        (if (showDate) dateW else 0.dp) - 118.dp >= 140.dp
                    // 列头：点按排序，同列翻升降；新点日期/大小默认降序、
                    // 名称默认升序；类型列不可排序
                    Row(
                        Modifier.fillMaxWidth().heightIn(min = UiSize.ButtonH)
                            .padding(horizontal = 8.dp),
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        Spacer(Modifier.width(48.dp))
                        FbHeaderCell(
                            pal, "名称", FbSortKey.NAME, sortKey, sortAsc,
                            Modifier.weight(1f)
                        ) {
                            if (sortKey == FbSortKey.NAME) sortAsc = !sortAsc
                            else { sortKey = FbSortKey.NAME; sortAsc = true }
                        }
                        if (showDate) {
                            FbHeaderCell(
                                pal, "修改日期", FbSortKey.DATE, sortKey, sortAsc,
                                Modifier.width(dateW)
                            ) {
                                if (sortKey == FbSortKey.DATE) sortAsc = !sortAsc
                                else { sortKey = FbSortKey.DATE; sortAsc = false }
                            }
                        }
                        if (showType) {
                            Text(
                                "类型", Modifier.width(118.dp),
                                color = pal.muted, fontSize = UiSize.Small,
                                fontWeight = FontWeight.Bold
                            )
                        }
                        FbHeaderCell(
                            pal, "大小", FbSortKey.SIZE, sortKey, sortAsc,
                            Modifier.width(sizeW), alignEnd = true
                        ) {
                            if (sortKey == FbSortKey.SIZE) sortAsc = !sortAsc
                            else { sortKey = FbSortKey.SIZE; sortAsc = false }
                        }
                    }
                    Box(
                        Modifier.fillMaxWidth().height(1.dp)
                            .background(pal.border)
                    )
                    when {
                        loading && entries.isEmpty() -> Box(
                            Modifier.weight(1f).fillMaxWidth(),
                            contentAlignment = Alignment.Center
                        ) {
                            Column(
                                horizontalAlignment =
                                    Alignment.CenterHorizontally
                            ) {
                                MochiProgressBar(
                                    Modifier.width(160.dp),
                                    color = pal.accent)
                                Spacer(Modifier.height(8.dp))
                                Text(
                                    "正在读取文件夹…", color = pal.muted,
                                    fontSize = UiSize.Small)
                            }
                        }
                        loadError != null -> Box(
                            Modifier.weight(1f).fillMaxWidth()
                                .padding(20.dp),
                            contentAlignment = Alignment.Center
                        ) {
                            Column(
                                horizontalAlignment =
                                    Alignment.CenterHorizontally,
                                verticalArrangement =
                                    Arrangement.spacedBy(12.dp)
                            ) {
                                Text(
                                    loadError!!, color = pal.muted,
                                    fontSize = UiSize.Body,
                                    textAlign = TextAlign.Center)
                                GlassGhostButton("回默认目录", pal) {
                                    navigate(appFilesDir(ctx))
                                }
                            }
                        }
                        entries.isEmpty() -> Box(
                            Modifier.weight(1f).fillMaxWidth()
                                .padding(20.dp),
                            contentAlignment = Alignment.Center
                        ) {
                            Column(
                                horizontalAlignment =
                                    Alignment.CenterHorizontally,
                                verticalArrangement =
                                    Arrangement.spacedBy(12.dp)
                            ) {
                                Text(
                                    when {
                                        search.isNotBlank() ->
                                            "搜索无结果：没有名字带" +
                                                "「${search.trim()}」的文件"
                                        typeIndex == 0 &&
                                            mode != FileDialogMode.SAVE_COPY ->
                                            "这个文件夹里没有符合类型的文件"
                                        else -> "这个文件夹是空的"
                                    },
                                    color = pal.muted, fontSize = UiSize.Body,
                                    textAlign = TextAlign.Center)
                                if (search.isBlank() && typeIndex == 0 &&
                                    mode != FileDialogMode.SAVE_COPY
                                ) {
                                    GlassGhostButton("看所有文件", pal) {
                                        typeIndex = 1
                                        selectedPath = null
                                    }
                                }
                            }
                        }
                        else -> LazyColumn(
                            Modifier.weight(1f).fillMaxWidth(),
                            state = listState
                        ) {
                            items(entries, key = { it.file.absolutePath }) { entry ->
                                FbFileRow(
                                    entry = entry,
                                    pal = pal,
                                    showType = showType,
                                    dateW = dateW,
                                    sizeW = sizeW,
                                    showDate = showDate,
                                    selected = selectedPath ==
                                        entry.file.absolutePath,
                                    showThumb = mode ==
                                        FileDialogMode.OPEN_IMAGE &&
                                        !entry.isDir &&
                                        fbExtOf(entry.name) in FB_IMAGE_EXTS,
                                    thumbCache = thumbCache,
                                    onClick = {
                                        // 换目录/搜索重列期间旧列表还在显示，
                                        // 这时点旧行会选错文件，先挡住
                                        if (!loading && entry.isDir) {
                                            navigate(entry.file)
                                        } else if (!loading) {
                                            // 单击选中并填文件名框；
                                            // 450ms 内同文件再点=双击直接确认
                                            val now = System.currentTimeMillis()
                                            val isDouble =
                                                lastTapPath ==
                                                    entry.file.absolutePath &&
                                                    now - lastTapAt < 450
                                            lastTapPath = entry.file.absolutePath
                                            lastTapAt = now
                                            selectedPath =
                                                entry.file.absolutePath
                                            fileName = entry.name
                                            inlineError = null
                                            if (isDouble &&
                                                mode != FileDialogMode.SAVE_COPY
                                            ) {
                                                tryConfirm()
                                            }
                                        }
                                    }
                                )
                            }
                        }
                    }
                }
            }
            }

            // ---------- 文件名 + 类型下拉 + 确认/取消 ----------
            Column(
                Modifier.fillMaxWidth()
                    .padding(horizontal = 12.dp, vertical = 8.dp),
                verticalArrangement = Arrangement.spacedBy(8.dp)
            ) {
                if (inlineError != null) {
                    Text(
                        inlineError!!,
                        color = pal.closeRed,
                        fontSize = UiSize.Small
                    )
                }
                val nameField: @Composable (Modifier) -> Unit = { modifier ->
                    Row(
                        modifier,
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        Text(
                            "文件名：", color = pal.text, fontSize = UiSize.Body,
                            maxLines = 1
                        )
                        MochiTextField(
                            fileName, { fileName = it.take(256) },
                            placeholder = "文件名",
                            modifier = Modifier.weight(1f),
                            singleLine = true
                        )
                    }
                }
                // 类型下拉：自研菜单，向上弹出、勾选标记 ✓
                val typeDropdown: @Composable (Modifier) -> Unit =
                    { modifier ->
                    val typeLabel =
                        if (narrow && compactH) {
                            if (typeIndex == 0) {
                                when (mode) {
                                    FileDialogMode.OPEN_IMAGE -> "图片"
                                    else -> "存档文件"
                                }
                            } else {
                                "所有文件"
                            }
                        } else {
                            typeOptions.getOrNull(typeIndex)?.first
                                ?: "所有文件"
                        }
                    FbTypeDropdown(
                        pal = pal,
                        label = typeLabel,
                        options = typeOptions.map { it.first },
                        selectedIndex = typeIndex,
                        open = typeMenuOpen,
                        onOpenChange = { typeMenuOpen = it },
                        onSelect = { idx ->
                            typeIndex = idx
                            selectedPath = null
                            if (mode != FileDialogMode.SAVE_COPY) {
                                fileName = ""
                            }
                            typeMenuOpen = false
                        },
                        modifier = modifier
                    )
                }
                if (narrow && !compactH) {
                    nameField(Modifier.fillMaxWidth())
                    typeDropdown(Modifier.fillMaxWidth())
                } else {
                    val typeW = when {
                        narrow && compactH -> 140.dp
                        narrow -> 190.dp
                        else -> 300.dp
                    }
                    Row(
                        Modifier.fillMaxWidth(),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(8.dp)
                    ) {
                        nameField(Modifier.weight(1f))
                        typeDropdown(Modifier.width(typeW))
                    }
                }
                Row(
                    Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.End,
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    if (!narrow) {
                        Text(
                            "单击文件夹进入 · 单击文件选中 · 双击文件直接$confirmLabel",
                            Modifier.weight(1f), color = pal.muted,
                            fontSize = UiSize.Small, maxLines = 1,
                            overflow = TextOverflow.Ellipsis
                        )
                    }
                    // 取消左、确认右（全 App 统一）；窄屏双按钮平分封顶
                    GlassGhostButton(
                        "取消", pal,
                        modifier = if (narrow) {
                            Modifier.weight(1f).widthIn(max = 132.dp)
                        } else {
                            Modifier.width(132.dp)
                        }
                    ) { onClose() }
                    Spacer(Modifier.width(8.dp))
                    GlassPrimaryButton(
                        confirmLabel,
                        modifier = if (narrow) {
                            Modifier.weight(1f).widthIn(max = 132.dp)
                        } else {
                            Modifier.width(132.dp)
                        }
                    ) { tryConfirm() }
                }
            }
        }
    }

    // ---------- 覆盖已有文件二次确认（自研浮层，取消回对话框继续改名） ----------
    overwriteTarget?.let { target ->
        val heuristic = target.name == originalSaveName &&
            originalSaveSize > 0 && target.length() == originalSaveSize
        Box(
            Modifier.fillMaxSize().background(Color.Black.copy(alpha = 0.45f))
                .clickable(
                    interactionSource = remember { MutableInteractionSource() },
                    indication = null
                ) { /* 点遮罩不关，用取消/覆盖保存决定 */ },
            contentAlignment = Alignment.Center
        ) {
            Column(
                Modifier.padding(horizontal = 24.dp)
                    .widthIn(max = 520.dp)
                    .fillMaxWidth()
                    .clip(MochiRoundedRectangle(28.dp))
                    .background(pal.dialogBg)
                    .border(1.dp, pal.border, MochiRoundedRectangle(28.dp))
                    .clickable(
                        interactionSource = remember { MutableInteractionSource() },
                        indication = null
                    ) {}
                    .padding(24.dp),
                verticalArrangement = Arrangement.spacedBy(16.dp)
            ) {
                Text(
                    "覆盖已有文件？", color = pal.text,
                    fontSize = UiSize.Body, fontWeight = FontWeight.Bold
                )
                Text(
                    "「${target.name}」已经存在（${fbFmtBytes(target.length())}），" +
                        "保存会覆盖它。" +
                        if (heuristic) {
                            "\n\n注意：它与原存档同名同大小，" +
                                "请确认这不是原存档的另一份拷贝。"
                        } else {
                            ""
                        },
                    color = pal.text, fontSize = UiSize.Body
                )
                Row(
                    Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.spacedBy(12.dp)
                ) {
                    GlassGhostButton(
                        "取消", pal,
                        modifier = Modifier.weight(1f)
                    ) { overwriteTarget = null }
                    GlassPrimaryButton(
                        "覆盖保存",
                        modifier = Modifier.weight(1f)
                    ) {
                        overwriteTarget = null
                        finish(target)
                    }
                }
            }
        }
    }
}

/**
 * 类型下拉（自研菜单）：锚点是玻璃次按钮，
 * 菜单向上弹出（锚点在对话框底部），选中项带 ✓，点外/返回关闭。
 */
@Composable
private fun FbTypeDropdown(
    pal: OrangePalette,
    label: String,
    options: List<String>,
    selectedIndex: Int,
    open: Boolean,
    onOpenChange: (Boolean) -> Unit,
    onSelect: (Int) -> Unit,
    modifier: Modifier = Modifier
) {
    var anchorWidthPx by remember { mutableIntStateOf(0) }
    var anchorHeightPx by remember { mutableIntStateOf(0) }
    val density = LocalDensity.current
    Box(
        modifier.onSizeChanged {
            anchorWidthPx = it.width
            anchorHeightPx = it.height
        }
    ) {
        GlassGhostButton(
            "$label ▾", pal,
            modifier = Modifier.fillMaxWidth().heightIn(min = UiSize.ButtonH)
        ) { onOpenChange(!open) }
        if (open) {
            val menuWidth = with(density) {
                maxOf(anchorWidthPx.toDp(), 260.dp)
            }
            Popup(
                alignment = Alignment.BottomStart,
                offset = IntOffset(0, -anchorHeightPx - 8),
                onDismissRequest = { onOpenChange(false) },
                properties = PopupProperties(focusable = true)
            ) {
                Column(
                    Modifier.width(menuWidth)
                        .clip(MochiRoundedRectangle(20.dp))
                        .background(pal.dialogBg)
                        .border(1.dp, pal.border, MochiRoundedRectangle(20.dp))
                        .padding(6.dp),
                    verticalArrangement = Arrangement.spacedBy(2.dp)
                ) {
                    options.forEachIndexed { idx, option ->
                        val selected = idx == selectedIndex
                        Row(
                            Modifier.fillMaxWidth().heightIn(min = UiSize.ButtonH)
                                .clip(MochiCapsule)
                                .hoverHighlight(
                                    if (selected) pal.dialogSelBg
                                    else Color.Transparent,
                                    pal.dialogSelBg)
                                .clickable { onSelect(idx) }
                                .padding(horizontal = 12.dp, vertical = 8.dp),
                            verticalAlignment = Alignment.CenterVertically
                        ) {
                            Text(
                                if (selected) "✓" else " ",
                                Modifier.width(24.dp),
                                color = pal.accentText, fontSize = UiSize.Body,
                                fontWeight = FontWeight.Bold
                            )
                            Text(
                                option, color = pal.text, fontSize = UiSize.Body,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                                fontWeight = if (selected) {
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
}

@Composable
private fun FbChip(
    pal: OrangePalette, label: String, selected: Boolean,
    onClick: () -> Unit
) {
    Box(
        Modifier.heightIn(min = UiSize.ButtonH)
            .clip(MochiCapsule)
            .hoverHighlight(
                if (selected) pal.dialogSelBg else pal.navBg,
                pal.dialogSelBg)
            .semantics {
                this.selected = selected
                contentDescription = label
            }
            .clickable(role = Role.Button) { onClick() }
            .padding(horizontal = 16.dp, vertical = 12.dp),
        contentAlignment = Alignment.Center
    ) {
        Text(
            label, color = pal.text, fontSize = UiSize.Body, maxLines = 1,
            fontWeight = if (selected) FontWeight.Bold else FontWeight.Normal)
    }
}

@Composable
private fun FbNavItem(
    pal: OrangePalette, icon: String, label: String, selected: Boolean,
    onClick: () -> Unit
) {
    Row(
        Modifier.fillMaxWidth().heightIn(min = UiSize.ButtonH)
            .clip(MochiCapsule)
            .hoverHighlight(
                if (selected) pal.dialogSelBg else Color.Transparent,
                pal.dialogSelBg)
            .semantics {
                this.selected = selected
                contentDescription = label
            }
            .clickable(role = Role.Button) { onClick() }
            .padding(horizontal = 8.dp, vertical = 8.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        Text(
            icon, color = if (selected) pal.accentText else pal.muted,
            fontSize = UiSize.Body)
        Spacer(Modifier.width(8.dp))
        Text(
            label, color = pal.text, fontSize = UiSize.Body, maxLines = 1,
            overflow = TextOverflow.Ellipsis,
            fontWeight = if (selected) FontWeight.Bold else FontWeight.Normal)
    }
}

@Composable
private fun FbHeaderCell(
    pal: OrangePalette, label: String, key: FbSortKey,
    sortKey: FbSortKey, sortAsc: Boolean, modifier: Modifier,
    alignEnd: Boolean = false, onClick: () -> Unit
) {
    val active = sortKey == key
    Text(
        label + if (active) (if (sortAsc) " ↑" else " ↓") else "",
        modifier.clip(MochiRoundedRectangle(12.dp))
            .hoverHighlight(Color.Transparent, pal.selBg)
            .semantics {
                contentDescription = "按$label 排序"
                stateDescription = if (active) {
                    if (sortAsc) "升序" else "降序"
                } else {
                    "未排序"
                }
            }
            .clickable(role = Role.Button) { onClick() }
            .heightIn(min = UiSize.ButtonH)
            .padding(horizontal = 4.dp, vertical = 12.dp),
        color = if (active) pal.text else pal.muted,
        fontSize = UiSize.Small, fontWeight = FontWeight.Bold, maxLines = 1,
        textAlign = if (alignEnd) TextAlign.End else TextAlign.Start
    )
}

@Composable
private fun FbFileRow(
    entry: FbFileEntry,
    pal: OrangePalette,
    showType: Boolean,
    showDate: Boolean,
    dateW: Dp,
    sizeW: Dp,
    selected: Boolean,
    showThumb: Boolean,
    thumbCache: MutableMap<String, Bitmap?>,
    onClick: () -> Unit
) {
    Row(
        Modifier.fillMaxWidth().heightIn(min = UiSize.ButtonH)
            .clip(MochiCapsule)
            .hoverHighlight(
                if (selected) pal.dialogSelBg else Color.Transparent,
                pal.dialogSelBg)
            .semantics {
                this.selected = selected
                contentDescription = entry.name + "，" +
                    entry.typeLabel +
                    if (entry.isDir) "" else "，" + fbFmtBytes(entry.size)
            }
            .clickable(role = Role.Button) { onClick() }
            .padding(horizontal = 8.dp, vertical = 4.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        // 图标 / 缩略图（图片模式后台解码小图，缓存上限 240 条清表，
        // 失败显 ▧ 占位；存档模式显 ▣ 文件夹 / ▤ 文件）
        Box(
            Modifier.size(38.dp).clip(MochiRoundedRectangle(12.dp))
                // 文件夹图标随主题：tileBg 底 + accentText 字，
                // 黑白灰下不留一抹写死的黄
                .background(pal.tileBg),
            contentAlignment = Alignment.Center
        ) {
            if (showThumb) {
                // 缓存键带修改时间：同名图片被覆盖后不显旧缩略图
                val cacheKey = entry.file.absolutePath + "|" + entry.modified
                var thumb by remember(cacheKey) {
                    mutableStateOf(thumbCache[cacheKey])
                }
                LaunchedEffect(cacheKey) {
                    if (thumb == null && !thumbCache.containsKey(cacheKey)) {
                        val bmp = withContext(Dispatchers.IO) {
                            fbDecodeThumbnail(entry.file)
                        }
                        thumbCache[cacheKey] = bmp
                        while (thumbCache.size > 120) {
                            thumbCache.remove(thumbCache.keys.first())
                        }
                        thumb = bmp
                    }
                }
                val bmp = thumb
                if (bmp != null) {
                    Image(
                        bmp.asImageBitmap(), contentDescription = null,
                        Modifier.fillMaxSize(),
                        contentScale = ContentScale.Crop)
                } else {
                    Text("▧", color = pal.accentText, fontSize = UiSize.Title)
                }
            } else {
                Text(
                    if (entry.isDir) "▣" else "▤",
                    color = pal.accentText,
                    fontSize = UiSize.Title)
            }
        }
        Spacer(Modifier.width(8.dp))
        Text(
            entry.name, Modifier.weight(1f), color = pal.text,
            fontSize = UiSize.Body, maxLines = 1,
            overflow = TextOverflow.Ellipsis,
            fontWeight = if (selected) FontWeight.Bold else FontWeight.Normal)
        if (showDate) {
            Text(
                if (entry.modified > 0) {
                    SimpleDateFormat("yyyy-MM-dd", Locale.ROOT)
                        .format(Date(entry.modified))
                } else {
                    "—"
                },
                Modifier.width(dateW), color = pal.muted, fontSize = UiSize.Small,
                maxLines = 1)
        }
        if (showType) {
            Text(
                entry.typeLabel, Modifier.width(118.dp), color = pal.muted,
                fontSize = UiSize.Small, maxLines = 1,
                overflow = TextOverflow.Ellipsis)
        }
        Text(
            if (entry.isDir) "—" else fbFmtBytes(entry.size),
            Modifier.width(sizeW), color = pal.muted, fontSize = UiSize.Small,
            maxLines = 1, textAlign = TextAlign.End)
    }
}
