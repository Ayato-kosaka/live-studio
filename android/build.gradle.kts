import org.gradle.api.tasks.testing.logging.TestExceptionFormat
import org.jetbrains.kotlin.gradle.dsl.JvmTarget
import org.jetbrains.kotlin.gradle.tasks.KotlinJvmCompile

plugins {
    alias(libs.plugins.android.application) apply false
    alias(libs.plugins.android.library) apply false
    alias(libs.plugins.kotlin.jvm) apply false
    alias(libs.plugins.kotlin.serialization) apply false
    alias(libs.plugins.kotlin.compose) apply false
    alias(libs.plugins.ksp) apply false
}

val testDataDir: Directory = layout.projectDirectory.dir("../testdata")

subprojects {
    // core と stream は Android にも載るので、全モジュールを Java 17 のバイトコードにそろえる。
    tasks.withType<KotlinJvmCompile>().configureEach {
        compilerOptions {
            jvmTarget = JvmTarget.JVM_17
            allWarningsAsErrors = true
        }
    }
    tasks.withType<JavaCompile>().configureEach {
        sourceCompatibility = "17"
        targetCompatibility = "17"
    }
    tasks.withType<Test>().configureEach {
        // 両 OS で共有する試験データの場所。TestData（core の testFixtures）が読む。
        systemProperty("livecaster.testdata", testDataDir.asFile.absolutePath)
        inputs.dir(testDataDir).withPropertyName("testdata").withPathSensitivity(PathSensitivity.RELATIVE)
        maxHeapSize = "1g"
        testLogging {
            events("failed", "skipped")
            exceptionFormat = TestExceptionFormat.FULL
        }
    }
}

tasks.register("jvmTest") {
    group = "verification"
    description = "端末なしで動く試験を全部走らせる。通しの試験（tools/stand）は :app の中で走る。"
    dependsOn(
        ":core:test",
        ":stream:test",
        ":fakeyt:test",
        ":media:testDebugUnitTest",
        ":data:testDebugUnitTest",
        ":app:testDebugUnitTest",
    )
}
