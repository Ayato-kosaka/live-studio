plugins {
    alias(libs.plugins.kotlin.jvm)
    alias(libs.plugins.kotlin.serialization)
    `java-library`
}

dependencies {
    api(project(":core"))

    testImplementation(testFixtures(project(":core")))
    testImplementation(libs.kotlin.test.junit)
    testImplementation(libs.kotlinx.coroutines.test)
}

// 仕様6章の負荷試験（約16分）。短い版は test に入っている。
tasks.register<JavaExec>("chatLoad") {
    group = "verification"
    description = "視聴1万人を想定したコメントの負荷試験。結果は build/chat-load/ と標準出力。"
    classpath = sourceSets.test.get().runtimeClasspath
    mainClass = "app.livecaster.fakeyt.load.LoadMain"
    // スマートフォンのアプリに割り当てられる量（256MB 前後）より小さくして、溜め込みがあれば分かるようにする。
    jvmArgs("-Xmx128m", "-XX:+UseG1GC")
    systemProperty("livecaster.testdata", rootProject.file("../testdata").absolutePath)
    args(layout.buildDirectory.dir("chat-load").get().asFile.path, "viewers-10k.json", "burst-1000.json")
}
