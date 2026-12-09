package cloud.tsbp.canondrop.ui

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeOut
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.CameraAlt
import androidx.compose.material.icons.filled.PhotoLibrary
import androidx.compose.material.icons.filled.Sensors
import androidx.compose.material.icons.filled.Settings
import androidx.compose.material.icons.filled.Videocam
import androidx.compose.material3.Badge
import androidx.compose.material3.BadgedBox
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.NavigationBar
import androidx.compose.material3.NavigationBarItem
import androidx.compose.material3.NavigationRail
import androidx.compose.material3.NavigationRailItem
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import cloud.tsbp.canondrop.core.TransferRepository
import cloud.tsbp.canondrop.ui.theme.CanonRed
import cloud.tsbp.canondrop.ui.theme.StudioBackground
import cloud.tsbp.canondrop.ui.theme.StudioCard

enum class AppTab(val label: String, val icon: ImageVector) {
    DASHBOARD("Receptor", Icons.Default.Sensors),
    LIVE_VIEW("Live View", Icons.Default.Videocam),
    GALLERY("Recebidas", Icons.Default.PhotoLibrary),
    GUIDE("Guia Canon", Icons.Default.CameraAlt),
    SETTINGS("Ajustes", Icons.Default.Settings)
}

@Composable
fun CanonDropRoot(repository: TransferRepository) {
    var selectedTab by rememberSaveable { mutableStateOf(AppTab.DASHBOARD) }
    var showSplash by rememberSaveable { mutableStateOf(true) }
    val uiState by repository.uiState.collectAsStateWithLifecycle()
    val config = LocalConfiguration.current
    val isTabletWide = config.screenWidthDp >= 640

    Box(modifier = Modifier.fillMaxSize()) {
        if (isTabletWide) {
            // Galaxy Tab S9 Ultra landscape / wide tablet NavigationRail
            Surface(
                modifier = Modifier.fillMaxSize(),
                color = StudioBackground,
                contentColor = MaterialTheme.colorScheme.onBackground
            ) {
                Row(
                    modifier = Modifier
                        .fillMaxSize()
                        .safeDrawingPadding()
                ) {
                    NavigationRail(
                        containerColor = StudioCard,
                        header = {
                            Spacer(Modifier.height(10.dp))
                            Text(
                                text = "CD",
                                color = CanonRed,
                                fontWeight = FontWeight.Black,
                                fontSize = 20.sp
                            )
                            Spacer(Modifier.height(10.dp))
                        }
                    ) {
                        AppTab.entries.forEach { tab ->
                            NavigationRailItem(
                                selected = selectedTab == tab,
                                onClick = { selectedTab = tab },
                                icon = {
                                    if (tab == AppTab.GALLERY && uiState.items.isNotEmpty()) {
                                        BadgedBox(badge = { Badge { Text("${uiState.items.size}") } }) {
                                            Icon(tab.icon, contentDescription = tab.label)
                                        }
                                    } else {
                                        Icon(tab.icon, contentDescription = tab.label)
                                    }
                                },
                                label = { Text(tab.label, fontSize = 11.sp) }
                            )
                        }
                    }

                    Box(modifier = Modifier.weight(1f).fillMaxSize()) {
                        TabContent(selectedTab, repository, onNavigate = { selectedTab = it })
                    }
                }
            }
        } else {
            // Compact / Split-screen / Phone bottom NavigationBar
            Scaffold(
                containerColor = StudioBackground,
                bottomBar = {
                    NavigationBar(containerColor = StudioCard) {
                        AppTab.entries.forEach { tab ->
                            NavigationBarItem(
                                selected = selectedTab == tab,
                                onClick = { selectedTab = tab },
                                icon = {
                                    if (tab == AppTab.GALLERY && uiState.items.isNotEmpty()) {
                                        BadgedBox(badge = { Badge { Text("${uiState.items.size}") } }) {
                                            Icon(tab.icon, contentDescription = tab.label)
                                        }
                                    } else {
                                        Icon(tab.icon, contentDescription = tab.label)
                                    }
                                },
                                label = { Text(tab.label, fontSize = 10.sp) }
                            )
                        }
                    }
                }
            ) { padding ->
                Box(
                    modifier = Modifier
                        .fillMaxSize()
                        .padding(padding)
                ) {
                    TabContent(selectedTab, repository, onNavigate = { selectedTab = it })
                }
            }
        }

        AnimatedVisibility(
            visible = showSplash,
            exit = fadeOut(animationSpec = tween(280))
        ) {
            SplashScreenOverlay(onFinished = { showSplash = false })
        }
    }
}

@Composable
private fun TabContent(
    tab: AppTab,
    repository: TransferRepository,
    onNavigate: (AppTab) -> Unit
) {
    when (tab) {
        AppTab.DASHBOARD -> DashboardScreen(repository, onNavigate)
        AppTab.LIVE_VIEW -> LiveViewScreen(repository)
        AppTab.GALLERY -> GalleryScreen(repository)
        AppTab.GUIDE -> SetupGuideScreen(repository)
        AppTab.SETTINGS -> SettingsScreen(repository)
    }
}
