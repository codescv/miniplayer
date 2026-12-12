package com.miniplayer.app.ui

import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.ClipData
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.SharedPreferences
import android.content.pm.PackageManager
import android.content.pm.ResolveInfo
import android.net.Uri
import android.os.Build
import android.provider.OpenableColumns
import androidx.core.content.FileProvider
import com.miniplayer.app.core.feedback.AgentFeedbackPayload
import com.miniplayer.app.core.feedback.FeedbackEmailTargetResolver
import com.miniplayer.app.core.feedback.FeedbackPreferenceStore
import com.miniplayer.app.core.feedback.FeedbackSendIntentSpec
import com.miniplayer.app.core.feedback.ResolvedEmailActivity
import com.miniplayer.app.core.i18n.AppStrings
import java.io.File
import java.io.IOException

class SharedPreferencesFeedbackStore(
    private val prefs: SharedPreferences,
) : FeedbackPreferenceStore {
    override fun getString(key: String, defaultValue: String): String =
        prefs.getString(key, defaultValue) ?: defaultValue

    override fun putString(key: String, value: String) {
        prefs.edit().putString(key, value).apply()
    }
}

data class StagedFeedbackAttachment(
    val file: File,
    val contentUri: Uri,
    val displayName: String,
    val mimeType: String,
)

object AgentFeedbackLauncher {
    private const val MAX_ATTACHMENT_BYTES = 20L * 1024L * 1024L
    private const val STALE_ATTACHMENT_AGE_MS = 24L * 60L * 60L * 1000L

