package ci.kz.kotiya.mapart

import android.content.Context
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.onRoot
import androidx.compose.ui.test.performClick
import androidx.test.core.app.ApplicationProvider
import com.github.takahirom.roborazzi.captureRoboImage
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode
import java.io.File

/** 仿真台真渲染：手机 393dp / 平板横竖，深浅。跳过开屏引导直达主界面。 */
@RunWith(RobolectricTestRunner::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
@Config(sdk = [35])
class SimrigScreenshotTest {

    @get:Rule
    val composeRule = createAndroidComposeRule<MainActivity>()

    @Before
    fun skipOnboarding() {
        val ctx = ApplicationProvider.getApplicationContext<Context>()
        ctx.getSharedPreferences("mapart_prefs", Context.MODE_PRIVATE)
            .edit().putBoolean("onboarding_seen", true).apply()
    }

    private fun shot(name: String) {
        // MainActivity.onCreate 已 setContent { App() }
        // 界面有常驻动画永不 idle：停自动时钟，手动推进后直接截
        composeRule.mainClock.autoAdvance = false
        composeRule.mainClock.advanceTimeBy(1500)
        // @Before 设 pref 晚于 Activity 启动，引导仍在：点跳过进主界面
        runCatching {
            composeRule.onNodeWithText("跳过").performClick()
            composeRule.mainClock.advanceTimeBy(1500)
        }
        val dir = File(System.getProperty("simrig.out") ?: "build/simrig-screenshots")
        dir.mkdirs()
        composeRule.onRoot().captureRoboImage(file = File(dir, "$name.png"))
    }

    @Test
    @Config(qualifiers = "w393dp-h851dp-xhdpi")
    fun phoneLight() = shot("phone-393-light")

    @Test
    @Config(qualifiers = "w393dp-h851dp-night-xhdpi")
    fun phoneDark() = shot("phone-393-dark")

    @Test
    @Config(qualifiers = "w1280dp-h800dp-xhdpi")
    fun tabletLandscapeLight() = shot("tablet-1280x800-light")

    @Test
    @Config(qualifiers = "w1280dp-h800dp-night-xhdpi")
    fun tabletLandscapeDark() = shot("tablet-1280x800-dark")

    @Test
    @Config(qualifiers = "w800dp-h1280dp-xhdpi")
    fun tabletPortraitLight() = shot("tablet-800x1280-light")

    // 平板大显示缩放：最小边跌破600也必须出平板多栏（无窗口外壳）
    @Test
    @Config(qualifiers = "w1152dp-h576dp-xhdpi")
    fun tabletScaledLight() = shot("tablet-scaled-1152x576-light")

    // 手机横屏：宽够但高不够，绝不准出窗口
    @Test
    @Config(qualifiers = "w851dp-h393dp-xhdpi")
    fun phoneLandscapeLight() = shot("phone-851x393-landscape-light")
}
