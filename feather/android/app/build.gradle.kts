import java.io.File
import java.time.OffsetDateTime
import java.time.ZoneOffset
import java.util.Properties
import org.gradle.api.GradleException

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
                "META-INF/*.properties",
                "META-INF/androidx/**",
                "META-INF/com/android/build/gradle/**",
                "META-INF/version-control-info.textproto",
                "META-INF/{AL2.0,LGPL2.1}",
                "META-INF/proguard/**",
                "DebugProbesKt.bin",
                "kotlin/**",
                "kotlin-tooling-metadata.json",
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
            vcsInfo {
                include = false
            }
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

val isLinuxHost = System.getProperty("os.name").lowercase().contains("linux")
val requireHostJni = System.getProperty("feather.requireHostJni")?.equals("true", ignoreCase = true) == true

fun findHostGcc(): File? {
    val pathEnv = System.getenv("PATH").orEmpty()
    for (dir in pathEnv.split(File.pathSeparatorChar)) {
        if (dir.isBlank()) continue
        val candidate = File(dir, "gcc")
        if (candidate.isFile && candidate.canExecute()) return candidate
    }
    val fallback = File("/usr/bin/gcc")
    return fallback.takeIf { it.isFile && it.canExecute() }
}

fun findHostJniIncludeDir(): File? {
    val candidates = listOfNotNull(
        System.getProperty("java.home"),
        System.getenv("JAVA_HOME"),
    ).map { File(it) }
    for (home in candidates) {
        val direct = File(home, "include")
        if (File(direct, "jni.h").isFile && File(direct, "linux/jni_md.h").isFile) {
            return direct
        }
        val parentInc = home.parentFile?.let { File(it, "include") }
        if (parentInc != null && File(parentInc, "jni.h").isFile && File(parentInc, "linux/jni_md.h").isFile) {
            return parentInc
        }
    }
    return null
}

val hostGcc = if (isLinuxHost) findHostGcc() else null
val hostJniInclude = if (isLinuxHost) findHostJniIncludeDir() else null
val canBuildHostJni = isLinuxHost && hostGcc != null && hostJniInclude != null
val hostJniDir = layout.buildDirectory.dir("host-jni")
val hostJniLib = hostJniDir.map { it.file("libfeather_extract.so") }

