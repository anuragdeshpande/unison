package dev.macdroid.app.platform.calls

import android.Manifest
import android.app.Notification
import android.app.PendingIntent
import android.app.Person
import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.drawable.Drawable
import android.net.Uri
import android.os.Build
import android.provider.ContactsContract
import android.service.notification.StatusBarNotification
import dev.macdroid.app.platform.Permissions
import dev.macdroid.core.calls.CallAvatarData
import dev.macdroid.core.calls.CallLabels
import dev.macdroid.core.calls.CallNotification
import dev.macdroid.core.calls.CallNumbers
import dev.macdroid.core.calls.CallType
import dev.macdroid.core.protocol.CallActionKind
import java.io.ByteArrayOutputStream
import java.security.MessageDigest
import java.util.Base64
import kotlin.math.max
import kotlin.math.roundToInt

/** Reads a phone app's call notification (Plan 10 spec §2.1). Null for anything else. */
object CallReader {
    private const val MAX_AVATAR_DIMENSION = 192

    fun read(sbn: StatusBarNotification, context: Context? = null): CallNotification? {
        val n = sbn.notification
        val type = callType(n) ?: return null
        val person = person(n)
        val name = person?.name?.toString()?.takeIf { it.isNotBlank() }
            ?: n.extras.getCharSequence(Notification.EXTRA_TITLE)?.toString()?.takeIf { it.isNotBlank() }
        val number = CallNumbers.fromUri(person?.uri)
        val actions = CallActionKind.entries.filter { intent(n, it) != null }.toSet()
        val avatar = context?.let { extractAvatar(it, sbn, n, person, name, number) }
        val appName = context?.let { resolveAppName(it, sbn.packageName) }
        return CallNotification(sbn.key, type, name, number, actions, avatar, appName)
    }

    private fun resolveAppName(context: Context, packageName: String): String? = runCatching {
        val pm = context.packageManager
        pm.getApplicationLabel(pm.getApplicationInfo(packageName, 0)).toString().takeIf { it.isNotBlank() }
    }.getOrNull()

    private fun extractAvatar(
        context: Context,
        sbn: StatusBarNotification,
        notification: Notification,
        person: Person?,
        name: String?,
        number: String?,
    ): CallAvatarData? {
        val pkgContext = runCatching { context.createPackageContext(sbn.packageName, 0) }.getOrNull()
        val bitmap = loadHighResContactPhoto(context, person?.uri, number, name)
            ?: loadIconBitmap(person?.icon, context, pkgContext)
            ?: loadIconBitmap(notification.getLargeIcon(), context, pkgContext)
            ?: loadLegacyLargeIconBitmap(notification)
            ?: return null
        return encodeAvatar(bitmap)
    }

    private fun loadHighResContactPhoto(
        context: Context,
        personUri: String?,
        number: String?,
        name: String?,
    ): Bitmap? {
        if (!Permissions.granted(context, Manifest.permission.READ_CONTACTS)) {
            return null
        }
        val cr = context.contentResolver

        // 1. Direct contact / lookup URI from Person (common in Google Phone CallStyle notifications)
        if (!personUri.isNullOrBlank() && personUri.startsWith("content://com.android.contacts/")) {
            val fromUri = runCatching {
                val parsed = Uri.parse(personUri)
                val contactUri = ContactsContract.Contacts.lookupContact(cr, parsed) ?: parsed
                ContactsContract.Contacts.openContactPhotoInputStream(cr, contactUri, true)?.use {
                    BitmapFactory.decodeStream(it)
                }
            }.getOrNull()
            if (fromUri != null) return fromUri
        }

        // 2. Phone number lookup
        if (!number.isNullOrBlank()) {
            val fromNumber = runCatching {
                val lookupUri = Uri.withAppendedPath(
                    ContactsContract.PhoneLookup.CONTENT_FILTER_URI,
                    Uri.encode(number),
                )
                val contactId = cr.query(
                    lookupUri,
                    arrayOf(ContactsContract.PhoneLookup._ID),
                    null,
                    null,
                    null,
                )?.use { cursor ->
                    if (cursor.moveToFirst()) cursor.getLong(0) else null
                } ?: return@runCatching null

                val contactUri = Uri.withAppendedPath(ContactsContract.Contacts.CONTENT_URI, contactId.toString())
                ContactsContract.Contacts.openContactPhotoInputStream(cr, contactUri, true)?.use {
                    BitmapFactory.decodeStream(it)
                }
            }.getOrNull()
            if (fromNumber != null) return fromNumber
        }

        // 3. Display name lookup fallback (when dialer omits tel: URI and only supplies contact name)
        if (!name.isNullOrBlank()) {
            val fromName = runCatching {
                val contactId = cr.query(
                    ContactsContract.Contacts.CONTENT_URI,
                    arrayOf(ContactsContract.Contacts._ID),
                    "${ContactsContract.Contacts.DISPLAY_NAME_PRIMARY} = ?",
                    arrayOf(name),
                    null,
                )?.use { cursor ->
                    if (cursor.moveToFirst()) cursor.getLong(0) else null
                } ?: return@runCatching null

                val contactUri = Uri.withAppendedPath(ContactsContract.Contacts.CONTENT_URI, contactId.toString())
                ContactsContract.Contacts.openContactPhotoInputStream(cr, contactUri, true)?.use {
                    BitmapFactory.decodeStream(it)
                }
            }.getOrNull()
            if (fromName != null) return fromName
        }

        return null
    }

