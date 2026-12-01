package dev.macdroid.app.platform.wallpaper

import android.app.WallpaperColors
import android.app.WallpaperManager
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.res.Configuration
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.LinearGradient
import android.graphics.Paint
import android.graphics.Shader
import android.net.Uri
import android.os.Build
import androidx.core.content.ContextCompat
import dev.macdroid.core.connection.ConnectionManager
import dev.macdroid.core.connection.ConnectionState
import dev.macdroid.core.protocol.Message
import dev.macdroid.core.protocol.WallpaperUpdatedBody
import java.io.ByteArrayOutputStream
import java.io.File
import java.security.MessageDigest
import java.util.Base64
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch

/**
 * Listens for Android wallpaper changes and exposes a downscaled wallpaper thumbnail +
 * Material You color swatches over Relay (`wallpaper.updated`), with Android 13+ fallback
 * to `WallpaperColors` when `SecurityException` restricts direct wallpaper bitmap access.
 */
class WallpaperBridge(
    private val context: Context,
    private val manager: ConnectionManager,
    private val scope: CoroutineScope,
) {
    private val prefs = context.getSharedPreferences("relay_wallpaper", Context.MODE_PRIVATE)
    private val _enabled = MutableStateFlow(prefs.getBoolean(KEY_ENABLED, true))
    val enabled: StateFlow<Boolean> = _enabled.asStateFlow()

    private val _latest = MutableStateFlow<WallpaperUpdatedBody?>(null)
    val latest: StateFlow<WallpaperUpdatedBody?> = _latest.asStateFlow()

    private val customFile: File = File(context.filesDir, "custom_wallpaper.jpg")
    private val _hasCustomWallpaper = MutableStateFlow(customFile.exists())
    val hasCustomWallpaper: StateFlow<Boolean> = _hasCustomWallpaper.asStateFlow()

    private var started = false
    private val receiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) {
            if (intent?.action == Intent.ACTION_WALLPAPER_CHANGED && _enabled.value) {
                scope.launch(Dispatchers.IO) { pushCurrentWallpaper() }
            }
        }
    }

    fun start() {
        if (started) return
        started = true
        val filter = IntentFilter(Intent.ACTION_WALLPAPER_CHANGED)
        ContextCompat.registerReceiver(context, receiver, filter, ContextCompat.RECEIVER_NOT_EXPORTED)

        scope.launch {
            manager.state.collect { state ->
                if (state is ConnectionState.Connected && _enabled.value) {
                    launch(Dispatchers.IO) { pushCurrentWallpaper() }
                }
            }
        }
        scope.launch {
            manager.incoming.collect { message ->
                if (message is Message.WallpaperGet && _enabled.value) {
                    launch(Dispatchers.IO) { pushCurrentWallpaper() }
                }
            }
        }
    }

    fun setEnabled(on: Boolean) {
        prefs.edit().putBoolean(KEY_ENABLED, on).apply()
        _enabled.value = on
        if (on) {
            scope.launch(Dispatchers.IO) { pushCurrentWallpaper() }
        }
    }

    fun setCustomWallpaper(uri: Uri) {
        scope.launch(Dispatchers.IO) {
            runCatching {
                context.contentResolver.openInputStream(uri)?.use { input ->
                    val decoded = android.graphics.BitmapFactory.decodeStream(input) ?: return@runCatching
                    val scaled = scaleBitmap(decoded, maxWidth = 360, maxHeight = 760)
                    customFile.outputStream().use { out ->
                        scaled.compress(Bitmap.CompressFormat.JPEG, 88, out)
                    }
                    _hasCustomWallpaper.value = true
                    pushCurrentWallpaper()
                }
            }
        }
    }

    fun saveCapturedWallpaper(bitmap: Bitmap) {
        scope.launch(Dispatchers.IO) {
            runCatching {
                val scaled = scaleBitmap(bitmap, maxWidth = 360, maxHeight = 760)
                customFile.outputStream().use { out ->
                    scaled.compress(Bitmap.CompressFormat.JPEG, 90, out)
                }
                _hasCustomWallpaper.value = true
                pushCurrentWallpaper()
            }
        }
    }

    fun clearCustomWallpaper() {
        scope.launch(Dispatchers.IO) {
            if (customFile.exists()) customFile.delete()
            _hasCustomWallpaper.value = false
            pushCurrentWallpaper()
        }
    }

    fun isLiveWallpaperActive(): Boolean {
        val wm = runCatching { WallpaperManager.getInstance(context) }.getOrNull() ?: return false
        return runCatching { wm.wallpaperInfo != null }.getOrDefault(false)
    }

    fun pushCurrentWallpaper() {
        if (!_enabled.value) return
        val snapshot = captureWallpaperSnapshot() ?: return
        _latest.value = snapshot
        manager.send(Message.WallpaperUpdated(snapshot))
    }

    internal fun captureWallpaperSnapshot(): WallpaperUpdatedBody? {
        val wm = runCatching { WallpaperManager.getInstance(context) }.getOrNull() ?: return null
        val colors = runCatching {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O_MR1) {
                wm.getWallpaperColors(WallpaperManager.FLAG_SYSTEM)
            } else {
                null
            }
        }.getOrNull()

        val isNight = (context.resources.configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK) == Configuration.UI_MODE_NIGHT_YES
        val darkToneBias = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S && colors != null) {
            (colors.colorHints and WallpaperColors.HINT_SUPPORTS_DARK_THEME) != 0 || isNight
        } else {
            isNight
        }

        val neutralBase = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            runCatching {
                context.getColor(if (darkToneBias) android.R.color.system_neutral1_900 else android.R.color.system_accent1_400)
            }.getOrNull()
        } else {
            null
        }
        val neutralMid = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            runCatching {
                context.getColor(if (darkToneBias) android.R.color.system_neutral2_800 else android.R.color.system_accent2_400)
            }.getOrNull()
        } else {
            null
        }

        val isLiveWallpaper = runCatching { wm.wallpaperInfo != null }.getOrDefault(false)
        val primaryColor: Int
        val secondaryColor: Int
        val tertiaryColor: Int
        if (isLiveWallpaper && darkToneBias) {
            primaryColor = neutralBase ?: 0xFF141820.toInt()
            secondaryColor = neutralMid ?: 0xFF1E2430.toInt()
            tertiaryColor = colors?.primaryColor?.toArgb() ?: secondaryColor
        } else {
            primaryColor = colors?.primaryColor?.toArgb() ?: neutralBase ?: 0xFF1E222A.toInt()
            secondaryColor = colors?.secondaryColor?.toArgb() ?: neutralMid ?: primaryColor
            tertiaryColor = colors?.tertiaryColor?.toArgb() ?: neutralBase ?: secondaryColor
        }

        val primaryHex = toHex(primaryColor)
        val secondaryHex = secondaryColor.let(::toHex)
        val tertiaryHex = tertiaryColor.let(::toHex)

        val customBmp = if (customFile.exists()) {
            runCatching { android.graphics.BitmapFactory.decodeFile(customFile.absolutePath) }.getOrNull()
        } else {
            null
        }

        val bitmap = customBmp
            ?: (if (!isLiveWallpaper) readWallpaperBitmapSafely(wm) else null)
            ?: synthesizeGradientBitmap(colors, primaryHexInt = primaryColor, secondaryHexInt = secondaryColor, tertiaryHexInt = tertiaryColor)

        val scaled = scaleBitmap(bitmap, maxWidth = 280, maxHeight = 600)
        val out = ByteArrayOutputStream()
        scaled.compress(Bitmap.CompressFormat.JPEG, 84, out)
        val jpegBytes = out.toByteArray()
        val digest = MessageDigest.getInstance("SHA-256").digest(jpegBytes)
            .joinToString("") { "%02x".format(it) }
        val base64 = Base64.getEncoder().encodeToString(jpegBytes)

        return WallpaperUpdatedBody(
            sha256 = digest,
            width = scaled.width,
            height = scaled.height,
            mime = "image/jpeg",
            base64Data = base64,
            primaryHex = primaryHex,
            secondaryHex = secondaryHex,
            tertiaryHex = tertiaryHex,
        )
    }

    private fun readWallpaperBitmapSafely(wm: WallpaperManager): Bitmap? = try {
        val drawable = wm.drawable ?: wm.peekDrawable() ?: return null
        val w = drawable.intrinsicWidth.coerceIn(120, 480)
        val h = drawable.intrinsicHeight.coerceIn(200, 960)
        val bmp = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
        val canvas = Canvas(bmp)
        drawable.setBounds(0, 0, canvas.width, canvas.height)
        drawable.draw(canvas)
        bmp
    } catch (_: SecurityException) {
        null
    } catch (_: Throwable) {
        null
    }

    private fun synthesizeGradientBitmap(
        colors: WallpaperColors?,
        primaryHexInt: Int,
        secondaryHexInt: Int? = null,
        tertiaryHexInt: Int? = null,
    ): Bitmap {
        val w = 220
        val h = 460
        val bmp = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
        val canvas = Canvas(bmp)
        val c1 = primaryHexInt
        val c2 = secondaryHexInt ?: colors?.secondaryColor?.toArgb() ?: 0xFF1A2238.toInt()
        val c3 = tertiaryHexInt ?: colors?.tertiaryColor?.toArgb() ?: c1
        val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            shader = LinearGradient(
                0f, 0f, w.toFloat(), h.toFloat(),
                intArrayOf(c1, c2, c3),
                floatArrayOf(0f, 0.55f, 1f),
                Shader.TileMode.CLAMP,
            )
        }
        canvas.drawRect(0f, 0f, w.toFloat(), h.toFloat(), paint)
        val glow = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            shader = android.graphics.RadialGradient(
                w * 0.72f, h * 0.28f, w * 0.85f,
                intArrayOf((c3 and 0x00FFFFFF) or 0xAA000000.toInt(), (c1 and 0x00FFFFFF)),
                null,
                Shader.TileMode.CLAMP,
            )
        }
        canvas.drawRect(0f, 0f, w.toFloat(), h.toFloat(), glow)
        return bmp
    }

    private fun scaleBitmap(source: Bitmap, maxWidth: Int, maxHeight: Int): Bitmap {
        val ratio = minOf(maxWidth.toFloat() / source.width, maxHeight.toFloat() / source.height, 1f)
        if (ratio >= 1f) return source
        val w = (source.width * ratio).toInt().coerceAtLeast(1)
        val h = (source.height * ratio).toInt().coerceAtLeast(1)
        return Bitmap.createScaledBitmap(source, w, h, true)
    }

    private fun toHex(argb: Int): String = "#%06X".format(0xFFFFFF and argb)

    companion object {
        private const val KEY_ENABLED = "enabled"
    }
}