val buildHostNativeExtractor = tasks.register("buildHostNativeExtractor") {
    val cppDir = layout.projectDirectory.dir("src/main/cpp")
    val zstdSrc = cppDir.file("zstddeclib.c")
    val extractSrc = cppDir.file("feather_extract.c")
    val jniSrc = cppDir.file("feather_extract_jni.c")
    val headerSrc = cppDir.file("feather_extract.h")
    val cryptoSrc = cppDir.file("feather_crypto.c")
    val cryptoHeader = cppDir.file("feather_crypto.h")

    inputs.files(zstdSrc, extractSrc, jniSrc, headerSrc)
    if (cryptoSrc.asFile.isFile) {
        inputs.file(cryptoSrc)
    }
    if (cryptoHeader.asFile.isFile) {
        inputs.file(cryptoHeader)
    }
    outputs.file(hostJniLib)
    onlyIf { canBuildHostJni || requireHostJni }

    doLast {
        if (!isLinuxHost || hostGcc == null || hostJniInclude == null) {
            throw GradleException(
                "Host JNI build required (-Dfeather.requireHostJni=true) but prerequisites are missing: " +
                    "linux=$isLinuxHost, gcc=${hostGcc?.absolutePath}, jniInclude=${hostJniInclude?.absolutePath}",
            )
        }
        val outDir = hostJniDir.get().asFile.apply { mkdirs() }
        val zstdObj = File(outDir, "zstddeclib.o")
        val outLib = hostJniLib.get().asFile

        fun runGcc(args: List<String>) {
            val proc = ProcessBuilder(args)
                .redirectErrorStream(true)
                .start()
            val output = proc.inputStream.bufferedReader().readText()
            val rc = proc.waitFor()
            if (rc != 0) {
                throw GradleException("gcc failed (exit $rc):\n${args.joinToString(" ")}\n$output")
            }
        }

        try {
            runGcc(
                listOf(
                    hostGcc.absolutePath,
                    "-std=c11",
                    "-O2",
                    "-fPIC",
                    "-fvisibility=hidden",
                    "-D_GNU_SOURCE",
                    "-D_FILE_OFFSET_BITS=64",
                    "-DZSTD_DISABLE_ASM=1",
                    "-DZSTDLIB_VISIBLE=",
                    "-DZSTDERRORLIB_VISIBLE=",
                    "-c",
                    zstdSrc.asFile.absolutePath,
                    "-o",
                    zstdObj.absolutePath,
                ),
            )
            val linkArgs = mutableListOf(
                hostGcc.absolutePath,
                "-std=c11",
                "-O2",
                "-fPIC",
                "-fvisibility=hidden",
                "-Wall",
                "-Wextra",
                "-Werror",
                "-D_GNU_SOURCE",
                "-D_FILE_OFFSET_BITS=64",
                "-DZSTD_DISABLE_ASM=1",
                "-DZSTDLIB_VISIBLE=",
                "-DZSTDERRORLIB_VISIBLE=",
                "-I${hostJniInclude.absolutePath}",
                "-I${File(hostJniInclude, "linux").absolutePath}",
                "-shared",
                extractSrc.asFile.absolutePath,
                jniSrc.asFile.absolutePath,
            )
            if (cryptoSrc.asFile.isFile) {
                linkArgs += cryptoSrc.asFile.absolutePath
            }
            linkArgs += listOf(
                zstdObj.absolutePath,
                "-lpthread",
                "-o",
                outLib.absolutePath,
            )
            runGcc(linkArgs)
        } finally {
            zstdObj.delete()
        }
    }
}

tasks.withType<Test>().configureEach {
    maxParallelForks = (Runtime.getRuntime().availableProcessors() / 2).coerceAtLeast(1)
    if (canBuildHostJni || requireHostJni) {
        dependsOn(buildHostNativeExtractor)
        val hostJniPath = hostJniDir.get().asFile.absolutePath
        val existingLibPath = System.getProperty("java.library.path").orEmpty()
        val combinedLibPath = if (existingLibPath.isNotEmpty()) {
            "$hostJniPath${File.pathSeparator}$existingLibPath"
        } else {
            hostJniPath
        }
        systemProperty("java.library.path", combinedLibPath)
    }
    System.getProperty("feather.requireHostJni")?.let {
        systemProperty("feather.requireHostJni", it)
    }
}

tasks.matching {
    it.name == "mergeReleaseAssets" || it.name == "copyFlutterAssetsRelease"
}.configureEach {
    doLast {
        val candidateDirs = linkedSetOf<File>()
        for (out in outputs.files) {
            if (!out.isDirectory) continue
            val nested = File(out, "flutter_assets")
            if (nested.isDirectory) {
                candidateDirs += nested
            }
            if (out.name == "flutter_assets" || File(out, "FontManifest.json").isFile) {
                candidateDirs += out
            }
        }
        val pruneScript = rootProject.file("../../tooling/prune_flutter_assets.py")
        if (candidateDirs.isNotEmpty() && pruneScript.isFile) {
            val pythonBin = listOf("python3", "python").firstOrNull { bin ->
                try {
                    ProcessBuilder(bin, "--version").start().waitFor() == 0
                } catch (_: Exception) {
                    false
                }
            } ?: throw GradleException("python3 is required to prune release Flutter assets cleanly")
            val cmd = mutableListOf(pythonBin, pruneScript.absolutePath)
            candidateDirs.forEach { cmd += it.absolutePath }
            val proc = ProcessBuilder(cmd).redirectErrorStream(true).start()
            val out = proc.inputStream.bufferedReader().readText()
            val rc = proc.waitFor()
            if (rc != 0) {
                throw GradleException("prune_flutter_assets.py failed (exit $rc):\n$out")
            }
        }
    }
}
