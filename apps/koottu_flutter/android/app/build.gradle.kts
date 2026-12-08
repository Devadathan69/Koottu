plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

val signingPath = System.getenv("KOOTTU_ANDROID_KEYSTORE")
val releaseRequested = gradle.startParameter.taskNames.any { it.contains("Release",ignoreCase=true) }
if (releaseRequested && listOf(signingPath,System.getenv("KOOTTU_ANDROID_KEY_ALIAS"),System.getenv("KOOTTU_ANDROID_STORE_PASSWORD"),System.getenv("KOOTTU_ANDROID_KEY_PASSWORD")).any { it.isNullOrBlank() }) {
    throw GradleException("A release requires the owner signing configuration. See docs/FIELD_DEPLOYMENT.md.")
}
android {
    signingConfigs {
        if (!signingPath.isNullOrBlank()) create("field") {
            storeFile = file(signingPath)
            storePassword = System.getenv("KOOTTU_ANDROID_STORE_PASSWORD")
            keyAlias = System.getenv("KOOTTU_ANDROID_KEY_ALIAS")
            keyPassword = System.getenv("KOOTTU_ANDROID_KEY_PASSWORD")
        }
    }
    namespace = "in.koottu.koottu"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "in.koottu.koottu"
        mapOf("google_app_id" to "FCM_ANDROID_APP_ID","google_api_key" to "FCM_ANDROID_API_KEY","gcm_defaultSenderId" to "FCM_SENDER_ID","project_id" to "FCM_PROJECT_ID").forEach { (resource, variable) ->
            System.getenv(variable)?.takeIf { it.isNotBlank() }?.let { resValue("string",resource,it) }
        }
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    buildTypes {
        release {
            signingConfig = signingConfigs.findByName("field")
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
