package dev.macdroid.app.platform.sftp

import android.content.Context
import android.os.Environment
import dev.macdroid.core.sftp.SftpAccessScope
import dev.macdroid.core.sftp.SftpConfig
import java.io.File
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow

/** Stores user preferences for Relay's toggleable scoped SFTP server. */
class SftpPrefs(private val context: Context) {
    private val prefs = context.getSharedPreferences("relay_sftp", Context.MODE_PRIVATE)
    private val _config = MutableStateFlow(load())
    val config: StateFlow<SftpConfig> = _config.asStateFlow()

    private fun load(): SftpConfig = SftpConfig(
        enabled = prefs.getBoolean("enabled", false),
        scope = SftpAccessScope.fromId(prefs.getString("scope", null)),
        customRootPath = prefs.getString("custom_root_path", null),
        readOnly = prefs.getBoolean("read_only", false),
        port = prefs.getInt("port", 2222),
        username = prefs.getString("username", "relay") ?: "relay",
    )

    fun update(transform: (SftpConfig) -> SftpConfig) {
        val next = transform(_config.value)
        prefs.edit()
            .putBoolean("enabled", next.enabled)
            .putString("scope", next.scope.id)
            .putString("custom_root_path", next.customRootPath)
            .putBoolean("read_only", next.readOnly)
            .putInt("port", next.port)
            .putString("username", next.username)
            .apply()
        _config.value = next
    }

    fun resolveRootDirectory(cfg: SftpConfig = _config.value): File {
        val dir = when (cfg.scope) {
            SftpAccessScope.RelayFolder -> {
                val base = Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS)
                File(base, "Relay")
            }
            SftpAccessScope.Downloads -> {
                Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS)
            }
            SftpAccessScope.CustomFolder -> {
                cfg.customRootPath?.let { File(it) } ?: context.filesDir
            }
        }
        if (!dir.exists()) dir.mkdirs()
        return dir
    }
}