    fun stageAttachmentFromUri(
        context: Context,
        sourceUri: Uri,
    ): StagedFeedbackAttachment {
        val appContext = context.applicationContext ?: context
        val cr = appContext.contentResolver
        val rawMime = cr.getType(sourceUri)?.trim()?.takeIf { it.startsWith("image/", ignoreCase = true) }
            ?: "image/jpeg"
        val queriedName = runCatching {
            cr.query(sourceUri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { cursor ->
                if (cursor.moveToFirst()) {
                    val idx = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                    if (idx >= 0) cursor.getString(idx) else null
                } else {
                    null
                }
            }
        }.getOrNull()?.trim()?.takeIf { it.isNotEmpty() }

        val fallbackExt = when {
            rawMime.contains("png", ignoreCase = true) -> ".png"
            rawMime.contains("webp", ignoreCase = true) -> ".webp"
            rawMime.contains("gif", ignoreCase = true) -> ".gif"
            else -> ".jpg"
        }
        val baseDisplayName = queriedName ?: "screenshot$fallbackExt"
        val safeName = baseDisplayName
            .replace(Regex("[^0-9A-Za-z._-]"), "_")
            .trim('_')
            .ifEmpty { "screenshot$fallbackExt" }

        val feedbackDir = File(appContext.cacheDir, "feedback").apply { mkdirs() }
        purgeStaleAttachments(feedbackDir)

        val strings = AppStrings.current()
        val destFile = File(feedbackDir, "fb_${System.currentTimeMillis()}_$safeName")
        val inputStream = cr.openInputStream(sourceUri)
            ?: throw IOException(strings.feedbackCannotReadImage)

        var totalBytes = 0L
        var copiedOk = false
        try {
            inputStream.use { ins ->
                destFile.outputStream().use { out ->
                    val buf = ByteArray(32 * 1024)
                    while (true) {
                        val n = ins.read(buf)
                        if (n < 0) break
                        if (n == 0) continue
                        totalBytes += n
                        if (totalBytes > MAX_ATTACHMENT_BYTES) {
                            throw IOException(strings.feedbackImageTooLarge)
                        }
                        out.write(buf, 0, n)
                    }
                    out.flush()
                }
            }
            if (totalBytes <= 0L) {
                throw IOException(strings.feedbackImageEmpty)
            }
            copiedOk = true
        } finally {
            if (!copiedOk) {
                runCatching { destFile.delete() }
            }
        }

        val authority = "${appContext.packageName}.fileprovider"
        val contentUri = FileProvider.getUriForFile(appContext, authority, destFile)
        return StagedFeedbackAttachment(
            file = destFile,
            contentUri = contentUri,
            displayName = baseDisplayName,
            mimeType = rawMime,
        )
    }

    /**
     * Stages a UTF-8 `.txt` diagnostic log in `cacheDir/feedback/` without disturbing sibling
     * staged files (such as a user-picked screenshot); purges only stale files >24h old.
     */
    fun stageDiagnosticLog(
        context: Context,
        fileName: String,
        content: String,
    ): StagedFeedbackAttachment {
        val appContext = context.applicationContext ?: context
        val safeName = fileName
            .replace(Regex("[^0-9A-Za-z._-]"), "_")
            .trim('_')
            .ifEmpty { "miniplayer-android-diag.txt" }
        val feedbackDir = File(appContext.cacheDir, "feedback").apply { mkdirs() }
        purgeStaleAttachments(feedbackDir)

        val destFile = File(feedbackDir, safeName)
        destFile.writeText(content, Charsets.UTF_8)

        val authority = "${appContext.packageName}.fileprovider"
        val contentUri = FileProvider.getUriForFile(appContext, authority, destFile)
        return StagedFeedbackAttachment(
            file = destFile,
            contentUri = contentUri,
            displayName = safeName,
            mimeType = FeedbackEmailTargetResolver.TEXT_PLAIN_MIME,
        )
    }

    /** Convenience single-attachment overload. */
    fun launchFeedbackEmail(
        context: Context,
        payload: AgentFeedbackPayload,
        attachment: StagedFeedbackAttachment? = null,
    ): Boolean = launchFeedbackEmail(
        context = context,
        payload = payload,
        attachments = listOfNotNull(attachment),
    )

    fun launchFeedbackEmail(
        context: Context,
        payload: AgentFeedbackPayload,
        attachments: List<StagedFeedbackAttachment>,
    ): Boolean {
        val needNewTask = context !is Activity
        val pm = context.packageManager
        val mailtoProbes = listOf(
            Intent(Intent.ACTION_SENDTO, Uri.parse(payload.mailtoUri)),
            Intent(Intent.ACTION_SENDTO, Uri.parse("mailto:")),
        )
        val defaultMailto = mailtoProbes.firstNotNullOfOrNull { probe ->
            runCatching { pm.resolveDefaultActivity(probe) }.getOrNull()
        }
        val mailtoActivities = mailtoProbes
            .flatMap { probe ->
                pm.queryActivitiesSafe(probe, PackageManager.MATCH_DEFAULT_ONLY) +
                    pm.queryActivitiesSafe(probe, 0)
            }
            .distinct()

        if (attachments.isEmpty()) {
            fun buildSendTo(pkg: String?): Intent = Intent(Intent.ACTION_SENDTO).apply {
                data = Uri.parse(payload.mailtoUri)
                if (pkg != null) setPackage(pkg)
                putExtra(Intent.EXTRA_EMAIL, arrayOf(payload.recipientEmail))
                putExtra(Intent.EXTRA_SUBJECT, payload.subject)
                putExtra(Intent.EXTRA_TEXT, payload.body)
                if (needNewTask) addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            if (context.tryStart(buildSendTo(null))) return true
            val emailPackages = FeedbackEmailTargetResolver.orderEmailPackages(
                defaultMailto = defaultMailto,
                mailtoActivities = mailtoActivities,
                includeGmailIfInstalled = false,
            )
            for (pkg in emailPackages) {
                if (context.tryStart(buildSendTo(pkg))) return true
            }

            val fallbackSend = Intent(Intent.ACTION_SEND).apply {
                type = FeedbackEmailTargetResolver.RFC822_MIME
                putExtra(Intent.EXTRA_EMAIL, arrayOf(payload.recipientEmail))
                putExtra(Intent.EXTRA_SUBJECT, payload.subject)
                putExtra(Intent.EXTRA_TEXT, payload.body)
            }
            val chooser = Intent.createChooser(fallbackSend, AppStrings.current().feedbackEntryTitle).apply {
                if (needNewTask) addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            return context.tryStart(chooser)
        }

        val uris = attachments.map { it.contentUri }
        val mimes = attachments.map { it.mimeType }
        val targets = FeedbackEmailTargetResolver.resolveComposeTargets(
            defaultMailto = defaultMailto,
            mailtoActivities = mailtoActivities,
            attachmentMimes = mimes,
        ) { pkg, action, mime ->
            val probe = Intent(action).apply {
                type = mime
                setPackage(pkg)
            }
            pm.queryActivitiesSafe(probe, PackageManager.MATCH_DEFAULT_ONLY)
                .ifEmpty { pm.queryActivitiesSafe(probe, 0) }
        }

        for (target in targets) {
            val spec = FeedbackEmailTargetResolver.buildAttachmentSendSpec(
                payload = payload,
                target = target,
                attachmentUris = uris.map { it.toString() },
            )
            uris.forEach { uri ->
                runCatching {
                    context.grantUriPermission(
                        target.packageName,
                        uri,
                        Intent.FLAG_GRANT_READ_URI_PERMISSION,
                    )
                }
            }
            val intent = spec.toIntent(uris).apply {
                if (needNewTask) addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            if (context.tryStart(intent)) return true
        }

        // Fallback chooser when no resolved email package supports the action/MIME.
        val isMultiple = uris.size >= 2
        val fallbackSend = Intent(if (isMultiple) Intent.ACTION_SEND_MULTIPLE else Intent.ACTION_SEND).apply {
            type = if (isMultiple) {
                FeedbackEmailTargetResolver.commonMimeType(mimes)
            } else {
                mimes.first().ifBlank { FeedbackEmailTargetResolver.WILDCARD_MIME }
            }
            putExtra(Intent.EXTRA_EMAIL, arrayOf(payload.recipientEmail))
            putExtra(Intent.EXTRA_SUBJECT, payload.subject)
            putExtra(Intent.EXTRA_TEXT, payload.body)
            if (isMultiple) {
                putParcelableArrayListExtra(Intent.EXTRA_STREAM, ArrayList(uris))
                clipData = buildClipData(FeedbackEmailTargetResolver.CLIP_LABEL_MULTIPLE, uris)
            } else {
                putExtra(Intent.EXTRA_STREAM, uris.first())
                clipData = ClipData.newRawUri(FeedbackEmailTargetResolver.CLIP_LABEL, uris.first())
            }
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        }
        val chooser = Intent.createChooser(fallbackSend, AppStrings.current().feedbackEntryTitle).apply {
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            if (needNewTask) addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        }
        return context.tryStart(chooser)
    }

    private fun FeedbackSendIntentSpec.toIntent(streamUris: List<Uri>): Intent {
        val spec = this
        val intent = Intent(spec.action)
        val explicitClass = spec.className
        if (explicitClass != null) {
            intent.component = ComponentName(spec.packageName, explicitClass)
        } else {
            intent.setPackage(spec.packageName)
        }
        intent.type = spec.mimeType
        intent.putExtra(Intent.EXTRA_EMAIL, spec.recipients.toTypedArray())
        intent.putExtra(Intent.EXTRA_SUBJECT, spec.subject)
        intent.putExtra(Intent.EXTRA_TEXT, spec.text)
        if (streamUris.size >= 2) {
            intent.putParcelableArrayListExtra(Intent.EXTRA_STREAM, ArrayList(streamUris))
            intent.clipData = buildClipData(spec.clipLabel, streamUris)
        } else if (streamUris.size == 1) {
            intent.putExtra(Intent.EXTRA_STREAM, streamUris.first())
            intent.clipData = ClipData.newRawUri(spec.clipLabel, streamUris.first())
        }
        if (spec.grantReadUriPermission) intent.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        // spec.hasSelector is always false by contract: never set `selector` on typed SEND/SEND_MULTIPLE.
        return intent
    }

    private fun buildClipData(label: String, uris: List<Uri>): ClipData {
        val clip = ClipData.newRawUri(label, uris.first())
        for (i in 1 until uris.size) {
            clip.addItem(ClipData.Item(uris[i]))
        }
        return clip
    }

    private fun Context.tryStart(intent: Intent): Boolean =
        try {
            startActivity(intent)
            true
        } catch (_: ActivityNotFoundException) {
            false
        } catch (_: SecurityException) {
            false
        }

    private fun PackageManager.resolveDefaultActivity(intent: Intent): ResolvedEmailActivity? {
        val info = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            resolveActivity(
                intent,
                PackageManager.ResolveInfoFlags.of(PackageManager.MATCH_DEFAULT_ONLY.toLong()),
            )
        } else {
            @Suppress("DEPRECATION")
            resolveActivity(intent, PackageManager.MATCH_DEFAULT_ONLY)
        }
        return info?.toResolvedEmailActivity()
    }

    private fun PackageManager.queryActivitiesSafe(intent: Intent, flags: Int): List<ResolvedEmailActivity> =
        runCatching {
            val infos = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                queryIntentActivities(intent, PackageManager.ResolveInfoFlags.of(flags.toLong()))
            } else {
                @Suppress("DEPRECATION")
                queryIntentActivities(intent, flags)
            }
            infos.mapNotNull { it.toResolvedEmailActivity() }
        }.getOrDefault(emptyList())

    private fun ResolveInfo.toResolvedEmailActivity(): ResolvedEmailActivity? {
        val ai = activityInfo ?: return null
        val pkg = ai.packageName ?: return null
        val name = ai.name ?: return null
        return ResolvedEmailActivity(packageName = pkg, activityName = name)
    }

    private fun purgeStaleAttachments(feedbackDir: File) {
        val now = System.currentTimeMillis()
        feedbackDir.listFiles()?.forEach { f ->
            if (f.isFile && now - f.lastModified() > STALE_ATTACHMENT_AGE_MS) {
                runCatching { f.delete() }
            }
        }
    }
}
