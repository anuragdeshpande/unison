package dev.macdroid.app.platform.wallpaper

import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.graphics.Bitmap
import android.graphics.PixelFormat
import android.hardware.display.DisplayManager
import android.hardware.display.VirtualDisplay
import android.media.ImageReader
import android.media.projection.MediaProjection
import android.media.projection.MediaProjectionManager
import android.os.Handler
import android.os.HandlerThread
import android.os.IBinder
import android.os.Looper
import android.util.DisplayMetrics
import android.view.WindowManager
import androidx.core.app.NotificationCompat
import androidx.core.content.ContextCompat
import dev.macdroid.app.R
import dev.macdroid.app.graph
import dev.macdroid.app.platform.mirror.MirrorNotifications

/** Single-frame foreground capture service to snapshot the active live wallpaper via MediaProjection. */
class WallpaperCaptureService : Service() {
    private val mainHandler = Handler(Looper.getMainLooper())
    private var captureThread: HandlerThread? = null
    private var projection: MediaProjection? = null
    private var virtualDisplay: VirtualDisplay? = null
    private var imageReader: ImageReader? = null
    private var captured = false

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        MirrorNotifications.createChannels(this)
        val notification = NotificationCompat.Builder(this, MirrorNotifications.CHANNEL)
            .setSmallIcon(R.drawable.ic_stat_macdroid)
            .setContentTitle("Capturing live wallpaper")
            .setOngoing(true)
            .build()
        startForeground(
            SERVICE_ID,
            notification,
            ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PROJECTION,
        )

        val resultCode = intent?.getIntExtra(EXTRA_CODE, 0) ?: 0
        @Suppress("DEPRECATION")
        val data = intent?.getParcelableExtra<Intent>(EXTRA_DATA)
        if (resultCode == 0 || data == null) {
            tearDownAndStop()
            return START_NOT_STICKY
        }

        mainHandler.postDelayed({ captureSingleFrame(resultCode, data) }, 220L)
        return START_NOT_STICKY
    }

    private fun captureSingleFrame(resultCode: Int, data: Intent) {
        runCatching {
            val metrics = DisplayMetrics()
            @Suppress("DEPRECATION")
            getSystemService(WindowManager::class.java).defaultDisplay.getRealMetrics(metrics)
            val width = (metrics.widthPixels / 2).coerceIn(360, 720)
            val height = (metrics.heightPixels / 2).coerceIn(640, 1600)

            val thread = HandlerThread("WallpaperCapture").apply { start() }
            captureThread = thread
            val bgHandler = Handler(thread.looper)

            val manager = getSystemService(MediaProjectionManager::class.java)
            val mp = manager.getMediaProjection(resultCode, data) ?: run {
                tearDownAndStop()
                return
            }
            projection = mp
            mp.registerCallback(object : MediaProjection.Callback() {
                override fun onStop() {
                    tearDownAndStop()
                }
            }, mainHandler)

            val reader = ImageReader.newInstance(width, height, PixelFormat.RGBA_8888, 2)
            imageReader = reader
            reader.setOnImageAvailableListener({ r ->
                if (captured) return@setOnImageAvailableListener
                val image = runCatching { r.acquireLatestImage() }.getOrNull() ?: return@setOnImageAvailableListener
                captured = true
                try {
                    val plane = image.planes[0]
                    val rowPadding = plane.rowStride - plane.pixelStride * width
                    val rawBmp = Bitmap.createBitmap(
                        width + rowPadding / plane.pixelStride,
                        height,
                        Bitmap.Config.ARGB_8888,
                    )
                    rawBmp.copyPixelsFromBuffer(plane.buffer)
                    val cropped = Bitmap.createBitmap(rawBmp, 0, 0, width, height)
                    graph.wallpaperBridge.saveCapturedWallpaper(cropped)
                } finally {
                    image.close()
                    mainHandler.post { tearDownAndStop() }
                }
            }, bgHandler)

            virtualDisplay = mp.createVirtualDisplay(
                "ArchipelagoWallpaperSnap",
                width,
                height,
                metrics.densityDpi,
                DisplayManager.VIRTUAL_DISPLAY_FLAG_AUTO_MIRROR,
                reader.surface,
                null,
                bgHandler,
            )
            mainHandler.postDelayed({ tearDownAndStop() }, 2500L)
        }.onFailure {
            tearDownAndStop()
        }
    }

    private fun tearDownAndStop() {
        mainHandler.removeCallbacksAndMessages(null)
        runCatching { virtualDisplay?.release() }
        virtualDisplay = null
        runCatching { imageReader?.close() }
        imageReader = null
        runCatching { projection?.stop() }
        projection = null
        runCatching { captureThread?.quitSafely() }
        captureThread = null
        stopForeground(STOP_FOREGROUND_REMOVE)
        stopSelf()
    }

    override fun onDestroy() {
        tearDownAndStop()
        super.onDestroy()
    }

    companion object {
        private const val SERVICE_ID = 4209
        private const val EXTRA_CODE = "result_code"
        private const val EXTRA_DATA = "result_data"

        fun startSingleShot(context: Context, resultCode: Int, data: Intent) {
            val intent = Intent(context, WallpaperCaptureService::class.java)
                .putExtra(EXTRA_CODE, resultCode)
                .putExtra(EXTRA_DATA, data)
            ContextCompat.startForegroundService(context, intent)
        }
    }
}
