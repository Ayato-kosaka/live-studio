plugins {
    alias(libs.plugins.android.library)
}

android {
    namespace = "app.livecaster.media"
    compileSdk {
        // いまの Compose が API 37.1 以上でのコンパイルを求める。動きが変わる targetSdk とは別。
        version = release(37) { minorApiLevel = 1 }
    }

    defaultConfig {
        minSdk = 29
        testInstrumentationRunner = "androidx.test.runner.AndroidJUnitRunner"
    }
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    lint {
        warningsAsErrors = true
        checkDependencies = false
        // 新しい版が出ただけで、関係のない変更の検査が落ちないようにする。版の更新は別の作業として行う。
        disable += setOf("AndroidGradlePluginVersion", "GradleDependency", "NewerVersionAvailable")
    }
}

dependencies {
    api(project(":core"))
    implementation(libs.kotlinx.coroutines.android)

    testImplementation(testFixtures(project(":core")))
    testImplementation(libs.kotlin.test.junit)
    testImplementation(libs.kotlinx.coroutines.test)

    androidTestImplementation(libs.androidx.test.runner)
    androidTestImplementation(libs.androidx.test.ext.junit)
}
