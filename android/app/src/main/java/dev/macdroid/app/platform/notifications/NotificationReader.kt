package dev.macdroid.app.platform.notifications

import android.app.Notification
import android.app.NotificationManager
import android.content.Context
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.drawable.Drawable
import android.graphics.drawable.Icon
import android.os.Build
import android.service.notification.NotificationListenerService
import android.service.notification.StatusBarNotification
import androidx.core.app.NotificationCompat
import dev.macdroid.core.notifications.AppIcon
import dev.macdroid.core.notifications.PhoneNotification
import dev.macdroid.core.protocol.NotificationButton
import java.io.ByteArrayOutputStream
import java.security.MessageDigest
import java.util.Base64
import kotlin.math.max
import kotlin.math.roundToInt

/** Reads a StatusBarNotification into the pure [PhoneNotification] the forwarder understands (spec §3.1, §8.5). */
object NotificationReader {
    private const val MAX_SENDER_AVATAR_DIM = 128

    fun read(context: Context, sbn: StatusBarNotification, ranking: NotificationListenerService.Ranking?): PhoneNotification {
        val n = sbn.notification
        val extras = n.extras
        val messagingStyle = NotificationCompat.MessagingStyle.extractMessagingStyleFromNotification(n)
        val messages = messagingStyle?.messages
        val (title, text) = NotificationText.pick(
            extras.getCharSequence(Notification.EXTRA_CONVERSATION_TITLE),
            extras.getCharSequence(Notification.EXTRA_TITLE),
            messages?.lastOrNull()?.text,
            extras.getCharSequence(Notification.EXTRA_BIG_TEXT),
            extras.getCharSequence(Notification.EXTRA_TEXT),
        )
        val buttons = n.actions.orEmpty().withIndex()
            .filter { (_, action) -> action.remoteInputs.isNullOrEmpty() && !action.title.isNullOrBlank() }
            .map { (index, action) -> NotificationButton(index, action.title.toString()) }
        val importance = ranking?.importance ?: NotificationManager.IMPORTANCE_UNSPECIFIED
        val senderIcon = extractSenderIcon(context, sbn, n, messages?.lastOrNull()?.person?.icon)
        return PhoneNotification(
            key = sbn.key,
            packageName = sbn.packageName,
            appName = appName(context, sbn.packageName),
            title = title,
            text = text,
            postedAt = sbn.postTime,
            actions = buttons,
            canReply = replyAction(n) != null,
            ongoing = (n.flags and (Notification.FLAG_ONGOING_EVENT or Notification.FLAG_FOREGROUND_SERVICE)) != 0,
            groupSummary = (n.flags and Notification.FLAG_GROUP_SUMMARY) != 0,
            minImportance = importance != NotificationManager.IMPORTANCE_UNSPECIFIED && importance <= NotificationManager.IMPORTANCE_MIN,
            senderIcon = senderIcon,
        )
    }

    private fun extractSenderIcon(
        context: Context,
        sbn: StatusBarNotification,
        notification: Notification,
        compatPersonIcon: androidx.core.graphics.drawable.IconCompat?,
    ): AppIcon? {
        val pkgContext = runCatching { context.createPackageContext(sbn.packageName, 0) }.getOrNull()
        val bitmap = loadCompatIcon(compatPersonIcon, context, pkgContext)
            ?: loadPlatformIcon(notification.getLargeIcon(), context, pkgContext)
            ?: loadLegacyLargeIcon(notification)
            ?: return null
        return encodeAvatar(bitmap)
    }

    private fun loadCompatIcon(
        icon: androidx.core.graphics.drawable.IconCompat?,
        context: Context,
        pkgContext: Context?,
    ): Bitmap? {
        icon ?: return null
        val drawable = runCatching { icon.loadDrawable(context) }.getOrNull()
            ?: pkgContext?.let { runCatching { icon.loadDrawable(it) }.getOrNull() }
        return loadDrawableBitmap(drawable)
    }

    private fun loadPlatformIcon(icon: Icon?, context: Context, pkgContext: Context?): Bitmap? {
        icon ?: return null
        val drawable = runCatching { icon.loadDrawable(context) }.getOrNull()
            ?: pkgContext?.let { runCatching { icon.loadDrawable(it) }.getOrNull() }
        return loadDrawableBitmap(drawable)
    }

    @Suppress("DEPRECATION")
    private fun loadLegacyLargeIcon(notification: Notification): Bitmap? = runCatching {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            notification.extras.getParcelable(Notification.EXTRA_LARGE_ICON, Bitmap::class.java)
        } else {
            notification.extras.getParcelable(Notification.EXTRA_LARGE_ICON) as? Bitmap
        }
    }.getOrNull()

    private fun loadDrawableBitmap(drawable: Drawable?): Bitmap? {
        drawable ?: return null
        return runCatching {
            val rawW = drawable.intrinsicWidth.takeIf { it > 0 } ?: MAX_SENDER_AVATAR_DIM
            val rawH = drawable.intrinsicHeight.takeIf { it > 0 } ?: MAX_SENDER_AVATAR_DIM
            val scale = minOf(1f, MAX_SENDER_AVATAR_DIM.toFloat() / max(rawW, rawH).toFloat())
            val w = max(1, (rawW * scale).roundToInt())
            val h = max(1, (rawH * scale).roundToInt())
            val bitmap = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
            val canvas = Canvas(bitmap)
            drawable.setBounds(0, 0, w, h)
            drawable.draw(canvas)
            bitmap
        }.getOrNull()
    }

    private fun encodeAvatar(source: Bitmap): AppIcon? = runCatching {
        val maxDim = max(source.width, source.height)
        val scaled = if (maxDim > MAX_SENDER_AVATAR_DIM) {
            val ratio = MAX_SENDER_AVATAR_DIM.toFloat() / maxDim.toFloat()
            val w = max(1, (source.width * ratio).roundToInt())
            val h = max(1, (source.height * ratio).roundToInt())
            Bitmap.createScaledBitmap(source, w, h, true).also {
                if (it !== source) source.recycle()
            }
        } else {
            source
        }
        val png = ByteArrayOutputStream().use { out ->
            scaled.compress(Bitmap.CompressFormat.PNG, 100, out)
            out.toByteArray()
        }
        scaled.recycle()
        if (png.isEmpty()) return null
        val hash = MessageDigest.getInstance("SHA-256").digest(png).take(8).joinToString("") { "%02x".format(it) }
        AppIcon(hash, Base64.getEncoder().encodeToString(png))
    }.getOrNull()

    /** The action with a free-form reply box, if any. */
    fun replyAction(n: Notification): Notification.Action? =
        n.actions?.firstOrNull { action -> action.remoteInputs?.any { it.allowFreeFormInput } == true }

    private fun appName(context: Context, packageName: String): String = runCatching {
        val pm = context.packageManager
        pm.getApplicationLabel(pm.getApplicationInfo(packageName, 0)).toString()
    }.getOrDefault(packageName)
}
