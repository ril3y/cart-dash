import java.util.Properties

plugins {
    id("com.android.application")
    id("kotlin-android")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// Release signing inputs (see `signingConfigs` below). One source only:
// the four CARTDASH_* environment variables if any of them is set (CI),
// otherwise android/key.properties if it exists. A source must give all
// four values, or the build stops (values are never printed). With
// neither, the release build is signed with the debug key.
data class ReleaseKey(val store: String, val storePassword: String, val alias: String, val keyPassword: String)

val releaseKey: ReleaseKey? = run {
    val envNames = listOf("CARTDASH_KEYSTORE", "CARTDASH_KEYSTORE_PASSWORD", "CARTDASH_KEY_ALIAS", "CARTDASH_KEY_PASSWORD")
    val propNames = listOf("storeFile", "storePassword", "keyAlias", "keyPassword")
    val fromEnv = envNames.map { System.getenv(it) }
    val propsFile = rootProject.file("key.properties")
    val (source, values, names) = when {
        fromEnv.any { it != null } -> Triple("environment", fromEnv, envNames)
        propsFile.exists() -> {
            val p = Properties().apply { propsFile.inputStream().use { load(it) } }
            Triple("key.properties", propNames.map { p.getProperty(it) }, propNames)
        }
        else -> return@run null
    }
    val missing = names.filterIndexed { i, _ -> values[i].isNullOrBlank() }
    if (missing.isNotEmpty()) {
        throw GradleException("Release signing from $source is incomplete; missing: ${missing.joinToString()}")
    }
    val store = file(values[0]!!)
    if (!store.isFile) throw GradleException("Release signing from $source: keystore file not found")
    ReleaseKey(store.path, values[1]!!, values[2]!!, values[3]!!)
}

android {
    namespace = "com.ril3y.cartdash.cart_dash"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    kotlinOptions {
        jvmTarget = JavaVersion.VERSION_17.toString()
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "com.ril3y.cartdash.cart_dash"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = flutter.minSdkVersion
        // API 28 on purpose: Cart Dash is the head unit's launcher, installed
        // directly (not from Play), and runs its own Wi-Fi pane. Apps that
        // target 29+ may no longer join networks or switch Wi-Fi themselves
        // (WifiManager.addNetwork / enableNetwork / setWifiEnabled).
        targetSdk = 28
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    // targetSdk 28 is deliberate (see defaultConfig), so release lint must not
    // fail the build on it. Every other lint check still runs.
    lint {
        disable += "ExpiredTargetSdkVersion"
    }

    // UsbReset (src/main/cpp): the USB port reset for the relay box.
    externalNativeBuild {
        cmake {
            path = file("src/main/cpp/CMakeLists.txt")
        }
    }

    // Release signing: the release key when configured ([releaseKey] above),
    // otherwise this machine's debug key, as before. An APK can only update an
    // installed app signed with the same key, so a unit moves from one key to
    // the other once (docs/ci.md).
    signingConfigs {
        releaseKey?.let { k ->
            create("release") {
                storeFile = file(k.store)
                storePassword = k.storePassword
                keyAlias = k.alias
                keyPassword = k.keyPassword
            }
        }
    }

    buildTypes {
        release {
            signingConfig = signingConfigs.findByName("release")
                ?: signingConfigs.getByName("debug")
        }
    }
}

dependencies {
    testImplementation("junit:junit:4.13.2")
}

flutter {
    source = "../.."
}
