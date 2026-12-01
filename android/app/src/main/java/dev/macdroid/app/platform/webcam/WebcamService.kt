package dev.macdroid.app.platform.webcam

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.IBinder
import androidx.camera.core.Camera
import androidx.camera.core.CameraSelector
import androidx.camera.core.Preview
import androidx.camera.lifecycle.ProcessCameraProvider
import androidx.core.app.NotificationCompat
import androidx.core.app.ServiceCompat
import androidx.core.content.ContextCompat
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleOwner
import androidx.lifecycle.LifecycleRegistry
import dev.macdroid.app.R
import dev.macdroid.app.graph
import dev.macdroid.core.mirror.MirrorFrame
import dev.macdroid.core.protocol.CameraLens
import dev.macdroid.core.protocol.Message
import dev.macdroid.core.protocol.WebcamStateBody
import java.util.concurrent.Executors
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch

/**
 * Foreground camera service streaming the phone's CameraX output as low-latency H.264
 * to Mac for virtual webcam / video conferencing input.
 */
class WebcamService : Service(), LifecycleOwner {
    private val lifecycleRegistry = LifecycleRegistry(this)
    override val lifecycle: Lifecycle get() = lifecycleRegistry

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    private val cameraExecutor = Executors.newSingleThreadExecutor()
    private var encoder: WebcamEncoder? = null
    private var drainJob: Job? = null
    private var boundCamera: Camera? = null
    private var activeLens: CameraLens = CameraLens.Back
    private var torchEnabled = false
    private var streamWidth = 1280
    private var streamHeight = 720
    private var streamFps = 30

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        lifecycleRegistry.currentState = Lifecycle.State.CREATED
        ensureChannel()
        ServiceCompat.startForeground(
            this,
            NOTIFICATION_ID,
            buildNotification(),
            ServiceInfo.FOREGROUND_SERVICE_TYPE_CAMERA,
        )
        lifecycleRegistry.currentState = Lifecycle.State.STARTED
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            ACTION_STOP -> {
                stopWebcamStream()
                stopSelf()
                return START_NOT_STICKY
            }
            ACTION_CONFIG -> {
                val lensName = intent.getStringExtra(EXTRA_LENS)
                val newLens = if (lensName == "front") CameraLens.Front else if (lensName == "back") CameraLens.Back else null
                if (newLens != null && newLens != activeLens) {
                    activeLens = newLens
                    bindCameraPipeline()
                }
                if (intent.hasExtra(EXTRA_TORCH)) {
                    torchEnabled = intent.getBooleanExtra(EXTRA_TORCH, false)
                    boundCamera?.cameraControl?.enableTorch(torchEnabled)
                }
            }
            else -> {
                activeLens = if (intent?.getStringExtra(EXTRA_LENS) == "front") CameraLens.Front else CameraLens.Back
                streamWidth = intent?.getIntExtra(EXTRA_WIDTH, 1280) ?: 1280
                streamHeight = intent?.getIntExtra(EXTRA_HEIGHT, 720) ?: 720
                streamFps = intent?.getIntExtra(EXTRA_FPS, 30) ?: 30
                startWebcamStream()
            }
        }
        return START_NOT_STICKY
    }

    private fun startWebcamStream() {
        stopWebcamStream()
        val enc = WebcamEncoder(streamWidth, streamHeight, streamFps) { bytes, isConfig, isKey, ptsMicros ->
            // Framed identically to MirrorFrame so Mac Relay WebcamReceiver ingests H.264 units uniformly.
            MirrorFrame.encode(
                type = if (isConfig) MirrorFrame.TYPE_CONFIG else MirrorFrame.TYPE_VIDEO,
                keyFrame = isKey,
                captureMicros = ptsMicros,
                payload = bytes,
            )
        }
        runCatching { enc.start() }.onFailure { err ->
            graph.connectionManager.send(
                Message.WebcamState(WebcamStateBody(active = false, error = err.message ?: "Camera encoder unavailable")),
            )
            stopSelf()
            return
        }
        encoder = enc
        drainJob = scope.launch(Dispatchers.Default) {
            while (isActive) {
                enc.drainOnce()
            }
        }
        bindCameraPipeline()
        graph.connectionManager.send(
            Message.WebcamState(
                WebcamStateBody(
                    active = true,
                    lens = activeLens,
                    width = streamWidth,
                    height = streamHeight,
                    fps = streamFps,
                ),
            ),
        )
    }

    private fun bindCameraPipeline() {
        val surface = encoder?.inputSurface ?: return
        val providerFuture = ProcessCameraProvider.getInstance(this)
        providerFuture.addListener({
            val provider = runCatching { providerFuture.get() }.getOrNull() ?: return@addListener
            val selector = if (activeLens == CameraLens.Front) {
                CameraSelector.DEFAULT_FRONT_CAMERA
            } else {
                CameraSelector.DEFAULT_BACK_CAMERA
            }
            val preview = Preview.Builder().build().apply {
                setSurfaceProvider(cameraExecutor) { request ->
                    request.provideSurface(surface, cameraExecutor) {}
                }
            }
            runCatching {
                provider.unbindAll()
                boundCamera = provider.bindToLifecycle(this, selector, preview)
                boundCamera?.cameraControl?.enableTorch(torchEnabled)
            }.onFailure { err ->
                graph.connectionManager.send(
                    Message.WebcamState(WebcamStateBody(active = false, error = err.message ?: "CameraX bind failed")),
                )
            }
        }, ContextCompat.getMainExecutor(this))
    }

    private fun stopWebcamStream() {
        drainJob?.cancel()
        drainJob = null
        encoder?.stop()
        encoder = null
        boundCamera = null
        graph.connectionManager.send(Message.WebcamState(WebcamStateBody(active = false, lens = activeLens)))
    }

    override fun onDestroy() {
        lifecycleRegistry.currentState = Lifecycle.State.DESTROYED
        stopWebcamStream()
        scope.cancel()
        cameraExecutor.shutdown()
        super.onDestroy()
    }

    private fun ensureChannel() {
        val nm = getSystemService(NotificationManager::class.java)
        nm.createNotificationChannel(
            NotificationChannel(CHANNEL_ID, "Relay Webcam", NotificationManager.IMPORTANCE_LOW),
        )
    }

    private fun buildNotification(): Notification {
        val stopIntent = PendingIntent.getService(
            this,
            0,
            Intent(this, WebcamService::class.java).setAction(ACTION_STOP),
            PendingIntent.FLAG_IMMUTABLE,
        )
        return NotificationCompat.Builder(this, CHANNEL_ID)
            .setSmallIcon(R.drawable.ic_stat_macdroid)
            .setContentTitle("Phone camera active for Mac")
            .setContentText("Streaming $streamWidth×$streamHeight (${activeLens.name.lowercase()} lens)")
            .addAction(0, "Stop", stopIntent)
            .setOngoing(true)
            .build()
    }

    companion object {
        private const val CHANNEL_ID = "relay_webcam"
        private const val NOTIFICATION_ID = 4102
        const val ACTION_START = "dev.macdroid.app.webcam.START"
        const val ACTION_STOP = "dev.macdroid.app.webcam.STOP"
        const val ACTION_CONFIG = "dev.macdroid.app.webcam.CONFIG"
        const val EXTRA_LENS = "lens"
        const val EXTRA_WIDTH = "width"
        const val EXTRA_HEIGHT = "height"
        const val EXTRA_FPS = "fps"
        const val EXTRA_TORCH = "torch"

        fun start(context: Context, lens: CameraLens?, width: Int, height: Int, fps: Int) {
            val intent = Intent(context, WebcamService::class.java)
                .setAction(ACTION_START)
                .putExtra(EXTRA_LENS, if (lens == CameraLens.Front) "front" else "back")
                .putExtra(EXTRA_WIDTH, width)
                .putExtra(EXTRA_HEIGHT, height)
                .putExtra(EXTRA_FPS, fps)
            ContextCompat.startForegroundService(context, intent)
        }

        fun configure(context: Context, lens: CameraLens?, torch: Boolean?) {
            val intent = Intent(context, WebcamService::class.java).setAction(ACTION_CONFIG)
            if (lens != null) intent.putExtra(EXTRA_LENS, if (lens == CameraLens.Front) "front" else "back")
            if (torch != null) intent.putExtra(EXTRA_TORCH, torch)
            context.startService(intent)
        }

        fun stop(context: Context) {
            context.startService(Intent(context, WebcamService::class.java).setAction(ACTION_STOP))
        }
    }
}
