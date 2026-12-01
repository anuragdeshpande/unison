package dev.macdroid.app.platform.wallpaper

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.media.projection.MediaProjectionConfig
import android.media.projection.MediaProjectionManager
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.view.View
import android.view.WindowManager
import android.widget.Toast
import androidx.activity.ComponentActivity
import androidx.activity.result.contract.ActivityResultContracts
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.WindowInsetsControllerCompat

/**
 * Transparent wallpaper-showing fullscreen window that reveals the active live wallpaper
 * cleanly (without launcher icons, widgets, or status chrome) either for:
 * 1) Single-frame MediaProjection capture triggered from Android Settings, OR
 * 2) Direct ADB `screencap -p` synchronization when launched with `adb_capture=true`.
 */
class WallpaperCaptureActivity : ComponentActivity() {
    private val mainHandler = Handler(Looper.getMainLooper())

    private val captureLauncher = registerForActivityResult(ActivityResultContracts.StartActivityForResult()) { result ->
        if (result.resultCode == Activity.RESULT_OK && result.data != null) {
            WallpaperCaptureService.startSingleShot(
                context = this,
                resultCode = result.resultCode,
                data = result.data!!,
            )
            // Delay finishing slightly so the transparent wallpaper-only window remains topmost for the single-frame snapshot.
            mainHandler.postDelayed({
                if (!isFinishing) finish()
            }, 650L)
        } else {
            Toast.makeText(this, "Live wallpaper capture cancelled", Toast.LENGTH_SHORT).show()
            finish()
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        if (intent.getBooleanExtra(EXTRA_DISMISS, false)) {
            finish()
            return
        }
        WindowCompat.setDecorFitsSystemWindows(window, false)
        window.addFlags(WindowManager.LayoutParams.FLAG_SHOW_WALLPAPER)
        setContentView(View(this))
        hideSystemChrome()

        val adbMode = intent.getBooleanExtra(EXTRA_ADB_CAPTURE, false)
        if (adbMode) {
            mainHandler.postDelayed({ if (!isFinishing) finish() }, 2500L)
        } else {
            val manager = getSystemService(MediaProjectionManager::class.java)
            val consentIntent = if (Build.VERSION.SDK_INT >= 34) {
                manager.createScreenCaptureIntent(MediaProjectionConfig.createConfigForDefaultDisplay())
            } else {
                manager.createScreenCaptureIntent()
            }
            mainHandler.postDelayed({
                if (!isFinishing) captureLauncher.launch(consentIntent)
            }, 120L)
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        if (intent.getBooleanExtra(EXTRA_DISMISS, false)) {
            finish()
        }
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (hasFocus) hideSystemChrome()
    }

    override fun onDestroy() {
        mainHandler.removeCallbacksAndMessages(null)
        super.onDestroy()
    }

    private fun hideSystemChrome() {
        WindowInsetsControllerCompat(window, window.decorView).apply {
            systemBarsBehavior = WindowInsetsControllerCompat.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
            hide(WindowInsetsCompat.Type.systemBars())
        }
    }

    companion object {
        const val EXTRA_ADB_CAPTURE = "adb_capture"
        const val EXTRA_DISMISS = "dismiss"

        fun launch(context: Context) {
            context.startActivity(
                Intent(context, WallpaperCaptureActivity::class.java)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
            )
        }
    }
}
