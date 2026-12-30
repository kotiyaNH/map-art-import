package ci.kz.kotiya.mapart

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Matrix
import android.graphics.Paint
import android.graphics.Rect
import android.graphics.RectF
import android.media.ExifInterface
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.saveable.Saver
import androidx.compose.runtime.setValue
import ci.kz.kotiya.mapart.engine.MapArtEngine
import ci.kz.kotiya.mapart.engine.SaveCryptoEngine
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
import java.util.zip.ZipEntry
import java.util.zip.ZipException
import java.util.zip.ZipInputStream
import java.util.zip.ZipOutputStream
import kotlin.math.max
import kotlin.math.min
import org.json.JSONArray
import org.json.JSONObject

// 业务逻辑层：状态/存档解压打包/注入恢复/图片处理。公开 API 与行为
// 与旧 WorkLogic.kt 逐项一致（重写只整理实现，不改规格）。

internal enum class Adapt { CROP, FIT, STRETCH }

internal val AdaptSaver = Saver<Adapt, Int>(
    save = { it.ordinal },
    restore = { Adapt.entries.getOrElse(it) { Adapt.CROP } }
)

/** 存档格式：导入按 db 魔数识别（网易加密/明文），明文再按后缀分
 *  解密 zip 与 .mcworld；导出三选一默认跟随导入格式。 */
internal enum class SaveFormat { NETEASE, PLAIN_ZIP, MCWORLD }

internal fun saveFormatLabel(format: SaveFormat): String = when (format) {
    SaveFormat.NETEASE -> "网易加密"
    SaveFormat.PLAIN_ZIP -> "解密 zip"
    SaveFormat.MCWORLD -> "国际版 .mcworld"
}

internal fun saveFormatDesc(format: SaveFormat): String = when (format) {
    SaveFormat.NETEASE -> "加密回网易格式"
    SaveFormat.PLAIN_ZIP -> "通用压缩包"
    SaveFormat.MCWORLD -> "点开就能导入"
}

/** 导出文件名：<画名>-地图画[-加密].zip / <画名>-地图画.mcworld。 */
internal fun exportFileName(format: SaveFormat, artBase: String): String =
    when (format) {
        SaveFormat.NETEASE -> "$artBase-地图画-加密.zip"
        SaveFormat.PLAIN_ZIP -> "$artBase-地图画.zip"
        SaveFormat.MCWORLD -> "$artBase-地图画.mcworld"
    }

internal val BackingSaver = Saver<MapArtEngine.Backing, Int>(
    save = { it.ordinal },
    restore = {
        MapArtEngine.Backing.values().getOrElse(it) { MapArtEngine.Backing.SMOOTH_STONE }
    }
)

internal class WorkState {
    var unzippedDir: File? = null    // 解压目录（副本，打包时整目录打包，保留顶层文件夹与额外文件）
    var worldDir: File? = null       // 解压目录里的存档根（含 db / level.dat）
    var savePath: String? = null     // 原存档绝对路径，保存时防覆盖
    var restoredLegacySave: Boolean = false // 旧版 content:// 恢复标记（不进 saver）
    var saveName: String = ""
    var saveSize: Long = 0
    var mapCount: Int = -1
    // 导出/备份/注入状态进快照状态：改完界面立刻重组刷新按钮与状态行
    var outputFile: File? by mutableStateOf(null)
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
    var backupPath: String? by mutableStateOf(null)
    var injected: Boolean by mutableStateOf(false)
}

/** WorkState 的进程被杀恢复：只存路径/字符串/数字，共 25 项，顺序与
 * 旧版一致保兼容。pending 不存——进程被杀时引擎写没写完无法确认，
 * 恢复成 pending 会把没写模板的副本当已写入打包；宁可撞名提示后
 * 让用户重选原存档。 */
