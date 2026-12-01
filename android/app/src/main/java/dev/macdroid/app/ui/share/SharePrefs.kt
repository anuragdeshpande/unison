package dev.macdroid.app.ui.share

import android.content.Context
import dev.macdroid.core.share.ShareContentKind

/** Stores optional per-type "Remember my choice" actions for [ShareHubActivity]. */
class SharePrefs(context: Context) {
    private val prefs = context.getSharedPreferences("share_hub_prefs", Context.MODE_PRIVATE)

    fun defaultActionFor(kind: ShareContentKind): String? =
        prefs.getString("action_${kind.key}", null)?.takeIf { it.isNotBlank() }

    fun setDefaultAction(kind: ShareContentKind, action: String?) {
        prefs.edit().apply {
            if (action.isNullOrBlank()) remove("action_${kind.key}") else putString("action_${kind.key}", action)
        }.apply()
    }

    fun hasAnyDefaults(): Boolean =
        ShareContentKind.entries.any { defaultActionFor(it) != null }

    fun clearAll() {
        prefs.edit().clear().apply()
    }

    companion object {
        const val ACTION_OPEN_ON_MAC = "open_on_mac"
        const val ACTION_COPY_CLIPBOARD = "copy_clipboard"
        const val ACTION_SEND_TEXT_FILE = "send_text_file"
        const val ACTION_SEND_FILES = "send_files"
        const val ACTION_PREFIX_MAC_FOLDER = "mac_folder:"
    }
}
