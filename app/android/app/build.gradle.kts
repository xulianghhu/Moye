plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

android {
    namespace = "local.inkleaf.moye"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "local.inkleaf.moye"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        // Uses the version code from pubspec.yaml. When using split APKs, 1000 * ABI_VERSION
        // is added automatically by Flutter. (https://developer.android.com/studio/build/configure-apk-splits#configure-APK-versions)
        // You can force using the value of versionCode by specifying the `-P force-version-code-ignoring-abi=true`
        // flag during build.
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    buildTypes {
        release {
            // TODO: Add your own signing config for the release build.
            // Signing with the debug keys for now, so `flutter run --release` works.
            signingConfig = signingConfigs.getByName("debug")
        }
    }
}

val bridgeLibs = layout.buildDirectory.dir("generated/moye/jniLibs").get().asFile
val ndkHome = androidComponents.sdkComponents.ndkDirectory
val bridgeAbis = listOf("arm64-v8a", "armeabi-v7a", "x86_64")
val buildBridge = tasks.register<Exec>("buildMoyeBridge") {
    workingDir(rootProject.file("../../engine"))
    doFirst {
        environment("ANDROID_NDK_HOME", ndkHome.get().asFile.absolutePath)
    }
    commandLine(
        listOf("cargo", "ndk", "--platform", flutter.minSdkVersion.toString()) +
            bridgeAbis.flatMap { listOf("-t", it) } +
            listOf("-o", bridgeLibs.absolutePath,
                "build", "--release", "--locked", "-p", "moye-bridge")
    )
}
android.sourceSets.getByName("main").jniLibs.srcDir(bridgeLibs)
tasks.named("preBuild") {
    dependsOn(buildBridge)
}

val pdfium = providers.environmentVariable("MOYE_PDFIUM_DIR").orNull
if (!pdfium.isNullOrEmpty()) {
    val root = File(pdfium)
    require(root.isAbsolute) { "MOYE_PDFIUM_DIR must be an absolute path to a trusted PDFium build" }
    for (name in listOf("LICENSE.txt", "THIRD-PARTY.txt")) {
        val original = root.resolve(name)
        val bundled = rootProject.file("../assets/book/PDFium-$name")
        require(original.length() > 0 && bundled.isFile &&
            original.readBytes().contentEquals(bundled.readBytes())) {
            "Missing or changed PDFium $name. Re-run dart tool/prepare.dart."
        }
    }
    val libraries = bridgeAbis.map { "$it/libmoye_pdfium.so" }
    val source = root.resolve("android")
    for (name in libraries) {
        val library = source.resolve(name)
        require(library.isFile && library.length() > 0) { "Missing PDFium library: $library" }
    }
    val pdfiumLibs = layout.buildDirectory.dir("generated/moye/pdfium").get().asFile
    val stagePdfium = tasks.register<Sync>("stageMoyePdfium") {
        from(source) { include(libraries) }
        into(pdfiumLibs)
    }
    android.sourceSets.getByName("main").jniLibs.srcDir(pdfiumLibs)
    tasks.named("preBuild") { dependsOn(stagePdfium) }
} else {
    logger.lifecycle("No bundled PDFium: existing editions support cover changes and PDF output only")
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

flutter {
    source = "../.."
}
