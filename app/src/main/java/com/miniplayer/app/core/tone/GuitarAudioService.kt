package com.miniplayer.app.core.tone

import android.Manifest
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import androidx.core.app.NotificationCompat
import androidx.core.app.ServiceCompat
import androidx.core.content.ContextCompat
import com.miniplayer.app.MainActivity
import com.miniplayer.app.R
import com.miniplayer.app.core.diag.AppDiagLog
import com.miniplayer.app.core.i18n.AppLocaleHolder
import com.miniplayer.app.core.i18n.ResolvedLanguage

/** Port controlling the Android 14/15 microphone foreground service for live guitar audio. */
interface GuitarFgsPort {
    val isRunning: Boolean
    fun hasRecordAudioPermission(): Boolean
    fun startIfAllowed(): Boolean
    fun stop()
}

/**
 * Production controller for [GuitarAudioService].
 *
 * **Amendment A1 (Crash-safe FGS startup)**: Always starts [GuitarAudioService] via plain
 * `context.startService(...)` (NEVER `startForegroundService(...)`). Because [GuitarRigController]
 * only starts live input while the app is in the foreground, plain `startService(...)` is always
 * permitted AND avoids Android's fatal `ForegroundServiceDidNotStartInTimeException` crash if any
 * `onStartCommand` guard (`intent == null`, missing permission, or `SecurityException`) calls
 * `stopSelf()` before `startForeground()` succeeds. Stops via `context.stopService(...)`.
 */
class AndroidGuitarFgsController(
    context: Context,
) : GuitarFgsPort {
    private val appContext = context.applicationContext

    override val isRunning: Boolean
        get() = GuitarAudioService.isRunning

    override fun hasRecordAudioPermission(): Boolean = runCatching {
        ContextCompat.checkSelfPermission(appContext, Manifest.permission.RECORD_AUDIO) ==
            PackageManager.PERMISSION_GRANTED
    }.getOrDefault(false)

    override fun startIfAllowed(): Boolean {
        if (!hasRecordAudioPermission()) return false
        return runCatching {
            val intent = Intent(appContext, GuitarAudioService::class.java).apply {
                action = GuitarAudioService.ACTION_START
            }
            appContext.startService(intent) != null
        }.onFailure { err ->
            AppDiagLog.log(AppDiagLog.TAG_GUITAR, "startService(GuitarAudioService) failed: ${err.message}")
        }.getOrDefault(false)
    }

    override fun stop() {
        runCatching {
            appContext.stopService(Intent(appContext, GuitarAudioService::class.java))
        }
    }
}

/**
 * Dedicated Android 14/15 `foregroundServiceType="microphone"` service keeping USB / live guitar
 * input active during screen-off or background tab viewing. Completely separate from
 * `PlaybackService` (`mediaPlayback`) so casual music playback never needs `RECORD_AUDIO`.
 */
class GuitarAudioService : Service() {

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent == null || intent.action == ACTION_STOP) {
            isRunning = false
            stopSelf()
            return START_NOT_STICKY
        }

        val hasPermission = ContextCompat.checkSelfPermission(
            this,
            Manifest.permission.RECORD_AUDIO,
        ) == PackageManager.PERMISSION_GRANTED
        if (!hasPermission) {
            AppDiagLog.log(AppDiagLog.TAG_GUITAR, "GuitarAudioService aborted: missing RECORD_AUDIO")
            isRunning = false
            GuitarRigHolder.onMicForegroundServiceFailed()
            stopSelf()
            return START_NOT_STICKY
        }

        ensureNotificationChannel()
        val notification = buildNotification()

        try {
            val fgsType = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE
            } else {
                0
            }
            ServiceCompat.startForeground(this, NOTIFICATION_ID, notification, fgsType)
            isRunning = true
            AppDiagLog.log(AppDiagLog.TAG_GUITAR, "GuitarAudioService promoted to foreground")
        } catch (e: SecurityException) {
            AppDiagLog.log(AppDiagLog.TAG_GUITAR, "GuitarAudioService startForeground SecurityException: ${e.message}")
            isRunning = false
            GuitarRigHolder.onMicForegroundServiceFailed()
            stopSelf()
        } catch (e: IllegalStateException) {
            // Covers ForegroundServiceStartNotAllowedException on API 31+
            AppDiagLog.log(AppDiagLog.TAG_GUITAR, "GuitarAudioService startForeground blocked: ${e.message}")
            isRunning = false
            GuitarRigHolder.onMicForegroundServiceFailed()
            stopSelf()
        }
        return START_NOT_STICKY
    }

    override fun onDestroy() {
        isRunning = false
        super.onDestroy()
    }

    private fun ensureNotificationChannel() {
        val nm = getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager ?: return
        val lang = AppLocaleHolder.activeLanguage
        val name = when (lang) {
            ResolvedLanguage.ZH -> "吉他实时监听"
            ResolvedLanguage.EN -> "Live Guitar Monitor"
            ResolvedLanguage.JA -> "ギターリアルタイムモニター"
        }
        val desc = when (lang) {
            ResolvedLanguage.ZH -> "保持 USB 声卡吉他实时监听在锁屏或后台持续运行"
            ResolvedLanguage.EN -> "Keeps USB audio interface guitar monitoring active in the background"
            ResolvedLanguage.JA -> "USBオーディオインターフェースのギターモニターをバックグラウンドで維持します"
        }
        val channel = NotificationChannel(CHANNEL_ID, name, NotificationManager.IMPORTANCE_LOW).apply {
            description = desc
            setShowBadge(false)
        }
        nm.createNotificationChannel(channel)
    }

    private fun buildNotification(): Notification {
        val lang = AppLocaleHolder.activeLanguage
        val title = when (lang) {
            ResolvedLanguage.ZH -> "MiniPlayer 音色实时监听中"
            ResolvedLanguage.EN -> "MiniPlayer Amp Studio Live"
            ResolvedLanguage.JA -> "MiniPlayer アンプモニター稼働中"
        }
        val text = when (lang) {
            ResolvedLanguage.ZH -> "USB 吉他输入正在运行，点按返回音色室"
            ResolvedLanguage.EN -> "Live guitar monitoring active — tap to return to Amp Studio"
            ResolvedLanguage.JA -> "ギター入力が稼働中・タップしてスタジオへ戻る"
        }
        val openIntent = Intent(this, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
        }
        val pendingOpen = PendingIntent.getActivity(
            this,
            NOTIFICATION_ID,
            openIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        return NotificationCompat.Builder(this, CHANNEL_ID)
            .setContentTitle(title)
            .setContentText(text)
            .setSmallIcon(R.mipmap.ic_launcher)
            .setOngoing(true)
            .setSilent(true)
            .setCategory(NotificationCompat.CATEGORY_SERVICE)
            .setPriority(NotificationCompat.PRIORITY_LOW)
            .setContentIntent(pendingOpen)
            .build()
    }

    companion object {
        const val CHANNEL_ID = "miniplayer_guitar_live"
        const val NOTIFICATION_ID = 4102
        const val ACTION_START = "com.miniplayer.app.core.tone.ACTION_START_GUITAR_AUDIO"
        const val ACTION_STOP = "com.miniplayer.app.core.tone.ACTION_STOP_GUITAR_AUDIO"

        @Volatile
        var isRunning: Boolean = false
            internal set
    }
}
