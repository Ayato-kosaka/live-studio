plugins {
    alias(libs.plugins.android.application)
    alias(libs.plugins.kotlin.compose)
    alias(libs.plugins.kotlin.serialization)
}

/**
 * 版ごとに変わる接続先。秘密ではないが、値はリポジトリに置かず、`-P`・`~/.gradle/gradle.properties`・環境変数のどれかで渡す。
 * 環境変数の名前は、`youtubeApiKey` なら `LIVECASTER_YOUTUBE_API_KEY`。鍵は、命令の記録に残らないこちらで渡す。
 * 渡さない版は、その機能を出さずに動く（ログイン → 配信キー、公開の配信のコメント → 出さない、遠隔設定 → 内蔵の既定値、要望 → 共有シート）。
 */
fun setting(name: String): String = providers.gradleProperty("livecaster.$name")
    .orElse(providers.environmentVariable("LIVECASTER_" + name.replace(Regex("[A-Z]"), "_$0").uppercase()))
    .getOrElse("")

fun quoted(value: String): String = "\"" + value.replace("\\", "\\\\").replace("\"", "\\\"") + "\""

android {
    // 仮のパッケージ名。正式名が決まったら、公開の前に1回だけ変える（公開後は変えられない）。
    namespace = "app.livecaster"
    compileSdk {
        // いまの Compose が API 37.1 以上でのコンパイルを求める。動きが変わる targetSdk とは別。
        version = release(37) { minorApiLevel = 1 }
    }

    defaultConfig {
        applicationId = "app.livecaster"
        minSdk = 29
        targetSdk = 37
        versionCode = 3
        versionName = "0.2.1"
        testInstrumentationRunner = "app.livecaster.stand.StandRunner"

        // Google Cloud にこのアプリ（パッケージ名と署名）の OAuth クライアントを登録した版だけ true にする。
        buildConfigField("boolean", "GOOGLE_SIGN_IN", (setting("googleSignIn") == "true").toString())
        // ログインなしで公開の配信のコメントを読む鍵（F-35）。アプリに入るので、Google Cloud でこのアプリと YouTube Data API だけに絞ったものを渡す。
        buildConfigField("String", "YOUTUBE_API_KEY", quoted(setting("youtubeApiKey")))
        buildConfigField("String", "REMOTE_CONFIG_URL", quoted(setting("remoteConfigUrl")))
        buildConfigField("String", "FEEDBACK_URL", quoted(setting("feedbackUrl")))
    }
    buildTypes {
        release {
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(getDefaultProguardFile("proguard-android-optimize.txt"))
            // 出荷する中身（R8 済み）を端末で確かめるための署名。ストアに出す版の鍵はリポジトリに置かず、公開の手順で付ける。
            signingConfig = signingConfigs.getByName("debug")
            // 顔の推論の部品は CPU の種類ごとに要る。スマートフォンに無い x86 の分で、配るファイルを太らせない。
            // エミュレーターで出荷用の版を起動するときだけ、その CPU の分を足す（`tools/e2e.sh` が `-PextraAbi=x86_64` を渡す）。
            val extraAbi = listOfNotNull(providers.gradleProperty("extraAbi").orNull)
            //noinspection ChromeOsAbiSupport
            ndk { abiFilters += listOf("arm64-v8a", "armeabi-v7a") + extraAbi }
        }
    }
    buildFeatures {
        compose = true
        buildConfig = true
    }
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    // 仮の部品と、画面を通しで動かす試験は、JVM（Robolectric）と端末の両方で同じものを使う。
    sourceSets {
        // プライバシーポリシーと利用規約の本文。iPhone と同じもの。
        getByName("main").assets.directories.add("../../legal")
        getByName("test").kotlin.directories.add("src/sharedTest/kotlin")
        getByName("androidTest").kotlin.directories.add("src/sharedTest/kotlin")
    }
    testOptions {
        unitTests.isIncludeAndroidResources = true
        unitTests.all {
            it.systemProperty("robolectric.graphicsMode", "NATIVE")
            it.systemProperty("robolectric.pixelCopyRenderMode", "hardware")
            // 画面写真。`-Pscreenshots` を付けたときだけ build/screenshots に書く（ふだんの試験は画面の中身だけを見る）。
            it.systemProperty("roborazzi.test.record", providers.gradleProperty("screenshots").isPresent.toString())
            it.systemProperty("roborazzi.output.dir", layout.buildDirectory.dir("screenshots").get().asFile.path)
            it.maxHeapSize = "2g"
        }
    }
    lint {
        warningsAsErrors = true
        checkDependencies = true
        // 新しい版が出ただけで、関係のない変更の検査が落ちないようにする。版の更新は別の作業として行う。
        disable += setOf("AndroidGradlePluginVersion", "GradleDependency", "NewerVersionAvailable")
    }
}

dependencies {
    implementation(project(":core"))
    implementation(project(":stream"))
    implementation(project(":media"))
    implementation(project(":data"))

    implementation(libs.kotlinx.coroutines.android)
    implementation(libs.androidx.core.ktx)
    implementation(libs.androidx.activity.compose)
    implementation(libs.androidx.datastore)
    implementation(libs.androidx.lifecycle.runtime.compose)
    implementation(libs.androidx.lifecycle.viewmodel.compose)
    implementation(platform(libs.compose.bom))
    implementation(libs.compose.ui)
    implementation(libs.compose.material3)
    implementation(libs.compose.ui.tooling.preview)
    // Google ログイン（AuthorizationClient）だけに使う。ライセンスの例外は docs/decisions.md。
    implementation(libs.play.services.auth)
    debugImplementation(libs.compose.ui.tooling)
    debugImplementation(libs.compose.ui.test.manifest)

    testImplementation(testFixtures(project(":core")))
    testImplementation(project(":fakeyt"))
    testImplementation(project(":stand"))
    testImplementation(testFixtures(project(":stream")))
    testImplementation(libs.kotlin.test.junit)
    testImplementation(libs.kotlinx.coroutines.test)
    testImplementation(platform(libs.compose.bom))
    testImplementation(libs.compose.ui.test.junit4)
    testImplementation(libs.androidx.test.core)
    testImplementation(libs.androidx.test.ext.junit)
    testImplementation(libs.robolectric) {
        // media と同じ理由で外す（ライセンス）。
        exclude(group = "javax.annotation", module = "javax.annotation-api")
        exclude(group = "com.ibm.icu", module = "icu4j")
    }
    testRuntimeOnly(libs.tomcat.annotations)
    testImplementation(libs.roborazzi)
    testImplementation(libs.roborazzi.compose)

    androidTestImplementation(testFixtures(project(":core")))
    androidTestImplementation(libs.kotlin.test.junit)
    androidTestImplementation(libs.kotlinx.coroutines.test)
    androidTestImplementation(platform(libs.compose.bom))
    androidTestImplementation(libs.compose.ui.test.junit4)
    androidTestImplementation(libs.androidx.test.runner)
    androidTestImplementation(libs.androidx.test.ext.junit)
    androidTestImplementation(libs.androidx.test.espresso.core)
}
