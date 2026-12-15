import java.time.OffsetDateTime
import java.time.ZoneOffset

plugins {
    alias(libs.plugins.android.application)
    alias(libs.plugins.kotlin.android)
    alias(libs.plugins.kotlin.compose)
}

val deployedAt = providers.environmentVariable("PARALLAX_DEPLOYED_AT").orElse("").get()
if (deployedAt.isNotEmpty()) {
    val parsed = try { OffsetDateTime.parse(deployedAt) } catch (e: Exception) {
        throw GradleException("PARALLAX_DEPLOYED_AT must be an ISO 8601 timestamp with +07:00 offset", e)
    }
    require(parsed.offset == ZoneOffset.ofHours(7) && deployedAt.endsWith("+07:00")) {
        "PARALLAX_DEPLOYED_AT must have a +07:00 offset"
    }
}
gradle.taskGraph.whenReady {
    if (allTasks.any { it.name.contains("Release", ignoreCase = true) } && deployedAt.isEmpty()) {
        throw GradleException("PARALLAX_DEPLOYED_AT is required for release builds")
    }
}

android {
    namespace = "com.parallax.receiver"
    compileSdk {
        version = release(36)
    }

    defaultConfig {
        applicationId = "com.parallax.receiver"
        minSdk = 29
        targetSdk = 36
        versionCode = 3
        versionName = "0.3.0"
        buildConfigField("String", "DEPLOYED_AT", "\"$deployedAt\"")

        testInstrumentationRunner = "androidx.test.runner.AndroidJUnitRunner"
    }

    buildTypes {
        release {
            isMinifyEnabled = false
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro"
            )
        }
    }
    sourceSets.getByName("test").resources.srcDir("../../proto")
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_11
        targetCompatibility = JavaVersion.VERSION_11
    }
    kotlinOptions {
        jvmTarget = "11"
    }
    buildFeatures {
        compose = true
        buildConfig = true
    }
}

dependencies {
    implementation(libs.androidx.core.ktx)
    implementation(libs.androidx.lifecycle.runtime.ktx)
    implementation(libs.androidx.lifecycle.viewmodel.ktx)
    implementation(libs.androidx.activity.compose)
    implementation(platform(libs.androidx.compose.bom))
    implementation(libs.androidx.compose.ui)
    implementation(libs.androidx.compose.ui.graphics)
    implementation(libs.androidx.compose.ui.tooling.preview)
    implementation(libs.androidx.compose.material3)
    implementation(libs.androidx.camera.core)
    implementation(libs.androidx.camera.camera2)
    implementation(libs.androidx.camera.lifecycle)
    implementation(libs.androidx.camera.view)
    implementation(libs.mlkit.barcode.scanning)
    testImplementation(libs.junit)
    androidTestImplementation(libs.androidx.junit)
    androidTestImplementation(libs.androidx.espresso.core)
    androidTestImplementation(platform(libs.androidx.compose.bom))
    androidTestImplementation(libs.androidx.compose.ui.test.junit4)
    debugImplementation(libs.androidx.compose.ui.tooling)
    debugImplementation(libs.androidx.compose.ui.test.manifest)
}

// Keep the packaged metadata tied to the same values used by the Android build.
val generateVersionMetadata by tasks.registering {
    val output = layout.buildDirectory.file("generated/version/assets/version.json")
    inputs.property("versionName", android.defaultConfig.versionName ?: "")
    inputs.property("versionCode", android.defaultConfig.versionCode ?: 0)
    inputs.property("deployedAt", deployedAt)
    outputs.file(output)
    doLast {
        output.get().asFile.apply {
            parentFile.mkdirs()
            writeText("{\"version\":\"${android.defaultConfig.versionName}\",\"build_number\":\"${android.defaultConfig.versionCode}\",\"deployed_at\":\"$deployedAt\"}\n")
        }
    }
}
android.sourceSets.getByName("main").assets.srcDir(layout.buildDirectory.dir("generated/version/assets"))
tasks.named("preBuild").configure { dependsOn(generateVersionMetadata) }
