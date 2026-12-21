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
import androidx.compose.foundation.BorderStroke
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
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.Saver
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Brush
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

class MainActivity : ComponentActivity() {
    // 平板外接键盘快捷键桥：Compose 侧注册处理函数（见 MainScreen），
    // Activity 在 dispatchKeyEvent 最前面拦截 Ctrl 组合键。只拦截
    // Ctrl+O/S/R/Enter，普通打字（含输入框）全部放行不影响。
    var shortcutHandler: ((android.view.KeyEvent) -> Boolean)? = null

    override fun dispatchKeyEvent(event: android.view.KeyEvent): Boolean {
        if (shortcutHandler?.invoke(event) == true) return true
        return super.dispatchKeyEvent(event)
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // targetSdk 37 在 Android 15+ 被系统强制 edge-to-edge（内容画到
        // 状态栏/导航栏底下、栏透明），旧系统默认不画。统一显式开启，
        // 再由布局的 safeContent insets 把内容让出安全区（见 BoxWithConstraints），
        // 图标明暗由 App() 按深浅主题设置。缺任何一环都会出现
        // 「状态栏看不见」（深色平台主题的白色图标落在浅色背景上）或标题被状态栏压住。
        WindowCompat.setDecorFitsSystemWindows(window, false)
        if (savedInstanceState == null) {
            // 全新启动（非进程被杀恢复）：上次留下的解压副本/导出已无状态引用，
            // 先同步列出清单再后台删——清单外的文件（本次新选的存档）不会被误删。
            // 有 savedInstanceState 时副本还要恢复，绝不能清。
            val stale = listOf(
                File(filesDir, "work"), File(filesDir, "exports"), File(cacheDir, "exports")
            ).flatMap { it.listFiles()?.toList() ?: emptyList() }
            if (stale.isNotEmpty()) {
                Thread { stale.forEach { it.deleteRecursively() } }.start()
            }
        }
        setContent { App() }
    }
}

private enum class Adapt { CROP, FIT, STRETCH }

private val AdaptSaver = Saver<Adapt, Int>(
    save = { it.ordinal },
    restore = { Adapt.entries.getOrElse(it) { Adapt.CROP } }
)

/** 存档格式：导入按 db 魔数识别（网易加密/明文），明文再按后缀分
 *  解密 zip 与 .mcworld；导出三选一默认跟随导入格式。 */
private enum class SaveFormat { NETEASE, PLAIN_ZIP, MCWORLD }

private fun saveFormatLabel(format: SaveFormat): String = when (format) {
    SaveFormat.NETEASE -> "网易加密"
    SaveFormat.PLAIN_ZIP -> "解密 zip"
    SaveFormat.MCWORLD -> "国际版 .mcworld"
}

private fun saveFormatDesc(format: SaveFormat): String = when (format) {
    SaveFormat.NETEASE -> "加密回网易格式"
    SaveFormat.PLAIN_ZIP -> "通用压缩包"
    SaveFormat.MCWORLD -> "双击快速导入"
}

/** 导出文件名：<画名>-地图画[-加密].zip / <画名>-地图画.mcworld。 */
private fun exportFileName(format: SaveFormat, artBase: String): String =
    when (format) {
        SaveFormat.NETEASE -> "$artBase-地图画-加密.zip"
        SaveFormat.PLAIN_ZIP -> "$artBase-地图画.zip"
        SaveFormat.MCWORLD -> "$artBase-地图画.mcworld"
    }

private val BackingSaver = Saver<MapArtEngine.Backing, Int>(
    save = { it.ordinal },
    restore = {
        MapArtEngine.Backing.values().getOrElse(it) { MapArtEngine.Backing.SMOOTH_STONE }
    }
)

private class WorkState {
    var unzippedDir: File? = null    // 解压目录（副本，打包时整目录打包，保留顶层文件夹与额外文件）
    var worldDir: File? = null       // 解压目录里的存档根（含 db / level.dat）
    var savePath: String? = null     // 原存档绝对路径，保存时防覆盖
    var restoredLegacySave: Boolean = false // 旧版 content:// 恢复标记（不进 saver）
    var saveName: String = ""
    var saveSize: Long = 0
    var mapCount: Int = -1
    var outputFile: File? = null
    var result: MapArtEngine.Result? = null
    // 完成页快照：显示导入那一刻的设置，不跟之后改的设置走
    var resultTemplate: String = ""
    var resultArt: String = ""
    var resultGridW: Int = 0
    var resultGridH: Int = 0
    var resultBacking: MapArtEngine.Backing = MapArtEngine.Backing.SMOOTH_STONE
    // 完成页预计增量快照：导入那一刻的估算（-1=当时没估算值，不显示）
    var resultEstimate: Long = -1L
    // 引擎已写入副本、但打包失败时留着：再点导入只重新打包，不重复写模板
    var pendingResult: MapArtEngine.Result? = null
    var pendingKey: String? = null
    // 三格式：导入识别出的格式 / 完成页所选导出格式（默认跟随导入）
    var sourceFormat: SaveFormat = SaveFormat.PLAIN_ZIP
    var outputFormat: SaveFormat = SaveFormat.PLAIN_ZIP
    // 网易密钥文本（默认密钥或 CURRENT 反推的自定义密钥），只内部用、不显示；
    // 导出网易加密时用它加密回去，明文导入时为空（加密用默认密钥）
    var cryptoKeyText: String = ""
    // 系统选择器选的存档：content:// Uri + 是否拿到了写授权（直接注入写回用）
    var saveUri: String? = null
    var saveUriWritable: Boolean = false
    // 直接注入的 .bak 备份路径（完成页恢复入口）；injected=已注入原存档
    var backupPath: String? = null
    var injected: Boolean = false
}

/** WorkState 的进程被杀恢复：只存路径/字符串/数字。pending 不存——
 * 进程被杀时引擎写没写完无法确认，恢复成 pending 会把没写模板的副本
 * 当已写入打包；宁可撞名提示后让用户重选原存档。 */
private val WorkStateSaver = Saver<WorkState, ArrayList<String>>(
    save = { w ->
        arrayListOf(
            w.unzippedDir?.absolutePath ?: "",
            w.worldDir?.absolutePath ?: "",
            w.savePath ?: "",
            w.saveName,
            w.saveSize.toString(),
            w.mapCount.toString(),
            w.outputFile?.absolutePath ?: "",
            w.result?.dbDeltaBytes?.toString() ?: "",
            w.result?.newMapCount?.toString() ?: "",
            w.result?.reusedMapCount?.toString() ?: "",
            w.resultTemplate,
            w.resultArt,
            w.resultGridW.toString(),
            w.resultGridH.toString(),
            w.resultBacking.ordinal.toString(),
            w.resultEstimate.toString(),
            w.sourceFormat.ordinal.toString(),
            w.outputFormat.ordinal.toString(),
            w.cryptoKeyText,
            w.saveUri ?: "",
            if (w.saveUriWritable) "1" else "0",
            w.backupPath ?: "",
            if (w.injected) "1" else "0",
            w.result?.presetReport ?: "",
            if (w.result?.presetApplied == true) "1" else "0"
        )
    },
    restore = { list ->
        fun str(i: Int) = list.getOrElse(i) { "" }
        val w = WorkState()
        w.unzippedDir = str(0).takeIf { it.isNotEmpty() }?.let { File(it) }
        w.worldDir = str(1).takeIf { it.isNotEmpty() }?.let { File(it) }
        // 旧版存的是 SAF content:// 字符串，新版文件对话框用不了：
        // 标记后在恢复逻辑里清空存档状态提示重选，不崩
        val savedPath = str(2)
        if (savedPath.startsWith("content://") ||
            savedPath.startsWith("file://")) {
            w.savePath = null
            w.restoredLegacySave = true
        } else {
            w.savePath = savedPath.takeIf { it.isNotEmpty() }
        }
        w.saveName = str(3)
        w.saveSize = str(4).toLongOrNull() ?: 0
        w.mapCount = str(5).toIntOrNull() ?: -1
        w.outputFile = str(6).takeIf { it.isNotEmpty() }?.let { File(it) }
        if (str(7).isNotEmpty()) {
            val r = MapArtEngine.Result()
            r.dbDeltaBytes = str(7).toLongOrNull() ?: 0
            r.newMapCount = str(8).toIntOrNull() ?: 0
            r.reusedMapCount = str(9).toIntOrNull() ?: 0
            r.templateName = str(10)
            // 背包预置报告（旧版 saver 无此两项，getOrElse 兜底不显示）
            r.presetReport = str(23).takeIf { it.isNotEmpty() }
            r.presetApplied = str(24) == "1"
            w.result = r
        }
        w.resultTemplate = str(10)
        w.resultArt = str(11)
        w.resultGridW = str(12).toIntOrNull() ?: 0
        w.resultGridH = str(13).toIntOrNull() ?: 0
        w.resultBacking = MapArtEngine.Backing.values()
            .getOrElse(str(14).toIntOrNull() ?: 0) { MapArtEngine.Backing.SMOOTH_STONE }
        // 旧版 saver 没有第 16 项，getOrElse 兜底为空 -> -1（不显示预计）
        w.resultEstimate = str(15).toLongOrNull() ?: -1L
        // 三格式/注入字段同理，旧版恢复兜底为解密 zip、无 Uri、无备份
        w.sourceFormat = SaveFormat.entries
            .getOrElse(str(16).toIntOrNull() ?: 1) { SaveFormat.PLAIN_ZIP }
        w.outputFormat = SaveFormat.entries
            .getOrElse(str(17).toIntOrNull() ?: 1) { SaveFormat.PLAIN_ZIP }
        w.cryptoKeyText = str(18)
        w.saveUri = str(19).takeIf { it.isNotEmpty() }
        w.saveUriWritable = str(20) == "1"
        w.backupPath = str(21).takeIf { it.isNotEmpty() }
        w.injected = str(22) == "1"
        w
    }
)

/** 把底层异常翻成人话；引擎与本文件的中文提示原样透传。 */
private fun friendlyError(e: Throwable, fallback: String): String = when (e) {
    is MapArtEngine.EngineException, is SaveCryptoEngine.EngineException,
    is IllegalStateException ->
        e.message ?: fallback
    is ZipException -> "存档压缩包已损坏，重新导出一份再试"
    is SecurityException -> "没有权限访问这个文件，去授权「所有文件访问」再试"
    is IOException ->
        if (e.message?.contains("No space", ignoreCase = true) == true)
            "手机空间不够，清出一些空间再试"
        else "$fallback（文件读写失败）"
    else -> fallback
}

private fun isCancelError(e: Throwable): Boolean = e.message == "已取消"

/** 模板名规范化：去首尾空白、命名空间转小写（游戏按小写命名空间找模板）。 */
private fun normalizeTemplateName(raw: String): String {
    val t = raw.trim()
    val i = t.indexOf(':')
    return if (i >= 0) t.substring(0, i).lowercase(Locale.ROOT) + t.substring(i) else t
}

/** 模板名校验，返回中文问题说明；null 表示没问题。 */
// 命名校验统一口径：128 字上限、全角冒号提示、斜杠只许中间单斜杠；
// * ? " < > | 一律拒绝（模板名/画名同一套，免得导出/分享时才出问题）。
private fun templateNameError(raw: String): String? {
    val t = raw.trim()
    if (t.isEmpty()) return "模板名不能为空"
    if (t.any { it in "*?\"<>|" }) return "模板名里不能有 * ? \" < > |"
    if (t.contains('：')) return "冒号要用英文冒号 :，如 mapart:海报1"
    if (t.length > 128) return "模板名太长了，控制在 128 个字以内"
    if (t.count { it == ':' } != 1) return "模板名要带命名空间，如 mapart:海报1"
    val ns = t.substringBefore(':')
    val name = t.substringAfter(':')
    if (ns.isEmpty() || name.isEmpty()) return "冒号前后都不能为空，如 mapart:海报1"
    if (!ns.matches(Regex("[A-Za-z0-9_.-]+")))
        return "冒号前只能用英文字母、数字和 _ . -，如 mapart:海报1"
    if (name.any { it.isWhitespace() || it.isISOControl() })
        return "模板名里不能有空格"
    if (name.startsWith("/") || name.endsWith("/") || name.contains("//") ||
        name.contains('\\'))
        return "模板名里的斜杠位置不对"
    return null
}

private fun artNameError(raw: String): String? {
    val t = raw.trim()
    if (t.length > 128) return "地图画名称太长了，控制在 128 个字以内"
    if (t.any { it in "*?\"<>|" }) return "地图画名称里不能有 * ? \" < > |"
    if (t.any { it.isISOControl() }) return "地图画名称里有不能用的字符"
    return null
}

/** 输出文件名清理：显示名可能带路径分隔符等，不能直接拼进文件路径。 */
private fun sanitizeFileBase(name: String): String {
    // 截断到 60 字（与 iOS 一致）：不截断时长存档名拼出的文件名会超
    // 文件系统 255 字节上限，打包/保存直接失败。60 个汉字约 180 字节，
    // 加 "_地图画.zip" 后缀仍在上限内。格式字符（双向控制符等）也清掉，
    // 防文件名显示被伪装。
    var base = name.substringBeforeLast('.')
        .map { c ->
            if (c.isISOControl() || c in "/\\:*?\"<>|" ||
                Character.getType(c) == Character.FORMAT.toInt()) '_' else c
        }.joinToString("").trim().trim('.', ' ')
        .take(60).trim().trim('.', ' ')
    if (base.isNotEmpty() && base.last().isHighSurrogate()) base = base.dropLast(1)
    return base.ifBlank { "存档" }
}

/** 画名转文件名基底：不剥扩展名（画名带点也保留），只清非法字符。 */
private fun sanitizeArtBase(name: String): String {
    var base = name.map { c ->
            if (c.isISOControl() || c in "/\\:*?\"<>|" ||
                Character.getType(c) == Character.FORMAT.toInt()) '_' else c
        }.joinToString("").trim().trim('.', ' ')
        .take(60).trim().trim('.', ' ')
    if (base.isNotEmpty() && base.last().isHighSurrogate()) base = base.dropLast(1)
    return base.ifBlank { "海报1" }
}

internal fun fmtBytes(n: Long): String = when {
    n < 1024 -> "$n B"
    n < 1024 * 1024 -> "%.1f KB".format(n / 1024.0)
    else -> "%.1f MB".format(n / 1024.0 / 1024.0)
}

/**
 * 解压存档 zip 到 dest（新目录，调用方保证不与正在用的副本重叠）。
 * 防路径穿越（含同前缀兄弟目录）、防文件数/解压总量失控，可取消。
 */
private fun unzipWorld(
    source: File, dest: File,
    cancelled: AtomicBoolean, onProgress: (Int) -> Unit
) {
    dest.deleteRecursively()
    if (!dest.mkdirs() && !dest.isDirectory) {
        throw IllegalStateException("建不了临时文件夹，检查一下手机空间")
    }
    val destPath = dest.canonicalPath
    // 解压总量上限：可用空间留 256MB 余量，防压缩包把手机塞满
    val usable = dest.parentFile?.usableSpace ?: Long.MAX_VALUE
    val sizeLimit = if (usable > 256L * 1024 * 1024) usable - 256L * 1024 * 1024 else usable
    var totalWritten = 0L
    if (!source.isFile) throw IllegalStateException("打不开这个存档文件（可能已被移动或删除）")
    // 记下大小/修改时间，解压完复核：文件在读取途中被改/没拷完
    // 单独报，不冒充存档损坏。
    val sizeBefore = source.length()
    val modifiedBefore = source.lastModified()
    // 先看文件头：不是 PK 开头根本不是 zip（选错文件/网易原档文件夹），
    // 与「是 zip 但截断/损坏」分开报（与 iOS 一致）。
    FileInputStream(source).use { head ->
        val b = ByteArray(2)
        val n = head.read(b)
        if (n < 2 || b[0] != 0x50.toByte() || b[1] != 0x4B.toByte()) {
            throw IllegalStateException("这不是存档压缩包（网易加密 zip / 解密 zip / .mcworld），确认选的是存档文件再试")
        }
    }
    val input = FileInputStream(source)
    try {
    ZipInputStream(BufferedInputStream(input)).use { zis ->
        var e: ZipEntry? = zis.nextEntry
        var count = 0
        val buf = ByteArray(64 * 1024)
        while (e != null) {
            if (cancelled.get()) throw IllegalStateException("已取消")
            if (++count > 200_000) throw IllegalStateException("存档文件数量太多了（超过 20 万个），暂时处理不了")
            // 个别工具用反斜杠做分隔符，统一成 / 再检查
            val entryName = e.name.replace('\\', '/')
            val out = File(dest, entryName)
            val outPath = out.canonicalPath
            if (outPath != destPath && !outPath.startsWith(destPath + File.separator)) {
                throw IllegalStateException("存档压缩包路径异常，已停止")
            }
            if (e.isDirectory) {
                out.mkdirs()
            } else if (outPath != destPath) {
                out.parentFile?.mkdirs()
                BufferedOutputStream(FileOutputStream(out)).use { os ->
                    while (true) {
                        if (cancelled.get()) throw IllegalStateException("已取消")
                        val n = zis.read(buf)
                        if (n < 0) break
                        totalWritten += n
                        if (totalWritten > sizeLimit) {
                            throw IllegalStateException("手机空间不够装下解压后的存档，清出一些空间再试")
                        }
                        os.write(buf, 0, n)
                    }
                }
            }
            if (count % 200 == 0) onProgress(count)
            e = zis.nextEntry
        }
        if (count == 0) {
            // 头是 PK 却读不出条目：文件没拷全/导出中断。
            throw IllegalStateException("存档文件不完整（可能拷贝截断），重新导出一份再试")
        }
        if (source.length() != sizeBefore ||
            source.lastModified() != modifiedBefore) {
            throw IllegalStateException("存档拷贝不完整，重新选择这个存档再试")
        }
    }
    } catch (e: ZipException) {
        val m = (e.message ?: "").lowercase(Locale.ROOT)
        throw IllegalStateException(when {
            "encrypt" in m || "password" in m -> "这个压缩包带密码，存档文件不该带密码，重新导出一份再试"
            "unsupported compression" in m || "unknown compression" in m ->
                "这个压缩包用了不支持的压缩方式，重新导出为 zip/.mcworld 再试"
            "eof" in m || "truncated" in m || "unexpected end" in m -> "存档文件不完整（可能拷贝截断），重新导出一份再试"
            else -> "存档压缩包已损坏，重新导出一份再试"
        })
    }
}

/** 在解压目录里定位存档根（含 db 文件夹和 level.dat）。
 *  有些打包工具会多套一两层文件夹，递归找 3 层；找到存档根就不再往里找
 *  （存档内部就算有备份世界也不算第二个）。目录数设上限防异常包拖死扫描。 */
private fun locateWorldRoot(dest: File): File {
    fun isWorld(dir: File) =
        File(dir, "db").isDirectory && File(dir, "level.dat").isFile
    val candidates = mutableListOf<File>()
    var visited = 0
    fun walk(dir: File, depth: Int) {
        if (isWorld(dir)) {
            candidates.add(dir)
            return
        }
        if (depth >= 3 || ++visited > 10_000) return
        dir.listFiles()?.forEach { child ->
            if (child.isDirectory) walk(child, depth + 1)
        }
    }
    walk(dest, 0)
    return when {
        candidates.size == 1 -> candidates[0]
        candidates.size > 1 ->
            throw IllegalStateException("压缩包里有多个存档，请只保留一个再选")
        else -> throw IllegalStateException(
            "压缩包里没找到存档数据（db 文件夹和 level.dat），确认选的是完整存档（网易加密 / 解密 zip / .mcworld）")
    }
}

/**
 * 把解压目录整目录打包（保留顶层文件夹、额外文件和空文件夹），可取消、报进度。
 * 调用方先写临时文件、成功再改名，失败不留半截 zip。
 */
private fun zipWorld(
    root: File, outFile: File,
    cancelled: AtomicBoolean,
    // 网易加密导出：worldRelPrefix 是存档根在 root 内的相对前缀（"" 或
    // "文件夹名/"），encryptKey 非空时 db 范围文件写魔数头+XOR，其余原样
    worldRelPrefix: String = "",
    encryptKey: ByteArray? = null,
    onProgress: (Int, Int) -> Unit
) {
    outFile.parentFile?.mkdirs()
    val entries = root.walkTopDown()
        .filter { it != root }
        .sortedBy { it.relativeTo(root).path }
        .toList()
    val fileCount = entries.count { it.isFile }
    var doneFiles = 0
    val buf = ByteArray(64 * 1024)
    ZipOutputStream(BufferedOutputStream(FileOutputStream(outFile))).use { zos ->
        for (f in entries) {
            if (cancelled.get()) throw IllegalStateException("已取消")
            val rel = f.relativeTo(root).path.replace(File.separatorChar, '/')
            if (f.isDirectory) {
                zos.putNextEntry(ZipEntry("$rel/"))
                zos.closeEntry()
            } else if (f.isFile) {
                zos.putNextEntry(ZipEntry(rel))
                // 是否加密只看存档根下的 db 直属文件名（LOCK/.log 不加密，
                // 与存档解密引擎同口径）；变量名避开界面状态同名遮蔽
                val dbFileName = if (encryptKey != null &&
                    rel.startsWith(worldRelPrefix + "db/")) {
                    rel.removePrefix(worldRelPrefix + "db/")
                        .takeIf { '/' !in it }
                } else null
                val encryptThis = dbFileName != null &&
                    SaveCryptoEngine.shouldEncryptDbFile(dbFileName)
                if (encryptThis) zos.write(SaveCryptoEngine.MAGIC)
                FileInputStream(f).use { ins ->
                    var position = 0L
                    while (true) {
                        if (cancelled.get()) throw IllegalStateException("已取消")
                        val n = ins.read(buf)
                        if (n < 0) break
                        if (encryptThis && encryptKey != null) {
                            SaveCryptoEngine.xorInto(
                                buf, 0, n, position, encryptKey)
                        }
                        position += n
                        zos.write(buf, 0, n)
                    }
                }
                zos.closeEntry()
                onProgress(++doneFiles, fileCount)
            }
        }
    }
}

