plugins {
    id("com.android.application") version "8.13.0"
    id("org.jetbrains.kotlin.android") version "2.0.21"
    id("org.jetbrains.kotlin.plugin.compose") version "2.0.21"
}
android {
    namespace = "com.dowsemac.companion"
    compileSdk = 36
    defaultConfig {
        applicationId = "com.dowsemac.companion"
        minSdk = 28
        targetSdk = 36
        versionCode = 1
        versionName = "1.1-ui"
    }
    buildFeatures { compose = true }
    sourceSets.getByName("main").assets.srcDir("../../Fixtures")
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    kotlinOptions { jvmTarget = "17" }
}
dependencies {
    implementation("androidx.activity:activity-compose:1.9.3")
    implementation("com.google.zxing:core:3.5.3")

    implementation("androidx.compose.material3:material3:1.3.1")
}

dependencies {
    implementation("androidx.compose.material:material-icons-core:1.7.5")
}
