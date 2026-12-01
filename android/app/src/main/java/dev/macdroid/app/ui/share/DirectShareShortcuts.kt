package dev.macdroid.app.ui.share

import android.content.Context
import android.content.Intent
import androidx.core.content.pm.ShortcutInfoCompat
import androidx.core.content.pm.ShortcutManagerCompat
import androidx.core.graphics.drawable.IconCompat
import dev.macdroid.app.R
import dev.macdroid.app.graph

object DirectShareShortcuts {
    private const val SHORTCUT_ID_MAC = "direct_share_paired_mac"
    private const val CATEGORY_SHARE_TARGET = "dev.macdroid.app.category.SHARE_TARGET"

    fun publish(context: Context) {
        val pairedName = runCatching { context.graph.pairingStore.paired.value?.name }.getOrNull()
        if (pairedName.isNullOrBlank()) {
            ShortcutManagerCompat.removeDynamicShortcuts(context, listOf(SHORTCUT_ID_MAC))
            return
        }
        val intent = Intent(context, ShareHubActivity::class.java).apply {
            action = Intent.ACTION_SEND
        }
        val shortcut = ShortcutInfoCompat.Builder(context, SHORTCUT_ID_MAC)
            .setShortLabel("Send to $pairedName")
            .setLongLabel("Archipelago · $pairedName")
            .setIcon(IconCompat.createWithResource(context, R.mipmap.ic_launcher))
            .setCategories(setOf(CATEGORY_SHARE_TARGET))
            .setIntent(intent)
            .setLongLived(true)
            .build()
        runCatching { ShortcutManagerCompat.pushDynamicShortcut(context, shortcut) }
    }
}