/**
 * 按所选格式把解压副本打包成导出文件（完成页三选一共用）：
 * 先写临时文件、校验 zip/db/level.dat 与格式一致、成功才落正式名，
 * 旧导出清掉不堆积。网易加密用导入时反推的密钥（明文导入用默认密钥）。
 */
private fun packWorldExport(
    unzipped: File, world: File, outDir: File,
    format: SaveFormat, artBase: String, cryptoKeyText: String,
    cancelled: AtomicBoolean, onProgress: (Int, Int) -> Unit
): File {
    outDir.mkdirs()
    val out = File(outDir, exportFileName(format, artBase))
    val tmp = File(outDir, ".打包中.tmp")
    val worldRelPrefix = if (world == unzipped) "" else
        world.relativeTo(unzipped).path.replace(File.separatorChar, '/') + "/"
    val encryptKey = if (format == SaveFormat.NETEASE) {
        SaveCryptoEngine.parseKey(
            if (cryptoKeyText.isBlank()) null else cryptoKeyText)
    } else null
    try {
        zipWorld(unzipped, tmp, cancelled, worldRelPrefix, encryptKey, onProgress)
        SaveCryptoEngine.validateWorldZip(
            tmp, format == SaveFormat.NETEASE, false)
        if (!tmp.renameTo(out)) {
            tmp.copyTo(out, overwrite = true)
            tmp.delete()
        }
    } catch (e: Exception) {
        tmp.delete()
        throw e
    }
    outDir.listFiles()?.forEach { if (it != out) it.delete() }
    return out
}

/** 流式拷贝并 fsync（备份/注入临时文件落盘要真写进存储）。 */
private fun copyFileSync(source: File, target: File) {
    FileInputStream(source).use { input ->
        FileOutputStream(target).use { fos ->
            val out = BufferedOutputStream(fos)
            input.copyTo(out)
            out.flush()
            fos.channel.force(true)
        }
    }
}

/** 同目录原子替换：优先 ATOMIC_MOVE，文件系统不支持时退普通替换。 */
private fun atomicReplace(tmp: File, target: File) {
    try {
        Files.move(tmp.toPath(), target.toPath(),
            StandardCopyOption.ATOMIC_MOVE,
            StandardCopyOption.REPLACE_EXISTING)
    } catch (e: AtomicMoveNotSupportedException) {
        Files.move(tmp.toPath(), target.toPath(),
            StandardCopyOption.REPLACE_EXISTING)
    }
}

/** 用 .bak 备份恢复原文件：拷临时文件校验后原子替换，备份本身保留。 */
private fun restoreBackupToFile(backup: File, target: File) {
    val parent = target.parentFile
        ?: throw IllegalStateException("原存档位置打不开")
    val tmp = File(parent, ".地图画恢复中-${System.currentTimeMillis()}.tmp")
    try {
        copyFileSync(backup, tmp)
        SaveCryptoEngine.validateWorldZip(tmp, null, true)
        atomicReplace(tmp, target)
        SaveCryptoEngine.validateWorldZip(target, null, false)
    } catch (e: Exception) {
        tmp.delete()
        throw e
    }
}

/**
 * 直接注入原存档文件：同目录 .bak 备份（只保留最近一份）→ 写同目录
 * 临时文件并全量校验（zip CRC/db 魔数/level.dat）→ 原子替换 →
 * 复检。替换前失败原文件不动；替换中/后失败自动用 .bak 恢复。
 * 返回备份文件。调用方负责二次确认与忙碌状态。
 */
private fun injectToFile(output: File, target: File, format: SaveFormat): File {
    val parent = target.parentFile
        ?: throw IllegalStateException("原存档位置打不开，改用另外导出")
    if (!target.isFile) {
        throw IllegalStateException("原存档不在了（可能已被移动或删除），改用另外导出")
    }
    if (!parent.canWrite()) {
        throw IllegalStateException(
            "原存档所在文件夹写不进去（无权限或只读）：去授权「所有文件访问」，" +
                "或改用另外导出")
    }
    val stamp = System.currentTimeMillis()
    val backup = File(parent, target.name + ".bak")
    val backupTmp = File(parent, ".地图画备份中-$stamp.tmp")
    val tmp = File(parent, ".地图画注入中-$stamp.tmp")
    var replaced = false
    try {
        // 1) 备份：先拷临时文件再替换旧 .bak，拷一半失败不毁上一份备份
        copyFileSync(target, backupTmp)
        atomicReplace(backupTmp, backup)
        // 2) 临时文件：写完并全量校验才动原文件
        copyFileSync(output, tmp)
        SaveCryptoEngine.validateWorldZip(
            tmp, format == SaveFormat.NETEASE, true)
        // 3) 原子替换 + 复检
        atomicReplace(tmp, target)
        replaced = true
        SaveCryptoEngine.validateWorldZip(
            target, format == SaveFormat.NETEASE, false)
        return backup
    } catch (e: Exception) {
        backupTmp.delete()
        tmp.delete()
        if (replaced || !target.isFile) {
            // 已动过原文件：自动恢复备份，恢复结果如实报
            try {
                restoreBackupToFile(backup, target)
                throw IllegalStateException(
                    "直接注入失败，已自动用备份恢复原存档（备份保留在 " +
                        "${backup.name}）。原因：${e.message ?: "写入失败"}")
            } catch (restoreError: IllegalStateException) {
                if (restoreError.message?.contains("已自动用备份恢复") == true) {
                    throw restoreError
                }
                throw IllegalStateException(
                    "直接注入失败，自动恢复也失败了：手动把同目录的 " +
                        "${backup.name} 改名回 ${target.name} 即可恢复。" +
                        "原因：${e.message ?: "写入失败"}")
            } catch (restoreError: Exception) {
                throw IllegalStateException(
                    "直接注入失败，自动恢复也失败了：手动把同目录的 " +
                        "${backup.name} 改名回 ${target.name} 即可恢复。" +
                        "原因：${e.message ?: "写入失败"}")
            }
        }
        throw IllegalStateException(
            "直接注入失败，原存档没有被修改" +
                (if (backup.isFile) "（备份已留在 ${backup.name}）" else "") +
                "。原因：${e.message ?: "写入失败"}")
    }
}

private fun decodeBitmap(file: File): Bitmap {
    // 注意：这里两个 apply 的接收者字段（inJustDecodeBounds/inSampleSize/
    // inPreferredConfig）与外层变量无同名，不存在 Options().apply 遮蔽问题；
    // 真正踩过坑的是 MapArtEngine.Options 与界面状态同名（见预计增量处）。
    if (!file.isFile) {
        throw IllegalStateException("这张图片找不到了（可能已被移动或删除），重新选一张")
    }
    val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
    BitmapFactory.decodeFile(file.absolutePath, bounds)
    if (bounds.outWidth <= 0 || bounds.outHeight <= 0) {
        throw IllegalStateException("这张图片读不出来（可能是不支持的格式），换一张试试")
    }
    var sample = 1
    while (max(bounds.outWidth, bounds.outHeight) / sample > 4096) sample *= 2
    val opts = BitmapFactory.Options().apply {
        inSampleSize = sample
        inPreferredConfig = Bitmap.Config.ARGB_8888
    }
    val decoded = BitmapFactory.decodeFile(file.absolutePath, opts)
        ?: throw IllegalStateException("这张图片读不出来（可能是不支持的格式），换一张试试")
    val bmp = if (decoded.config == Bitmap.Config.ARGB_8888) decoded else {
        // copy 内存不够时返回 null，不能直接当非空 Bitmap 用
        val copied = decoded.copy(Bitmap.Config.ARGB_8888, false)
        decoded.recycle()
        copied ?: throw IllegalStateException("这张图片太大了，手机内存不够，换一张小一点的试试")
    }
    return applyExifOrientation(file, bmp)
}

/** BitmapFactory 不处理 EXIF 方向，拍照图可能横/倒；按 EXIF 校正（含镜像）。 */
private fun applyExifOrientation(file: File, bmp: Bitmap): Bitmap {
    val orientation = try {
        ExifInterface(file.absolutePath).getAttributeInt(
            ExifInterface.TAG_ORIENTATION, ExifInterface.ORIENTATION_NORMAL)
    } catch (e: Exception) {
        ExifInterface.ORIENTATION_NORMAL // PNG 等无 EXIF 格式直接原样
    }
    val matrix = Matrix()
    when (orientation) {
        ExifInterface.ORIENTATION_ROTATE_90 -> matrix.postRotate(90f)
        ExifInterface.ORIENTATION_ROTATE_180 -> matrix.postRotate(180f)
        ExifInterface.ORIENTATION_ROTATE_270 -> matrix.postRotate(270f)
        ExifInterface.ORIENTATION_FLIP_HORIZONTAL -> matrix.postScale(-1f, 1f)
        ExifInterface.ORIENTATION_FLIP_VERTICAL -> matrix.postScale(1f, -1f)
        ExifInterface.ORIENTATION_TRANSPOSE -> {
            matrix.postRotate(90f); matrix.postScale(-1f, 1f)
        }
        ExifInterface.ORIENTATION_TRANSVERSE -> {
            matrix.postRotate(270f); matrix.postScale(-1f, 1f)
        }
        else -> return bmp
    }
    val out = Bitmap.createBitmap(bmp, 0, 0, bmp.width, bmp.height, matrix, true)
    if (out !== bmp) bmp.recycle()
    return out
}

/** 源图顺时针旋转 90°（宽高互换），连点 4 次回原样。 */
private fun rotate90(src: Bitmap): Bitmap {
    val matrix = Matrix().apply { postRotate(90f) }
    return Bitmap.createBitmap(src, 0, 0, src.width, src.height, matrix, true)
}

/** 按适配方式把原图处理成 w*128 × h*128。 */
private fun processImage(src: Bitmap, w: Int, h: Int, adapt: Adapt, borderColor: Int): Bitmap {
    val tw = w * 128; val th = h * 128
    val out = Bitmap.createBitmap(tw, th, Bitmap.Config.ARGB_8888)
    val canvas = Canvas(out)
    val paint = Paint(Paint.ANTI_ALIAS_FLAG or Paint.FILTER_BITMAP_FLAG)
    when (adapt) {
        Adapt.STRETCH -> canvas.drawBitmap(src, null, android.graphics.Rect(0, 0, tw, th), paint)
        Adapt.CROP -> {
            val scale = max(tw.toFloat() / src.width, th.toFloat() / src.height)
            val dw = src.width * scale; val dh = src.height * scale
            val left = (tw - dw) / 2f; val top = (th - dh) / 2f
            canvas.drawBitmap(src, null,
                android.graphics.RectF(left, top, left + dw, top + dh), paint)
        }
        Adapt.FIT -> {
            canvas.drawColor(borderColor)
            val scale = min(tw.toFloat() / src.width, th.toFloat() / src.height)
            val dw = src.width * scale; val dh = src.height * scale
            val left = (tw - dw) / 2f; val top = (th - dh) / 2f
            canvas.drawBitmap(src, null,
                android.graphics.RectF(left, top, left + dw, top + dh), paint)
        }
    }
    return out
}

private fun averageEdgeColor(src: Bitmap): Int {
    val small = Bitmap.createScaledBitmap(src, 16, 16, true)
    var r = 0L; var g = 0L; var b = 0L; var n = 0
    for (x in 0 until 16) for (y in intArrayOf(0, 15)) {
        val c = small.getPixel(x, y)
        r += android.graphics.Color.red(c); g += android.graphics.Color.green(c)
        b += android.graphics.Color.blue(c); n++
    }
    return android.graphics.Color.rgb((r / n).toInt(), (g / n).toInt(), (b / n).toInt())
}

private fun tilesOf(processed: Bitmap, w: Int, h: Int): List<ByteArray> {
    val tiles = ArrayList<ByteArray>(w * h)
    val px = IntArray(128 * 128)
    for (row in 0 until h) for (col in 0 until w) {
        processed.getPixels(px, 0, 128, col * 128, row * 128, 128, 128)
        val bytes = ByteArray(128 * 128 * 4)
        for (i in px.indices) {
            val c = px[i]
            bytes[i * 4] = android.graphics.Color.red(c).toByte()
            bytes[i * 4 + 1] = android.graphics.Color.green(c).toByte()
            bytes[i * 4 + 2] = android.graphics.Color.blue(c).toByte()
            bytes[i * 4 + 3] = 255.toByte()
        }
        tiles.add(bytes)
    }
    return tiles
}

/**
 * 预览图：对拼图每个像素套与引擎 quantize 完全相同的量化
 * （RGB 掩码截断 5bit &0xF8、4bit &0xF0、8bit 不变，无舍入无还原展开；
 * alpha 压平 255，与 tilesOf 切块一致），显示像素与写入存档逐像素一致。
 * 只作用于显示副本；导入仍把未量化 processed 交给引擎量化，不双重量化。
 */
private fun quantizedPreview(processed: Bitmap, quantBits: Int): Bitmap {
    val mask = when (quantBits) {
        5 -> 0xF8
        4 -> 0xF0
        else -> 0xFF
    }
    val w = processed.width; val h = processed.height
    val px = IntArray(w * h)
    processed.getPixels(px, 0, w, 0, 0, w, h)
    for (i in px.indices) {
        val c = px[i]
        val r = android.graphics.Color.red(c) and mask
        val g = android.graphics.Color.green(c) and mask
        val b = android.graphics.Color.blue(c) and mask
        px[i] = (0xFF shl 24) or (r shl 16) or (g shl 8) or b
    }
    val out = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
    out.setPixels(px, 0, w, 0, 0, w, h)
    return out
}

@Composable
private fun App() {
    // 主题模式：0 跟随系统 / 1 浅色 / 2 深色。SharedPreferences 持久化，
    // 冷启动保留（rememberSaveable 只保进程恢复、冷启动会丢）。
    val appCtx = LocalContext.current
    var themeMode by remember {
        mutableIntStateOf(
            mapArtPrefs(appCtx).getInt("theme_mode", 0).coerceIn(0, 2))
    }
    val dark = when (themeMode) {
        1 -> false
        2 -> true
        else -> isSystemInDarkTheme()
    }
    // 同步 iOS 界面语言：浅纯白/深纯黑底、grouped 灰面板、绿强调。
    // 布局层主要走 proPalette(dark)，这里给对话框/输入框等 Material 组件兜底同色。
    val scheme = if (dark) darkColorScheme(
        primary = Color(0xFF30D158), onPrimary = Color.White,
        primaryContainer = Color(0xFF24402E), onPrimaryContainer = Color(0xFF8FE3AE),
        tertiaryContainer = Color(0xFF4A3A12), onTertiaryContainer = Color(0xFFF2D38A),
        background = Color(0xFF000000), onBackground = Color(0xFFFFFFFF),
        surface = Color(0xFF1C1C1E), onSurface = Color(0xFFFFFFFF),
        surfaceVariant = Color(0xFF2C2C2E), onSurfaceVariant = Color(0xFF98989F),
        error = Color(0xFFFF6961),
        outline = Color(0xFF38383A), outlineVariant = Color(0xFF2C2C2E)
    ) else lightColorScheme(
        primary = Color(0xFF1F9D4D), onPrimary = Color.White,
        primaryContainer = Color(0xFFDCF0E4), onPrimaryContainer = Color(0xFF0E5C34),
        tertiaryContainer = Color(0xFFFDF3D6), onTertiaryContainer = Color(0xFF92600A),
        background = Color(0xFFFFFFFF), onBackground = Color(0xFF000000),
        surface = Color(0xFFF2F2F7), onSurface = Color(0xFF000000),
        surfaceVariant = Color(0xFFE9E9EB), onSurfaceVariant = Color(0xFF6C6C70),
        error = Color(0xFFFF3B30),
        outline = Color(0xFFD1D1D6), outlineVariant = Color(0xFFE5E5EA)
    )
    // 状态栏/导航栏图标明暗必须跟应用主题走：平台主题是深色的
    // Theme.Material（默认白色图标），浅色界面下白图标落在近白背景上
    // 等于看不见；深浅切换（uiMode 在 configChanges 里、不重建）也要即时翻。
    val view = LocalView.current
    SideEffect {
        val window = (view.context as? Activity)?.window ?: return@SideEffect
        val controller = WindowCompat.getInsetsController(window, view)
        controller.isAppearanceLightStatusBars = !dark
        controller.isAppearanceLightNavigationBars = !dark
    }
    MaterialTheme(colorScheme = scheme) {
        Surface(Modifier.fillMaxSize(), color = MaterialTheme.colorScheme.background) {
            MainScreen(dark, themeMode) { mode ->
                themeMode = mode
                mapArtPrefs(appCtx).edit().putInt("theme_mode", mode).apply()
            }
        }
    }
}

