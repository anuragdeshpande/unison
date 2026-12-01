package dev.macdroid.app.ui.camera

import android.Manifest
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.compose.setContent
import androidx.activity.result.contract.ActivityResultContracts
import androidx.camera.core.CameraSelector
import androidx.camera.core.ImageCapture
import androidx.camera.core.ImageCaptureException
import androidx.camera.core.Preview
import androidx.camera.lifecycle.ProcessCameraProvider
import androidx.camera.view.PreviewView
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.layout.size
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.CameraAlt
import androidx.compose.material.icons.rounded.Cameraswitch
import androidx.compose.material.icons.rounded.Check
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.Refresh
import androidx.compose.material3.Button
import androidx.compose.material3.FilledIconButton
import androidx.compose.material3.FilledTonalIconButton
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.core.content.ContextCompat
import androidx.lifecycle.compose.LocalLifecycleOwner
import dev.macdroid.app.graph
import dev.macdroid.app.ui.theme.MacDroidTheme
import dev.macdroid.core.protocol.CameraCaptureState
import dev.macdroid.core.protocol.CameraCaptureStatusBody
import dev.macdroid.core.protocol.CameraLens
import dev.macdroid.core.protocol.Message
import dev.macdroid.core.protocol.TransferPurpose
import dev.macdroid.core.transfer.OutgoingFile
import java.io.File
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

/**
 * Full-screen Material 3 Compose CameraX capture flow opened by Mac Finder's
 * "Capture Photo from Phone with Relay" Quick Action.
 */
class RemoteCaptureActivity : ComponentActivity() {
    private var requestId: String = ""
    private var destinationHint: String = "Mac"
    private var finishedOutcomeSent = false

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        requestId = intent.getStringExtra(EXTRA_REQUEST_ID).orEmpty()
        destinationHint = intent.getStringExtra(EXTRA_DEST_HINT) ?: "Mac"
        val initialLens = if (intent.getStringExtra(EXTRA_LENS) == "front") CameraLens.Front else CameraLens.Back

        sendCaptureStatus(CameraCaptureState.Capturing, message = "Camera open on phone")

        setContent {
            MacDroidTheme {
                RemoteCaptureScreen(
                    destinationHint = destinationHint,
                    initialLens = initialLens,
                    onCaptured = { file -> uploadCapturedPhoto(file) },
                    onCancel = { cancelAndFinish() },
                )
            }
        }
    }

    override fun onDestroy() {
        if (!finishedOutcomeSent && requestId.isNotEmpty() && isFinishing) {
            sendCaptureStatus(CameraCaptureState.Cancelled, message = "Capture closed")
        }
        super.onDestroy()
    }

    private fun uploadCapturedPhoto(file: File) {
        finishedOutcomeSent = true
        sendCaptureStatus(CameraCaptureState.Uploading, transferId = requestId, message = "Sending ${file.name}…")
        graph.transferEngine.enqueueWithId(
            id = requestId,
            file = OutgoingFile(
                source = file.absolutePath,
                name = file.name,
                size = file.length(),
                mime = "image/jpeg",
            ),
            purpose = TransferPurpose.CameraCapture,
        )
        finish()
    }

    private fun cancelAndFinish() {
        finishedOutcomeSent = true
        sendCaptureStatus(CameraCaptureState.Cancelled, message = "Cancelled on phone")
        finish()
    }

    private fun sendCaptureStatus(state: CameraCaptureState, transferId: String? = null, message: String? = null) {
        if (requestId.isEmpty()) return
        graph.connectionManager.send(
            Message.CameraCaptureStatus(
                CameraCaptureStatusBody(
                    requestId = requestId,
                    state = state,
                    transferId = transferId,
                    message = message,
                ),
            ),
        )
    }

    companion object {
        const val EXTRA_REQUEST_ID = "request_id"
        const val EXTRA_DEST_HINT = "dest_hint"
        const val EXTRA_LENS = "lens"

        fun createIntent(context: Context, requestId: String, destinationHint: String, lens: CameraLens?): Intent =
            Intent(context, RemoteCaptureActivity::class.java)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
                .putExtra(EXTRA_REQUEST_ID, requestId)
                .putExtra(EXTRA_DEST_HINT, destinationHint)
                .putExtra(EXTRA_LENS, if (lens == CameraLens.Front) "front" else "back")
    }
}

