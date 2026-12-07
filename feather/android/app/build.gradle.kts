import java.io.File
import java.time.OffsetDateTime
import java.time.ZoneOffset
import java.util.Properties

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android Gradle plugin.
    id("dev.flutter.flutter-gradle-plugin")
}

val keyProps = Properties().apply {
    rootProject.file("key.properties").takeIf { it.exists() }?.inputStream()?.use { load(it) }
}

fun resolveKeystoreFile(raw: String?): File? {
    val trimmed = raw?.trim()?.takeIf { it.isNotEmpty() } ?: return null
    val f = File(trimmed)
    return if (f.isAbsolute) f else rootProject.file(trimmed)
}

val hasWholeReleaseKey = listOf("storeFile", "storePassword", "keyAlias", "keyPassword").all {
    !keyProps.getProperty(it).isNullOrBlank()
} && (resolveKeystoreFile(keyProps.getProperty("storeFile"))?.exists() == true)

fun buildMinuteVersionCode(): Int {
    val t = OffsetDateTime.now(ZoneOffset.ofHours(8))
    return (t.year - 2026) * 100_000_000 + t.monthValue * 1_000_000 + t.dayOfMonth * 10_000 + t.hour * 100 + t.minute
}

android {
    namespace = "io.github.mjyoke1111.dsh_feather"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "io.github.mjyoke1111.dsh_feather"
        // java.nio.file (symlinks while unpacking the rootfs) requires API 26.
        minSdk = 26
        // Target 28 like Termux so app-private binaries inside the extracted rootfs remain executable.
        targetSdk = 28
        versionCode = flutter.versionCode.takeIf { it > 1 } ?: buildMinuteVersionCode()
        versionName = flutter.versionName
        ndk {
            abiFilters += "arm64-v8a"
        }
        externalNativeBuild {
            cmake {
                arguments += "-DANDROID_STL=none"
            }
        }
    }

    externalNativeBuild {
        cmake {
            path = file("src/main/cpp/CMakeLists.txt")
        }
    }

    sourceSets {
        getByName("main") {
            // Only the 5 tiny prebuilt helper binaries (~0.25 MB total); libfeather_extract.so is built via CMake
            // and the rootfs (.tar.zst / .tar.xz) is downloaded on demand.
            jniLibs.srcDir(rootProject.file("../../runtime/out/arm64-v8a/jniLibs"))
            jniLibs.srcDir(rootProject.file("../../runtime/out-tawcroot/jniLibs"))
        }
    }

    androidResources {
        localeFilters += listOf("en", "zh")
    }

    packaging {
        jniLibs {
            // Extract lib*.so helpers into nativeLibraryDir so PRoot / Tawcroot can execute them.
            useLegacyPackaging = true
            excludes += "**/libsqlite3*.so"
            keepDebugSymbols += listOf(
                "**/libproot.so",
                "**/libproot-loader.so",
                "**/libtalloc.so",
                "**/libandroid-shmem.so",
                "**/libtawcroot.so",
            )
        }
        resources {
            excludes += listOf(
                "META-INF/*.kotlin_module",
                "META-INF/*.version",
                "META-INF/{AL2.0,LGPL2.1}",
                "META-INF/proguard/**",
                "DebugProbesKt.bin",
                "kotlin/**",
            )
        }
    }

    lint {
        // targetSdk 28 is deliberate so the on-device Linux rootfs can execute binaries.
        disable += "ExpiredTargetSdkVersion"
    }

    signingConfigs {
        if (hasWholeReleaseKey) {
            create("release") {
                storeFile = resolveKeystoreFile(keyProps.getProperty("storeFile"))
                storePassword = keyProps.getProperty("storePassword")
                keyAlias = keyProps.getProperty("keyAlias")
                keyPassword = keyProps.getProperty("keyPassword")
                enableV1Signing = false
                enableV2Signing = true
                enableV3Signing = true
            }
        }
    }

    buildTypes {
        debug {
            if (hasWholeReleaseKey) {
                signingConfig = signingConfigs.getByName("release")
            }
        }
        release {
            signingConfig = signingConfigs.getByName(if (hasWholeReleaseKey) "release" else "debug")
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(getDefaultProguardFile("proguard-android-optimize.txt"), "proguard-rules.pro")
        }
    }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

flutter {
    source = "../.."
}

dependencies {
    implementation("androidx.profileinstaller:profileinstaller:1.4.0")
    implementation("org.tukaani:xz:1.10")
    testImplementation("junit:junit:4.13.2")
    testImplementation("org.json:json:20240303")
}

tasks.withType<Test>().configureEach {
    maxParallelForks = (Runtime.getRuntime().availableProcessors() / 2).coerceAtLeast(1)
}