@Composable
private fun MainScreen(dark: Boolean, themeMode: Int, onThemeMode: (Int) -> Unit) {
    val ctx = LocalContext.current
    val scope = rememberCoroutineScope()
    // 进程被杀恢复：设置/步骤/存档副本路径/结果快照都走 rememberSaveable，
    // configChanges 只覆盖旋转/深浅/字体，覆盖不了后台被系统回收
    // （选图/选存档时选择器在前台，正是本进程最容易被杀的时候）。
    val work = rememberSaveable(saver = WorkStateSaver) { WorkState() }

    var step by rememberSaveable { mutableIntStateOf(0) }
    var busy by remember { mutableStateOf<String?>(null) }
    var busyCanCancel by remember { mutableStateOf(true) }
    var cancelRequested by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }
    var notice by remember { mutableStateOf<String?>(null) }
    var copied by remember { mutableStateOf(false) }
    var rotating by remember { mutableStateOf(false) }
    val cancelled = remember { AtomicBoolean(false) }
    // 操作序号：过期的进度回调不能把已结束的忙碌弹窗又顶回来
    var activeOp by remember { mutableIntStateOf(0) }

    var saveLabel by rememberSaveable { mutableStateOf<String?>(null) }
    // List 而非 Set：rememberSaveable 默认保存只认 Bundle 可存类型
    var templateNames by rememberSaveable { mutableStateOf<List<String>>(emptyList()) }
    var image by remember { mutableStateOf<Bitmap?>(null) }
    var imageName by rememberSaveable { mutableStateOf<String?>(null) }
    var imageLabel by rememberSaveable { mutableStateOf<String?>(null) }
    // 图片本体不进 savedState（Bitmap 太大），存文件路径 + 旋转次数恢复时
    // 重解码；文件被移动/删除就清掉重选。
    var imagePathString by rememberSaveable { mutableStateOf<String?>(null) }
    var imageRotation by rememberSaveable { mutableIntStateOf(0) }
    // 图片代次：换图/旋转就 +1。预览与 pending 的一致性靠代次判断，
    // 不用 identityHashCode（32 位会撞、旧 Bitmap 回收后新图还可能复用同一哈希，
    // 撞上就会拿旧预览图导入/把 pending 当成当前设置）。
    var imageGen by rememberSaveable { mutableIntStateOf(0) }
    // 文件对话框已打开（含最小化）：防叠开、防忙碌中叠操作
    var pickerOpen by remember { mutableStateOf(false) }
    // 图片选择方式：0 未选过 / 1 本应用文件对话框 / 2 系统图片选择器，
    // SharedPreferences 记住上次选择，来源弹窗里标「上次用的」并排前面
    var imagePickerPref by remember {
        mutableIntStateOf(mapArtPrefs(ctx).getInt("image_picker", 0).coerceIn(0, 2))
    }
    var showImageSource by remember { mutableStateOf(false) }
    // 存档选择方式：0 未选过 / 1 本应用文件对话框 / 2 系统选择器（同图片）
    var savePickerPref by remember {
        mutableIntStateOf(mapArtPrefs(ctx).getInt("save_picker", 0).coerceIn(0, 2))
    }
    var showSaveSource by remember { mutableStateOf(false) }
    // 完成页写到哪里：false=另外导出（默认）/ true=直接注入原存档
    var destinationInject by rememberSaveable { mutableStateOf(false) }
    var showInjectConfirm by remember { mutableStateOf(false) }
    var showRestoreConfirm by remember { mutableStateOf(false) }
    var fileDialog by remember { mutableStateOf<FileDialogRequest?>(null) }
    var dialogMinimized by remember { mutableStateOf(false) }
    // 预览查看改画布缩放/平移（见 UI 状态 zoom/panX/panY），不再用滚动
    // 分享连点防重：分享没有结果回调可复位 pickerOpen，用时间戳挡双击双开
    var lastShareAt by remember { mutableLongStateOf(0L) }

    var gridW by rememberSaveable { mutableIntStateOf(4) }
    var gridH by rememberSaveable { mutableIntStateOf(4) }
    var quantBits by rememberSaveable { mutableIntStateOf(5) }
    var adapt by rememberSaveable(stateSaver = AdaptSaver) { mutableStateOf(Adapt.CROP) }
    var backing by rememberSaveable(stateSaver = BackingSaver) {
        mutableStateOf(MapArtEngine.Backing.SMOOTH_STONE)
    }
    var borderChoice by rememberSaveable { mutableIntStateOf(0) } // 0 平均色 1 黑 2 白
    var templateName by rememberSaveable { mutableStateOf("mapart:海报1") }
    var artName by rememberSaveable { mutableStateOf("海报1") }
    // 背包预置方块（与 MC 音乐工坊同款）：开关默认关，开关/方块类型/
    // 格子/数量/结构名是否跟随都走 SharedPreferences 冷启动保留。
    // 结构名跟随=显示并使用本次模板名；用户改过（follow=false）用改的，
    // 改空则引擎仍按模板名填。
    var presetEnabled by remember {
        mutableStateOf(mapArtPrefs(ctx).getBoolean("preset_enabled", false))
    }
    var presetBlockId by remember {
        mutableStateOf(
            mapArtPrefs(ctx).getString("preset_block", null)
                ?.takeIf { id -> PRESET_BLOCKS.any { it.first == id } }
                ?: "minecraft:structure_block")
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
    var estimate by remember { mutableLongStateOf(-1L) }
    // 估算失败态：与「计算中」分开，失败后不再假装还在算
    var estimateFailed by remember { mutableStateOf(false) }
    var processed by remember { mutableStateOf<Bitmap?>(null) }
    var processedKey by remember { mutableStateOf<String?>(null) }
    // 显示用预览（已量化，与写入存档像素一致）；processed 保持未量化供导入
    var preview by remember { mutableStateOf<Bitmap?>(null) }
    // 预览对应的设置 key（见 currentQuantPreviewKey）：key 对不上就是旧图，
    // 绝不拿旧量化预览冒充当前设置（改画质/旋转/宽高后尤其明显）
    var previewKey by remember { mutableStateOf<String?>(null) }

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
                    busy = if (total > 0) "$s（$done/$total）" else s
                }
            }
        }
        override fun isCancelled(): Boolean = cancelled.get()
    }

    // 当前设置对应的预览标识：预览算完且标识一致才允许导入，防拿旧图导入
    val currentPreviewKey = listOf(
        imageGen, gridW, gridH, adapt.ordinal, borderChoice
    ).joinToString("-")
    val previewMatches = processed != null && processedKey == currentPreviewKey
    // 量化预览 key = 图片代次+宽高+适配+边色（currentPreviewKey 已含）
    // + 画质 + 旋转次数；显示前必须与 previewKey 完全一致
    val currentQuantPreviewKey = "$currentPreviewKey-$quantBits-$imageRotation"
    val normalizedTemplate = normalizeTemplateName(templateName)
    val templateError = templateNameError(templateName)
    val artError = artNameError(artName)
    // 撞名按规范化名比（与 iOS 一致）：存档里已有 MapArt:x 时，
    // 输入 mapart:x 也是撞名，原始集合 contains 会漏检。
    val templateTaken = templateNames.any { normalizeTemplateName(it) == normalizedTemplate }
    val effectiveArt = artName.trim().ifBlank {
        normalizedTemplate.substringAfter(':', normalizedTemplate)
    }
    // 预置结构方块的有效结构名：跟随时=本次模板名，改过用改的（改空回模板名）
    val effectivePresetStructure = if (presetStructureFollow) normalizedTemplate
        else presetStructureName.trim().ifBlank { normalizedTemplate }
    val presetStructureError = if (presetEnabled &&
        presetBlockId == "minecraft:structure_block" &&
        !presetStructureFollow && presetStructureName.isNotBlank()) {
        templateNameError(presetStructureName)?.replace("模板名", "结构名")
    } else null
    // importKey 用 processedKey（含图片代次/宽高/适配/边色）而非 Bitmap 身份：
    // 打包失败后改设置再改回来，processed 是新 Bitmap 但 processedKey 相同，
    // pending 仍能认出来只重新打包；用身份哈希则认不出、还被撞名挡死。
    val importKey = listOf(
        normalizedTemplate, effectiveArt, gridW, gridH, quantBits,
        backing.name, processedKey ?: "",
        // 预置参数进 key：打包失败后改了预置再点导入，不能拿没预置/
        // 旧预置的 pending 冒充当前设置只重新打包
        if (presetEnabled) "preset|$presetBlockId|$presetSlot|$presetCount|" +
            effectivePresetStructure else "preset-off"
    ).joinToString("|")
    val pendingMatches = work.pendingResult != null && work.pendingKey == importKey

    // 进程被杀/重建后恢复：副本目录可能已被清（全新启动清理/系统清数据），
    // 先校验再用；图片按保存的路径重解码并重放旋转次数。
    LaunchedEffect(Unit) {
        // 恢复值兜底：异常值（旧版本/状态损坏）先夹回合法范围，
        // 免得宽高 0 让预览直接抛错、画质异常值与显示对不上
        step = step.coerceIn(0, 2)
        gridW = gridW.coerceIn(1, 16)
        gridH = gridH.coerceIn(1, 16)
        if (quantBits != 8 && quantBits != 5 && quantBits != 4) quantBits = 5
        borderChoice = borderChoice.coerceIn(0, 2)
        imageRotation = ((imageRotation % 4) + 4) % 4
        // 旧版 content:// 存档位置新版用不了：清空存档状态提示重选（不崩）。
        // 完成页且导出还在时保留完成页（还能保存/分享），只清存档侧。
        if (work.restoredLegacySave) {
            work.restoredLegacySave = false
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
            if (step == 1 || (step == 2 && work.outputFile?.isFile != true)) step = 0
            if (step < 2) error = "旧版本选的存档位置新版用不了，重新打开一次存档"
        }
        val world = work.worldDir
        if (world != null && !File(world, "db").isDirectory) {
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
            // 完成页且导出还在时保留完成页（还能保存/分享），否则回第一步
            if (step == 1 || (step == 2 && work.outputFile?.isFile != true)) step = 0
        }
        val pathStr = imagePathString
        if (image == null && pathStr != null) {
            if (pathStr.startsWith("content://") ||
                pathStr.startsWith("file://") || !File(pathStr).isFile) {
                // 旧版 content:// 或文件已不在：清掉提示重选，存档/设置保留
                imagePathString = null; imageName = null; imageLabel = null
                if (step == 1) step = 0
                if (step < 2) error = "之前选的图片找不到了，重新选一张（存档和设置还在）"
            } else {
            val op = beginOp(canCancel = false)
            busy = "正在恢复图片…"
            try {
                val rotations = imageRotation
                val bmp = withContext(Dispatchers.IO) {
                    var b = decodeBitmap(File(pathStr))
                    // 中间图及时回收：大图连转 3 次不回收会同时占几份内存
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
                }
            } catch (e: CancellationException) {
                throw e
            } catch (e: OutOfMemoryError) {
                imagePathString = null; imageName = null; imageLabel = null
                if (step == 1) step = 0
                if (step < 2) error = "之前选的图片恢复不出来了，重新选一张（存档和设置还在）"
            } catch (e: Exception) {
                // 文件被移动/删除或读不出来，清掉让用户重选，
                // 存档副本与设置都保留，不用从头来。
                imagePathString = null; imageName = null; imageLabel = null
                if (step == 1) step = 0
                if (step < 2) error = "之前选的图片恢复不出来了，重新选一张（存档和设置还在）"
            } finally { endOp(op) }
            }
        }
        // 设置页必须同时有存档副本和图片，缺一就回第一步，不留半恢复状态
        if (step == 1 && (work.worldDir == null || image == null)) step = 0
    }

    // ---------- 文件对话框回调（Windows 式自研对话框，见 FileDialog.kt） ----------
    // 对话框确认后关对话框再走原流程；忙碌中打不开对话框（openFileDialog 挡）。

    fun openSaveFile(
        file: File,
        sourceUri: String? = null,
        uriWritable: Boolean = false,
        displayName: String = file.name
    ) {
        if (busy != null) return
        val op = beginOp(canCancel = true)
        // busy 同步置位（不等协程调度）：防连点间隙重复触发操作
        busy = "正在解压存档…"
        scope.launch {
            // 解压到新目录，全部成功才换掉旧副本；失败/取消不丢之前选好的存档
            val staging = File(ctx.filesDir, "work/world-${System.currentTimeMillis()}")
            var adopted = false
            try {
                val name = displayName.ifBlank { "存档.zip" }
                val size = file.length()
                val lastProgressAt = AtomicLong(0)
                // 解压 -> 定位存档根 -> 按 db 魔数分流：网易加密就地解密
                // 副本（原文件不动），明文按后缀分解密 zip / .mcworld
                val opened = withContext(Dispatchers.IO) {
                    unzipWorld(file, staging, cancelled) { count ->
                        // 进度节流：大存档文件多时不每 200 个就往主线程发一条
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
                // 系统选择器的文件只有 Uri（注入靠授权写回），本应用对话框
                // 选的记真实路径（注入靠同目录 .bak+原子替换）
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
                work.backupPath = null
                work.injected = false
                destinationInject = false
                work.saveName = name; work.saveSize = size
                work.mapCount = info.mapCount
                work.outputFile = null
                work.result = null
                work.resultEstimate = -1L
                work.pendingResult = null
                work.pendingKey = null
                adopted = true
                templateNames = info.templateNames.toList()
                saveLabel = if (size > 0)
                    "$name · ${saveFormatLabel(opened.second)} · " +
                        "${fmtBytes(size)} · 地图记录 ${info.mapCount} 条"
                else "$name · ${saveFormatLabel(opened.second)} · " +
                    "地图记录 ${info.mapCount} 条"
                // 清掉旧副本和历次残留的解压目录，只留当前这份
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

    fun openImageFile(file: File, displayName: String = file.name) {
        if (busy != null) return
        val op = beginOp(canCancel = true)
        busy = "正在读取图片…"
        scope.launch {
            try {
                val bmp = withContext(Dispatchers.IO) { decodeBitmap(file) }
                // 读取途中点了取消就丢弃这张，保留之前选的图
                if (!cancelled.get()) {
                    // 不手动 recycle 旧图：后台预览可能还在读它，交给系统回收
                    image = bmp
                    imageGen++
                    imagePathString = file.absolutePath
                    imageRotation = 0
                    val name = displayName.ifBlank { "图片" }
                    imageName = name
                    imageLabel = "$name · ${bmp.width}×${bmp.height}"
                    // 换了新图：旧图的实际增量/完成页结果作废，不再冒充新图的
                    // （旧导出文件本身保留，保存/分享仍可用）
                    work.result = null
                    work.resultEstimate = -1L
                    // 按比例推荐宽高（总块数约 16）
                    val aspect = bmp.width.toFloat() / bmp.height
                    val hh = sqrt(16f / aspect).roundToInt().coerceIn(1, 16)
                    val ww = (hh * aspect).roundToInt().coerceIn(1, 16)
                    gridW = ww; gridH = hh
                }
            } catch (e: CancellationException) {
                throw e
            } catch (e: OutOfMemoryError) {
                if (!cancelled.get()) {
                    error = "这张图片太大了，手机内存不够，换一张小一点的试试"
                }
            } catch (e: Exception) {
                // 读取途中点了取消：解码停不下来但结果已丢弃，不再报错吓人
                if (!cancelled.get()) error = friendlyError(e, "图片读取失败")
            } finally { endOp(op) }
        }
    }

    /** 真正写副本：先写同目录临时文件，成功才落到目标名，失败不留半截、
     *  也不毁掉要覆盖的旧文件。保存途中取消会留半截，所以不给取消按钮。 */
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
                    // 覆盖时先把旧文件改名备份、新文件落位成功才删备份：
                    // 中途失败能把旧文件还原，不出现「旧的删了新的没写成」
                    var backup: File? = null
                    try {
                        FileInputStream(out).use { input ->
                            BufferedOutputStream(FileOutputStream(tmp)).use { os ->
                                input.copyTo(os)
                            }
                        }
                        if (target.exists()) {
                            val bak = File(parent, ".地图画备份-$stamp.tmp")
                            if (!target.renameTo(bak)) {
                                throw IllegalStateException(
                                    "覆盖不了「${target.name}」（可能只读或被占用），换个名字")
                            }
                            backup = bak
                        }
                        if (!tmp.renameTo(target)) {
                            // 跨文件系统等 rename 失败时退回直拷
                            FileInputStream(tmp).use { input ->
                                BufferedOutputStream(
                                    FileOutputStream(target)).use { os ->
                                    input.copyTo(os)
                                }
                            }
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
                notice = "新存档已保存到 ${target.absolutePath}"
            } catch (e: CancellationException) {
                throw e
            } catch (e: SecurityException) {
                error = "没有权限写这个位置，去授权「所有文件访问」或换个文件夹保存"
            } catch (e: IOException) {
                error = if (e.message?.contains("No space", ignoreCase = true) == true)
                    "手机空间不够，清出一些空间再试"
                else "保存失败：这个位置写不进去（可能只读或无权限），换个文件夹试试"
            } catch (e: Exception) {
                error = friendlyError(e, "保存失败")
            } finally { endOp(op) }
        }
    }

    fun saveCopyTo(target: File) {
        // 防覆盖原存档（对话框内已拦一道，这里再兜底一层）：
        // 真实路径相同直接拒；同名同大小启发式走二次确认。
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
        // 同名同大小启发式已在对话框覆盖确认里警告，这里不再叠一层确认
        writeSaveCopy(target)
    }

    // 预览在后台算（大图缩放不在主线程卡界面），选项连点时防抖、旧结果丢弃
    LaunchedEffect(image, gridW, gridH, adapt, borderChoice) {
        val src = image
        if (src == null) {
            processed = null; processedKey = null
            return@LaunchedEffect
        }
        val key = currentPreviewKey
        val w = gridW; val h = gridH; val ad = adapt; val bc = borderChoice
        delay(100)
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
            error = "预览生成时内存不够，减小宽高再试"
        } catch (e: Exception) {
            error = friendlyError(e, "预览生成失败")
        }
    }
    // 显示预览随拼图/画质重算量化（后台算，切画质预览立即跟着变）
    LaunchedEffect(processed, quantBits) {
        val p = processed
        if (p == null) {
            preview = null
            previewKey = null
            return@LaunchedEffect
        }
        val q = quantBits
        // key 按这张拼图实际对应的设置算（processedKey），不是当前设置：
        // 拼图本身已过期时算出的预览 key 必然与当前 key 对不上，不会显示
        val keyForThis = processedKey?.let { "$it-$q-$imageRotation" }
        try {
            val bmp = withContext(Dispatchers.Default) { quantizedPreview(p, q) }
            preview = bmp
            previewKey = keyForThis
        } catch (e: CancellationException) {
            throw e
        } catch (e: OutOfMemoryError) {
            previewKey = null
            error = "预览生成时内存不够，减小宽高再试"
        } catch (e: Exception) {
            previewKey = null
            error = friendlyError(e, "预览生成失败")
        }
    }
    // 预计增量随预览/画质/背板重算；重算期间显示「计算中」，不拿旧数冒充
    LaunchedEffect(processed, quantBits, backing, effectiveArt) {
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
        // 改名打字也会触发重算，防抖放宽到 200ms，旧估算可取消不堵线程
        delay(200)
        try {
            val job = currentCoroutineContext()[Job]
            estimate = withContext(Dispatchers.Default) {
                val w = p.width / 128; val h = p.height / 128
                val tiles = tilesOf(p, w, h)
                // 必须显式 o.xxx 赋值：apply 里 quantBits/templateName/artName/backing
                // 会被同名界面状态变量遮蔽，赋值写进状态、Options 字段全是默认值
                // （曾导致导入报「量化档位只支持 8/5/4 bit」、模板名被覆盖成 mapart:x）
                val o = MapArtEngine.Options()
                o.width = w; o.height = h; o.quantBits = q
                o.templateName = "mapart:x"; o.artName = artForEstimate; o.backing = bk
                // 可取消估算：连改画质/背板时旧估算逐块 deflate 立即停，
                // 不堵 Default 线程池拖住新预览。取消返回 -1 时保持「计算中」。
                val delta = MapArtEngine.estimateDelta(tiles, o, object : MapArtEngine.Progress {
                    override fun onProgress(s: String, done: Long, total: Long) {}
                    override fun isCancelled(): Boolean = job?.isActive != true
                })
                if (delta < 0) -1L else (delta * 1.15).toLong()
            }
            // 引擎返回负数（非取消：取消会在 withContext 处抛
            // CancellationException）就是估算失败，别一直显示「计算中」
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

    // 旋转源图 90°（后台转，防连点）：宽高块数互换保持墙面比例
    fun rotateImage() {
        val src = image ?: return
        if (rotating || busy != null || pickerOpen) return
        rotating = true
        val w0 = gridW; val h0 = gridH
        scope.launch {
            try {
                val rotated = withContext(Dispatchers.Default) { rotate90(src) }
                // 旋转途中换了图就丢弃这次结果，不覆盖新图
                if (image === src) {
                    image = rotated
                    imageGen++
                    imageRotation = (imageRotation + 1) % 4
                    // 旋转途中用户改过宽高就保留用户的，不互换覆盖
                    if (gridW == w0 && gridH == h0) {
                        gridW = h0; gridH = w0
                    }
                    imageName?.let {
                        imageLabel = "$it · ${rotated.width}×${rotated.height}"
                    }
                    // 旋转后画面已变，旧实际增量同样作废
                    work.result = null
                    work.resultEstimate = -1L
                }
            } catch (e: CancellationException) {
                throw e
            } catch (e: OutOfMemoryError) {
                error = "图片太大了，旋转时内存不够"
            } catch (e: Exception) {
                error = friendlyError(e, "旋转失败")
            } finally { rotating = false }
        }
    }

    fun doImport() {
        if (busy != null || rotating || pickerOpen) return
        val root = work.worldDir ?: return
        val unzipped = work.unzippedDir ?: return
        val p = processed ?: return
        if (!previewMatches || templateError != null || artError != null) return
        if (presetStructureError != null) return
        if (templateTaken && !pendingMatches) return
        // 点击这一刻把设置全部定格，后台只用定格值；画质定格值只可能是 8/5/4
        val w = gridW; val h = gridH
        val q = if (quantBits == 8 || quantBits == 4) quantBits else 5
        val bk = backing
        val tpl = normalizedTemplate; val art = effectiveArt
        val presetOn = presetEnabled
        val presetBlock = presetBlockId
        val presetSlotSnapshot = presetSlot
        val presetCountSnapshot = presetCount
        val presetStructureSnapshot = effectivePresetStructure
        val key = importKey
        // 完成页预计增量用导入这一刻的快照，之后改设置不回改完成页数字；
        // 当时没算出来（-1/失败）就记 -1，完成页只显示实际
        val estimateSnapshot = if (estimate >= 0 && !estimateFailed) estimate else -1L
        // 导出格式默认跟随导入格式、写到哪里默认另外导出（完成页可改）
        val formatSnapshot = work.sourceFormat
        val cryptoKeySnapshot = work.cryptoKeyText
        val artBaseSnapshot = sanitizeArtBase(art)
        work.outputFormat = formatSnapshot
        destinationInject = false
        val op = beginOp(canCancel = true)
        busy = "正在导入…"
        scope.launch {
            work.outputFile = null // 旧导出即将被清掉，不留失效路径
            var engineDone = pendingMatches
            try {
                val result = withContext(Dispatchers.IO) {
                    val r = if (pendingMatches) {
                        work.pendingResult!!
                    } else {
                        val tiles = tilesOf(p, w, h)
                        // 显式 o.xxx 赋值，理由同预计增量处（apply 同名遮蔽）
                        val o = MapArtEngine.Options()
                        o.width = w; o.height = h; o.quantBits = q
                        o.templateName = tpl; o.artName = art; o.backing = bk
                        o.presetEnabled = presetOn
                        o.presetBlockId = presetBlock
                        o.presetSlot = presetSlotSnapshot
                        o.presetCount = presetCountSnapshot
                        o.presetStructureName = presetStructureSnapshot
                        val imported = MapArtEngine.importTiles(
                            File(root, "db"), tiles, o, progress(op))
                        work.pendingResult = imported
                        work.pendingKey = key
                        imported
                    }
                    engineDone = true
                    // 按导入格式打包（网易加密就加密回去）：先临时文件、
                    // 校验、成功才落正式名，旧导出清掉不堆积。放 filesDir
                    // 不放 cacheDir：cache 会被系统在存储紧张时清掉，导出
                    // 丢了完成页就保存/分享不了、也没有重打包入口。
                    val outDir = File(ctx.filesDir, "exports")
                    val lastProgressAt = AtomicLong(0)
                    val out = packWorldExport(
                        unzipped, root, outDir, formatSnapshot,
                        artBaseSnapshot, cryptoKeySnapshot, cancelled
                    ) { done, total ->
                        // 进度节流：文件多时不逐个往主线程发更新
                        val now = System.currentTimeMillis()
                        if (done == total || now - lastProgressAt.get() >= 200) {
                            lastProgressAt.set(now)
                            scope.launch {
                                if (activeOp == op && busy != null && !cancelRequested) {
                                    busy = "正在打包新存档…（$done/$total）"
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
                step = 2
            } catch (e: CancellationException) {
                throw e
            } catch (e: OutOfMemoryError) {
                error = if (engineDone)
                    "打包时内存不够。地图画已经写入存档副本，不要改设置，再点一次「导入到存档副本」只会重新打包"
                else "拼图太大了，导入时内存不够，减小宽高或换省体积再试"
                if (engineDone) templateNames = (templateNames + tpl).distinct()
            } catch (e: Exception) {
                // 引擎已写入但打包失败/取消：模板已在副本里，提示只重新打包
                if (engineDone) {
                    templateNames = (templateNames + tpl).distinct()
                    error = friendlyError(e, "打包新存档失败") +
                        "。地图画已经写入存档副本，不要改设置，再点一次「导入到存档副本」只会重新打包"
                } else if (!isCancelError(e)) {
                    error = friendlyError(e, "导入失败，原存档没有被修改")
                }
            } finally { endOp(op) }
        }
    }

    /** 完成页切换导出格式：按新格式重新打包副本，失败保留旧导出。 */
    fun repackExport(format: SaveFormat) {
        if (busy != null || pickerOpen) return
        val root = work.worldDir ?: return
        val unzipped = work.unzippedDir ?: return
        if (format == work.outputFormat && work.outputFile?.isFile == true) return
        val artBase = sanitizeArtBase(
            work.resultArt.ifBlank {
                work.resultTemplate.substringAfter(':', "海报1")
            })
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
            } catch (e: CancellationException) {
                throw e
            } catch (e: OutOfMemoryError) {
                error = "打包时内存不够，关掉其他应用再试（旧导出还在）"
            } catch (e: Exception) {
                if (!isCancelError(e)) {
                    error = friendlyError(e, "按${saveFormatLabel(format)}打包失败") +
                        "（旧导出还在）"
                }
            } finally { endOp(op) }
        }
    }

    /** 点直接注入：先查写回条件，没授权当场引导，不进确认框装样子。 */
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
                    "或改用另外导出")
        os.use { out ->
            FileInputStream(source).use { ins -> ins.copyTo(out) }
            out.flush()
        }
    }

    /** 把 Uri 内容读回缓存临时文件做全量校验（zip CRC/db/level.dat）。 */
    fun validateUriContent(uri: Uri, format: SaveFormat?) {
        val dir = File(ctx.cacheDir, "inject-check").apply { mkdirs() }
        val tmp = File(dir, ".校验中-${System.currentTimeMillis()}.tmp")
        try {
            val input = ctx.contentResolver.openInputStream(uri)
                ?: throw IllegalStateException("写回后读不回原存档校验")
            input.use { ins ->
                BufferedOutputStream(FileOutputStream(tmp)).use { os ->
                    ins.copyTo(os)
                }
            }
            SaveCryptoEngine.validateWorldZip(
                tmp, format?.let { it == SaveFormat.NETEASE }, true)
        } finally {
            tmp.delete()
        }
    }

    /**
     * 系统选择器文件的注入写回：单文件授权建不了同目录 .bak，
     * 备份放应用文件区 backups/（只保留最近一份）；写回靠 Uri
     * 授权流，写完读回全量校验，失败用备份写回恢复。
     */
    fun injectToUri(
        output: File, uri: Uri, format: SaveFormat, saveName: String
    ): File {
        val backupDir = File(ctx.filesDir, "backups").apply { mkdirs() }
        val backup = File(backupDir, sanitizeArtBase(saveName) + ".bak")
        val backupTmp = File(backupDir,
            ".地图画备份中-${System.currentTimeMillis()}.tmp")
        var writeStarted = false
        try {
            // 1) 备份当前原文件内容（读不到就中止，绝不先写后备）
            val input = ctx.contentResolver.openInputStream(uri)
                ?: throw IllegalStateException(
                    "原存档打不开了（授权可能已失效），重新用系统选择器选一次，" +
                        "或改用另外导出")
            input.use { ins ->
                FileOutputStream(backupTmp).use { fos ->
                    val os = BufferedOutputStream(fos)
                    ins.copyTo(os)
                    os.flush()
                    fos.channel.force(true)
                }
            }
            atomicReplace(backupTmp, backup)
            // 2) 导出文件先全量校验，再动原文件
            SaveCryptoEngine.validateWorldZip(
                output, format == SaveFormat.NETEASE, true)
            // 3) 授权流写回（"wt" 截断重写）+ 读回校验；截断一开始
            // 就算动过原文件，写一半失败也要走备份恢复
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
                            "（备份保留在 ${backup.absolutePath}）。" +
                            "原因：${e.message ?: "写入失败"}")
                } catch (restoreError: IllegalStateException) {
                    if (restoreError.message?.contains("已自动用备份恢复") == true) {
                        throw restoreError
                    }
                    throw IllegalStateException(
                        "直接注入失败，自动恢复也失败了：备份在 " +
                            "${backup.absolutePath}，手动用它覆盖原存档即可恢复。" +
                            "原因：${e.message ?: "写入失败"}")
                }
            }
            throw IllegalStateException(
                "直接注入失败，原存档没有被修改。原因：${e.message ?: "写入失败"}")
        }
    }

    fun doInject() {
        if (busy != null) return
        val out = work.outputFile ?: return
        val format = work.outputFormat
        val savePathSnapshot = work.savePath
        val saveUriSnapshot = work.saveUri
        val saveNameSnapshot = work.saveName
        // 注入中途不能取消：备份/替换/恢复必须一口气走完
        val op = beginOp(canCancel = false)
        busy = "正在直接注入原存档…"
        scope.launch {
            try {
                val backup = withContext(Dispatchers.IO) {
                    if (saveUriSnapshot != null) {
                        injectToUri(out, Uri.parse(saveUriSnapshot),
                            format, saveNameSnapshot)
                    } else {
                        injectToFile(out, File(savePathSnapshot!!), format)
                    }
                }
                work.backupPath = backup.absolutePath
                work.injected = true
                notice = "已直接注入原存档「$saveNameSnapshot」" +
                    "（${saveFormatLabel(format)}）。原文件备份在 " +
                    "${backup.absolutePath}，完成页可恢复备份"
            } catch (e: CancellationException) {
                throw e
            } catch (e: SecurityException) {
                error = "没有权限写回原存档：去授权「所有文件访问」，" +
                    "或重新用系统选择器选这个文件并允许写入，或改用另外导出"
            } catch (e: Exception) {
                error = friendlyError(e, "直接注入失败")
            } finally { endOp(op) }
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
                                    "备份在 ${backup.absolutePath}")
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
                notice = "已用备份恢复原存档「$saveNameSnapshot」" +
                    "（备份 .bak 仍保留，可再次恢复）"
            } catch (e: CancellationException) {
                throw e
            } catch (e: SecurityException) {
                error = "没有权限写回原存档：去授权「所有文件访问」，" +
                    "或重新用系统选择器选这个文件并允许写入"
            } catch (e: Exception) {
                error = friendlyError(e, "恢复备份失败")
            } finally { endOp(op) }
        }
    }

    /** 打开文件对话框：忙碌中/已打开（含最小化）不叠开。 */
    fun openFileDialog(request: FileDialogRequest) {
        if (pickerOpen) {
            // 对话框最小化时再按打开/保存（或 Ctrl+O/S）：先恢复它，
            // 不叠开第二个，也不装作没反应
            if (dialogMinimized) dialogMinimized = false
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

    // ---------- 电脑专业软件风 UI 状态（布局层专用，不碰导入逻辑） ----------
    var showLeft by rememberSaveable { mutableStateOf(true) }
    var showRight by rememberSaveable { mutableStateOf(true) }
    var drawerLeft by remember { mutableStateOf(false) }
    var drawerRight by remember { mutableStateOf(false) }
    // 当前布局档（BoxWithConstraints 里回写）：返回键只关看得见的抽屉，
    // 抽屉开着旋转到宽屏后它变成内嵌栏，返回键不该先吞一按关空气
    var layoutWide by remember { mutableStateOf(false) }
    var layoutMedium by remember { mutableStateOf(false) }
    var fullscreen by rememberSaveable { mutableStateOf(false) }
    var zoom by rememberSaveable { mutableFloatStateOf(1f) }
    LaunchedEffect(Unit) { zoom = zoom.coerceIn(0.25f, 4f) }
    // pan 与 zoom 一样进 savedState：进程被杀恢复后缩放和平移一致，不跳回
    var panX by rememberSaveable { mutableFloatStateOf(0f) }
    var panY by rememberSaveable { mutableFloatStateOf(0f) }
    var selRow by rememberSaveable { mutableIntStateOf(-1) }
    var selCol by rememberSaveable { mutableIntStateOf(-1) }
    var confirmKind by remember { mutableStateOf<String?>(null) }
    var infoTitle by remember { mutableStateOf<String?>(null) }
    var infoBody by remember { mutableStateOf("") }
    val pal = proPalette(dark)
    val activity = ctx as? Activity
    val selValid = selRow in 0 until gridH && selCol in 0 until gridW
    val importReady = busy == null && !rotating && !pickerOpen &&
        work.worldDir != null &&
        previewMatches && templateError == null && artError == null &&
        presetStructureError == null &&
        (!templateTaken || pendingMatches)
    // 导出文件真在才算有输出：进程恢复后文件可能已被清，
    // 只看路径非空会让保存/分享按钮亮着、点了才报错
    val hasOutputFile = work.outputFile?.isFile == true
    val missingHint: String? = when {
        work.worldDir == null && image == null -> "先打开存档并选择图片"
        work.worldDir == null -> "还差打开存档"
        image == null -> "还差选择图片"
        !previewMatches -> "预览生成中…"
        templateTaken && !pendingMatches -> "模板名撞名，换个名字"
        templateError != null -> templateError
        artError != null -> artError
        presetStructureError != null -> presetStructureError
        else -> null
    }
    val quantLabel = when (quantBits) {
        8 -> "原图 · 8bit"; 4 -> "省体积 · 4bit"; else -> "均衡 · 5bit"
    }
    val adaptLabel = when (adapt) {
        Adapt.CROP -> "裁剪填满"; Adapt.FIT -> "留边适配"; Adapt.STRETCH -> "拉伸填满"
    }
    val borderLabel = when (borderChoice) { 1 -> "黑"; 2 -> "白"; else -> "平均色" }
    val estimating = estimate < 0 || !previewMatches
    val estimateText = when {
        image == null -> "—"
        estimateFailed && previewMatches -> "估算失败"
        estimating -> "计算中…"
        else -> "+${fmtBytes(estimate)}"
    }

    // 全屏沉浸（标题栏 ▢ / 视图菜单）：隐藏系统栏，边缘滑动可临时唤出；
    // 恢复时 show 回来。图标明暗仍由 App() 的 SideEffect 管，互不覆盖。
    val uiView = LocalView.current
    SideEffect {
        val window = (uiView.context as? Activity)?.window ?: return@SideEffect
        val controller = WindowCompat.getInsetsController(window, uiView)
        controller.systemBarsBehavior =
            WindowInsetsControllerCompat.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
        if (fullscreen) controller.hide(WindowInsetsCompat.Type.systemBars())
        else controller.show(WindowInsetsCompat.Type.systemBars())
    }
    // 换图/旋转后画布回 100% 居中，不带着旧平移看新图
    LaunchedEffect(imageGen) {
        zoom = 1f; panX = 0f; panY = 0f
    }

    fun showInfo(title: String, body: String) {
        infoTitle = title; infoBody = body
    }

    fun rememberSavePicker(pref: Int) {
        savePickerPref = pref
        mapArtPrefs(ctx).edit().putInt("save_picker", pref).apply()
    }

    fun openSaveInApp() {
        rememberSavePicker(1)
        openFileDialog(
            FileDialogRequest(
                FileDialogMode.OPEN_SAVE,
                lastDirFor(ctx, FileDialogMode.OPEN_SAVE).absolutePath))
    }

    /** 点「打开存档」先选来源：本应用对话框 / 系统选择器，上次用的排前面。 */
    fun openSave() {
        if (busy != null || pickerOpen) return
        showSaveSource = true
    }
    fun rememberImagePicker(pref: Int) {
        imagePickerPref = pref
        mapArtPrefs(ctx).edit().putInt("image_picker", pref).apply()
    }

    fun openImageInApp() {
        rememberImagePicker(1)
        openFileDialog(
            FileDialogRequest(
                FileDialogMode.OPEN_IMAGE,
                lastDirFor(ctx, FileDialogMode.OPEN_IMAGE).absolutePath))
    }

    /** 系统选择器选回的 Uri：先完整拷贝到应用缓存再走原解码链路
     *  （EXIF 旋转/大图采样/HEIC 都在 decodeBitmap 里），拷贝校验大小，
     *  不完整不冒充图片损坏。取消选择不进这里、不报错。 */
    fun openSystemImage(uri: Uri) {
        if (busy != null) return
        val op = beginOp(canCancel = true)
        busy = "正在读取图片…"
        scope.launch {
            try {
                val (copied, displayName) = withContext(Dispatchers.IO) {
                    var name = "图片"
                    var expectedSize = -1L
                    ctx.contentResolver.query(uri,
                        arrayOf(OpenableColumns.DISPLAY_NAME,
                            OpenableColumns.SIZE), null, null, null)?.use { c ->
                        if (c.moveToFirst()) {
                            val ni = c.getColumnIndex(
                                OpenableColumns.DISPLAY_NAME)
                            if (ni >= 0 && !c.isNull(ni)) {
                                name = c.getString(ni)?.ifBlank { "图片" }
                                    ?: "图片"
                            }
                            val si = c.getColumnIndex(OpenableColumns.SIZE)
                            if (si >= 0 && !c.isNull(si)) {
                                expectedSize = c.getLong(si)
                            }
                        }
                    }
                    val dir = File(ctx.cacheDir, "system-images")
                    if (!dir.isDirectory) dir.mkdirs()
                    // 清掉历次系统选图残留，只留当前这张（恢复路径指向它）
                    dir.listFiles()?.forEach { it.delete() }
                    val safeName = name.replace(Regex("[\\/:*?\"<>|]"), "_")
                        .ifBlank { "图片" }
                    val stamp = System.currentTimeMillis()
                    val tmp = File(dir, ".拷贝中-$stamp.tmp")
                    val dest = File(dir, "$stamp-$safeName")
                    try {
                        val input = ctx.contentResolver.openInputStream(uri)
                            ?: throw IllegalStateException(
                                "这张图片打不开，重新选一张试试")
                        input.use { ins ->
                            BufferedOutputStream(FileOutputStream(tmp)).use { os ->
                                val buf = ByteArray(64 * 1024)
                                while (true) {
                                    if (cancelled.get()) {
                                        throw IllegalStateException("已取消")
                                    }
                                    val n = ins.read(buf)
                                    if (n < 0) break
                                    os.write(buf, 0, n)
                                }
                            }
                        }
                        if (expectedSize > 0 && tmp.length() != expectedSize) {
                            throw IllegalStateException(
                                "图片拷贝不完整，重新选一次试试")
                        }
                        if (!tmp.renameTo(dest)) {
                            tmp.copyTo(dest, overwrite = true)
                            tmp.delete()
                        }
                    } catch (e: Exception) {
                        tmp.delete()
                        throw e
                    }
                    dest to name
                }
                endOp(op)
                if (!cancelled.get()) openImageFile(copied, displayName)
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                if (!cancelled.get() && !isCancelError(e)) {
                    error = friendlyError(e, "图片读取失败")
                }
            } finally { endOp(op) }
        }
    }

    // 系统图片选择器（Photo Picker，免权限；旧系统由 activity 库
    // 自动回退系统文件选择）。pickerOpen 挡叠开，取消只复位不报错。
    val systemImageLauncher = rememberLauncherForActivityResult(
        ActivityResultContracts.PickVisualMedia()) { uri ->
        pickerOpen = false
        if (uri != null) openSystemImage(uri)
    }

    fun openImageSystem() {
        if (busy != null || pickerOpen) return
        rememberImagePicker(2)
        pickerOpen = true
        try {
            systemImageLauncher.launch(
                PickVisualMediaRequest(
                    ActivityResultContracts.PickVisualMedia.ImageOnly))
        } catch (e: Exception) {
            pickerOpen = false
            error = "这台设备打不开系统图片选择器，用「本应用文件对话框」选图"
        }
    }

    /** 系统选择器选回的存档 Uri：先完整拷贝到应用缓存再走原解压链路，
     *  并尝试拿持久读写授权（直接注入写回靠它；拿不到写授权就标记，
     *  注入时引导另外导出/重新授权，不假装能写）。 */
    fun openSystemSave(uri: Uri) {
        if (busy != null) return
        val op = beginOp(canCancel = true)
        busy = "正在读取存档…"
        scope.launch {
            try {
                // 持久授权：先试读写，被拒再退只读
                var writable = false
                try {
                    ctx.contentResolver.takePersistableUriPermission(
                        uri,
                        Intent.FLAG_GRANT_READ_URI_PERMISSION or
                            Intent.FLAG_GRANT_WRITE_URI_PERMISSION)
                    writable = true
                } catch (e: SecurityException) {
                    try {
                        ctx.contentResolver.takePersistableUriPermission(
                            uri, Intent.FLAG_GRANT_READ_URI_PERMISSION)
                    } catch (e2: SecurityException) {
                        // 临时授权还在，本次读取照常；注入时再引导
                    }
                }
                val (copied, displayName) = withContext(Dispatchers.IO) {
                    var name = "存档.zip"
                    var expectedSize = -1L
                    ctx.contentResolver.query(uri,
                        arrayOf(OpenableColumns.DISPLAY_NAME,
                            OpenableColumns.SIZE), null, null, null)?.use { c ->
                        if (c.moveToFirst()) {
                            val ni = c.getColumnIndex(
                                OpenableColumns.DISPLAY_NAME)
                            if (ni >= 0 && !c.isNull(ni)) {
                                name = c.getString(ni)?.ifBlank { "存档.zip" }
                                    ?: "存档.zip"
                            }
                            val si = c.getColumnIndex(OpenableColumns.SIZE)
                            if (si >= 0 && !c.isNull(si)) {
                                expectedSize = c.getLong(si)
                            }
                        }
                    }
                    val dir = File(ctx.cacheDir, "system-saves")
                    if (!dir.isDirectory) dir.mkdirs()
                    dir.listFiles()?.forEach { it.delete() }
                    val safeName = name.replace(Regex("[\\/:*?\"<>|]"), "_")
                        .ifBlank { "存档.zip" }
                    val stamp = System.currentTimeMillis()
                    val tmp = File(dir, ".拷贝中-$stamp.tmp")
                    val dest = File(dir, "$stamp-$safeName")
                    try {
                        val input = ctx.contentResolver.openInputStream(uri)
                            ?: throw IllegalStateException(
                                "这个存档打不开，重新选一次试试")
                        input.use { ins ->
                            BufferedOutputStream(FileOutputStream(tmp)).use { os ->
                                val buf = ByteArray(64 * 1024)
                                while (true) {
                                    if (cancelled.get()) {
                                        throw IllegalStateException("已取消")
                                    }
                                    val n = ins.read(buf)
                                    if (n < 0) break
                                    os.write(buf, 0, n)
                                }
                            }
                        }
                        if (expectedSize > 0 && tmp.length() != expectedSize) {
                            throw IllegalStateException(
                                "存档拷贝不完整，重新选一次试试")
                        }
                        if (!tmp.renameTo(dest)) {
                            tmp.copyTo(dest, overwrite = true)
                            tmp.delete()
                        }
                    } catch (e: Exception) {
                        tmp.delete()
                        throw e
                    }
                    dest to name
                }
                endOp(op)
                if (!cancelled.get()) {
                    openSaveFile(copied, uri.toString(), writable, displayName)
                }
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                if (!cancelled.get() && !isCancelError(e)) {
                    error = friendlyError(e, "存档读取失败")
                }
            } finally { endOp(op) }
        }
    }

    // 系统文件选择器选存档（SAF，免所有文件访问；类型放宽到 */*，
    // .mcworld/网易 zip 的 MIME 各家不一，格式靠 db 魔数识别不靠后缀）
    val systemSaveLauncher = rememberLauncherForActivityResult(
        ActivityResultContracts.OpenDocument()) { uri ->
        pickerOpen = false
        if (uri != null) openSystemSave(uri)
    }

    fun openSaveSystem() {
        if (busy != null || pickerOpen) return
        rememberSavePicker(2)
        pickerOpen = true
        try {
            systemSaveLauncher.launch(arrayOf("*/*"))
        } catch (e: Exception) {
            pickerOpen = false
            error = "这台设备打不开系统文件选择器，用「本应用文件对话框」选存档"
        }
    }

    /** 点「选择图片」先选来源：本应用对话框 / 系统选择器，上次用的排前面。 */
    fun openImage() {
        if (busy != null || pickerOpen) return
        showImageSource = true
    }

    fun doSave() {
        val out = work.outputFile
        if (out == null || !out.isFile) {
            error = "导出文件不在了，重新导入一次再保存"
        } else {
            // 先关完成页再开文件对话框：完成页是 AlertDialog，
            // 不关会把文件对话框盖住、保存点不到
            step = 0
            openFileDialog(
                FileDialogRequest(
                    FileDialogMode.SAVE_COPY,
                    lastDirFor(ctx, FileDialogMode.SAVE_COPY).absolutePath,
                    out.name))
        }
    }

    fun doShare() {
        // 连点会叠开两个分享面板（分享无回调复位）
        val now = System.currentTimeMillis()
        if (now - lastShareAt < 1000) return
        lastShareAt = now
        val out = work.outputFile
        if (out == null || !out.isFile) {
            error = "导出文件不在了，重新导入一次再分享"
            return
        }
        val uri = FileProvider.getUriForFile(
            ctx, "${ctx.packageName}.fileprovider", out)
        // 显式 intent.xxx 赋值，不用 apply：防将来新增同名
        // 状态变量（type/clipData）时重蹈 Options 遮蔽覆辙。
        val intent = Intent(Intent.ACTION_SEND)
        intent.type = if (out.name.lowercase(Locale.ROOT)
                .endsWith(".mcworld")) {
            "application/octet-stream"
        } else {
            "application/zip"
        }
        intent.putExtra(Intent.EXTRA_STREAM, uri)
        // 带上 ClipData，授权才能传到分享目标应用
        intent.clipData =
            ClipData.newUri(ctx.contentResolver, out.name, uri)
        intent.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        ctx.startActivity(Intent.createChooser(intent, "分享新存档"))
    }

    fun copyTemplateName(text: String, announce: Boolean) {
        if (text.isBlank()) return
        val cm = ctx.getSystemService(Context.CLIPBOARD_SERVICE)
            as ClipboardManager
        cm.setPrimaryClip(ClipData.newPlainText("模板名", text))
        copied = true
        if (announce) notice = "模板名已复制：$text"
    }

    fun recommendedSize() {
        val img = image ?: return
        // 与选图时同一公式（总块数约 16、按比例）
        val aspect = img.width.toFloat() / img.height
        val hh = sqrt(16f / aspect).roundToInt().coerceIn(1, 16)
        gridH = hh
        gridW = (hh * aspect).roundToInt().coerceIn(1, 16)
    }

    fun resetSettings() {
        quantBits = 5
        adapt = Adapt.CROP
        backing = MapArtEngine.Backing.SMOOTH_STONE
        borderChoice = 0
        templateName = "mapart:海报1"
        artName = "海报1"
        // 背包预置回默认（关/结构方块/快捷栏第 1 格/数量 1/结构名跟随）
        setPresetEnabled(false)
        setPresetBlockId("minecraft:structure_block")
        setPresetSlot(0)
        setPresetCount(1)
        setPresetStructure("", follow = true)
        if (image != null) recommendedSize() else { gridW = 4; gridH = 4 }
        zoom = 1f; panX = 0f; panY = 0f
        selRow = -1; selCol = -1
    }

    fun clearSelections() {
        if (busy != null || pickerOpen || rotating) return
        val oldUnzipped = work.unzippedDir
        val oldOutput = work.outputFile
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
        selRow = -1; selCol = -1
        step = 0
        scope.launch(Dispatchers.IO) {
            oldUnzipped?.deleteRecursively()
            oldOutput?.delete()
        }
    }

    // 平板外接键盘快捷键：Ctrl+O 打开存档 / Ctrl+S 保存副本 /
    // Ctrl+R 旋转 90° / Ctrl+Enter 导入生成。只认 Ctrl 组合键，
    // 输入框正常打字、中文输入法选词都不受影响；长按重复触发忽略。
    // 各动作自带忙碌/对话框防重（openFileDialog/doImport/rotateImage
    // 内部都挡），这里不用再判。rememberUpdatedState 保证处理函数
    // 永远拿到最新状态，不用每次重组重新注册。
    val shortcutState = rememberUpdatedState<(Int) -> Boolean> { keyCode ->
        when (keyCode) {
            android.view.KeyEvent.KEYCODE_O -> { openSave(); true }
            android.view.KeyEvent.KEYCODE_S -> { doSave(); true }
            android.view.KeyEvent.KEYCODE_R -> { rotateImage(); true }
            android.view.KeyEvent.KEYCODE_ENTER,
            android.view.KeyEvent.KEYCODE_NUMPAD_ENTER -> {
                doImport(); true
            }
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

    // 系统返回键：先关抽屉/退全屏/关完成对话框；忙碌中吞掉返回键，
    // 不能让 Activity 在解压/导入中途被 finish（协程取消但 IO 线程还在写）。
    val drawerLeftVisible = drawerLeft && !layoutWide
    val drawerRightVisible = drawerRight && !layoutWide && !layoutMedium
    BackHandler(
        enabled = step > 0 || busy != null || drawerLeftVisible ||
            drawerRightVisible || fullscreen || fileDialog != null
    ) {
        when {
            fileDialog != null -> closeFileDialog() // 对话框打开时先关对话框
            busy != null -> Unit // 忙碌中吞掉，见上
            drawerLeftVisible -> drawerLeft = false
            drawerRightVisible -> drawerRight = false
            fullscreen -> fullscreen = false
            else -> step = 0
        }
    }

    // ---------- 电脑专业软件风布局 ----------
    // safeContent = 状态栏+导航栏+刘海+键盘的并集：内容不钻到栏底下，
    // 键盘弹起时容器收缩、右面板滚动区能把输入框滚出来（edge-to-edge 下
    // adjustResize 不再缩窗口，没这层键盘会盖住模板名输入框）。
    // 背景铺满全屏，栏下透出的是应用底色。全屏沉浸时 insets 归零、自动铺满。
    BoxWithConstraints(
        Modifier.fillMaxSize().windowInsetsPadding(WindowInsets.safeContent)
    ) {
        // 宽度分档（平板适配）：
        // wide ≥840 三栏（横屏平板/大分屏）；medium 600–839 双栏
        // （竖屏平板：画布+右属性，左项目收抽屉）；<600 手机/窄分屏
        // 画布为主、双抽屉。面板宽先算成 val 再用（Modifier.width 里
        // 直接写 if(maxWidth…) 曾编译报错，别再写回去）。
        val boxMaxW = maxWidth
        val wide = maxWidth >= 840.dp
        val medium = !wide && maxWidth >= 600.dp
        // 高度分档：横屏分屏时高度很矮，固定栏会把画布挤没。
        // compactH/tinyH 只藏工具栏，菜单栏永远保留（矮屏也要有入口，
        // 菜单里功能齐全）。高度判断排除键盘（IME）：safeContent 已把
        // 键盘高度从 maxHeight 里扣掉，加回去再判断，键盘弹起不藏栏。
        val density = LocalDensity.current
        val imeBottomDp = with(density) {
            WindowInsets.ime.getBottom(density).toDp()
        }
        val layoutHeight = maxHeight + imeBottomDp
        val compactH = layoutHeight < 540.dp
        val tinyH = layoutHeight < 400.dp
        val leftPanelW = when {
            maxWidth >= 1280.dp -> 296.dp
            maxWidth >= 1100.dp -> 272.dp
            maxWidth >= 920.dp -> 240.dp
            else -> 216.dp
        }
        val rightPanelW = when {
            maxWidth >= 1280.dp -> 336.dp
            maxWidth >= 1100.dp -> 308.dp
            maxWidth >= 920.dp -> 284.dp
            wide -> 260.dp
            maxWidth >= 720.dp -> 292.dp
            else -> 264.dp
        }
        val windowKeyW = if (maxWidth < 420.dp) 44.dp else 52.dp
        SideEffect {
            layoutWide = wide
            layoutMedium = medium
        }
        // 11 抽屉跨断点不复活：进 wide 两边都变内嵌栏、进 medium 右边
        // 变内嵌栏，清掉对应抽屉标记，缩回窄屏时不会自己弹出来
        LaunchedEffect(wide, medium) {
            if (wide) {
                drawerLeft = false
                drawerRight = false
            } else if (medium) {
                drawerRight = false
            }
        }

        // ---------- 标题栏：图标 + 文档名 + 窗口三键（真功能） ----------
        val titleBar: @Composable () -> Unit = {
            Row(
                Modifier.fillMaxWidth().height(44.dp)
                    .padding(start = 12.dp),
                verticalAlignment = Alignment.CenterVertically
            ) {
                Box(
                    Modifier.size(28.dp).clip(CircleShape)
                        .background(pal.accent),
                    contentAlignment = Alignment.Center
                ) {
                    Text("图", color = Color.White, fontSize = 13.sp,
                        fontWeight = FontWeight.Bold)
                }
                Spacer(Modifier.width(10.dp))
                Text("地图画导入 — $effectiveArt.mapart",
                    Modifier.weight(1f), color = pal.text, fontSize = 16.sp,
                    fontWeight = FontWeight.Bold, maxLines = 1,
                    overflow = TextOverflow.Ellipsis)
                // — 最小化：退到桌面（不 finish，状态全保留）
                WindowKey("—", pal.text, width = windowKeyW, hoverColor = pal.selBg) {
                    activity?.moveTaskToBack(true)
                }
                // ▢ 最大化：切换全屏沉浸 / 恢复系统栏
                WindowKey("▢", pal.text, width = windowKeyW, hoverColor = pal.selBg) {
                    fullscreen = !fullscreen
                }
                // ✕ 关闭：忙碌中不许退（IO 还在写），否则二次确认防误触
                WindowKey("✕", pal.closeRed, width = windowKeyW, hoverColor = pal.selBg) {
                    if (busy != null) error = "正在处理中，先取消或等它完成再退出"
                    else confirmKind = "exit"
                }
            }
        }

        // ---------- 菜单栏：每项都是真功能 ----------
        val menuBar: @Composable () -> Unit = {
            val canPick = busy == null && !pickerOpen
            val hasOutput = hasOutputFile && busy == null
            Row(
                Modifier.fillMaxWidth().height(44.dp)
                    .horizontalScroll(rememberScrollState())
                    .padding(horizontal = 6.dp),
                verticalAlignment = Alignment.CenterVertically
            ) {
                ProMenu("文件", pal, listOf(
                    MenuEntry("打开存档…（Ctrl+O）", enabled = canPick) { openSave() },
                    MenuEntry("系统选择存档…", enabled = canPick) {
                        openSaveSystem()
                    },
                    MenuEntry("选择图片…", enabled = canPick) { openImage() },
                    MenuEntry("系统选择图片…", enabled = canPick) {
                        openImageSystem()
                    },
                    MenuEntry("保存副本…（Ctrl+S）", enabled = hasOutput) { doSave() },
                    MenuEntry("分享…", enabled = hasOutput) { doShare() },
                    MenuEntry(""),
                    MenuEntry("退出") {
                        if (busy != null) error = "正在处理中，先取消或等它完成再退出"
                        else confirmKind = "exit"
                    }
                ))
                ProMenu("编辑", pal, listOf(
                    MenuEntry("旋转 90°（Ctrl+R）",
                        enabled = image != null && busy == null && !rotating) {
                        rotateImage()
                    },
                    MenuEntry("复制模板名", enabled = templateError == null) {
                        copyTemplateName(normalizedTemplate, announce = true)
                    },
                    MenuEntry("重置设置") { confirmKind = "reset" }
                ))
                ProMenu("导入", pal, listOf(
                    MenuEntry("导入生成（Ctrl+Enter）", enabled = importReady) { doImport() },
                    MenuEntry("查看导入结果", enabled = work.result != null) {
                        step = 2
                    },
                    MenuEntry("预计增量说明") {
                        showInfo("预计增量说明",
                            "预计增量 = 去重后真正要新写的地图记录 + 结构模板" +
                                "（含背板时还有背板方块）的大致体积，导入前先算账。\n\n" +
                                "• 画面相同的地图块只写一份，其余复用，不重复占体积。\n" +
                                "• 画质越低（省体积 4bit）像素种类越少、去重率越高，" +
                                "增量越小；原图 8bit 增量最大。\n" +
                                "• 背板选「无」能省一点，但墙面背后没有支撑方块。\n\n" +
                                "预计是估算值，实际增量以导入完成后的结果为准。")
                    }
                ))
                ProMenu("导出", pal, listOf(
                    MenuEntry("保存副本…（Ctrl+S）", enabled = hasOutput) { doSave() },
                    MenuEntry("分享…", enabled = hasOutput) { doShare() },
                    MenuEntry("直接注入原存档…", enabled = hasOutput) {
                        requestInject()
                    },
                    MenuEntry("恢复备份（.bak）…",
                        enabled = busy == null &&
                            work.backupPath?.let { File(it).isFile } == true) {
                        requestRestore()
                    },
                    MenuEntry("复制模板名",
                        enabled = templateError == null || work.result != null) {
                        val tpl = work.resultTemplate.ifBlank {
                            work.result?.templateName ?: normalizedTemplate
                        }
                        copyTemplateName(tpl, announce = true)
                    }
                ))
                ProMenu("视图", pal, listOf(
                    MenuEntry(if (wide) "左面板（项目）" else "左面板（项目）…",
                        checked = if (wide) showLeft else drawerLeft) {
                        if (wide) showLeft = !showLeft
                        else { drawerLeft = !drawerLeft; drawerRight = false }
                    },
                    MenuEntry(
                        if (wide || medium) "右面板（属性）"
                        else "右面板（属性）…",
                        checked = if (wide || medium) showRight
                            else drawerRight) {
                        if (wide || medium) showRight = !showRight
                        else { drawerRight = !drawerRight; drawerLeft = false }
                    },
                    MenuEntry(""),
                    MenuEntry("放大画布") {
                        zoom = (zoom * 1.25f).coerceIn(0.25f, 4f)
                    },
                    MenuEntry("缩小画布") {
                        zoom = (zoom / 1.25f).coerceIn(0.25f, 4f)
                    },
                    MenuEntry("缩放 100%") { zoom = 1f; panX = 0f; panY = 0f },
                    MenuEntry(""),
                    MenuEntry("全屏沉浸", checked = fullscreen) {
                        fullscreen = !fullscreen
                    },
                    MenuEntry(""),
                    MenuEntry("主题：跟随系统", checked = themeMode == 0) {
                        onThemeMode(0)
                    },
                    MenuEntry("主题：浅色", checked = themeMode == 1) {
                        onThemeMode(1)
                    },
                    MenuEntry("主题：深色", checked = themeMode == 2) {
                        onThemeMode(2)
                    }
                ))
                ProMenu("工具", pal, listOf(
                    MenuEntry("按图片比例推荐尺寸", enabled = image != null) {
                        recommendedSize()
                    },
                    MenuEntry(""),
                    MenuEntry("留边边色：平均色",
                        enabled = adapt == Adapt.FIT,
                        checked = borderChoice == 0) { borderChoice = 0 },
                    MenuEntry("留边边色：黑",
                        enabled = adapt == Adapt.FIT,
                        checked = borderChoice == 1) { borderChoice = 1 },
                    MenuEntry("留边边色：白",
                        enabled = adapt == Adapt.FIT,
                        checked = borderChoice == 2) { borderChoice = 2 },
                    MenuEntry(""),
                    MenuEntry("引擎去重说明") {
                        showInfo("引擎去重说明",
                            "导入时引擎逐块比对画面：与存档里已有地图、或本次拼图里" +
                                "其他块画面完全相同的地图块，不再新写记录，" +
                                "模板直接引用已有的那张。\n\n" +
                                "所以纯色/重复图案多的图增量很小，照片类图增量接近" +
                                "块数上限。降低画质（均衡 5bit / 省体积 4bit）会让" +
                                "相近颜色合并、重复率上升，体积明显变小，" +
                                "代价是颜色略有损失——预览里看到的就是游戏里的像素。\n\n" +
                                "导入完成后状态栏会显示去重后真正新增的块数。")
                    },
                    MenuEntry("清空已选（存档 + 图片）",
                        enabled = busy == null && !rotating &&
                            (work.worldDir != null || image != null)) {
                        confirmKind = "clear"
                    }
                ))
                ProMenu("帮助", pal, listOf(
                    MenuEntry("使用说明") {
                        showInfo("使用说明",
                            "1）打开存档：网易加密 zip / 解密 zip / .mcworld 都能选，" +
                                "按 db 魔数自动识别、加密的自动解密（本应用对话框需" +
                                "「所有文件访问」浏览内部存储，系统选择器免授权）。" +
                                "导入只写副本，原存档默认不动。\n" +
                                "2）选择图片：在右面板调宽高（块）、画质、适配、背板，" +
                                "预览像素与游戏内一致。\n" +
                                "3）起名字：模板名带命名空间（如 mapart:海报1），" +
                                "撞名会提示换名；地图画每张自动编号（行-列）。" +
                                "右面板可开「背包预置方块」，导入时把结构方块等" +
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
                                "Ctrl+Enter 导入生成；鼠标悬停有高亮。")
                    },
                    MenuEntry("关于") {
                        showInfo("关于",
                            "地图画导入 v" + BuildConfig.VERSION_NAME + "\n\n" +
                                "把图片拼成地图画墙，写入 Minecraft 存档副本" +
                                "（网易加密 / 解密 zip / .mcworld 自动识别），" +
                                "生成结构模板，进游戏用结构方块一次加载整面墙。\n\n" +
                                "默认另外导出、原存档不修改；直接注入带 .bak 备份；" +
                                "相同画面地图块自动去重。")
                    }
                ))
            }
        }

        // ---------- 工具栏 ----------
        val toolBar: @Composable () -> Unit = {
            Row(
                Modifier.fillMaxWidth().height(56.dp)
                    .padding(horizontal = 10.dp),
                verticalAlignment = Alignment.CenterVertically
            ) {
                Row(
                    Modifier.weight(1f).horizontalScroll(rememberScrollState()),
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    if (dialogMinimized) {
                        ToolBtn("恢复文件对话框", pal, primary = true,
                            enabled = true) { dialogMinimized = false }
                    }
                    if (!wide) {
                        ToolBtn("项目", pal, primary = false, enabled = true) {
                            drawerLeft = !drawerLeft; drawerRight = false
                        }
                        ToolBtn("属性", pal, primary = false, enabled = true) {
                            // 竖屏平板双栏：属性是内嵌栏，开关它；
                            // 手机窄屏：属性是抽屉
                            if (medium) showRight = !showRight
                            else {
                                drawerRight = !drawerRight
                                drawerLeft = false
                            }
                        }
                    }
                    ToolBtn("打开存档", pal,
                        primary = work.worldDir == null,
                        enabled = busy == null && !pickerOpen) { openSave() }
                    ToolBtn("选择图片", pal, primary = false,
                        enabled = busy == null && !pickerOpen) { openImage() }
                    ToolBtn(if (rotating) "旋转中…" else "旋转 90°", pal,
                        primary = false,
                        enabled = image != null && busy == null && !rotating) {
                        rotateImage()
                    }
                    ToolBtn("保存副本", pal, primary = false,
                        enabled = hasOutputFile && busy == null &&
                            !pickerOpen) { doSave() }
                    ToolBtn("分享", pal, primary = false,
                        enabled = hasOutputFile && busy == null) {
                        doShare()
                    }
                }
                Spacer(Modifier.width(10.dp))
                // 导入生成固定在滚动区外，窄屏不用横滚找它；
                // 预计增量不在工具栏重复显示（右面板/状态栏已有）
                ToolBtn("导入生成", pal, primary = true,
                    enabled = importReady) { doImport() }
            }
        }

        // ---------- 左面板：项目树 + 地图块图层格 ----------
        val leftPanel: @Composable (Modifier, Boolean) -> Unit = { modifier, overlay ->
            Column(
                modifier.clip(RoundedCornerShape(24.dp))
                    .background(pal.panelBg)
                    .border(1.dp, pal.border, RoundedCornerShape(24.dp))
                    .then(
                        if (overlay) Modifier.clickable(
                            interactionSource = remember {
                                MutableInteractionSource()
                            }, indication = null) {}
                        else Modifier
                    )
                    .verticalScroll(rememberScrollState())
                    .padding(12.dp),
                verticalArrangement = Arrangement.spacedBy(4.dp)
            ) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    SectionTitle("项目", pal, Modifier.weight(1f))
                    if (overlay) {
                        WindowKey("✕", pal.muted, hoverColor = pal.selBg) { drawerLeft = false }
                    }
                }
                TreeRow(pal, "▣",
                    if (work.worldDir != null)
                        "存档  ${work.saveName.ifBlank { saveLabel ?: "" }}"
                    else "存档  未打开（点这里打开）",
                    selected = work.worldDir != null,
                    muted = work.worldDir == null) {
                    if (busy == null && !pickerOpen) openSave()
                }
                if (work.worldDir != null) {
                    val spec = listOfNotNull(
                        saveFormatLabel(work.sourceFormat),
                        if (work.saveSize > 0) fmtBytes(work.saveSize) else null,
                        if (work.mapCount >= 0) "地图记录 ${work.mapCount} 条"
                        else null
                    ).joinToString(" · ")
                    if (spec.isNotEmpty()) {
                        Text(spec, Modifier.padding(start = 28.dp),
                            color = pal.muted, fontSize = 12.sp)
                    }
                }
                if (work.worldDir == null) {
                    Text("网易加密 / 解密 zip / .mcworld 自动识别 · 默认另外导出",
                        Modifier.padding(start = 28.dp),
                        color = pal.muted, fontSize = 12.sp)
                }
                TreeRow(pal, "▧",
                    if (image != null) "图片  ${imageLabel ?: imageName ?: ""}"
                    else "图片  未选择（点这里选择）",
                    selected = false, muted = image == null) {
                    if (busy == null && !pickerOpen) openImage()
                }
                val imgNow = image
                if (imgNow != null) {
                    // 推荐块数与选图时同一公式（总块数约 16、按比例）
                    val aspectNow = imgNow.width.toFloat() / imgNow.height
                    val recH = sqrt(16f / aspectNow).roundToInt()
                        .coerceIn(1, 16)
                    val recW = (recH * aspectNow).roundToInt()
                        .coerceIn(1, 16)
                    Text("推荐 $recW × $recH 块（工具菜单可一键应用）",
                        Modifier.padding(start = 28.dp),
                        color = pal.muted, fontSize = 12.sp)
                }
                Spacer(Modifier.height(6.dp))
                TreeRow(pal, "▦", "拼图设置", selected = false, muted = false) {
                    if (wide || medium) showRight = true
                    else { drawerRight = true; drawerLeft = false }
                }
                TreeChild(pal, "尺寸  $gridW × $gridH")
                TreeChild(pal, "画质  $quantLabel")
                TreeChild(pal, "适配  $adaptLabel" +
                    if (adapt == Adapt.FIT) "（边色 $borderLabel）" else "")
                TreeChild(pal, "背板  ${backingLabel(backing)}")
                TreeChild(pal, if (presetEnabled)
                    "背包预置  ${presetBlockLabel(presetBlockId)} · " +
                        presetSlotLabel(presetSlot)
                    else "背包预置  关")
                Spacer(Modifier.height(6.dp))
                TreeRow(pal, "✎", "命名", selected = false, muted = false) {
                    if (wide || medium) showRight = true
                    else { drawerRight = true; drawerLeft = false }
                }
                TreeChild(pal, "模板  $normalizedTemplate")
                TreeChild(pal,
                    if (gridW == 1 && gridH == 1) "画名  $effectiveArt 1-1"
                    else "画名  $effectiveArt 1-1…$gridH-$gridW")
                Spacer(Modifier.height(10.dp))
                SectionTitle("图层 / 地图块", pal)
                Text("点格子选中，画布上同步高亮；编号为行-列",
                    color = pal.muted, fontSize = 12.sp)
                Spacer(Modifier.height(4.dp))
                for (r in 0 until gridH) {
                    Row(horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                        for (c in 0 until gridW) {
                            val sel = selValid && selRow == r && selCol == c
                            Box(
                                Modifier.weight(1f)
                                    .height(44.dp)
                                    .clip(RoundedCornerShape(12.dp))
                                    .hoverHighlight(
                                        if (sel) pal.accent else pal.tileBg,
                                        if (sel) pal.accent else pal.selBg)
                                    .semantics {
                                        selected = sel
                                        contentDescription =
                                            "第${r + 1}行第${c + 1}列地图块"
                                    }
                                    .clickable(role = Role.Button) {
                                        selRow = r; selCol = c
                                    },
                                contentAlignment = Alignment.Center
                            ) {
                                // 列数多时格子窄，只显列号防挤成一团；
                                // 行号看所在行，完整编号在无障碍描述里
                                Text(
                                    if (gridW > 8) "${c + 1}"
                                    else "${r + 1}-${c + 1}",
                                    color = if (sel) Color.White else pal.text,
                                    fontSize = if (gridW > 8) 11.sp else 12.sp,
                                    maxLines = 1)
                            }
                        }
                    }
                    Spacer(Modifier.height(4.dp))
                }
            }
        }

        // ---------- 中间画布：标尺 + 最近邻预览 + 缩放/平移 ----------
        val canvasArea: @Composable (Modifier) -> Unit = { modifier ->
            BoxWithConstraints(
                modifier.background(pal.canvasBg)
                    .border(1.dp, pal.border, RoundedCornerShape(24.dp))
            ) {
                // 画布底纹：细网格，像专业软件的画布背景
                androidx.compose.foundation.Canvas(Modifier.fillMaxSize()) {
                    val stepPx = 32.dp.toPx()
                    var gx = stepPx
                    while (gx < size.width) {
                        drawLine(pal.gridLine, Offset(gx, 0f),
                            Offset(gx, size.height), 1f)
                        gx += stepPx
                    }
                    var gy = stepPx
                    while (gy < size.height) {
                        drawLine(pal.gridLine, Offset(0f, gy),
                            Offset(size.width, gy), 1f)
                        gy += stepPx
                    }
                }
                // 几何按已算好的拼图格数走，不按目标 gridW/gridH：
                // 改宽高后新拼图算好前，旧图按新比例会被拉变形
                val p = processed
                val dispW = if (p != null) p.width / 128 else gridW
                val dispH = if (p != null) p.height / 128 else gridH
                // 矮画布（横屏分屏/键盘弹起）藏标尺和说明行，高度全给图
                val canvasMaxW = maxWidth // 先捕获，Column 内用隐式接收者会 DSL_SCOPE_VIOLATION
                val compactCanvas = maxHeight < 340.dp
                val rulerTop = if (compactCanvas) 0.dp else 22.dp
                val rulerLeft = if (compactCanvas) 0.dp else 30.dp
                val captionH = if (compactCanvas) 0.dp else 28.dp
                val availW = (maxWidth - rulerLeft - 20.dp)
                    .coerceAtLeast(80.dp)
                val availH = (maxHeight - rulerTop - captionH - 16.dp)
                    .coerceAtLeast(80.dp)
                val ratio = dispW.toFloat() / dispH.toFloat()
                var imgW = availW
                var imgH = availW / ratio
                if (imgH > availH) { imgH = availH; imgW = availH * ratio }
                // 画布尺寸/拼图比例/缩放变化时把 pan 夹回合法范围，
                // 不然旧平移会把图推出画布、只剩空白（手势里夹的
                // limit 只在拖动那一刻按当时尺寸算）
                val canvasDensity = LocalDensity.current
                LaunchedEffect(imgW, imgH, zoom, dispW, dispH) {
                    val limitX = with(canvasDensity) { imgW.toPx() } *
                        zoom / 2f + 80f
                    val limitY = with(canvasDensity) { imgH.toPx() } *
                        zoom / 2f + 80f
                    panX = panX.coerceIn(-limitX, limitX)
                    panY = panY.coerceIn(-limitY, limitY)
                }
                Column(
                    Modifier.align(Alignment.Center),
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
                                .clip(RoundedCornerShape(8.dp))
                                .background(pal.panelBg)
                                .border(1.dp, pal.border,
                                    RoundedCornerShape(8.dp))
                                .pointerInput(imgW, imgH) {
                                    val imgWpx = imgW.toPx()
                                    val imgHpx = imgH.toPx()
                                    detectTransformGestures { _, pan, zoomChange, _ ->
                                        zoom = (zoom * zoomChange)
                                            .coerceIn(0.25f, 4f)
                                        val limitX = imgWpx * zoom / 2f + 80f
                                        val limitY = imgHpx * zoom / 2f + 80f
                                        panX = (panX + pan.x)
                                            .coerceIn(-limitX, limitX)
                                        panY = (panY + pan.y)
                                            .coerceIn(-limitY, limitY)
                                    }
                                }
                                // 鼠标滚轮缩放（平板接鼠标）；只消费滚轮事件，
                                // 触摸双指/拖动走上面的 transform 手势互不干扰
                                .pointerInput(Unit) {
                                    awaitPointerEventScope {
                                        while (true) {
                                            val event = awaitPointerEvent()
                                            if (event.type ==
                                                PointerEventType.Scroll) {
                                                val delta = event.changes
                                                    .firstOrNull()
                                                    ?.scrollDelta?.y ?: 0f
                                                if (delta != 0f) {
                                                    zoom = (zoom *
                                                        if (delta < 0f) 1.1f
                                                        else 0.9f)
                                                        .coerceIn(0.25f, 4f)
                                                    event.changes.forEach {
                                                        it.consume()
                                                    }
                                                }
                                            }
                                        }
                                    }
                                }
                        ) {
                            if (p == null || !previewMatches) {
                                // 空/加载/更新中状态不在图片框里画：极端比例
                                // （如 16×1）图片框高度极小，内容会被裁掉。
                                // 改画布级居中覆盖层，见 Column 之后的 overlay；
                                // 拼图已过期时这里留空，不显示旧图冒充
                            } else {
                                Box(
                                    Modifier.fillMaxSize().graphicsLayer {
                                        scaleX = zoom
                                        scaleY = zoom
                                        translationX = panX
                                        translationY = panY
                                    }
                                ) {
                                    // 显示量化后的预览（与游戏内一致），但必须
                                    // key 全对（图片代次/宽高/适配/画质/旋转）；
                                    // key 对不上是旧量化图，绝不显示——此时拼图
                                    // 本身是当前的（previewMatches），先用未
                                    // 量化拼图占位并挂「更新中」角标
                                    val shown = preview?.takeIf {
                                        previewKey == currentQuantPreviewKey &&
                                            it.width == p.width &&
                                            it.height == p.height
                                    } ?: p
                                    Image(shown.asImageBitmap(),
                                        contentDescription = null,
                                        Modifier.fillMaxSize(),
                                        contentScale = ContentScale.FillBounds,
                                        // 最近邻：像素块分明，模拟游戏内地图贴图
                                        filterQuality = FilterQuality.None)
                                    androidx.compose.foundation.Canvas(Modifier.fillMaxSize()) {
                                        val cols = p.width / 128
                                        val rows = p.height / 128
                                        val cw = size.width / cols
                                        val ch = size.height / rows
                                        // 网格线深浅双描边：先粗黑底、再细白芯，
                                        // 深图浅图上都看得见分块线
                                        for (i in 1 until cols) {
                                            drawLine(
                                                Color.Black.copy(alpha = 0.45f),
                                                Offset(i * cw, 0f),
                                                Offset(i * cw, size.height), 3f)
                                            drawLine(
                                                Color.White.copy(alpha = 0.65f),
                                                Offset(i * cw, 0f),
                                                Offset(i * cw, size.height), 1.2f)
                                        }
                                        for (i in 1 until rows) {
                                            drawLine(
                                                Color.Black.copy(alpha = 0.45f),
                                                Offset(0f, i * ch),
                                                Offset(size.width, i * ch), 3f)
                                            drawLine(
                                                Color.White.copy(alpha = 0.65f),
                                                Offset(0f, i * ch),
                                                Offset(size.width, i * ch), 1.2f)
                                        }
                                        // 左面板选中的块在画布上高亮
                                        if (selValid && selRow < rows &&
                                            selCol < cols) {
                                            val left = selCol * cw
                                            val top = selRow * ch
                                            drawRect(
                                                pal.accent.copy(alpha = 0.18f),
                                                topLeft = Offset(left, top),
                                                size = androidx.compose.ui.geometry
                                                    .Size(cw, ch))
                                            drawRect(
                                                pal.accent,
                                                topLeft = Offset(left, top),
                                                size = androidx.compose.ui.geometry
                                                    .Size(cw, ch),
                                                style = androidx.compose.ui.graphics
                                                    .drawscope.Stroke(3f))
                                        }
                                    }
                                }
                            }
                        }
                    }
                    if (!compactCanvas) Text(
                        when {
                            image == null -> "打开存档并选择图片后开始拼图"
                            !previewMatches ||
                                previewKey != currentQuantPreviewKey ->
                                "预览更新中…（目标 $gridW × $gridH 块）"
                            else -> "$gridW × $gridH 块 · 每块 128×128 · " +
                                "预览与游戏内像素一致 · 最近邻渲染 · 双指缩放/拖动平移"
                        },
                        Modifier.padding(top = 6.dp, start = rulerLeft),
                        color = pal.muted, fontSize = 12.sp, maxLines = 1,
                        overflow = TextOverflow.Ellipsis)
                }
                // 画布级居中覆盖层：空状态/加载/预览更新中都画在这里，
                // 不受拼图比例影响、不会被极端比例的图片框裁掉
                if (p == null || !previewMatches) {
                    Column(
                        Modifier.align(Alignment.Center)
                            .padding(horizontal = 16.dp)
                            .widthIn(max = 440.dp)
                            .clip(RoundedCornerShape(24.dp))
                            .background(pal.panelBg.copy(alpha = 0.96f))
                            .border(1.dp, pal.border, RoundedCornerShape(24.dp))
                            .padding(horizontal = 24.dp, vertical = 20.dp),
                        horizontalAlignment = Alignment.CenterHorizontally,
                        verticalArrangement = Arrangement.Center
                    ) {
                        if (p == null && image == null) {
                            Text("尚未选择图片", color = pal.text,
                                fontSize = 17.sp, fontWeight = FontWeight.Bold)
                            Spacer(Modifier.height(6.dp))
                            Text(
                                if (work.worldDir == null)
                                    "先打开存档，再选择图片，这里显示拼图预览"
                                else "选择图片后，这里显示拼图预览",
                                color = pal.muted, fontSize = 13.sp,
                                textAlign = TextAlign.Center)
                            Spacer(Modifier.height(14.dp))
                            // 极窄画布双按钮改上下排，不横向溢出
                            if (canvasMaxW < 340.dp) {
                                Column(
                                    verticalArrangement =
                                        Arrangement.spacedBy(10.dp),
                                    horizontalAlignment =
                                        Alignment.CenterHorizontally
                                ) {
                                    ToolBtn("打开存档", pal,
                                        primary = work.worldDir == null,
                                        enabled = busy == null &&
                                            !pickerOpen) { openSave() }
                                    ToolBtn("选择图片", pal,
                                        primary = work.worldDir != null,
                                        enabled = busy == null &&
                                            !pickerOpen) { openImage() }
                                }
                            } else {
                                Row(
                                    horizontalArrangement =
                                        Arrangement.spacedBy(10.dp)
                                ) {
                                    ToolBtn("打开存档", pal,
                                        primary = work.worldDir == null,
                                        enabled = busy == null &&
                                            !pickerOpen) { openSave() }
                                    ToolBtn("选择图片", pal,
                                        primary = work.worldDir != null,
                                        enabled = busy == null &&
                                            !pickerOpen) { openImage() }
                                }
                            }
                        } else {
                            CircularProgressIndicator(
                                Modifier.size(28.dp), color = pal.accent)
                            Spacer(Modifier.height(10.dp))
                            Text(
                                if (p == null) "预览生成中…"
                                else "预览更新中…（目标 $gridW × $gridH 块）",
                                color = pal.muted, fontSize = 13.sp,
                                textAlign = TextAlign.Center)
                        }
                    }
                } else if (previewKey != currentQuantPreviewKey) {
                    // 拼图是当前的、量化预览还没算好：图上先看拼图，
                    // 角标明说更新中，不拿旧量化图冒充
                    Text(
                        "预览更新中…",
                        Modifier.align(Alignment.TopCenter)
                            .padding(top = 10.dp)
                            .clip(RoundedCornerShape(percent = 50))
                            .background(pal.panelBg.copy(alpha = 0.92f))
                            .border(1.dp, pal.border, RoundedCornerShape(percent = 50))
                            .padding(horizontal = 12.dp, vertical = 6.dp),
                        color = pal.muted, fontSize = 13.sp, maxLines = 1)
                }
            }
        }

        // ---------- 右属性面板 ----------
        val rightPanel: @Composable (Modifier, Boolean) -> Unit = { modifier, overlay ->
            Column(
                modifier.clip(RoundedCornerShape(24.dp))
                    .background(pal.panelBg)
                    .border(1.dp, pal.border, RoundedCornerShape(24.dp))
                    .then(
                        if (overlay) Modifier.clickable(
                            interactionSource = remember {
                                MutableInteractionSource()
                            }, indication = null) {}
                        else Modifier
                    )
                    .verticalScroll(rememberScrollState())
                    .padding(12.dp),
                verticalArrangement = Arrangement.spacedBy(9.dp)
            ) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    SectionTitle("属性", pal, Modifier.weight(1f))
                    if (overlay) {
                        WindowKey("✕", pal.muted, hoverColor = pal.selBg) { drawerRight = false }
                    }
                }
                StepperRowPro(pal, "宽（块）", gridW) {
                    gridW = it.coerceIn(1, 16)
                }
                StepperRowPro(pal, "高（块）", gridH) {
                    gridH = it.coerceIn(1, 16)
                }
                SegmentedRowPro(pal, "画质", listOf("原图", "均衡", "省体积"),
                    // 恢复出异常值时 indexOf=-1 会无选中态，与实际按
                    // 均衡(5)估算/导入不一致，兜底到均衡
                    listOf(8, 5, 4).indexOf(quantBits).takeIf { it >= 0 } ?: 1) {
                    quantBits = listOf(8, 5, 4)[it]
                }
                SegmentedRowPro(pal, "适配", listOf("裁剪", "留边", "拉伸"),
                    adapt.ordinal) {
                    adapt = Adapt.entries[it]
                }
                if (adapt == Adapt.FIT) {
                    SegmentedRowPro(pal, "边色", listOf("平均色", "黑", "白"),
                        borderChoice) {
                        borderChoice = it
                    }
                }
                SegmentedRowPro(pal, "背板", listOf("平滑石", "石英", "无"),
                    listOf(MapArtEngine.Backing.SMOOTH_STONE,
                        MapArtEngine.Backing.QUARTZ,
                        MapArtEngine.Backing.NONE).indexOf(backing)
                        .takeIf { it >= 0 } ?: 0) {
                    backing = listOf(MapArtEngine.Backing.SMOOTH_STONE,
                        MapArtEngine.Backing.QUARTZ,
                        MapArtEngine.Backing.NONE)[it]
                }
                OutlinedTextField(templateName, { templateName = it.take(256) },
                    label = { Text("结构模板名（可中文）") },
                    singleLine = true, modifier = Modifier.fillMaxWidth(),
                    shape = RoundedCornerShape(percent = 50),
                    isError = (templateError != null &&
                        templateName.isNotBlank()) ||
                        (templateTaken && !pendingMatches),
                    colors = proFieldColors(pal))
                when {
                    pendingMatches -> Text(
                        "地图画已写入副本，点导入只会重新打包",
                        color = pal.accentText, fontSize = 13.sp)
                    work.pendingResult != null -> Text(
                        "副本里已有一张之前写入的地图画：换名导入会把它一起带上，" +
                            "想只要这一张就重新选原存档",
                        color = MaterialTheme.colorScheme.error,
                        fontSize = 13.sp)
                    templateTaken -> Text(
                        "存档里已有同名模板，换个名字",
                        color = MaterialTheme.colorScheme.error,
                        fontSize = 13.sp)
                    templateError != null && templateName.isNotBlank() -> Text(
                        templateError,
                        color = MaterialTheme.colorScheme.error,
                        fontSize = 13.sp)
                }
                OutlinedTextField(artName, { artName = it.take(256) },
                    label = { Text("地图画名称（可中文）") },
                    singleLine = true, modifier = Modifier.fillMaxWidth(),
                    shape = RoundedCornerShape(percent = 50),
                    isError = artError != null,
                    colors = proFieldColors(pal))
                if (artError != null) {
                    Text(artError, color = MaterialTheme.colorScheme.error,
                        fontSize = 13.sp)
                }
                Text(
                    if (gridW == 1 && gridH == 1) "只有一张，编号 1-1"
                    else "每张自动编号 1-1…$gridH-$gridW（行-列）",
                    color = pal.muted, fontSize = 13.sp)
                HLine(pal)
                // 背包预置方块（预览同款）：开关默认关，开启后展开方块类型
                // 胶囊、结构名/数量、36 格点选。深浅走 pal 调色板。
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Column(Modifier.weight(1f)) {
                        Text("背包预置方块", color = pal.text, fontSize = 16.sp,
                            fontWeight = FontWeight.Bold)
                        Text("开启后导入时写入玩家背包，默认关",
                            color = pal.muted, fontSize = 13.sp)
                    }
                    Switch(
                        checked = presetEnabled,
                        onCheckedChange = { setPresetEnabled(it) },
                        colors = SwitchDefaults.colors(
                            checkedTrackColor = pal.accent,
                            checkedThumbColor = Color.White,
                            uncheckedTrackColor = pal.btnBg,
                            uncheckedThumbColor = pal.muted,
                            uncheckedBorderColor = pal.border))
                }
                if (presetEnabled) {
                    Text("方块类型", color = pal.muted, fontSize = 13.sp,
                        fontWeight = FontWeight.Bold)
                    PRESET_BLOCKS.chunked(3).forEach { rowBlocks ->
                        Row(Modifier.fillMaxWidth(),
                            horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                            rowBlocks.forEach { block ->
                                val sel = block.first == presetBlockId
                                Box(
                                    Modifier.weight(1f).height(44.dp)
                                        .clip(RoundedCornerShape(percent = 50))
                                        .hoverHighlight(
                                            if (sel) pal.accent else pal.btnBg,
                                            if (sel) pal.accent else pal.selBg)
                                        .semantics {
                                            this.selected = sel
                                            contentDescription = block.second
                                        }
                                        .clickable(role = Role.RadioButton) {
                                            setPresetBlockId(block.first)
                                        }
                                        .padding(horizontal = 4.dp),
                                    contentAlignment = Alignment.Center
                                ) {
                                    Text(block.second, maxLines = 1,
                                        overflow = TextOverflow.Ellipsis,
                                        fontSize = 14.sp,
                                        color = if (sel) Color.White else pal.text,
                                        fontWeight = if (sel) FontWeight.Bold
                                            else FontWeight.Normal)
                                }
                            }
                            repeat(3 - rowBlocks.size) {
                                Spacer(Modifier.weight(1f))
                            }
                        }
                    }
                    if (presetBlockId == "minecraft:structure_block") {
                        OutlinedTextField(
                            value = if (presetStructureFollow) normalizedTemplate
                                else presetStructureName,
                            onValueChange = { setPresetStructure(it.take(256), follow = false) },
                            label = { Text("结构名（默认填本次模板名）") },
                            singleLine = true, modifier = Modifier.fillMaxWidth(),
                            shape = RoundedCornerShape(percent = 50),
                            isError = presetStructureError != null,
                            colors = proFieldColors(pal))
                        when {
                            presetStructureError != null -> Text(
                                presetStructureError,
                                color = MaterialTheme.colorScheme.error,
                                fontSize = 13.sp)
                            presetStructureFollow -> Text(
                                "已预设为加载模式并填好尺寸，跟随本次模板名；改了就用改的",
                                color = pal.muted, fontSize = 13.sp)
                            else -> Row(verticalAlignment = Alignment.CenterVertically) {
                                Text("用上面填的结构名（留空跟随模板名）",
                                    color = pal.muted, fontSize = 13.sp,
                                    modifier = Modifier.weight(1f))
                                TextButton(onClick = {
                                    setPresetStructure("", follow = true)
                                }) {
                                    Text("恢复跟随", color = pal.accentText)
                                }
                            }
                        }
                    }
                    StepperRowPro(pal, "数量", presetCount,
                        minValue = 1, maxValue = 64) {
                        setPresetCount(it)
                    }
                    Text("放进哪一格（点选，背包满也替换该格）",
                        color = pal.muted, fontSize = 13.sp,
                        fontWeight = FontWeight.Bold)
                    // 36 格：上 27 背包（9..35）+ 下 9 快捷栏（0..8），
                    // 与游戏背包同布局；选中格绿底显方块简称。
                    val presetShort = PRESET_BLOCKS
                        .firstOrNull { it.first == presetBlockId }?.third ?: "结"
                    listOf(9..17, 18..26, 27..35, 0..8).forEachIndexed { rowIdx, slots ->
                        if (rowIdx == 3) Spacer(Modifier.height(4.dp))
                        Row(Modifier.fillMaxWidth(),
                            horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                            slots.forEach { slot ->
                                val sel = slot == presetSlot
                                Box(
                                    Modifier.weight(1f).height(44.dp)
                                        .clip(RoundedCornerShape(10.dp))
                                        .hoverHighlight(
                                            if (sel) pal.accent else pal.btnBg,
                                            if (sel) pal.accent else pal.selBg)
                                        .semantics {
                                            this.selected = sel
                                            contentDescription =
                                                presetSlotLabel(slot) + "（格 $slot）"
                                        }
                                        .clickable(role = Role.RadioButton) {
                                            setPresetSlot(slot)
                                        },
                                    contentAlignment = Alignment.Center
                                ) {
                                    Text(if (sel) presetShort else "$slot",
                                        maxLines = 1,
                                        fontSize = if (sel) 15.sp else 13.sp,
                                        color = if (sel) Color.White else pal.muted,
                                        fontWeight = if (sel) FontWeight.Bold
                                            else FontWeight.Normal)
                                }
                            }
                        }
                    }
                    Text("${presetSlotLabel(presetSlot)}（格 $presetSlot）· " +
                        "该格原物品会被替换丢失",
                        color = pal.warnText, fontSize = 13.sp,
                        fontWeight = FontWeight.Bold)
                    Text("生存模式下隐藏方块需要创造 / OP 才能拿出使用；" +
                        "存档没有玩家记录时会自动跳过预置、导入照常。",
                        color = pal.muted, fontSize = 13.sp)
                }
                PropValueRow(pal, "预计增量",
                    if (backing == MapArtEngine.Backing.NONE)
                        "$estimateText（无背板）" else "$estimateText（含背板）")
                PropValueRow(pal, "实际增量",
                    work.result?.let { "+${fmtBytes(it.dbDeltaBytes)}" } ?: "—")
                if (missingHint != null && busy == null) {
                    Text(missingHint, color = pal.muted, fontSize = 13.sp)
                }
                Button(
                    onClick = { doImport() },
                    enabled = importReady,
                    modifier = Modifier.fillMaxWidth().height(52.dp),
                    shape = RoundedCornerShape(percent = 50),
                    colors = ButtonDefaults.buttonColors(
                        containerColor = pal.accent, contentColor = Color.White,
                        disabledContainerColor = pal.btnBg,
                        disabledContentColor = pal.muted)
                ) { Text("导入生成", fontSize = 17.sp,
                    fontWeight = FontWeight.Bold) }
                OutlinedButton(
                    onClick = { doSave() },
                    enabled = hasOutputFile && busy == null &&
                        !pickerOpen,
                    modifier = Modifier.fillMaxWidth().height(48.dp),
                    shape = RoundedCornerShape(percent = 50),
                    border = BorderStroke(1.dp, pal.border),
                    colors = ButtonDefaults.outlinedButtonColors(
                        contentColor = pal.text,
                        disabledContentColor = pal.muted)
                ) { Text("保存副本", fontSize = 15.sp) }
                OutlinedButton(
                    onClick = { doShare() },
                    enabled = hasOutputFile && busy == null,
                    modifier = Modifier.fillMaxWidth().height(48.dp),
                    shape = RoundedCornerShape(percent = 50),
                    border = BorderStroke(1.dp, pal.border),
                    colors = ButtonDefaults.outlinedButtonColors(
                        contentColor = pal.text,
                        disabledContentColor = pal.muted)
                ) { Text("分享", fontSize = 15.sp) }
                if (work.result != null) {
                    TextButton(onClick = { step = 2 },
                        modifier = Modifier.align(Alignment.CenterHorizontally)
                    ) { Text("查看导入结果", color = pal.accentText) }
                }
                Text("完成页可选导出格式；默认另外导出，直接注入带 .bak 备份",
                    color = pal.muted, fontSize = 12.sp)
                Spacer(Modifier.height(16.dp))
            }
        }

        // ---------- 底部状态栏 ----------
        val statusBar: @Composable () -> Unit = {
            val r = work.result
            val statusText = when {
                busy != null -> "忙碌 · $busy"
                wide -> "就绪 · " +
                    (if (work.worldDir != null) "存档已载入" else "存档未载入") +
                    " · ${gridW * gridH} 块地图 · " +
                    if (r != null)
                        "去重后新增 ${r.newMapCount} 块（复用 ${r.reusedMapCount}）"
                    else "预计增量 $estimateText"
                else -> "就绪 · ${gridW * gridH} 块 · " +
                    if (r != null) "新增 ${r.newMapCount} 块"
                    else "预计 $estimateText"
            }
            Row(
                Modifier.fillMaxWidth().height(44.dp)
                    .padding(horizontal = 12.dp),
                verticalAlignment = Alignment.CenterVertically
            ) {
                Box(
                    Modifier.size(10.dp).clip(CircleShape)
                        .background(
                            if (busy != null) Color(0xFFE8A33D)
                            else pal.accent)
                )
                Spacer(Modifier.width(8.dp))
                Text(statusText, Modifier.weight(1f), color = pal.text,
                    fontSize = 13.sp, maxLines = 1,
                    overflow = TextOverflow.Ellipsis)
                if (dialogMinimized) {
                    Text(
                        "恢复文件对话框",
                        Modifier.clip(RoundedCornerShape(12.dp))
                            .hoverHighlight(pal.selBg, pal.dialogSelBg)
                            .clickable { dialogMinimized = false }
                            .padding(horizontal = 10.dp, vertical = 6.dp),
                        color = pal.accentText, fontSize = 13.sp,
                        fontWeight = FontWeight.Bold, maxLines = 1)
                    Spacer(Modifier.width(8.dp))
                }
                WindowKey("−", pal.text, width = 40.dp, hoverColor = pal.selBg) {
                    zoom = (zoom / 1.25f).coerceIn(0.25f, 4f)
                }
                Text(
                    if (wide) "缩放 ${(zoom * 100).roundToInt()}%"
                    else "${(zoom * 100).roundToInt()}%",
                    color = pal.text, fontSize = 13.sp, maxLines = 1)
                WindowKey("＋", pal.text, width = 40.dp, hoverColor = pal.selBg) {
                    zoom = (zoom * 1.25f).coerceIn(0.25f, 4f)
                }
                // 窄分屏状态栏先保状态文字和缩放，选中位置/版本号让位
                if (selValid && boxMaxW >= 460.dp) {
                    Spacer(Modifier.width(6.dp))
                    Text("行${selRow + 1} 列${selCol + 1}", color = pal.text,
                        fontSize = 13.sp, maxLines = 1)
                }
                if (boxMaxW >= 420.dp) {
                    Spacer(Modifier.width(10.dp))
                    Text("v" + BuildConfig.VERSION_NAME, color = pal.muted,
                        fontSize = 13.sp, maxLines = 1)
                }
            }
        }

        // iOS 同步：实色标题/菜单栏 + 三栏大圆角面板卡 + 状态细条，
        // 卡片间留 12dp 间距、发丝描边分层。
        val cardShape = RoundedCornerShape(24.dp)
        Column(
            Modifier.fillMaxSize().background(pal.appBg).padding(12.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp)
        ) {
            Box(
                Modifier.fillMaxWidth().shadow(2.dp, cardShape).clip(cardShape)
                    .background(
                        Brush.horizontalGradient(
                            listOf(pal.titleGradStart, pal.titleGradEnd)))
                    .border(1.dp, pal.border, cardShape)
            ) { titleBar() }
            // 菜单栏永不藏：tinyH（矮屏）也保留，只藏工具栏，
            // 否则打开存档/导入等功能在矮屏上没有任何入口
            Column(
                Modifier.fillMaxWidth().shadow(2.dp, cardShape)
                    .clip(cardShape)
                    .background(pal.menuBg)
                    .border(1.dp, pal.border, cardShape)
            ) {
                menuBar()
                if (!compactH && !tinyH) {
                    HLine(pal)
                    toolBar()
                }
            }
            Row(
                Modifier.weight(1f).fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(8.dp)
            ) {
                if (wide && showLeft) {
                    leftPanel(
                        Modifier.width(leftPanelW).fillMaxHeight()
                            .shadow(2.dp, cardShape).clip(cardShape), false)
                }
                canvasArea(
                    Modifier.weight(1f).fillMaxHeight()
                        .shadow(2.dp, cardShape).clip(cardShape))
                if ((wide || medium) && showRight) {
                    rightPanel(
                        Modifier.width(rightPanelW).fillMaxHeight()
                            .shadow(2.dp, cardShape).clip(cardShape), false)
                }
            }
            Box(
                Modifier.fillMaxWidth().shadow(2.dp, cardShape).clip(cardShape)
                    .background(pal.menuBg)
                    .border(1.dp, pal.border, cardShape)
            ) { statusBar() }
        }

        // 窄屏：左右面板收成抽屉式覆盖层，画布为主
        if (!wide && drawerLeft) {
            Box(Modifier.fillMaxSize()
                .background(Color.Black.copy(alpha = 0.45f))
                .clickable(
                    interactionSource = remember { MutableInteractionSource() },
                    indication = null) { drawerLeft = false })
            leftPanel(
                Modifier.align(Alignment.CenterStart).fillMaxHeight()
                    .width(minOf(320.dp, maxWidth * 0.86f))
                    .shadow(8.dp, RoundedCornerShape(
                        topEnd = 28.dp, bottomEnd = 28.dp))
                    .clip(RoundedCornerShape(
                        topEnd = 28.dp, bottomEnd = 28.dp)), true)
        }
        if (!wide && !medium && drawerRight) {
            Box(Modifier.fillMaxSize()
                .background(Color.Black.copy(alpha = 0.45f))
                .clickable(
                    interactionSource = remember { MutableInteractionSource() },
                    indication = null) { drawerRight = false })
            rightPanel(
                Modifier.align(Alignment.CenterEnd).fillMaxHeight()
                    .width(minOf(340.dp, maxWidth * 0.88f))
                    .shadow(8.dp, RoundedCornerShape(
                        topStart = 28.dp, bottomStart = 28.dp))
                    .clip(RoundedCornerShape(
                        topStart = 28.dp, bottomStart = 28.dp)), true)
        }
        // Windows 式文件对话框（最小化时保留状态不画，工具栏可恢复）
        fileDialog?.let { request ->
            WindowsFileDialog(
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
                originalSaveSize = work.saveSize
            )
        }
    }

    // ---------- 导入完成对话框（原完成页内容全保留） ----------
    if (step == 2 && work.result != null) {
        // 显示与复制用同一份模板名（恢复场景 resultTemplate 可能为空、
        // 靠 result.templateName 兜底，复制不能复制出空字符串）
        val tpl = work.resultTemplate.ifBlank {
            work.result?.templateName ?: ""
        }
        val r = work.result
        AlertDialog(
            onDismissRequest = { step = 0 },
            title = { Text("导入完成") },
            text = {
                Column(
                    Modifier.verticalScroll(rememberScrollState()),
                    verticalArrangement = Arrangement.spacedBy(10.dp)
                ) {
                    Column(
                        Modifier.fillMaxWidth()
                            .clip(RoundedCornerShape(24.dp))
                            .background(pal.selBg)
                            .padding(horizontal = 16.dp, vertical = 18.dp),
                        horizontalAlignment = Alignment.CenterHorizontally,
                        verticalArrangement = Arrangement.spacedBy(4.dp)
                    ) {
                        Text("✓ 地图画已写入", fontSize = 20.sp,
                            fontWeight = FontWeight.Bold, color = pal.text)
                        Text("模板名（进游戏填这个）", fontSize = 13.sp,
                            color = pal.muted)
                        // 长模板名自动缩字号并可换行，不挤压
                        Text(tpl,
                            fontSize = when {
                                tpl.length <= 14 -> 30.sp
                                tpl.length <= 22 -> 25.sp
                                tpl.length <= 32 -> 20.sp
                                else -> 17.sp
                            },
                            fontWeight = FontWeight.Bold,
                            color = pal.accentText,
                            textAlign = TextAlign.Center)
                    }
                    Button(
                        onClick = { copyTemplateName(tpl, announce = false) },
                        modifier = Modifier.fillMaxWidth().height(48.dp),
                        shape = RoundedCornerShape(percent = 50),
                        colors = ButtonDefaults.buttonColors(
                            containerColor = pal.accent,
                            contentColor = Color.White)
                    ) {
                        Text(if (copied) "已复制模板名" else "复制模板名",
                            fontSize = 16.sp)
                    }
                    InfoRow("地图画", "${work.resultArt} · " +
                        "${work.resultGridW * work.resultGridH} 张" +
                        if (work.resultGridW > 0 && work.resultGridH > 0 &&
                            !(work.resultGridW == 1 && work.resultGridH == 1))
                            "（1-1…${work.resultGridH}-${work.resultGridW}）"
                        else "")
                    InfoRow("背板", backingLabel(work.resultBacking))
                    // 预计 vs 实际：预计用导入那一刻的快照
                    // （resultEstimate），之后改设置不回改；
                    // 快照为 -1（当时没算出来/旧版恢复）就只显示实际
                    InfoRow("体积增量", r?.let {
                        "+${fmtBytes(it.dbDeltaBytes)}" +
                            if (work.resultEstimate >= 0)
                                "（预计 +${fmtBytes(work.resultEstimate)}）"
                            else ""
                    } ?: "—")
                    if (r != null) {
                        InfoRow("地图记录",
                            "新建 ${r.newMapCount} 条 · 复用 ${r.reusedMapCount} 条")
                    }
                    // 背包预置结果：成功写方块名+格子位置，跳过写原因；
                    // 没开启预置时 presetReport 为 null、不显示这一行
                    r?.presetReport?.takeIf { it.isNotBlank() }?.let { report ->
                        InfoRow("背包预置", report)
                    }
                    work.outputFile?.name?.takeIf { it.isNotBlank() }?.let {
                        InfoRow("输出文件", it)
                    }
                    InfoRow("导入格式", saveFormatLabel(work.sourceFormat))
                    InfoRow("用法", "结构方块填模板名加载")
                    // 导出格式三选一：默认跟随导入格式，点选即按新格式重打包
                    Text("导出格式（默认跟随导入格式）",
                        fontWeight = FontWeight.Bold, color = pal.text)
                    val artBaseForName = sanitizeArtBase(
                        work.resultArt.ifBlank {
                            tpl.substringAfter(':', "海报1")
                        })
                    SaveFormat.entries.forEach { fmtOption ->
                        Row(
                            Modifier.fillMaxWidth()
                                .clip(RoundedCornerShape(16.dp))
                                .background(
                                    if (work.outputFormat == fmtOption) {
                                        pal.selBg
                                    } else {
                                        pal.btnBg
                                    })
                                .clickable(
                                    enabled = busy == null && !pickerOpen &&
                                        hasOutputFile
                                ) { repackExport(fmtOption) }
                                .padding(horizontal = 12.dp, vertical = 8.dp),
                            verticalAlignment = Alignment.CenterVertically
                        ) {
                            RadioButton(
                                selected = work.outputFormat == fmtOption,
                                onClick = { repackExport(fmtOption) },
                                enabled = busy == null && !pickerOpen &&
                                    hasOutputFile)
                            Column(Modifier.weight(1f)) {
                                Text(saveFormatLabel(fmtOption),
                                    fontWeight = FontWeight.Bold,
                                    color = pal.text)
                                Text(
                                    saveFormatDesc(fmtOption) + " · " +
                                        exportFileName(fmtOption, artBaseForName),
                                    color = pal.muted, fontSize = 13.sp)
                            }
                        }
                    }
                    // 写到哪里：默认另外导出，直接注入必须显式选+二次确认
                    Text("写到哪里", fontWeight = FontWeight.Bold,
                        color = pal.text)
                    Row(
                        Modifier.fillMaxWidth()
                            .clip(RoundedCornerShape(16.dp))
                            .background(
                                if (!destinationInject) pal.selBg else pal.btnBg)
                            .clickable(enabled = busy == null) {
                                destinationInject = false
                            }
                            .padding(horizontal = 12.dp, vertical = 8.dp),
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        RadioButton(
                            selected = !destinationInject,
                            onClick = { destinationInject = false },
                            enabled = busy == null)
                        Column(Modifier.weight(1f)) {
                            Text("另外导出（默认）",
                                fontWeight = FontWeight.Bold, color = pal.text)
                            Text("原存档不动，另存副本到所选位置",
                                color = pal.muted, fontSize = 13.sp)
                        }
                    }
                    Row(
                        Modifier.fillMaxWidth()
                            .clip(RoundedCornerShape(16.dp))
                            .background(
                                if (destinationInject) pal.selBg else pal.btnBg)
                            .clickable(enabled = busy == null) {
                                destinationInject = true
                            }
                            .padding(horizontal = 12.dp, vertical = 8.dp),
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        RadioButton(
                            selected = destinationInject,
                            onClick = { destinationInject = true },
                            enabled = busy == null)
                        Column(Modifier.weight(1f)) {
                            Text("直接注入原存档",
                                fontWeight = FontWeight.Bold, color = pal.text)
                            Text("写回原存档位置，注入前自动备份 .bak，需二次确认",
                                color = pal.muted, fontSize = 13.sp)
                        }
                    }
                    if (work.injected) {
                        Text("✓ 已直接注入原存档",
                            color = pal.accentText, fontWeight = FontWeight.Bold)
                    }
                    work.backupPath?.takeIf { File(it).isFile }?.let { bakPath ->
                        Text("备份：$bakPath（保留最近一份 .bak）",
                            color = pal.muted, fontSize = 13.sp)
                        OutlinedButton(
                            onClick = { requestRestore() },
                            enabled = busy == null && !pickerOpen,
                            modifier = Modifier.fillMaxWidth().height(48.dp),
                            shape = RoundedCornerShape(percent = 50),
                            border = BorderStroke(1.dp, pal.border),
                            colors = ButtonDefaults.outlinedButtonColors(
                                contentColor = pal.text,
                                disabledContentColor = pal.muted)
                        ) { Text("恢复备份（.bak）", fontSize = 15.sp) }
                    }
                    Column(
                        Modifier.fillMaxWidth()
                            .clip(RoundedCornerShape(24.dp))
                            .background(pal.warnBg)
                            .padding(14.dp),
                        verticalArrangement = Arrangement.spacedBy(4.dp)
                    ) {
                        Text("⚠ 先在空地试加载确认朝向，再正式放。",
                            color = pal.warnText, fontWeight = FontWeight.Bold)
                        Text("生成位置错了会覆盖那里的方块，游戏里没有撤销；" +
                            "结构方块需要创造 / OP 才能拿。",
                            color = pal.warnText, fontSize = 14.sp)
                    }
                    Button(
                        onClick = {
                            if (destinationInject) requestInject() else doSave()
                        },
                        enabled = busy == null && !pickerOpen &&
                            hasOutputFile,
                        modifier = Modifier.fillMaxWidth().height(52.dp),
                        shape = RoundedCornerShape(percent = 50),
                        colors = ButtonDefaults.buttonColors(
                            containerColor = pal.accent,
                            contentColor = Color.White,
                            disabledContainerColor = pal.btnBg,
                            disabledContentColor = pal.muted)
                    ) {
                        Text(
                            if (destinationInject) {
                                "直接注入原存档…"
                            } else {
                                "保存副本"
                            },
                            fontSize = 16.sp, fontWeight = FontWeight.Bold)
                    }
                    OutlinedButton(
                        onClick = { doShare() },
                        enabled = busy == null && hasOutputFile,
                        modifier = Modifier.fillMaxWidth().height(48.dp),
                        shape = RoundedCornerShape(percent = 50),
                        border = BorderStroke(1.dp, pal.border),
                        colors = ButtonDefaults.outlinedButtonColors(
                            contentColor = pal.text,
                            disabledContentColor = pal.muted)
                    ) { Text("分享副本", fontSize = 15.sp) }
                    Text(
                        "另外导出默认名：" +
                            (work.outputFile?.name ?: "—") +
                            "；直接注入会先备份原文件为 .bak，失败自动恢复",
                        color = pal.muted, fontSize = 13.sp)
                }
            },
            confirmButton = {
                TextButton(onClick = { step = 0 }) { Text("再导入一张") }
            }
        )
    }

    // ---------- 二次确认（退出 / 重置设置 / 清空已选） ----------
    confirmKind?.let { kind ->
        val title = when (kind) {
            "exit" -> "退出地图画导入？"
            "reset" -> "重置设置？"
            else -> "清空已选？"
        }
        val body = when (kind) {
            "exit" -> "退出后已选的存档、图片和拼图设置（宽高/画质/适配/" +
                "背板/命名）不会保留，下次打开要重新选；" +
                "主题和上次打开的文件夹位置会保留。"
            "reset" -> "宽高、画质、适配、背板和命名恢复默认，" +
                "已选的存档和图片不动。"
            else -> "已选的存档副本和图片都会清掉（原存档不动），" +
                "导入结果也一并清除，需要重新选择。"
        }
        AlertDialog(
            onDismissRequest = { confirmKind = null },
            title = { Text(title) },
            text = { Text(body) },
            confirmButton = {
                TextButton(onClick = {
                    confirmKind = null
                    when (kind) {
                        "exit" -> activity?.finish()
                        "reset" -> resetSettings()
                        else -> clearSelections()
                    }
                }) {
                    Text(when (kind) {
                        "exit" -> "退出"
                        "reset" -> "重置"
                        else -> "清空"
                    })
                }
            },
            dismissButton = {
                TextButton(onClick = { confirmKind = null }) { Text("取消") }
            }
        )
    }

    // ---------- 直接注入二次确认 ----------
    if (showInjectConfirm) {
        val targetLabel = work.savePath ?: work.saveName
        val backupLabel = if (work.saveUri != null) {
            "应用文件区 backups/${sanitizeArtBase(work.saveName)}.bak" +
                "（系统选择器单文件授权建不了同目录备份）"
        } else {
            "${work.saveName}.bak（与原存档同目录）"
        }
        AlertDialog(
            onDismissRequest = { showInjectConfirm = false },
            title = { Text("直接注入原存档？") },
            text = {
                Text(
                    "将把地图画写回原存档「$targetLabel」" +
                        "（${saveFormatLabel(work.outputFormat)}），原文件会被替换。\n\n" +
                        "注入前自动备份到 $backupLabel；先写临时文件全量校验" +
                        "（zip/db/level.dat）再原子替换，失败自动恢复备份。" +
                        if (work.outputFormat != work.sourceFormat) {
                            "\n\n注意：所选格式与导入格式（" +
                                saveFormatLabel(work.sourceFormat) +
                                "）不同，注入后原文件内容格式会随之改变" +
                                "（文件名不变）。"
                        } else {
                            ""
                        })
            },
            confirmButton = {
                TextButton(onClick = {
                    showInjectConfirm = false
                    doInject()
                }) { Text("直接注入") }
            },
            dismissButton = {
                TextButton(onClick = { showInjectConfirm = false }) {
                    Text("取消")
                }
            }
        )
    }

    // ---------- 恢复备份二次确认 ----------
    if (showRestoreConfirm) {
        AlertDialog(
            onDismissRequest = { showRestoreConfirm = false },
            title = { Text("恢复备份？") },
            text = {
                Text(
                    "将用备份 ${work.backupPath ?: ""} 覆盖原存档" +
                        "「${work.saveName}」，注入的地图画会随之消失。" +
                        "备份 .bak 本身保留，可再次恢复。")
            },
            confirmButton = {
                TextButton(onClick = {
                    showRestoreConfirm = false
                    doRestore()
                }) { Text("恢复备份") }
            },
            dismissButton = {
                TextButton(onClick = { showRestoreConfirm = false }) {
                    Text("取消")
                }
            }
        )
    }

    // ---------- 存档来源选择（本应用对话框 / 系统选择器） ----------
    if (showSaveSource) {
        AlertDialog(
            onDismissRequest = { showSaveSource = false },
            title = { Text("打开存档") },
            text = {
                Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                    val options = if (savePickerPref == 2) {
                        listOf(2, 1)
                    } else {
                        listOf(1, 2)
                    }
                    options.forEach { pref ->
                        val isSystem = pref == 2
                        Button(
                            onClick = {
                                showSaveSource = false
                                if (isSystem) openSaveSystem()
                                else openSaveInApp()
                            },
                            modifier = Modifier.fillMaxWidth().height(52.dp),
                            shape = RoundedCornerShape(percent = 50),
                            colors = ButtonDefaults.buttonColors(
                                containerColor = if (savePickerPref == pref) {
                                    pal.accent
                                } else {
                                    pal.btnBg
                                },
                                contentColor = if (savePickerPref == pref) {
                                    Color.White
                                } else {
                                    pal.text
                                })
                        ) {
                            Text(
                                (if (isSystem) {
                                    "系统文件选择器"
                                } else {
                                    "本应用文件对话框"
                                }) + if (savePickerPref == pref) {
                                    " · 上次用的"
                                } else {
                                    ""
                                },
                                fontSize = 16.sp,
                                fontWeight = FontWeight.Bold)
                        }
                    }
                    Text(
                        "网易加密 zip / 解密 zip / .mcworld 都能选，按 db 魔数" +
                            "自动识别；系统选择器免所有文件访问，直接注入靠" +
                            "选文件时拿到的写回授权。",
                        color = pal.muted, fontSize = 13.sp)
                }
            },
            confirmButton = {},
            dismissButton = {
                TextButton(onClick = { showSaveSource = false }) {
                    Text("取消")
                }
            }
        )
    }

    // ---------- 图片来源选择（本应用对话框 / 系统选择器） ----------
    if (showImageSource) {
        AlertDialog(
            onDismissRequest = { showImageSource = false },
            title = { Text("选择图片") },
            text = {
                Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                    val options = if (imagePickerPref == 2) {
                        listOf(2, 1)
                    } else {
                        listOf(1, 2)
                    }
                    options.forEach { pref ->
                        val isSystem = pref == 2
                        Button(
                            onClick = {
                                showImageSource = false
                                if (isSystem) openImageSystem()
                                else openImageInApp()
                            },
                            modifier = Modifier.fillMaxWidth().height(52.dp),
                            shape = RoundedCornerShape(percent = 50),
                            colors = ButtonDefaults.buttonColors(
                                containerColor = if (imagePickerPref == pref) {
                                    pal.accent
                                } else {
                                    pal.btnBg
                                },
                                contentColor = if (imagePickerPref == pref) {
                                    Color.White
                                } else {
                                    pal.text
                                })
                        ) {
                            Text(
                                (if (isSystem) {
                                    "系统图片选择器（相册）"
                                } else {
                                    "本应用文件对话框"
                                }) + if (imagePickerPref == pref) {
                                    " · 上次用的"
                                } else {
                                    ""
                                },
                                fontSize = 16.sp,
                                fontWeight = FontWeight.Bold)
                        }
                    }
                    Text("系统选择器免授权、直接从相册选；" +
                        "本应用对话框可浏览任意文件夹里的图片。",
                        color = pal.muted, fontSize = 13.sp)
                }
            },
            confirmButton = {},
            dismissButton = {
                TextButton(onClick = { showImageSource = false }) {
                    Text("取消")
                }
            }
        )
    }

    // ---------- 说明类对话框（菜单：预计增量/去重/使用说明/关于） ----------
    infoTitle?.let { title ->
        AlertDialog(
            onDismissRequest = { infoTitle = null },
            title = { Text(title) },
            text = {
                Text(infoBody,
                    Modifier.verticalScroll(rememberScrollState()))
            },
            confirmButton = {
                TextButton(onClick = { infoTitle = null }) { Text("知道了") }
            }
        )
    }

    busy?.let { msg ->
        AlertDialog(
            onDismissRequest = {},
            title = { Text("处理中") },
            text = {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    CircularProgressIndicator(Modifier.size(28.dp))
                    Spacer(Modifier.width(14.dp))
                    Text(msg)
                }
            },
            confirmButton = {
                if (busyCanCancel) {
                    TextButton(
                        onClick = {
                            cancelled.set(true)
                            cancelRequested = true
                            busy = "正在取消…"
                        },
                        enabled = !cancelRequested
                    ) { Text(if (cancelRequested) "正在取消…" else "取消") }
                }
            }
        )
    }
    notice?.let { msg ->
        AlertDialog(
            onDismissRequest = { notice = null },
            title = { Text("完成") },
            text = { Text(msg) },
            confirmButton = { TextButton(onClick = { notice = null }) { Text("知道了") } }
        )
    }
    error?.let { msg ->
        AlertDialog(
            onDismissRequest = { error = null },
            title = { Text("出问题了") },
            text = { Text(msg) },
            confirmButton = { TextButton(onClick = { error = null }) { Text("知道了") } }
        )
    }
}

