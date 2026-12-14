import java.util.Properties

plugins {
    id("com.android.application")
    id("kotlin-android")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// Mai An's release key: android/key.properties (not in git) names the
// keystore and its password. Every build type is signed with it, so debug,
// profile and release builds install over each other, and the Soulseek
// engine (signed with the same key) trusts them all. Without the file (a
// fresh clone) builds fall back to the debug key: they run, but can't
// update an installed Mai An.
val keyProps = Properties().apply {
    val f = rootProject.file("key.properties")
    if (f.exists()) f.inputStream().use { load(it) }
}
// tool/migrate_port.sh only: a debuggable build under the pre-release ID
// (…mai_an_lab.port), signed like that app was (the debug key), so adb can
// read its data and move it into this one. ORG_GRADLE_PROJECT_maianLegacyPort.
val legacyPort = project.findProperty("maianLegacyPort") == "true"

android {
    namespace = "com.mitsakopoulos.maianlab.mai_an_lab"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    kotlinOptions {
        jvmTarget = JavaVersion.VERSION_17.toString()
    }

    signingConfigs {
        if (keyProps.containsKey("storeFile")) {
            create("maian") {
                storeFile = file(keyProps.getProperty("storeFile"))
                storePassword = keyProps.getProperty("storePassword")
                keyAlias = keyProps.getProperty("keyAlias")
                keyPassword = keyProps.getProperty("keyPassword")
            }
        }
    }

    defaultConfig {
        // The release ID. The Soulseek engine's manifest names it in <queries>
        // for its caller check (soulseek_engine/AndroidManifest.xml).
        applicationId = "com.mitsakopoulos.maianlab.mai_an_lab"
        resValue("string", "app_name", "Mai An")
        if (legacyPort) {
            applicationIdSuffix = ".port"
            resValue("string", "app_name", "Mai An (port)")
        }
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
        testInstrumentationRunner = "androidx.test.runner.AndroidJUnitRunner"
    }

    val signing = signingConfigs.findByName("maian")?.takeUnless { legacyPort }
        ?: signingConfigs.getByName("debug")
    buildTypes {
        getByName("debug") { signingConfig = signing }
        getByName("profile") { signingConfig = signing }
        getByName("release") { signingConfig = signing }
    }
}

flutter {
    source = "../.."
}

dependencies {
    // Wake-ups (Wake.kt): Firebase Messaging alone, started from the wake
    // gateway's options, so no google-services plugin or file.
    implementation("com.google.firebase:firebase-messaging:26.0.3")

    androidTestImplementation("androidx.test:runner:1.6.2")
    androidTestImplementation("androidx.test.ext:junit:1.2.1")
}
