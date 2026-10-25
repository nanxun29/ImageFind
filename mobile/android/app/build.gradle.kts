import java.util.Properties

plugins {
    id("com.android.application")
    id("kotlin-android")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}


val releaseKeys = Properties().apply {
    val propertiesFile = rootProject.file("key.properties")
    if (propertiesFile.isFile) propertiesFile.inputStream().use { load(it) }
}
fun releaseKey(property: String, environment: String): String? =
    System.getenv(environment)?.takeIf { it.isNotBlank() }
        ?: releaseKeys.getProperty(property)?.takeIf { it.isNotBlank() }
val releaseStore = releaseKey("storeFile", "IMAGEFIND_ANDROID_STORE_FILE")
val releaseStorePassword = releaseKey("storePassword", "IMAGEFIND_ANDROID_STORE_PASSWORD")
val releaseAlias = releaseKey("keyAlias", "IMAGEFIND_ANDROID_KEY_ALIAS")
val releasePassword = releaseKey("keyPassword", "IMAGEFIND_ANDROID_KEY_PASSWORD")

gradle.taskGraph.whenReady {
    if (allTasks.any { it.project == project && it.name.endsWith("Release") &&
            listOf("assemble", "bundle", "package", "validateSigning").any(it.name::startsWith) }) {
        check(listOf(releaseStore, releaseStorePassword, releaseAlias, releasePassword).all { it != null }) {
            "Release signing is required. Configure android/key.properties or IMAGEFIND_ANDROID_* signing variables."
        }
        check(rootProject.file(releaseStore!!).isFile) { "Release keystore file does not exist." }
    }
}

android {
    namespace = "com.imagefind.mobile"
    // Flutter 3.41 defaults to API 37, while the stable Android SDK installed
    // for this project is API 36. Keep the app on the stable platform until
    // Android's API 37 package leaves the `android-37.0` preview naming scheme.
    compileSdk = 36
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
        applicationId = "com.imagefind.mobile"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = flutter.minSdkVersion
        ndk {
            val requested = (project.findProperty("target-platform") as? String)
                ?.split(",") ?: listOf("android-arm", "android-arm64", "android-x64")
            abiFilters += requested.mapNotNull { platform ->
                when (platform) {
                    "android-arm" -> "armeabi-v7a"
                    "android-arm64" -> "arm64-v8a"
                    "android-x64" -> "x86_64"
                    else -> null
                }
            }
        }
        targetSdk = 36
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    signingConfigs {
        create("release") {
            storeFile = releaseStore?.let { rootProject.file(it) }
            storePassword = releaseStorePassword
            keyAlias = releaseAlias
            keyPassword = releasePassword
        }
    }

    buildTypes {
        release {
            signingConfig = signingConfigs.getByName("release")
            proguardFiles(getDefaultProguardFile("proguard-android-optimize.txt"), "proguard-rules.pro")
        }
    }

    // Flutter provides build-type defaults; explicitly apply the requested
    // ABIs there too so helper libraries cannot advertise unsupported CPUs.
    buildTypes.forEach { type ->
        type.ndk.abiFilters.clear()
        type.ndk.abiFilters.addAll(defaultConfig.ndk.abiFilters)
    }

    packaging {
        jniLibs {
            // media_kit's Android package declares android:extractNativeLibs="true"
            // ("DynamicLibrary.open on Dart side may not work on some ancient devices
            // unless System.loadLibrary is called first"), while AGP defaults to
            // loading the shared libraries straight out of the APK. Extract them on
            // install so libmpv.so / libmediakitandroidhelper.so always resolve.
            useLegacyPackaging = true
        }
    }
}

flutter {
    source = "../.."
}


dependencies {
    implementation("androidx.work:work-runtime-ktx:2.10.1")
    testImplementation("junit:junit:4.13.2")
}
