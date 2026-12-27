plugins {
    alias(libs.plugins.android.application)
    alias(libs.plugins.kotlin.compose)
}

// Play App Signing holds the app key; uploads are signed with the developer's upload key.
// These live in ~/.gradle/gradle.properties, never in the repo (store/RELEASE.md).
val uploadKey = listOf("MUXA_UPLOAD_STORE_FILE", "MUXA_UPLOAD_STORE_PASSWORD", "MUXA_UPLOAD_KEY_ALIAS", "MUXA_UPLOAD_KEY_PASSWORD")
    .associateWith { providers.gradleProperty(it).orNull }
val missingUploadKey = uploadKey.filterValues { it.isNullOrEmpty() }.keys

// `make test-android-release` sets this: the instrumented tests then run against the
// minified release build (src/androidTestRelease), signed with the debug key.
val releaseTest = providers.gradleProperty("muxa.releaseTest").orNull == "true"

android {
    namespace = "tech.xdge.muxa.app"
    compileSdk = 37

    defaultConfig {
        applicationId = "tech.xdge.muxa"
        // Keystore keys bound to an unlocked device, and ImageDecoder (HEIC), start at 28.
        minSdk = 28
        targetSdk = 36
        // Raise versionCode for every upload to Play.
        versionCode = 1
        versionName = "1.0.0"
        testInstrumentationRunner = "androidx.test.runner.AndroidJUnitRunner"
    }

    signingConfigs {
        if (missingUploadKey.isEmpty()) {
            create("upload") {
                storeFile = file(uploadKey.getValue("MUXA_UPLOAD_STORE_FILE")!!)
                storePassword = uploadKey.getValue("MUXA_UPLOAD_STORE_PASSWORD")
                keyAlias = uploadKey.getValue("MUXA_UPLOAD_KEY_ALIAS")
                keyPassword = uploadKey.getValue("MUXA_UPLOAD_KEY_PASSWORD")
            }
        }
    }

    buildTypes {
        release {
            // Full R8: removes, renames and optimizes (ADR 0029, proguard-rules.pro).
            isMinifyEnabled = true
            proguardFiles(getDefaultProguardFile("proguard-android-optimize.txt"), "proguard-rules.pro")
            testProguardFiles("proguard-test-rules.pro")
            if (releaseTest) {
                // The test APK must share the app's key; never the upload key.
                signingConfig = signingConfigs.getByName("debug")
                proguardFile("proguard-release-test.pro")
            } else {
                signingConfigs.findByName("upload")?.let { signingConfig = it }
            }
        }
    }
    if (releaseTest) testBuildType = "release"

    buildFeatures {
        compose = true
        buildConfig = true
    }

    sourceSets {
        // The Reader's page and its vendored scripts are shared with the iOS app. Both
        // folders are roots: the page loads the scripts from beside it, as on iOS.
        // The fonts and their licenses (ADR 0080) are shared too.
        getByName("main").assets.directories += listOf(
            "../../apple/Muxa/Muxa/Reader", "../../apple/Muxa/Muxa/Reader/vendor", "../../apple/Muxa/Muxa/Fonts",
        )
    }

    androidResources {
        // The shared Reader folder also holds the iOS app's Swift files, and vendor/ is its own root.
        ignoreAssetsPatterns += listOf("*.swift", "<dir>vendor")
    }

    packaging {
        resources {
            // BouncyCastle and sshj bring license and module files of their own.
            excludes += setOf("META-INF/versions/**", "META-INF/*.md", "META-INF/DEPENDENCIES", "META-INF/LICENSE*", "META-INF/NOTICE*")
        }
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    testOptions { unitTests.isReturnDefaultValues = true }
}

dependencies {
    implementation(project(":session"))
    implementation(project(":terminal"))
    implementation(project(":v2"))
    implementation(libs.bcprov)
    implementation(libs.serialization.json)
    implementation(platform(libs.compose.bom))
    implementation(libs.compose.ui)
    implementation(libs.compose.foundation)
    implementation(libs.compose.material3)
    implementation(libs.compose.icons)
    implementation(libs.adaptive)
    implementation(libs.adaptive.layout)
    implementation(libs.adaptive.navigation)
    implementation(libs.activity.compose)
    implementation(libs.lifecycle.process)
    implementation(libs.lifecycle.runtime.compose)
    implementation(libs.window)
    implementation(libs.webkit)
    implementation(libs.core.ktx)
    implementation(libs.markdown.m3)

    testImplementation(libs.junit)
    androidTestImplementation(platform(libs.compose.bom))
    androidTestImplementation(libs.compose.ui.test)
    androidTestImplementation(libs.androidx.junit)
    androidTestImplementation(libs.androidx.test.runner)
    // Compose's test library brings Espresso 3.5, which calls an InputManager method API 37 removed.
    androidTestImplementation(libs.espresso.core)
    androidTestImplementation(libs.window.testing)
    // The release test drives the app from outside, so R8's renaming cannot break it.
    androidTestImplementation(libs.uiautomator)
    debugImplementation(libs.compose.ui.test.manifest)
}

// An unsigned bundle cannot be uploaded; say what is missing before building one.
tasks.matching { it.name == "bundleRelease" }.configureEach {
    doFirst {
        if (releaseTest) throw GradleException("muxa.releaseTest signs with the debug key; build the bundle without it.")
        if (missingUploadKey.isNotEmpty()) {
            throw GradleException("Set ${missingUploadKey.joinToString()} in ~/.gradle/gradle.properties (store/RELEASE.md: the upload key).")
        }
    }
}
