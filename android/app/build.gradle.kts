import java.security.SecureRandom
import java.util.Base64
import java.util.Properties

plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
    id("org.jetbrains.kotlin.plugin.compose")
}

val keystorePropsFile = rootProject.file("keystore.properties")
val keystoreProps = Properties().apply {
    if (keystorePropsFile.exists()) {
        keystorePropsFile.inputStream().use { load(it) }
    }
}

val oauthSecretsFile = rootProject.file("../secrets.properties")
val oauthSecretsProps = Properties().apply {
    if (oauthSecretsFile.exists()) {
        oauthSecretsFile.inputStream().use { load(it) }
    }
}

fun buildObfuscatedOAuthBlob(): String {
    fun esc(v: String): String = v.replace("\\", "\\\\").replace("\"", "\\\"")
    val googleAndroid = oauthSecretsProps.getProperty("GOOGLE_ANDROID_CLIENT_ID", "").trim()
    val adobeId = oauthSecretsProps.getProperty("ADOBE_LIGHTROOM_CLIENT_ID", "").trim()
    val adobeSecret = oauthSecretsProps.getProperty("ADOBE_LIGHTROOM_CLIENT_SECRET", "").trim()
    val adobeRedirect = oauthSecretsProps.getProperty("ADOBE_LIGHTROOM_REDIRECT_URI", "").trim()
    val json = "{\"google_android_client_id\":\"${esc(googleAndroid)}\",\"adobe_lightroom_client_id\":\"${esc(adobeId)}\",\"adobe_lightroom_client_secret\":\"${esc(adobeSecret)}\",\"adobe_lightroom_redirect_uri\":\"${esc(adobeRedirect)}\"}"
    val raw = json.toByteArray(Charsets.UTF_8)
    val pad = ByteArray(32).also { SecureRandom().nextBytes(it) }
    val out = ByteArray(4 + pad.size + raw.size)
    "CD01".toByteArray(Charsets.US_ASCII).copyInto(out, 0)
    pad.copyInto(out, 4)
    for (i in raw.indices) {
        out[36 + i] = (raw[i].toInt() xor pad[i % pad.size].toInt()).toByte()
    }
    return Base64.getEncoder().encodeToString(out)
}

fun resolveAdobeRedirectScheme(): String {
    val uri = oauthSecretsProps.getProperty("ADOBE_LIGHTROOM_REDIRECT_URI", "").trim()
    val idx = uri.indexOf("://")
    if (idx > 0) {
        val scheme = uri.substring(0, idx)
        if (scheme != "http" && scheme != "https") return scheme
    }
    return "canondrop-adobe-unused"
}

android {
    namespace = "cloud.tsbp.canondrop"
    compileSdk = 35

    defaultConfig {
        applicationId = "cloud.tsbp.canondrop"
        minSdk = 26
        targetSdk = 35
        versionCode = 17
        versionName = "1.2.10"
        buildConfigField("String", "OAUTH_CONFIG_BLOB", "\"${buildObfuscatedOAuthBlob()}\"")
        manifestPlaceholders["adobeRedirectScheme"] = resolveAdobeRedirectScheme()
    }

    signingConfigs {
        if (keystorePropsFile.exists()) {
            create("release") {
                storeFile = file(keystoreProps.getProperty("storeFile"))
                storePassword = keystoreProps.getProperty("storePassword")
                keyAlias = keystoreProps.getProperty("keyAlias")
                keyPassword = keystoreProps.getProperty("keyPassword")
            }
        }
    }

    buildTypes {
        release {
            isMinifyEnabled = false
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro"
            )
            if (keystorePropsFile.exists()) {
                signingConfig = signingConfigs.getByName("release")
            }
        }
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    kotlinOptions {
        jvmTarget = "17"
    }

    buildFeatures {
        compose = true
        buildConfig = true
    }
}

dependencies {
    val composeBom = platform("androidx.compose:compose-bom:2024.12.01")
    implementation(composeBom)

    implementation("androidx.core:core-ktx:1.15.0")
    implementation("androidx.lifecycle:lifecycle-runtime-ktx:2.8.7")
    implementation("androidx.lifecycle:lifecycle-runtime-compose:2.8.7")
    implementation("androidx.activity:activity-compose:1.9.3")

    implementation("androidx.compose.ui:ui")
    implementation("androidx.compose.ui:ui-graphics")
    implementation("androidx.compose.material3:material3")
    implementation("androidx.compose.material:material-icons-extended")

    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-android:1.9.0")
    implementation("androidx.documentfile:documentfile:1.0.1")
    implementation("androidx.browser:browser:1.8.0")
    implementation("androidx.exifinterface:exifinterface:1.3.7")
}
