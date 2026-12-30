val mirror = "https://maven-central.storage-download.googleapis.com/maven2/"
fun RepositoryHandler.useMirror() {
    exclusiveMirror(this)
}
fun exclusiveMirror(repositories: RepositoryHandler) {
    val repo = repositories.maven { name = "centralMirror"; setUrl(mirror) }
    repositories.remove(repo)
    repositories.addFirst(repo)
}
settingsEvaluated {
    pluginManagement.repositories.useMirror()
    dependencyResolutionManagement.repositories.useMirror()
}
allprojects {
    tasks.withType<Test>().configureEach {
        systemProperty("robolectric.dependency.repo.url", mirror)
        systemProperty("robolectric.dependency.repo.id", "central-mirror")
    }
}
