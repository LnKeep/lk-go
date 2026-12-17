import java.util.Properties

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// Release signing: android/key.properties points at the upload keystore.
// Both stay out of git; without them the release build signs with the
// debug key so `flutter run --release` still works on a fresh checkout.
val keystoreProperties = Properties()
val keystorePropertiesFile = rootProject.file("key.properties")
if (keystorePropertiesFile.exists()) {
    keystorePropertiesFile.inputStream().use { keystoreProperties.load(it) }
}

android {
    namespace = "net.linekeeper.plc_dashboard"
    compileSdk = flutter.compileSdkVersion
    // No ndkVersion on purpose: the app is pure Dart (no FFI, no native
    // code), and requesting an NDK makes AGP download ~4 GB just to strip
    // the already-stripped Flutter engine libraries.

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "net.linekeeper.plc_dashboard"
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    signingConfigs {
        if (keystorePropertiesFile.exists()) {
            create("release") {
                keyAlias = keystoreProperties["keyAlias"] as String
                keyPassword = keystoreProperties["keyPassword"] as String
                storeFile = file(keystoreProperties["storeFile"] as String)
                storePassword = keystoreProperties["storePassword"] as String
            }
        }
    }

    buildTypes {
        release {
            signingConfig = if (keystorePropertiesFile.exists()) {
                signingConfigs.getByName("release")
            } else {
                signingConfigs.getByName("debug")
            }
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

// The Flutter Gradle plugin points AGP at an empty CMake project purely to
// force an NDK download for debug-symbol stripping (see forceNdkDownload in
// flutter_tools). This app has no native code, so skip the fake CMake build;
// with no NDK strip tool present AGP packages the Flutter libraries as-is.
tasks.configureEach {
    if (name.contains("CMake")) {
        enabled = false
    }
}
