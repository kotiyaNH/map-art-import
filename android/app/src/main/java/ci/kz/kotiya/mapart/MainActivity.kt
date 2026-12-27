package ci.kz.kotiya.mapart

import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.core.view.WindowCompat
import java.io.File

/**
 * 地图画导入入口（2026-12-28 全面重建）。
 * UI 编排在 MainScreen.kt，主题组件 Theme.kt，文件浏览器
 * FileBrowser.kt，工作逻辑 Work.kt，引擎 engine/ 两 Java 原样。
 */
class MainActivity : ComponentActivity() {
    // 平板外接键盘快捷键桥：Compose 侧注册，Activity 最前面拦截
    // Ctrl+O/S/R/Enter，普通打字全部放行。
    var shortcutHandler: ((android.view.KeyEvent) -> Boolean)? = null

    override fun dispatchKeyEvent(event: android.view.KeyEvent): Boolean {
        if (shortcutHandler?.invoke(event) == true) return true
        return super.dispatchKeyEvent(event)
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // edge-to-edge：内容画到系统栏底下，布局用 insets 让安全区，
        // 系统栏图标明暗由 App() 按主题设置。
        WindowCompat.setDecorFitsSystemWindows(window, false)
        if (savedInstanceState == null) {
            // 全新启动：清上次残留的解压副本/导出（先列清单再后台删，
            // 本次新选文件不在清单内不会误删）。进程恢复绝不清。
            val stale = listOf(
                File(filesDir, "work"), File(filesDir, "exports"),
                File(cacheDir, "exports")
            ).flatMap { it.listFiles()?.toList() ?: emptyList() }
            if (stale.isNotEmpty()) {
                Thread { stale.forEach { it.deleteRecursively() } }.start()
            }
        }
        setContent { App() }
    }
}
