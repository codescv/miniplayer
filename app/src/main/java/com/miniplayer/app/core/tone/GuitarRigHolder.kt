package com.miniplayer.app.core.tone

import android.content.Context
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob

/**
 * Process-scoped holder for [GuitarRigController] (Amendment A4).
 *
 * Lives for the duration of the app process so `MiniPlayerViewModel.onCleared()` NEVER tears down
 * an active USB live monitoring session or [GuitarAudioService]. ViewModels bind/unbind their
 * [GuitarPlaybackPort] across configuration changes and Activity recreations cleanly.
 */
object GuitarRigHolder {
    private val lock = Any()

    @Volatile
    private var controller: GuitarRigController? = null

    private val processScope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)

    fun getOrCreate(context: Context): GuitarRigController {
        controller?.let { return it }
        return synchronized(lock) {
            controller?.let { return it }
            val appContext = context.applicationContext
            val store = TonePresetStore(
                file = TonePresetStore.defaultStoreFile(appContext.filesDir),
                cacheRootDir = TonePresetStore.defaultCacheRootDir(appContext.filesDir),
            )
            val secrets = AndroidKeystoreSecretStore(appContext)
            val tone3000 = Tone3000Client(secrets = secrets)
            val engine = NativeAmpEnginePort(NativeAmpBridge())
            val routeMonitor = AndroidAudioRouteMonitor(appContext)
            val fgs = AndroidGuitarFgsController(appContext)
            val directUsb = AndroidDirectUsbAudioHost(appContext)
            val assetLoader: (String) -> ByteArray? = { relPath ->
                runCatching { appContext.assets.open(relPath).use { it.readBytes() } }.getOrNull()
            }
            GuitarRigController(
                context = appContext,
                store = store,
                tone3000 = tone3000,
                ampEngine = engine,
                routeMonitor = routeMonitor,
                scope = processScope,
                assetByteLoader = assetLoader,
                fgsController = fgs,
                directUsbPort = directUsb,
            ).also { created ->
                controller = created
            }
        }
    }

    fun getOrNull(): GuitarRigController? = controller

    fun bindPlayback(port: GuitarPlaybackPort) {
        controller?.bindPlaybackPort(port)
    }

    fun unbindPlayback(port: GuitarPlaybackPort? = null) {
        controller?.unbindPlaybackPort(port)
    }

    fun setAppInForeground(inForeground: Boolean) {
        controller?.setAppInForeground(inForeground)
    }

    internal fun onMicForegroundServiceFailed() {
        controller?.onMicForegroundServiceFailed()
    }
}
