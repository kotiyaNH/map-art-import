package ci.kz.kotiya.mapart

import android.content.Intent
import android.net.Uri
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.core.view.WindowCompat
import java.io.File

/**
 * 地图画导入入口（2026-12-28 全面重建）。
 * UI 编排在 MainScreen.kt，主题组件 Theme.kt，文件浏览器
 * FileBrowser.kt，工作逻辑 Work.kt，引擎 engine/ 两 Java 原样。
 * 外部打开 .mcworld/.zip（ACTION_VIEW）经 externalUri 交给
 * MainScreen 走系统 Uri 打开链路，忙碌时排队不丢。
 */
class MainActivity : ComponentActivity() {
    // 平板外接键盘快捷键桥：Compose 侧注册，Activity 最前面拦截
    // Ctrl+O/S/R/Enter，普通打字全部放行。
    var shortcutHandler: ((android.view.KeyEvent) -> Boolean)? = null

    var externalUri by mutableStateOf<Uri?>(null)
        private set

    override fun dispatchKeyEvent(event: android.view.KeyEvent): Boolean {
        if (shortcutHandler?.invoke(event) == true) return true
        return super.dispatchKeyEvent(event)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        handleViewIntent(intent)
    }

    private fun handleViewIntent(intent: Intent?) {
        if (intent?.action == Intent.ACTION_VIEW) {
            intent.data?.let { externalUri = it }
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // edge-to-edge：内容画到系统栏底下，布局用 insets 让安全区，
        // 系统栏图标明暗由 App() 按主题设置。
        WindowCompat.setDecorFitsSystemWindows(window, false)
        if (savedInstanceState == null) {
            // 全新启动只清上次残留的解压副本；导出保留不清
            // （冷启动保留导出，进程恢复更不清）。
            val stale = File(filesDir, "work")
                .listFiles()?.toList() ?: emptyList()
            if (stale.isNotEmpty()) {
                // 一次性清理线程设 daemon：退出不留后台、不拖住进程
                Thread { stale.forEach { it.deleteRecursively() } }
                    .apply { isDaemon = true; name = "stale-cleanup" }
                    .start()
            }
            handleViewIntent(intent)
        }
        setContent {
            App(
                externalUri = externalUri,
                onExternalConsumed = { externalUri = null }
            )
        }
    }
}
