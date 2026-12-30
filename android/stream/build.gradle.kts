plugins {
    alias(libs.plugins.kotlin.jvm)
    `java-library`
    `java-test-fixtures`
}

dependencies {
    api(project(":core"))

    // 本物の受信サーバー（ffmpeg）を使う道具。tools/stand も使う。
    testFixturesApi(project(":core"))
    testFixturesImplementation(libs.kotlin.test.junit)

    testImplementation(testFixtures(project(":core")))
    testImplementation(libs.kotlin.test.junit)
    testImplementation(libs.kotlinx.coroutines.test)
    testImplementation(libs.turbine)
}