    private fun loadIconBitmap(
        icon: android.graphics.drawable.Icon?,
        context: Context,
        pkgContext: Context?,
    ): Bitmap? {
        icon ?: return null
        val drawable = runCatching { icon.loadDrawable(context) }.getOrNull()
            ?: pkgContext?.let { runCatching { icon.loadDrawable(it) }.getOrNull() }
        return loadDrawableBitmap(drawable)
    }

    @Suppress("DEPRECATION")
    private fun loadLegacyLargeIconBitmap(notification: Notification): Bitmap? = runCatching {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            notification.extras.getParcelable(Notification.EXTRA_LARGE_ICON, Bitmap::class.java)
                ?: notification.extras.getParcelable(Notification.EXTRA_LARGE_ICON_BIG, Bitmap::class.java)
        } else {
            (notification.extras.getParcelable(Notification.EXTRA_LARGE_ICON) as? Bitmap)
                ?: (notification.extras.getParcelable(Notification.EXTRA_LARGE_ICON_BIG) as? Bitmap)
        }
    }.getOrNull()

    private fun loadDrawableBitmap(drawable: Drawable?): Bitmap? {
        drawable ?: return null
        return runCatching {
            val rawW = drawable.intrinsicWidth.takeIf { it > 0 } ?: MAX_AVATAR_DIMENSION
            val rawH = drawable.intrinsicHeight.takeIf { it > 0 } ?: MAX_AVATAR_DIMENSION
            val scale = minOf(1f, MAX_AVATAR_DIMENSION.toFloat() / max(rawW, rawH).toFloat())
            val w = max(1, (rawW * scale).roundToInt())
            val h = max(1, (rawH * scale).roundToInt())
            val bitmap = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
            val canvas = Canvas(bitmap)
            drawable.setBounds(0, 0, w, h)
            drawable.draw(canvas)
            bitmap
        }.getOrNull()
    }

    private fun encodeAvatar(source: Bitmap): CallAvatarData? = runCatching {
        val maxDim = max(source.width, source.height)
        val scaled = if (maxDim > MAX_AVATAR_DIMENSION) {
            val ratio = MAX_AVATAR_DIMENSION.toFloat() / maxDim.toFloat()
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
        CallAvatarData(hash = hash, png = Base64.getEncoder().encodeToString(png))
    }.getOrNull()

    /** The notification's own intent for [kind]: the call-style extra, else a button with that label. */
    fun intent(n: Notification, kind: CallActionKind): PendingIntent? {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            val key = when (kind) {
                CallActionKind.Answer -> Notification.EXTRA_ANSWER_INTENT
                CallActionKind.Decline -> Notification.EXTRA_DECLINE_INTENT
                CallActionKind.HangUp -> Notification.EXTRA_HANG_UP_INTENT
            }
            pendingIntent(n, key)?.let { return it }
        }
        return n.actions?.firstOrNull { CallLabels.kindOf(it.title?.toString()) == kind }?.actionIntent
    }

    private fun callType(n: Notification): CallType? {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            when (n.extras.getInt(Notification.EXTRA_CALL_TYPE, 0)) {
                Notification.CallStyle.CALL_TYPE_INCOMING -> return CallType.Incoming
                Notification.CallStyle.CALL_TYPE_ONGOING -> return CallType.Ongoing
                Notification.CallStyle.CALL_TYPE_SCREENING -> return CallType.Screening
            }
        }
        if (n.category != Notification.CATEGORY_CALL) return null
        val ongoing = (n.flags and (Notification.FLAG_ONGOING_EVENT or Notification.FLAG_FOREGROUND_SERVICE)) != 0
        return CallLabels.legacyType(ongoing, n.actions.orEmpty().map { it.title?.toString() })
    }

    @Suppress("DEPRECATION")
    private fun person(n: Notification): Person? = when {
        Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU -> n.extras.getParcelable(Notification.EXTRA_CALL_PERSON, Person::class.java)
        Build.VERSION.SDK_INT >= Build.VERSION_CODES.S -> n.extras.getParcelable(Notification.EXTRA_CALL_PERSON)
        else -> null
    }

    @Suppress("DEPRECATION")
    private fun pendingIntent(n: Notification, key: String): PendingIntent? =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) n.extras.getParcelable(key, PendingIntent::class.java)
        else n.extras.getParcelable(key)
}
