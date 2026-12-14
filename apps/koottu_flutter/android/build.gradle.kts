plugins {
    id("org.jetbrains.kotlin.android") apply false
}

allprojects {
    repositories {
        google()
        mavenCentral()
    }
}

val newBuildDir: Directory =
    rootProject.layout.buildDirectory
        .dir("../../build")
        .get()
rootProject.layout.buildDirectory.value(newBuildDir)

subprojects {
    val newSubprojectBuildDir: Directory = newBuildDir.dir(project.name)
    project.layout.buildDirectory.value(newSubprojectBuildDir)
    // file_picker 11.0.3 skips Kotlin on AGP 9 even when built-in Kotlin is off.
    // Remove this compatibility block once the app migrates to file_picker 12+.
    if (name == "file_picker" &&
        providers.gradleProperty("android.builtInKotlin").orNull == "false"
    ) {
        pluginManager.withPlugin("com.android.library") {
            pluginManager.apply("org.jetbrains.kotlin.android")
            tasks.withType<org.jetbrains.kotlin.gradle.tasks.KotlinCompile>().configureEach {
                compilerOptions.jvmTarget.set(org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17)
            }
        }
    }
}
subprojects {
    pluginManager.withPlugin("com.android.library") {
        // Some Flutter plugins guard their namespace with hasProperty(), which
        // can return false with the AGP 9 legacy DSL. Keep explicit namespaces.
        val manifest = layout.projectDirectory.file("src/main/AndroidManifest.xml")
        extensions.configure<com.android.build.api.variant.LibraryAndroidComponentsExtension> {
            finalizeDsl { library ->
                if (library.namespace.isNullOrBlank()) {
                    val xml = providers.fileContents(manifest).asText.orNull.orEmpty()
                    val packageName = Regex("""<manifest\b[^>]*\bpackage\s*=\s*["']([\w.]+)["']""")
                        .find(xml)?.groupValues?.get(1)
                    if (packageName != null) library.namespace = packageName
                }
            }
        }
    }
}
subprojects {
    project.evaluationDependsOn(":app")
}

tasks.register<Delete>("clean") {
    delete(rootProject.layout.buildDirectory)
}
