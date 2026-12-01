package dev.macdroid.app.ui.theme

import android.os.Build
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.dynamicDarkColorScheme
import androidx.compose.material3.dynamicLightColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext

/** Material You colours from the wallpaper on Android 12+, a warm fallback palette before that. */
@Composable
fun MacDroidTheme(content: @Composable () -> Unit) {
    val dark = isSystemInDarkTheme()
    val context = LocalContext.current
    val colors = when {
        Build.VERSION.SDK_INT >= Build.VERSION_CODES.S -> if (dark) dynamicDarkColorScheme(context) else dynamicLightColorScheme(context)
        dark -> FallbackDark
        else -> FallbackLight
    }
    MaterialTheme(colorScheme = colors, content = content)
}

private val FallbackLight = lightColorScheme(
    primary = Color(0xFF0A6699),
    onPrimary = Color(0xFFFFFFFF),
    primaryContainer = Color(0xFFCDEEFF),
    onPrimaryContainer = Color(0xFF04243B),
    surface = Color(0xFFF4F8FB),
    background = Color(0xFFF4F8FB),
    surfaceVariant = Color(0xFFDFECF4),
    onSurfaceVariant = Color(0xFF3E4E59),
)

private val FallbackDark = darkColorScheme(
    primary = Color(0xFF5CE1E6),
    onPrimary = Color(0xFF052B3B),
    primaryContainer = Color(0xFF0A3D61),
    onPrimaryContainer = Color(0xFFCDEEFF),
    surface = Color(0xFF0A1429),
    background = Color(0xFF0A1429),
    surfaceVariant = Color(0xFF152847),
    onSurfaceVariant = Color(0xFFBFD4E6),
)
