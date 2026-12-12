package com.miniplayer.app

import android.app.Application
import android.os.Build
import com.miniplayer.app.core.CoreRegistry
import com.miniplayer.app.core.MiniPlayerCoreProvider
import com.miniplayer.app.core.diag.AppDiagLog
import com.miniplayer.app.core.diag.CrashLogRecorder

class MiniPlayerApplication : Application() {
    val core: MiniPlayerCoreProvider by lazy { CoreRegistry.get(this) }

    override fun onCreate() {
        super.onCreate()
        // Zero disk I/O until an actual uncaught exception occurs.
        CrashLogRecorder.install(filesDir = filesDir, ringBuffer = AppDiagLog.shared)
        AppDiagLog.log(
            AppDiagLog.TAG_APP,
            "launch version=${BuildConfig.VERSION_NAME} (${BuildConfig.VERSION_CODE}) sdk=${Build.VERSION.SDK_INT}",
        )
    }
}
