pluginManagement {
    repositories {
        google {
            content {
                includeGroupByRegex("com\\.android.*")
                includeGroupByRegex("com\\.google.*")
                includeGroupByRegex("androidx.*")
            }
        }
        mavenCentral()
        gradlePluginPortal()
    }
}

dependencyResolutionManagement {
    repositoriesMode = RepositoriesMode.FAIL_ON_PROJECT_REPOS
    repositories {
        google {
            content {
                includeGroupByRegex("com\\.android.*")
                includeGroupByRegex("com\\.google.*")
                includeGroupByRegex("androidx.*")
            }
        }
        mavenCentral()
    }
}

rootProject.name = "live-caster"

include(":core", ":stream", ":media", ":data", ":app")

// 試験だけで使うので、アプリのモジュールと並べず tools/ に置いたまま組み込む。
include(":fakeyt", ":stand")
project(":fakeyt").projectDir = file("../tools/fakeyt")
project(":stand").projectDir = file("../tools/stand")