@Composable
private fun RemoteCaptureScreen(
    destinationHint: String,
    initialLens: CameraLens,
    onCaptured: (File) -> Unit,
    onCancel: () -> Unit,
) {
    val context = LocalContext.current
    val lifecycleOwner = LocalLifecycleOwner.current
    var hasCamera by remember {
        mutableStateOf(
            ContextCompat.checkSelfPermission(context, Manifest.permission.CAMERA) == PackageManager.PERMISSION_GRANTED,
        )
    }
    val askCamera = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { granted ->
        hasCamera = granted
    }

    var lens by remember { mutableStateOf(initialLens) }
    var pendingFile by remember { mutableStateOf<File?>(null) }
    var imageCapture by remember { mutableStateOf<ImageCapture?>(null) }
    var captureError by remember { mutableStateOf<String?>(null) }

    Surface(Modifier.fillMaxSize(), color = MaterialTheme.colorScheme.background) {
        Column(Modifier.fillMaxSize().safeDrawingPadding().padding(16.dp)) {
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween, verticalAlignment = Alignment.CenterVertically) {
                Column {
                    Text("Capture for Mac", style = MaterialTheme.typography.titleLarge)
                    Text("Saving to \"$destinationHint\"", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                }
                FilledTonalIconButton(onClick = onCancel) {
                    Icon(Icons.Rounded.Close, contentDescription = "Cancel")
                }
            }
            Spacer(Modifier.height(12.dp))

            if (!hasCamera) {
                Box(Modifier.weight(1f).fillMaxWidth(), contentAlignment = Alignment.Center) {
                    Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(12.dp)) {
                        Text("Camera permission is needed to snap a photo for Finder.")
                        Button(onClick = { askCamera.launch(Manifest.permission.CAMERA) }) {
                            Text("Allow Camera")
                        }
                    }
                }
            } else if (pendingFile != null) {
                val file = pendingFile!!
                Box(Modifier.weight(1f).fillMaxWidth(), contentAlignment = Alignment.Center) {
                    Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(8.dp)) {
                        Icon(Icons.Rounded.Check, contentDescription = null, modifier = Modifier.size(56.dp), tint = MaterialTheme.colorScheme.primary)
                        Text("Captured ${file.name}", style = MaterialTheme.typography.titleMedium)
                        Text("${file.length() / 1024} KB · Ready to send to Mac", color = MaterialTheme.colorScheme.onSurfaceVariant)
                    }
                }
                Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                    OutlinedButton(onClick = { file.delete(); pendingFile = null }, modifier = Modifier.weight(1f)) {
                        Icon(Icons.Rounded.Refresh, contentDescription = null)
                        Text(" Retake")
                    }
                    Button(onClick = { onCaptured(file) }, modifier = Modifier.weight(1f)) {
                        Icon(Icons.Rounded.Check, contentDescription = null)
                        Text(" Send to Mac")
                    }
                }
            } else {
                val previewView = remember { PreviewView(context) }
                DisposableEffect(lens, hasCamera) {
                    val providerFuture = ProcessCameraProvider.getInstance(context)
                    providerFuture.addListener({
                        val provider = runCatching { providerFuture.get() }.getOrNull() ?: return@addListener
                        val preview = Preview.Builder().build().apply { surfaceProvider = previewView.surfaceProvider }
                        val cap = ImageCapture.Builder().setCaptureMode(ImageCapture.CAPTURE_MODE_MINIMIZE_LATENCY).build()
                        val selector = if (lens == CameraLens.Front) CameraSelector.DEFAULT_FRONT_CAMERA else CameraSelector.DEFAULT_BACK_CAMERA
                        runCatching {
                            provider.unbindAll()
                            provider.bindToLifecycle(lifecycleOwner, selector, preview, cap)
                            imageCapture = cap
                        }.onFailure { captureError = it.localizedMessage }
                    }, ContextCompat.getMainExecutor(context))
                    onDispose {}
                }

                Box(Modifier.weight(1f).fillMaxWidth()) {
                    AndroidView(factory = { previewView }, modifier = Modifier.fillMaxSize())
                }
                captureError?.let {
                    Text(it, color = MaterialTheme.colorScheme.error, style = MaterialTheme.typography.bodySmall)
                }
                Spacer(Modifier.height(12.dp))
                Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceEvenly, verticalAlignment = Alignment.CenterVertically) {
                    FilledTonalIconButton(onClick = { lens = if (lens == CameraLens.Back) CameraLens.Front else CameraLens.Back }) {
                        Icon(Icons.Rounded.Cameraswitch, contentDescription = "Switch Camera")
                    }
                    FilledIconButton(
                        onClick = {
                            val cap = imageCapture ?: return@FilledIconButton
                            val stamp = SimpleDateFormat("yyyyMMdd_HHmmss", Locale.US).format(Date())
                            val outFile = File(context.cacheDir, "Relay_Photo_$stamp.jpg")
                            val options = ImageCapture.OutputFileOptions.Builder(outFile).build()
                            cap.takePicture(
                                options,
                                ContextCompat.getMainExecutor(context),
                                object : ImageCapture.OnImageSavedCallback {
                                    override fun onImageSaved(outputFileResults: ImageCapture.OutputFileResults) {
                                        pendingFile = outFile
                                    }
                                    override fun onError(exception: ImageCaptureException) {
                                        captureError = exception.message
                                    }
                                },
                            )
                        },
                        modifier = Modifier.size(64.dp),
                    ) {
                        Icon(Icons.Rounded.CameraAlt, contentDescription = "Take Photo", modifier = Modifier.size(30.dp))
                    }
                }
            }
        }
    }
}
