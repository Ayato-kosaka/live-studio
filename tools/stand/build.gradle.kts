plugins {
    alias(libs.plugins.kotlin.jvm)
    application
}

dependencies {
    api(project(":fakeyt"))
    implementation(testFixtures(project(":stream")))
}

application {
    mainClass = "app.livecaster.stand.StandMain"
}
