package cloud.tsbp.canondrop.ui.theme

import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.graphics.Color
import cloud.tsbp.canondrop.data.AppTheme

data class StudioPalette(
    val accent: Color,
    val onAccent: Color,
    val background: Color,
    val card: Color,
    val cardElevated: Color,
    val border: Color,
    val textPrimary: Color,
    val textSecondary: Color,
    val isLight: Boolean
)

fun paletteFor(theme: AppTheme): StudioPalette = when (theme) {
    AppTheme.L_SERIES_OLED -> StudioPalette(
        accent = Color(0xFFE51A2E),
        onAccent = Color.White,
        background = Color(0xFF07070A),
        card = Color(0xFF131318),
        cardElevated = Color(0xFF1C1C23),
        border = Color(0xFF282832),
        textPrimary = Color(0xFFF6F6FA),
        textSecondary = Color(0xFF9898A6),
        isLight = false
    )
    AppTheme.GRAPHITE_EDITORIAL -> StudioPalette(
        accent = Color(0xFFF59E0B),
        onAccent = Color(0xFF111317),
        background = Color(0xFF111317),
        card = Color(0xFF1B1E24),
        cardElevated = Color(0xFF242832),
        border = Color(0xFF303542),
        textPrimary = Color(0xFFF3F4F6),
        textSecondary = Color(0xFF9CA3AF),
        isLight = false
    )
    AppTheme.LIQUID_GLASS_PRO -> StudioPalette(
        accent = Color(0xFF38BDF8),
        onAccent = Color(0xFF082F49),
        background = Color(0xFF090F1D),
        card = Color(0xFF131E34),
        cardElevated = Color(0xFF1B2945),
        border = Color(0xFF2B4166),
        textPrimary = Color(0xFFF8FAFC),
        textSecondary = Color(0xFF94A3B8),
        isLight = false
    )
    AppTheme.DAYLIGHT_FIELD -> StudioPalette(
        accent = Color(0xFFD91B2C),
        onAccent = Color.White,
        background = Color(0xFFF2F4F7),
        card = Color(0xFFFFFFFF),
        cardElevated = Color(0xFFE9EDF3),
        border = Color(0xFFD5DCE6),
        textPrimary = Color(0xFF0F172A),
        textSecondary = Color(0xFF526071),
        isLight = true
    )
}

val LocalStudioPalette = staticCompositionLocalOf { paletteFor(AppTheme.L_SERIES_OLED) }

val CanonRed: Color @Composable get() = LocalStudioPalette.current.accent
val StudioBackground: Color @Composable get() = LocalStudioPalette.current.background
val StudioCard: Color @Composable get() = LocalStudioPalette.current.card
val StudioCardElevated: Color @Composable get() = LocalStudioPalette.current.cardElevated
val StudioBorder: Color @Composable get() = LocalStudioPalette.current.border
val StatusGreen = Color(0xFF22C55E)
val StatusOrange = Color(0xFFF59E0B)
val StatusCyan = Color(0xFF38BDF8)

@Composable
fun CanonDropTheme(
    appTheme: AppTheme = AppTheme.L_SERIES_OLED,
    content: @Composable () -> Unit
) {
    val p = paletteFor(appTheme)
    val colorScheme = if (p.isLight) {
        lightColorScheme(
            primary = p.accent,
            onPrimary = p.onAccent,
            secondary = StatusCyan,
            onSecondary = Color.White,
            background = p.background,
            onBackground = p.textPrimary,
            surface = p.card,
            onSurface = p.textPrimary,
            surfaceVariant = p.cardElevated,
            onSurfaceVariant = p.textSecondary,
            outline = p.border
        )
    } else {
        darkColorScheme(
            primary = p.accent,
            onPrimary = p.onAccent,
            secondary = StatusCyan,
            onSecondary = Color.Black,
            background = p.background,
            onBackground = p.textPrimary,
            surface = p.card,
            onSurface = p.textPrimary,
            surfaceVariant = p.cardElevated,
            onSurfaceVariant = p.textSecondary,
            outline = p.border
        )
    }

    CompositionLocalProvider(LocalStudioPalette provides p) {
        MaterialTheme(
            colorScheme = colorScheme,
            content = content
        )
    }
}
