import java.util.Base64

plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.plugin.compose")
}

// 固定签名：keystore 文件本身有 32 位强随机密码保护，可公开存放在仓库
// android/signing/keystore.b64；密码与 alias 只经 GitHub Secrets 以环境变量注入构建
// （STORE_PASSWORD / KEY_ALIAS / KEY_PASSWORD），绝不进仓库。
// keystore 优先读环境变量 KEYSTORE_B64，没有则读 signing/keystore.b64 文件。
// 密码等环境变量缺失时（如本地或 fork 构建）回退默认 debug 签名，保证能构建。
val envKeystoreB64: String? = System.getenv("KEYSTORE_B64")?.takeIf { it.isNotBlank() }
    ?: rootProject.file("signing/keystore.b64").takeIf { it.exists() }
        ?.readText()?.trim()?.takeIf { it.isNotBlank() }
val envStorePassword: String? = System.getenv("STORE_PASSWORD")?.takeIf { it.isNotBlank() }
val envKeyAlias: String? = System.getenv("KEY_ALIAS")?.takeIf { it.isNotBlank() }
val envKeyPassword: String? = System.getenv("KEY_PASSWORD")?.takeIf { it.isNotBlank() }
val fixedKeystoreFile: File? = run {
    if (envKeystoreB64 != null && envStorePassword != null && envKeyAlias != null && envKeyPassword != null) {
        val out = File(layout.buildDirectory.get().asFile, "signing/mapart.p12")
        out.parentFile.mkdirs()
        val decoded = Base64.getMimeDecoder().decode(envKeystoreB64)
        if (!out.exists() || !out.readBytes().contentEquals(decoded)) {
            out.writeBytes(decoded)
        }
        out
    } else {
        null
    }
}

android {
    namespace = "ci.kz.kotiya.mapart"
    compileSdk {
        version = release(37) {
            minorApiLevel = 2
        }
    }

    defaultConfig {
        applicationId = "ci.kz.kotiya.mapart"
        minSdk = 31
        targetSdk = 37
        versionCode = 20
        versionName = "2.0.1"
        // 只出 arm64-v8a 单包（主流机型+kotiya 设备全覆盖，省其余 ABI 的 .so）；
        // 选 ndk.abiFilters 而非 splits：单 APK 不分包，安装/分发口径不变。
        ndk {
            abiFilters += "arm64-v8a"
        }
    }

    // Glasmio 的 glasmio-glass 把 glasmio-icons 列为传递依赖，
    // 其 SF Symbols 字形数据 sfc 共 75 个约 72MiB 且含 Apple
    // CoreGlyphs 几何（不在 Apache-2.0 内）。本应用不用任何
    // SF 图标（自有图标集），裁掉字形数据、保留 icons 类，
    // 同时解决包体与版权。菜单勾选标记真机待验（方案 A 未验项）。
    // 注意：assets 裁剪走 ignoreAssetsPattern，packaging.resources
    // .excludes 只管 Java resources，实测裁不掉 assets（76MiB 包）。
    androidResources {
        ignoreAssetsPattern += "glasmio/sfcompose/*"
    }

    signingConfigs {
        if (fixedKeystoreFile != null) {
            create("fixed") {
                storeFile = fixedKeystoreFile
                storeType = "PKCS12"
                storePassword = envStorePassword
                keyAlias = envKeyAlias
                keyPassword = envKeyPassword
            }
        }
    }

    buildTypes {
        debug {
            if (fixedKeystoreFile != null) {
                signingConfig = signingConfigs.getByName("fixed")
            }
        }
        release {
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro"
            )
            if (fixedKeystoreFile != null) {
                signingConfig = signingConfigs.getByName("fixed")
            }
        }
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_21
        targetCompatibility = JavaVersion.VERSION_21
    }

    buildFeatures {
        compose = true
        buildConfig = true
    }
}

kotlin {
    compilerOptions {
        jvmTarget.set(org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_21)
    }
}

dependencies {
    val bom = platform("androidx.compose:compose-bom:2026.09.00")
    implementation(bom)
    implementation("androidx.compose.ui:ui")
    implementation("androidx.compose.ui:ui-graphics")
    implementation("androidx.compose.material3:material3")
    implementation("androidx.activity:activity-compose:1.13.0")
    implementation("androidx.core:core:1.13.0")
    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-android:1.9.0")
    // 最新两个库：Mochi Compose 0.7.0（官方 feice11，MC 工坊同款坐标；
    // 管主题令牌/正文实色卡/列表设置/G2 连续圆角）
    implementation("io.github.feice11:mochi-compose:0.7.0")
    // Glasmio 0.1.7（NEORUAA，Apache-2.0；管玻璃按钮/底栏/分段/
    // 开关滑杆透镜/菜单，只加 glasmio-ui，绝不加 glasmio-icons
    // ——其 SF Symbols 几何含 Apple 版权内容，图标走自有集）
    implementation("io.github.neoruaa.glasmio:glasmio-ui:0.1.7")
}
