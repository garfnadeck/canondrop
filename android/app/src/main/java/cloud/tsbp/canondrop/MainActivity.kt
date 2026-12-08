package cloud.tsbp.canondrop

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import android.os.Bundle
import android.view.WindowManager
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.core.content.ContextCompat
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import cloud.tsbp.canondrop.data.OAuthConfig
import cloud.tsbp.canondrop.ui.CanonDropRoot
import cloud.tsbp.canondrop.ui.theme.CanonDropTheme

class MainActivity : ComponentActivity() {

    private val permissionsLauncher = registerForActivityResult(
        ActivityResultContracts.RequestMultiplePermissions()
    ) { _ ->
        val repo = (application as CanonDropApp).repository
        if (repo.settings.current.geotagPhotos) {
            repo.locationTracker.startIfPermitted()
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()

        val repo = (application as CanonDropApp).repository

        val neededPermissions = buildList {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
                ContextCompat.checkSelfPermission(this@MainActivity, Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED
            ) {
                add(Manifest.permission.POST_NOTIFICATIONS)
            }
            if (ContextCompat.checkSelfPermission(this@MainActivity, Manifest.permission.ACCESS_FINE_LOCATION) != PackageManager.PERMISSION_GRANTED &&
                ContextCompat.checkSelfPermission(this@MainActivity, Manifest.permission.ACCESS_COARSE_LOCATION) != PackageManager.PERMISSION_GRANTED
            ) {
                add(Manifest.permission.ACCESS_FINE_LOCATION)
                add(Manifest.permission.ACCESS_COARSE_LOCATION)
            }
        }
        if (neededPermissions.isNotEmpty()) {
            permissionsLauncher.launch(neededPermissions.toTypedArray())
        }
        if (repo.settings.current.geotagPhotos) {
            repo.locationTracker.startIfPermitted()
        }

        handleOAuthIntent(intent)

        if (repo.settings.current.autoStartServer && !repo.uiState.value.isServerRunning) {
            repo.requestStartServer()
        }

        setContent {
            val uiState by repo.uiState.collectAsStateWithLifecycle()

            CanonDropTheme(appTheme = uiState.settings.appTheme) {
                LaunchedEffect(uiState.isServerRunning, uiState.settings.keepScreenOnWhenOpen) {
                    if (uiState.isServerRunning && uiState.settings.keepScreenOnWhenOpen) {
                        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                    } else {
                        window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                    }
                }

                CanonDropRoot(repository = repo)
            }
        }
    }

    private var handledRedirectOnThisResume = false

    override fun onResume() {
        super.onResume()
        val repo = (application as CanonDropApp).repository
        repo.networkMonitor.refresh()
        if (repo.settings.current.geotagPhotos) {
            repo.locationTracker.startIfPermitted()
        }
        if (!handledRedirectOnThisResume) {
            repo.driveSync.onAppResumedWithoutRedirect()
            repo.lightroomSync.onAppResumedWithoutRedirect()
        }
        handledRedirectOnThisResume = false
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        handleOAuthIntent(intent)
    }

    private fun handleOAuthIntent(intent: Intent?) {
        val data = intent?.data ?: return
        val adobeScheme = OAuthConfig.builtInAdobeRedirectScheme

        val isGoogleCallback = data.scheme == "cloud.tsbp.canondrop" &&
            (data.host == "oauth2redirect" || data.path?.startsWith("/oauth2redirect") == true)
        val isLightroomCallback = (data.scheme == "cloud.tsbp.canondrop" &&
            (data.host == "lightroomredirect" || data.path?.startsWith("/lightroomredirect") == true)) ||
            (adobeScheme.isNotEmpty() && data.scheme == adobeScheme)

        if (isGoogleCallback) {
            handledRedirectOnThisResume = true
            (application as CanonDropApp).repository.driveSync.handleOAuthRedirect(data)
        } else if (isLightroomCallback) {
            handledRedirectOnThisResume = true
            (application as CanonDropApp).repository.lightroomSync.handleOAuthRedirect(data)
        }
    }
}