internal val WorkStateSaver = Saver<WorkState, ArrayList<String>>(
    save = { w ->
        arrayListOf(
            w.unzippedDir?.absolutePath ?: "",              // 0
            w.worldDir?.absolutePath ?: "",                 // 1
            w.savePath ?: "",                               // 2
            w.saveName,                                     // 3
            w.saveSize.toString(),                          // 4
            w.mapCount.toString(),                          // 5
            w.outputFile?.absolutePath ?: "",               // 6
            w.result?.dbDeltaBytes?.toString() ?: "",       // 7
            w.result?.newMapCount?.toString() ?: "",        // 8
            w.result?.reusedMapCount?.toString() ?: "",     // 9
            w.resultTemplate,                               // 10
            w.resultArt,                                    // 11
            w.resultGridW.toString(),                       // 12
            w.resultGridH.toString(),                       // 13
            w.resultBacking.ordinal.toString(),             // 14
            w.resultEstimate.toString(),                    // 15
            w.sourceFormat.ordinal.toString(),              // 16
            w.outputFormat.ordinal.toString(),              // 17
            w.cryptoKeyText,                                // 18
            w.saveUri ?: "",                                // 19
            if (w.saveUriWritable) "1" else "0",            // 20
            w.backupPath ?: "",                             // 21
            if (w.injected) "1" else "0",                   // 22
            w.result?.presetReport ?: "",                   // 23
            if (w.result?.presetApplied == true) "1" else "0" // 24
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
internal fun friendlyError(e: Throwable, fallback: String): String = when (e) {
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

internal fun isCancelError(e: Throwable): Boolean = e.message == "已取消"

/** 模板名规范化：去首尾空白、命名空间转小写（游戏按小写命名空间找模板）。 */
internal fun normalizeTemplateName(raw: String): String {
    val t = raw.trim()
    val i = t.indexOf(':')
    return if (i >= 0) t.substring(0, i).lowercase(Locale.ROOT) + t.substring(i) else t
}

/** 模板名校验，返回中文问题说明；null 表示没问题。 */
// 命名校验统一口径：128 字上限、全角冒号提示、斜杠只许中间单斜杠；
// * ? " < > | 一律拒绝（模板名/画名同一套，免得导出/分享时才出问题）。
internal fun templateNameError(raw: String): String? {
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

internal fun artNameError(raw: String): String? {
    val t = raw.trim()
    if (t.length > 128) return "地图画名称太长了，控制在 128 个字以内"
    if (t.any { it in "*?\"<>|" }) return "地图画名称里不能有 * ? \" < > |"
    if (t.any { it.isISOControl() }) return "地图画名称里有不能用的字符"
    return null
}

/** 文件名基底清理共用：非法/控制/格式字符换 _，截 60 字（与 iOS 一致，
 *  防拼后缀后超文件系统 255 字节上限），尾部高代理截断防半个字符。 */
private fun sanitizeBase(raw: String, fallback: String): String {
    var base = raw.map { c ->
        if (c.isISOControl() || c in "/\\:*?\"<>|" ||
            Character.getType(c) == Character.FORMAT.toInt()) '_' else c
    }.joinToString("").trim().trim('.', ' ')
        .take(60).trim().trim('.', ' ')
    if (base.isNotEmpty() && base.last().isHighSurrogate()) base = base.dropLast(1)
    return base.ifBlank { fallback }
}

/** 输出文件名清理：显示名可能带路径分隔符等，不能直接拼进文件路径。 */
internal fun sanitizeFileBase(name: String): String =
    sanitizeBase(name.substringBeforeLast('.'), "存档")

/** 画名转文件名基底：不剥扩展名（画名带点也保留），只清非法字符。 */
internal fun sanitizeArtBase(name: String): String =
    sanitizeBase(name, "海报1")

// ---- 批量多图队列（上限 20，与 iOS 同口径） ----

internal const val BATCH_QUEUE_MAX = 20

internal enum class BatchItemStatus {
    PENDING, PROCESSING, SUCCESS, FAILED, CANCELLED
}

internal fun batchStatusLabel(status: BatchItemStatus): String = when (status) {
    BatchItemStatus.PENDING -> "待处理"
    BatchItemStatus.PROCESSING -> "处理中"
    BatchItemStatus.SUCCESS -> "成功"
    BatchItemStatus.FAILED -> "失败"
    BatchItemStatus.CANCELLED -> "已取消"
}

/**
 * 队列一项：图片已拷贝到应用缓存（filePath），删项/清空/成功移出
 * 时删缓存文件。artName/templateName 在批量运行开始时按文件名
 * 清洗+撞名后缀定格，失败留队列重试时重新定格。
 */
internal data class BatchQueueItem(
    val id: Long,
    val filePath: String,
    val displayName: String,
    val status: BatchItemStatus = BatchItemStatus.PENDING,
    val artName: String = "",
    val templateName: String = "",
    val failure: String = ""
)

/** 批量一轮里一张图的结果（完成页清单/分享说明/历史共用）。 */
internal data class BatchOutcome(
    val itemId: Long = 0L,
    val artName: String,
    val templateName: String,
    val success: Boolean,
    val reason: String = "",
    val deltaBytes: Long = 0L,
    val newCount: Int = 0,
    val reusedCount: Int = 0,
    val presetReport: String? = null,
    val presetApplied: Boolean = false
)

/**
 * 批量已写入副本、但还没打包成功（打包失败/打包中取消/处理中
 * 取消且已有成功）时留着：重试只重新打包，不重复写引擎。
 * 与单图 pendingResult/pendingKey 完全分离，互不破坏。
 * outcomes 含本轮全部结果（成功+失败+已取消），打包成功后
 * 完成页清单与历史都按它呈现。
 */
internal data class BatchPendingState(
    val outcomes: List<BatchOutcome>,
    val gridW: Int,
    val gridH: Int,
    val quantBits: Int,
    val adapt: Adapt,
    val borderChoice: Int,
    val backing: MapArtEngine.Backing,
    val format: SaveFormat,
    val exportBase: String
) {
    val successCount: Int get() = outcomes.count { it.success }
}

/**
 * 批量画名：取文件名去扩展名，空白/控制/非法字符换 _ 并折叠，
 * 首尾去 _ . 空格，截 60 字（与 sanitizeBase 同口径防超长），
 * 空了兜底「地图画」。模板名 mapart:<画名> 由此拼，画名里
 * 不留空格/冒号/斜杠，模板名校验天然通过。
 */
internal fun batchArtName(displayName: String): String {
    val raw = displayName.substringAfterLast('/').substringAfterLast('\\')
    val noExt = if (raw.lastIndexOf('.') > 0) {
        raw.substring(0, raw.lastIndexOf('.'))
    } else {
        raw
    }
    var base = noExt.map { c ->
        if (c.isWhitespace() || c.isISOControl() || c in "/\\:*?\"<>|" ||
            Character.getType(c) == Character.FORMAT.toInt()
        ) '_' else c
    }.joinToString("")
    base = base.replace(Regex("_{2,}"), "_")
        .trim('_', '.', ' ')
        .take(60).trim('_', '.', ' ')
    if (base.isNotEmpty() && base.last().isHighSurrogate()) {
        base = base.dropLast(1).trim('_', '.', ' ')
    }
    return base.ifBlank { "地图画" }
}

/**
 * 撞名加 -2/-3：base 不在 taken 里原样返回，否则从 -2 起找
 * 第一个空位；截断保证结果 ≤ maxLen（后缀不被截掉）。
 * taken 须已规范化（模板名比对口径与 templateNames 一致）。
 */
internal fun dedupeWithSuffix(
    base: String, taken: Set<String>, maxLen: Int = 60
): String {
    val clean = base.take(maxLen)
    if (clean !in taken) return clean
    var n = 2
    while (true) {
        val suffix = "-$n"
        val candidate = clean.take((maxLen - suffix.length).coerceAtLeast(1)) +
            suffix
        if (candidate !in taken) return candidate
        n++
    }
}

internal fun fmtBytes(n: Long): String {
    val sign = if (n < 0) "-" else ""
    val a = kotlin.math.abs(n)
    return sign + when {
        a < 1024 -> "$a B"
        a < 1024L * 1024 -> "%.1f KB".format(a / 1024.0)
        a < 1024L * 1024 * 1024 -> "%.1f MB".format(a / 1024.0 / 1024.0)
        else -> "%.2f GB".format(a / 1024.0 / 1024.0 / 1024.0)
    }
}

/** 带符号增量：正数加 +，负数自带 -，零不加号。 */
internal fun fmtDelta(n: Long): String =
    if (n > 0) "+" + fmtBytes(n) else fmtBytes(n)

/**
 * 解压存档 zip 到 dest（新目录，调用方保证不与正在用的副本重叠）。
 * 防路径穿越（含同前缀兄弟目录）、防文件数/解压总量失控，可取消。
 */
internal fun unzipWorld(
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
    try {
        ZipInputStream(BufferedInputStream(FileInputStream(source))).use { zis ->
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
internal fun locateWorldRoot(dest: File): File {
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
internal fun zipWorld(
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
internal fun packWorldExport(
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
    // 旧导出保留不清（冷启动保留口径），只清打包临时文件
    return out
}

/** 流式拷贝并 fsync（备份/注入临时文件落盘要真写进存储）。 */
internal fun copyFileSync(source: File, target: File) {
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
internal fun atomicReplace(tmp: File, target: File) {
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
internal fun restoreBackupToFile(backup: File, target: File) {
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
internal fun injectToFile(output: File, target: File, format: SaveFormat): File {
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

internal fun decodeBitmap(file: File, maxSide: Int = 4096): Bitmap {
    if (!file.isFile) {
        throw IllegalStateException("这张图片找不到了（可能已被移动或删除），重新选一张")
    }
    val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
    BitmapFactory.decodeFile(file.absolutePath, bounds)
    if (bounds.outWidth <= 0 || bounds.outHeight <= 0) {
        throw IllegalStateException("这张图片读不出来（可能是不支持的格式），换一张试试")
    }
    var sample = 1
    val cap = maxSide.coerceAtLeast(512)
    while (max(bounds.outWidth, bounds.outHeight) / sample > cap) sample *= 2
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
internal fun applyExifOrientation(file: File, bmp: Bitmap): Bitmap {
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
internal fun rotate90(src: Bitmap): Bitmap {
    val matrix = Matrix().apply { postRotate(90f) }
    return Bitmap.createBitmap(src, 0, 0, src.width, src.height, matrix, true)
}

/** 按适配方式把原图处理成 w*128 × h*128。 */
internal fun processImage(src: Bitmap, w: Int, h: Int, adapt: Adapt, borderColor: Int): Bitmap {
    val tw = w * 128; val th = h * 128
    val out = Bitmap.createBitmap(tw, th, Bitmap.Config.ARGB_8888)
    val canvas = Canvas(out)
    val paint = Paint(Paint.ANTI_ALIAS_FLAG or Paint.FILTER_BITMAP_FLAG)
    when (adapt) {
        Adapt.STRETCH -> canvas.drawBitmap(src, null, Rect(0, 0, tw, th), paint)
        Adapt.CROP -> {
            val scale = max(tw.toFloat() / src.width, th.toFloat() / src.height)
            val dw = src.width * scale; val dh = src.height * scale
            val left = (tw - dw) / 2f; val top = (th - dh) / 2f
            canvas.drawBitmap(src, null,
                RectF(left, top, left + dw, top + dh), paint)
        }
        Adapt.FIT -> {
            canvas.drawColor(borderColor)
            val scale = min(tw.toFloat() / src.width, th.toFloat() / src.height)
            val dw = src.width * scale; val dh = src.height * scale
            val left = (tw - dw) / 2f; val top = (th - dh) / 2f
            canvas.drawBitmap(src, null,
                RectF(left, top, left + dw, top + dh), paint)
        }
    }
    return out
}

internal fun averageEdgeColor(src: Bitmap): Int {
    val small = Bitmap.createScaledBitmap(src, 16, 16, true)
    var r = 0L; var g = 0L; var b = 0L; var n = 0
    for (x in 0 until 16) for (y in intArrayOf(0, 15)) {
        val c = small.getPixel(x, y)
        r += Color.red(c); g += Color.green(c)
        b += Color.blue(c); n++
    }
    if (small !== src) small.recycle()
    return Color.rgb((r / n).toInt(), (g / n).toInt(), (b / n).toInt())
}

internal fun tilesOf(
    processed: Bitmap, w: Int, h: Int,
    isCancelled: () -> Boolean = { false }
): List<ByteArray> {
    val tiles = ArrayList<ByteArray>(w * h)
    val px = IntArray(128 * 128)
    for (row in 0 until h) {
        if (isCancelled()) throw java.util.concurrent.CancellationException("已取消")
        for (col in 0 until w) {
            processed.getPixels(px, 0, 128, col * 128, row * 128, 128, 128)
        val bytes = ByteArray(128 * 128 * 4)
        for (i in px.indices) {
            val c = px[i]
            bytes[i * 4] = (c shr 16).toByte()
            bytes[i * 4 + 1] = (c shr 8).toByte()
            bytes[i * 4 + 2] = c.toByte()
            bytes[i * 4 + 3] = 255.toByte()
        }
        tiles.add(bytes)
        }
    }
    return tiles
}

/**
 * 预览图：对拼图每个像素套与引擎 quantize 完全相同的量化
 * （RGB 掩码截断 5bit &0xF8、4bit &0xF0、8bit 不变，无舍入无还原展开；
 * alpha 压平 255，与 tilesOf 切块一致），显示像素与写入存档逐像素一致。
 * 只作用于显示副本；导入仍把未量化 processed 交给引擎量化，不双重量化。
 */
internal fun quantizedPreview(processed: Bitmap, quantBits: Int): Bitmap {
    val mask = when (quantBits) {
        5 -> 0xF8
        4 -> 0xF0
        else -> 0xFF
    }
    val w = processed.width; val h = processed.height
    val out = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
    // 逐行处理，不再整图 IntArray（16x16 时省约 16MiB 峰值）
    val px = IntArray(w)
    for (y in 0 until h) {
        processed.getPixels(px, 0, w, 0, y, w, 1)
        for (i in px.indices) {
            val c = px[i]
            val r = ((c shr 16) and 0xFF) and mask
            val g = ((c shr 8) and 0xFF) and mask
            val b = (c and 0xFF) and mask
            px[i] = (0xFF shl 24) or (r shl 16) or (g shl 8) or b
        }
        out.setPixels(px, 0, w, 0, y, w, 1)
    }
    return out
}

// ---- 拼图预设收藏 / 导入历史（prefs JSON，坏数据钳制后丢弃不崩） ----

/**
 * 拼图预设：只存宽高/画质/适配/边色/背板，不含模板名/画名/
 * 背包预置/导出格式。name 是自动命名（设置摘要），不让用户起名。
 */
internal data class PuzzlePreset(
    val name: String,
    val gridW: Int,
    val gridH: Int,
    val quantBits: Int,
    val adapt: Adapt,
    val borderChoice: Int,
    val backing: MapArtEngine.Backing
) {
    fun sameSettingsAs(other: PuzzlePreset): Boolean =
        gridW == other.gridW && gridH == other.gridH &&
            quantBits == other.quantBits && adapt == other.adapt &&
            borderChoice == other.borderChoice && backing == other.backing
}

internal const val PUZZLE_PRESET_MAX = 8
internal const val IMPORT_HISTORY_MAX = 50

/** 预设自动命名：宽×高 · 画质 · 适配（留边带边色、背板非默认带背板）。 */
internal fun autoPresetName(
    gridW: Int, gridH: Int, quantBits: Int, adapt: Adapt,
    borderChoice: Int, backing: MapArtEngine.Backing
): String {
    val quant = when (quantBits) {
        8 -> "原图"
        4 -> "省体积"
        else -> "均衡"
    }
    val adaptText = when (adapt) {
        Adapt.CROP -> "裁剪"
        Adapt.STRETCH -> "拉伸"
        Adapt.FIT -> "留边·" + when (borderChoice) {
            1 -> "黑边"
            2 -> "白边"
            else -> "平均边"
        }
    }
    val backingText = when (backing) {
        MapArtEngine.Backing.QUARTZ -> " · 石英背板"
        MapArtEngine.Backing.NONE -> " · 无背板"
        else -> ""
    }
    return "$gridW×$gridH · $quant · $adaptText$backingText"
}

private fun clampQuantBits(v: Int): Int =
    if (v == 8 || v == 4) v else 5

private fun clampAdapt(v: Int): Adapt =
    Adapt.entries.getOrElse(v) { Adapt.CROP }

private fun clampBacking(v: Int): MapArtEngine.Backing =
    MapArtEngine.Backing.values().getOrElse(v) {
        MapArtEngine.Backing.SMOOTH_STONE
    }

/** 读预设：JSON 坏/字段越界一律钳制或丢弃，上限 8、按设置去重。 */
internal fun loadPuzzlePresets(ctx: Context): List<PuzzlePreset> = try {
    val raw = mapArtPrefs(ctx).getString("puzzle_presets_v1", null)
    if (raw.isNullOrBlank()) {
        emptyList()
    } else {
        val arr = JSONArray(raw)
        val out = mutableListOf<PuzzlePreset>()
        for (i in 0 until minOf(arr.length(), PUZZLE_PRESET_MAX * 2)) {
            val o = arr.optJSONObject(i) ?: continue
            val w = o.optInt("w", 0).coerceIn(1, 16)
            val h = o.optInt("h", 0).coerceIn(1, 16)
            val q = clampQuantBits(o.optInt("q", 5))
            val adapt = clampAdapt(o.optInt("adapt", 0))
            val border = o.optInt("border", 0).coerceIn(0, 2)
            val backing = clampBacking(o.optInt("backing", 0))
            val name = o.optString("name", "").trim().take(40).ifBlank {
                autoPresetName(w, h, q, adapt, border, backing)
            }
            val preset = PuzzlePreset(name, w, h, q, adapt, border, backing)
            if (out.none { it.sameSettingsAs(preset) }) out.add(preset)
            if (out.size >= PUZZLE_PRESET_MAX) break
        }
        out
    }
} catch (e: Exception) {
    emptyList()
}

internal fun savePuzzlePresets(ctx: Context, presets: List<PuzzlePreset>) {
    val arr = JSONArray()
    presets.take(PUZZLE_PRESET_MAX).forEach { preset ->
        arr.put(
            JSONObject()
                .put("name", preset.name.take(40))
                .put("w", preset.gridW.coerceIn(1, 16))
                .put("h", preset.gridH.coerceIn(1, 16))
                .put("q", clampQuantBits(preset.quantBits))
                .put("adapt", preset.adapt.ordinal)
                .put("border", preset.borderChoice.coerceIn(0, 2))
                .put("backing", preset.backing.ordinal)
        )
    }
    mapArtPrefs(ctx).edit()
        .putString("puzzle_presets_v1", arr.toString()).apply()
}

/**
 * 导入历史一条：只存展示/套用/再分享需要的信息，不存路径、
 * Uri、密钥。exportFileName 只存文件名，再分享时在应用导出
 * 目录里按名找，找不到就明说文件不在了。
 */
internal data class ImportHistoryEntry(
    val id: Long,
    val time: Long,
    val templateName: String,
    val artName: String,
    val gridW: Int,
    val gridH: Int,
    val quantBits: Int,
    val adapt: Adapt,
    val borderChoice: Int,
    val backing: MapArtEngine.Backing,
    val saveName: String,
    val format: SaveFormat,
    val exportFileName: String,
    val deltaBytes: Long,
    val newCount: Int,
    val reusedCount: Int
)

internal fun loadImportHistory(ctx: Context): List<ImportHistoryEntry> = try {
    val raw = mapArtPrefs(ctx).getString("import_history_v1", null)
    if (raw.isNullOrBlank()) {
        emptyList()
    } else {
        val arr = JSONArray(raw)
        val out = mutableListOf<ImportHistoryEntry>()
        for (i in 0 until minOf(arr.length(), IMPORT_HISTORY_MAX * 2)) {
            val o = arr.optJSONObject(i) ?: continue
            val time = o.optLong("time", 0L)
            val template = o.optString("template", "").trim().take(256)
            if (time <= 0L || template.isBlank()) continue
            out.add(
                ImportHistoryEntry(
                    id = o.optLong("id", time),
                    time = time,
                    templateName = template,
                    artName = o.optString("art", "").trim().take(256),
                    gridW = o.optInt("w", 0).coerceIn(1, 16),
                    gridH = o.optInt("h", 0).coerceIn(1, 16),
                    quantBits = clampQuantBits(o.optInt("q", 5)),
                    adapt = clampAdapt(o.optInt("adapt", 0)),
                    borderChoice = o.optInt("border", 0).coerceIn(0, 2),
                    backing = clampBacking(o.optInt("backing", 0)),
                    saveName = o.optString("save", "").trim().take(256),
                    format = SaveFormat.entries
                        .getOrElse(o.optInt("format", 1)) {
                            SaveFormat.PLAIN_ZIP
                        },
                    // 只留文件名：坏数据里带路径也剥掉，防指到别处
                    exportFileName = o.optString("file", "")
                        .substringAfterLast('/').substringAfterLast('\\')
                        .trim().take(256),
                    deltaBytes = o.optLong("delta", 0L),
                    newCount = o.optInt("new", 0).coerceAtLeast(0),
                    reusedCount = o.optInt("reused", 0).coerceAtLeast(0)
                )
            )
            if (out.size >= IMPORT_HISTORY_MAX) break
        }
        out
    }
} catch (e: Exception) {
    emptyList()
}

internal fun saveImportHistory(
    ctx: Context, entries: List<ImportHistoryEntry>
) {
    val arr = JSONArray()
    entries.take(IMPORT_HISTORY_MAX).forEach { e ->
        arr.put(
            JSONObject()
                .put("id", e.id)
                .put("time", e.time)
                .put("template", e.templateName.take(256))
                .put("art", e.artName.take(256))
                .put("w", e.gridW.coerceIn(1, 16))
                .put("h", e.gridH.coerceIn(1, 16))
                .put("q", clampQuantBits(e.quantBits))
                .put("adapt", e.adapt.ordinal)
                .put("border", e.borderChoice.coerceIn(0, 2))
                .put("backing", e.backing.ordinal)
                .put("save", e.saveName.take(256))
                .put("format", e.format.ordinal)
                .put("file", e.exportFileName.take(256))
                .put("delta", e.deltaBytes)
                .put("new", e.newCount.coerceAtLeast(0))
                .put("reused", e.reusedCount.coerceAtLeast(0))
        )
    }
    mapArtPrefs(ctx).edit()
        .putString("import_history_v1", arr.toString()).apply()
}
