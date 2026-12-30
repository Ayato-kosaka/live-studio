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
    // 端末の試験でも、同じ CG の顔を使う。
    sourceSets["androidTest"].resources.srcDir("src/test/resources")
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

dependencies {
    api(project(":core"))
    implementation(libs.kotlinx.coroutines.android)
    // 顔の点を端末の中で取る（docs/beauty.md）。使うのは推論の部品だけで、通信する部品は入っていない。
    implementation(libs.litert)

    testImplementation(testFixtures(project(":core")))
    testImplementation(libs.kotlin.test.junit)
    testImplementation(libs.kotlinx.coroutines.test)
    testImplementation(libs.androidx.test.core)
    testImplementation(libs.robolectric) {
        // 使える部品のライセンス（NOTICE.md）に入らないもの。icu4j は無くても動き、もう1つは下の部品が同じ型を持つ。
        exclude(group = "javax.annotation", module = "javax.annotation-api")
        exclude(group = "com.ibm.icu", module = "icu4j")
    }
    testRuntimeOnly(libs.tomcat.annotations)
    // 端末の無い場所で、本物のシェーダーをソフトウェア描画（Mesa）で動かして画素を確かめる。
    // 重ねた QR を、出来上がりの画から読み取る。
    testImplementation(libs.zxing.core)
    testImplementation(libs.lwjgl.core)
    testImplementation(libs.lwjgl.egl)
    testImplementation(libs.lwjgl.opengles)
    testRuntimeOnly(variantOf(libs.lwjgl.core) { classifier("natives-linux") })
    testRuntimeOnly(variantOf(libs.lwjgl.opengles) { classifier("natives-linux") })

    androidTestImplementation(libs.androidx.test.runner)
    androidTestImplementation(libs.androidx.test.ext.junit)
    androidTestImplementation(libs.androidx.test.rules)
}