private fun backingLabel(b: MapArtEngine.Backing): String = when (b) {
    MapArtEngine.Backing.SMOOTH_STONE -> "平滑石头"
    MapArtEngine.Backing.QUARTZ -> "石英块"
    MapArtEngine.Backing.NONE -> "无"
}

/** 背包预置隐藏方块清单（与 MC 音乐工坊一致）：id / 胶囊名 / 格子简称。 */
private val PRESET_BLOCKS: List<Triple<String, String, String>> = listOf(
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

private fun presetBlockLabel(blockId: String): String =
    PRESET_BLOCKS.firstOrNull { it.first == blockId }?.second ?: blockId

/** 格子位置文案：0..8 快捷栏第 1..9 格，9..35 背包第 1..27 格。 */
private fun presetSlotLabel(slot: Int): String =
    if (slot < 9) "快捷栏第 ${slot + 1} 格" else "背包第 ${slot - 8} 格"

/** iOS 同步配色：浅纯白底/深纯黑底、栏实色、面板 grouped 灰、发丝描边。
 *  muted 用 iOS 次级标签色（深 #98989F / 浅 #6C6C70），面板底上可读。 */
internal class ProPalette(
    val appBg: Color, val titleBg: Color, val menuBg: Color,
    val panelBg: Color, val canvasBg: Color, val btnBg: Color,
    val border: Color, val text: Color, val muted: Color,
    val accent: Color, val accentText: Color, val selBg: Color,
    val tileBg: Color, val inputBg: Color, val gridLine: Color,
    val warnBg: Color, val warnText: Color, val closeRed: Color,
    val titleGradStart: Color, val titleGradEnd: Color,
    val navBg: Color, val dialogBg: Color, val dialogSelBg: Color
)

internal fun proPalette(dark: Boolean): ProPalette = if (dark) ProPalette(
    appBg = Color(0xFF000000), titleBg = Color(0xFF000000),
    menuBg = Color(0xFF000000), panelBg = Color(0xFF1C1C1E),
    canvasBg = Color(0xFF000000), btnBg = Color(0xFF2C2C2E),
    border = Color(0xFF38383A), text = Color(0xFFFFFFFF),
    muted = Color(0xFF98989F), accent = Color(0xFF1F9D4D),
    accentText = Color(0xFF30D158), selBg = Color(0xFF1E3A28),
    tileBg = Color(0xFF1E3A28), inputBg = Color(0xFF2C2C2E),
    gridLine = Color(0x1FFFFFFF), warnBg = Color(0xFF4A3A12),
    warnText = Color(0xFFF2D38A), closeRed = Color(0xFFFF6961),
    titleGradStart = Color(0xFF000000), titleGradEnd = Color(0xFF000000),
    navBg = Color(0xFF1C1C1E), dialogBg = Color(0xFF1C1C1E),
    dialogSelBg = Color(0xFF123A5C)
) else ProPalette(
    appBg = Color(0xFFFFFFFF), titleBg = Color(0xFFFFFFFF),
    menuBg = Color(0xFFFFFFFF), panelBg = Color(0xFFF2F2F7),
    canvasBg = Color(0xFFFFFFFF), btnBg = Color(0xFFE9E9EB),
    border = Color(0xFFD1D1D6), text = Color(0xFF000000),
    muted = Color(0xFF6C6C70), accent = Color(0xFF1F9D4D),
    accentText = Color(0xFF1B7A3D), selBg = Color(0xFFDCF0E4),
    tileBg = Color(0xFFE2EFE6), inputBg = Color(0xFFFFFFFF),
    gridLine = Color(0x14000000), warnBg = Color(0xFFFDF3D6),
    warnText = Color(0xFF7A4D00), closeRed = Color(0xFFFF3B30),
    titleGradStart = Color(0xFFFFFFFF), titleGradEnd = Color(0xFFFFFFFF),
    navBg = Color(0xFFF2F2F7), dialogBg = Color(0xFFFFFFFF),
    dialogSelBg = Color(0xFFE1F0FF)
)

private class MenuEntry(
    val label: String,
    val enabled: Boolean = true,
    val checked: Boolean = false,
    val action: () -> Unit = {}
)

/** 菜单栏一项：点开下拉，空 label 是分隔线。 */
@Composable
private fun ProMenu(label: String, pal: ProPalette, items: List<MenuEntry>) {
    var expanded by remember { mutableStateOf(false) }
    Box {
        Box(
            Modifier.height(40.dp).clip(RoundedCornerShape(percent = 50))
                .hoverHighlight(pal.btnBg, pal.selBg)
                .clickable { expanded = true }
                .padding(horizontal = 14.dp),
            contentAlignment = Alignment.Center
        ) {
            Text(label, color = pal.text, fontSize = 15.sp)
        }
        DropdownMenu(
            expanded = expanded,
            onDismissRequest = { expanded = false },
            containerColor = pal.panelBg
        ) {
            items.forEach { item ->
                if (item.label.isEmpty()) {
                    HorizontalDivider(color = pal.border)
                } else {
                    DropdownMenuItem(
                        text = {
                            Text(
                                (if (item.checked) "✓ " else "　 ") + item.label,
                                fontSize = 15.sp)
                        },
                        enabled = item.enabled,
                        colors = MenuDefaults.itemColors(
                            textColor = pal.text,
                            disabledTextColor = pal.muted),
                        onClick = {
                            expanded = false
                            item.action()
                        }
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

/** 标题栏窗口键 / 状态栏缩放键：圆形按钮，44dp 高触摸区。 */
@Composable
internal fun WindowKey(
    symbol: String, color: Color, width: androidx.compose.ui.unit.Dp = 52.dp,
    hoverColor: Color = Color.Transparent,
    onClick: () -> Unit
) {
    Box(
        Modifier.size(width = width, height = 44.dp)
            .clickable { onClick() },
        contentAlignment = Alignment.Center
    ) {
        Box(
            Modifier.size(36.dp).clip(CircleShape)
                .hoverHighlight(hoverColor, hoverColor),
            contentAlignment = Alignment.Center
        ) {
            Text(symbol, color = color, fontSize = 15.sp)
        }
    }
}

/** 工具栏按钮：44dp 高，手指尺寸。 */
@Composable
private fun ToolBtn(
    label: String, pal: ProPalette, primary: Boolean, enabled: Boolean,
    onClick: () -> Unit
) {
    Button(
        onClick = onClick, enabled = enabled,
        modifier = Modifier.height(if (primary) 52.dp else 44.dp),
        shape = RoundedCornerShape(percent = 50),
        contentPadding = PaddingValues(
            horizontal = if (primary) 24.dp else 18.dp, vertical = 0.dp),
        colors = ButtonDefaults.buttonColors(
            containerColor = if (primary) pal.accent else pal.btnBg,
            contentColor = if (primary) Color.White else pal.text,
            disabledContainerColor = pal.btnBg.copy(alpha = 0.5f),
            disabledContentColor = pal.muted)
    ) {
        Text(label, fontSize = 15.sp, maxLines = 1,
            fontWeight = if (primary) FontWeight.Bold else FontWeight.Normal)
    }
}

@Composable
private fun HLine(pal: ProPalette) {
    Box(Modifier.fillMaxWidth().height(1.dp).background(pal.border))
}

@Composable
private fun VLine(pal: ProPalette) {
    Box(Modifier.width(1.dp).fillMaxHeight().background(pal.border))
}

@Composable
private fun SectionTitle(
    text: String, pal: ProPalette, modifier: Modifier = Modifier
) {
    Text(text, modifier, color = pal.muted, fontSize = 13.sp,
        fontWeight = FontWeight.Bold)
}

/** 项目树一行：图标 + 文字，选中绿底，可点。 */
@Composable
private fun TreeRow(
    pal: ProPalette, icon: String, text: String, selected: Boolean,
    muted: Boolean, onClick: () -> Unit
) {
    Row(
        Modifier.fillMaxWidth().heightIn(min = 44.dp)
            .clip(RoundedCornerShape(12.dp))
            .hoverHighlight(
                if (selected) pal.selBg else Color.Transparent, pal.selBg)
            .clickable { onClick() }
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
private fun TreeChild(pal: ProPalette, text: String) {
    Text(text, Modifier.padding(start = 28.dp, top = 2.dp, bottom = 2.dp),
        color = pal.text, fontSize = 14.sp, maxLines = 1,
        overflow = TextOverflow.Ellipsis)
}

/** 属性面板只读值行：标签 + 灰底值框。 */
@Composable
private fun PropValueRow(pal: ProPalette, label: String, value: String) {
    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
        Text(label, color = pal.muted, fontSize = 14.sp,
            modifier = Modifier.width(76.dp))
        Box(
            Modifier.weight(1f).heightIn(min = 40.dp)
                .clip(RoundedCornerShape(12.dp))
                .background(pal.inputBg)
                .border(1.dp, pal.border, RoundedCornerShape(12.dp))
                .padding(horizontal = 10.dp, vertical = 8.dp),
            contentAlignment = Alignment.CenterStart
        ) {
            Text(value, color = pal.text, fontSize = 14.sp, maxLines = 1,
                overflow = TextOverflow.Ellipsis)
        }
    }
}

@Composable
private fun StepperRowPro(
    pal: ProPalette, label: String, value: Int,
    minValue: Int = 1, maxValue: Int = 16, onChange: (Int) -> Unit
) {
    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
        Text(label, color = pal.muted, fontSize = 14.sp,
            modifier = Modifier.width(76.dp))
        OutlinedButton(
            onClick = { onChange(value - 1) }, enabled = value > minValue,
            modifier = Modifier.size(width = 52.dp, height = 44.dp),
            contentPadding = PaddingValues(0.dp),
            shape = RoundedCornerShape(12.dp),
            border = BorderStroke(1.dp, pal.border),
            colors = ButtonDefaults.outlinedButtonColors(
                contentColor = pal.text, disabledContentColor = pal.muted)
        ) { Text("−", fontSize = 20.sp) }
        Box(
            Modifier.weight(1f).height(44.dp).padding(horizontal = 6.dp)
                .clip(RoundedCornerShape(12.dp))
                .background(pal.inputBg)
                .border(1.dp, pal.border, RoundedCornerShape(12.dp)),
            contentAlignment = Alignment.Center
        ) {
            Text("$value", color = pal.text, fontSize = 17.sp,
                fontWeight = FontWeight.Bold)
        }
        OutlinedButton(
            onClick = { onChange(value + 1) }, enabled = value < maxValue,
            modifier = Modifier.size(width = 52.dp, height = 44.dp),
            contentPadding = PaddingValues(0.dp),
            shape = RoundedCornerShape(12.dp),
            border = BorderStroke(1.dp, pal.border),
            colors = ButtonDefaults.outlinedButtonColors(
                contentColor = pal.text, disabledContentColor = pal.muted)
        ) { Text("＋", fontSize = 18.sp) }
    }
}

/** 等宽分段控件：灰底轨道、选中绿底白字。 */
@Composable
private fun SegmentedRowPro(
    pal: ProPalette, label: String, options: List<String>, selected: Int,
    onSelect: (Int) -> Unit
) {
    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
        Text(label, color = pal.muted, fontSize = 14.sp,
            modifier = Modifier.width(76.dp))
        Row(
            Modifier.weight(1f)
                .clip(RoundedCornerShape(percent = 50))
                .background(pal.inputBg)
                .border(1.dp, pal.border, RoundedCornerShape(percent = 50))
                .padding(3.dp),
            horizontalArrangement = Arrangement.spacedBy(3.dp)
        ) {
            options.forEachIndexed { i, text ->
                val sel = i == selected
                Box(
                    Modifier.weight(1f).height(44.dp)
                        .clip(RoundedCornerShape(percent = 50))
                        .hoverHighlight(
                            if (sel) pal.accent else Color.Transparent,
                            if (sel) pal.accent else pal.selBg)
                        .semantics { this.selected = sel }
                        .clickable(role = Role.RadioButton) { onSelect(i) },
                    contentAlignment = Alignment.Center
                ) {
                    Text(
                        text, maxLines = 1, overflow = TextOverflow.Ellipsis,
                        fontSize = 14.sp,
                        color = if (sel) Color.White else pal.text,
                        fontWeight = if (sel) FontWeight.Bold
                            else FontWeight.Normal
                    )
                }
            }
        }
    }
}

/** 画布顶部标尺：每块一刻度，隔几块标块号（0 起）。 */
@Composable
private fun RulerH(pal: ProPalette, blocks: Int, width: androidx.compose.ui.unit.Dp) {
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
                // 标签夹取：首尾标签居中画会裁掉半个字，按实测字宽夹回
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
private fun RulerV(pal: ProPalette, blocks: Int, height: androidx.compose.ui.unit.Dp) {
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
                // 基线夹取：首行标签顶部、末行标签底部都不裁半字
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
internal fun proFieldColors(pal: ProPalette) =
    OutlinedTextFieldDefaults.colors(
        focusedBorderColor = pal.accent,
        unfocusedBorderColor = pal.border,
        focusedContainerColor = pal.inputBg,
        unfocusedContainerColor = pal.inputBg,
        focusedTextColor = pal.text,
        unfocusedTextColor = pal.text,
        cursorColor = pal.accent,
        focusedLabelColor = pal.accentText,
        unfocusedLabelColor = pal.muted
    )

@Composable
private fun InfoRow(k: String, v: String) {
    Row(Modifier.fillMaxWidth()) {
        Text(k, color = MaterialTheme.colorScheme.onSurfaceVariant)
        Spacer(Modifier.width(16.dp))
        Text(v, fontWeight = FontWeight.Medium,
            modifier = Modifier.weight(1f), textAlign = TextAlign.End)
    }
}
