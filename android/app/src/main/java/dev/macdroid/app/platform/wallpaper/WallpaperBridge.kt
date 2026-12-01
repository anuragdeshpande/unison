package dev.macdroid.app.platform.wallpaper

import android.app.WallpaperColors
import android.app.WallpaperManager
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.LinearGradient
import android.graphics.Paint
import android.graphics.Shader
import android.os.Build
import androidx.core.content.ContextCompat
import dev.macdroid.core.connection.ConnectionManager
import dev.macdroid.core.connection.ConnectionState
import dev.macdroid.core.protocol.Message
import dev.macdroid.core.protocol.WallpaperUpdatedBody
import java.io.ByteArrayOutputStream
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

        val primaryHex = colors?.primaryColor?.toArgb()?.let(::toHex) ?: "#2B4C7E"
        val secondaryHex = colors?.secondaryColor?.toArgb()?.let(::toHex)
        val tertiaryHex = colors?.tertiaryColor?.toArgb()?.let(::toHex)

        val bitmap = readWallpaperBitmapSafely(wm)
            ?: synthesizeGradientBitmap(colors, primaryHexInt = colors?.primaryColor?.toArgb() ?: 0xFF2B4C7E.toInt())

        val scaled = scaleBitmap(bitmap, maxWidth = 240, maxHeight = 520)
        val out = ByteArrayOutputStream()
        scaled.compress(Bitmap.CompressFormat.JPEG, 78, out)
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
        val drawable = wm.peekDrawable() ?: wm.drawable ?: return null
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

    private fun synthesizeGradientBitmap(colors: WallpaperColors?, primaryHexInt: Int): Bitmap {
        val w = 180
        val h = 380
        val bmp = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
        val canvas = Canvas(bmp)
        val c1 = primaryHexInt
        val c2 = colors?.secondaryColor?.toArgb() ?: 0xFF1A2238.toInt()
        val paint = Paint().apply {
            shader = LinearGradient(0f, 0f, w.toFloat(), h.toFloat(), c1, c2, Shader.TileMode.CLAMP)
        }
        canvas.drawRect(0f, 0f, w.toFloat(), h.toFloat(), paint)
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
