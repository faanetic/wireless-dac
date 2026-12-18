plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
}

android {
    namespace = "com.example.wirelessdac"
    compileSdk = 35

    defaultConfig {
        applicationId = "com.example.wirelessdac"
        minSdk = 29          // AudioPlaybackCapture = Android 10+
        targetSdk = 34
        versionCode = 1
        versionName = "1.0"
    }
    buildTypes {
        release { isMinifyEnabled = false }
    }
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    kotlinOptions { jvmTarget = "17" }
}

dependencies {
    // Sengaja tanpa dependency eksternal.
}
