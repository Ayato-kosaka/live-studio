plugins {
    alias(libs.plugins.android.library)
    alias(libs.plugins.kotlin.serialization)
    alias(libs.plugins.ksp)
}

/** 端末の中の保存（docs/data/database.md）。データベースの部品を使うのは、このモジュールだけにする。 */
android {
    namespace = "app.livecaster.data"
    compileSdk {
        // いまの Compose が API 37.1 以上でのコンパイルを求める。動きが変わる targetSdk とは別。
        version = release(37) { minorApiLevel = 1 }
    }

    defaultConfig {
        minSdk = 29
    }
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    testOptions {
        unitTests.isIncludeAndroidResources = true
    }
    lint {
        warningsAsErrors = true
        checkDependencies = false
        // 新しい版が出ただけで、関係のない変更の検査が落ちないようにする。版の更新は別の作業として行う。
        disable += setOf("AndroidGradlePluginVersion", "GradleDependency", "NewerVersionAvailable")
    }
}

ksp {
    // 版を上げるときに、前の版の形と比べるための写し。リポジトリに入れる。
    arg("room.schemaLocation", "$projectDir/schemas")
}

dependencies {
    api(project(":core"))
    implementation(libs.androidx.room.runtime)
    implementation(libs.kotlinx.coroutines.android)
    implementation(libs.kotlinx.serialization.json)
    ksp(libs.androidx.room.compiler)

    testImplementation(testFixtures(project(":core")))
    testImplementation(libs.kotlin.test.junit)
    testImplementation(libs.kotlinx.coroutines.test)
    testImplementation(libs.androidx.test.core)
    testImplementation(libs.robolectric) {
        // media と同じ理由で外す（ライセンス）。
        exclude(group = "javax.annotation", module = "javax.annotation-api")
        exclude(group = "com.ibm.icu", module = "icu4j")
    }
    testRuntimeOnly(libs.tomcat.annotations)
}
