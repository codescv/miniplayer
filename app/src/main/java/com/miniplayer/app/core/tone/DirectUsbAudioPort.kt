package com.miniplayer.app.core.tone

import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.hardware.usb.UsbConstants
import android.hardware.usb.UsbDevice
import android.hardware.usb.UsbDeviceConnection
import android.hardware.usb.UsbInterface
import android.hardware.usb.UsbManager
import android.os.Build
import androidx.core.content.ContextCompat
import java.util.Locale
import java.util.concurrent.atomic.AtomicBoolean

/** Metadata for a USB Audio Class device visible to Android [UsbManager]. */
data class DirectUsbDeviceInfo(
    val deviceId: Int,
    val deviceName: String,
    val productName: String,
    val vendorId: Int,
    val productId: Int,
    val hasPermission: Boolean,
    val audioInterfaceCount: Int,
) {
    val vidPidHex: String
        get() = String.format(Locale.US, "%04x:%04x", vendorId, productId)
}

/** Active claimed USB audio handle owned by Kotlin while native C++ drives `fd`. */
interface DirectUsbConnectionHandle : AutoCloseable {
    val fd: Int
    val rawDescriptors: ByteArray
    val device: DirectUsbDeviceInfo
    val claimedInterfacesSummary: String
}

/** Result of attempting to open & claim a USB Audio device for Tier-0 Direct USB I/O. */
sealed class DirectUsbOpenResult {
    data class Opened(val handle: DirectUsbConnectionHandle) : DirectUsbOpenResult()
    data class PermissionRequired(val device: DirectUsbDeviceInfo) : DirectUsbOpenResult()
    data class Unavailable(
        val reason: String,
        val device: DirectUsbDeviceInfo? = null,
        val detachedKernel: Boolean = false,
    ) : DirectUsbOpenResult()
}

/** Testable abstraction over Android [UsbManager] for Tier-0 Direct USB Audio. */
interface DirectUsbAudioPort {
    fun findAudioDevice(preferredNameHint: String? = null): DirectUsbDeviceInfo?
    fun openForDirectAudio(preferredNameHint: String? = null): DirectUsbOpenResult
    fun requestPermission(deviceId: Int, onResult: (granted: Boolean) -> Unit)
    fun startDetachMonitoring(onDetached: (deviceId: Int) -> Unit)
    fun stopDetachMonitoring()
}

object NoOpDirectUsbAudioPort : DirectUsbAudioPort {
    override fun findAudioDevice(preferredNameHint: String?): DirectUsbDeviceInfo? = null
    override fun openForDirectAudio(preferredNameHint: String?): DirectUsbOpenResult =
        DirectUsbOpenResult.Unavailable("USB host unavailable")
    override fun requestPermission(deviceId: Int, onResult: (Boolean) -> Unit) = onResult(false)
    override fun startDetachMonitoring(onDetached: (Int) -> Unit) = Unit
    override fun stopDetachMonitoring() = Unit
}

/**
 * Production Android [UsbManager] host for experimental Tier-0 Direct USB Audio.
 *
 * Uses Android's official non-root USB Host API (`UsbManager.requestPermission` +
 * `UsbManager.openDevice` + `UsbDeviceConnection.claimInterface(intf, true)`) to detach
 * `snd-usb-audio` and hand `fileDescriptor` + `rawDescriptors` to C++ `DirectUsbAudioEngine`.
 * On [DirectUsbConnectionHandle.close], releases interfaces and issues best-effort
 * `USBDEVFS_CONNECT` so Linux re-attaches `snd-usb-audio` immediately without replugging.
 */
class AndroidDirectUsbAudioHost(
    context: Context,
) : DirectUsbAudioPort {
    private val appContext = context.applicationContext
    private val usbManager: UsbManager? =
        runCatching { appContext.getSystemService(Context.USB_SERVICE) as? UsbManager }.getOrNull()

    private val permAction: String = "${appContext.packageName}.ACTION_DIRECT_USB_AUDIO_PERMISSION"
    private val receiverLock = Any()
    private var permReceiver: BroadcastReceiver? = null
    private var detachReceiver: BroadcastReceiver? = null

    override fun findAudioDevice(preferredNameHint: String?): DirectUsbDeviceInfo? {
        val mgr = usbManager ?: return null
        val dev = selectUsbAudioDevice(mgr, preferredNameHint) ?: return null
        return toDeviceInfo(mgr, dev)
    }

    override fun openForDirectAudio(preferredNameHint: String?): DirectUsbOpenResult {
        val mgr = usbManager ?: return DirectUsbOpenResult.Unavailable("UsbManager unavailable")
        val dev = selectUsbAudioDevice(mgr, preferredNameHint)
            ?: return DirectUsbOpenResult.Unavailable("No USB Audio Class device found via UsbManager")
        val info = toDeviceInfo(mgr, dev)
        if (!info.hasPermission) {
            return DirectUsbOpenResult.PermissionRequired(info)
        }

        val conn = runCatching { mgr.openDevice(dev) }.getOrNull()
            ?: return DirectUsbOpenResult.Unavailable("UsbManager.openDevice returned null (${info.vidPidHex})", info)
        val fd = conn.fileDescriptor
        val rawDesc = runCatching { conn.rawDescriptors }.getOrNull()
        if (fd < 0 || rawDesc == null || rawDesc.size < 18) {
            runCatching { conn.close() }
            return DirectUsbOpenResult.Unavailable(
                "Invalid USB fd ($fd) or empty rawDescriptors (${rawDesc?.size ?: 0}B)",
                info,
            )
        }

        // Pre-validate UAC1 full-duplex compatibility BEFORE calling claimInterface(force=true),
        // so UAC2 or output-only DACs never detach `snd-usb-audio` unnecessarily.
        if (NativeAmpBridge.isAvailable) {
            val probe = runCatching {
                NativeAmpBridge.nativeProbeUsbAudioDescriptors(rawDesc, 48_000)
            }.getOrDefault("")
            val unsupportedMarker = " -> unsupported: "
            val markerIdx = probe.indexOf(unsupportedMarker)
            if (markerIdx >= 0) {
                val reason = probe.substring(markerIdx + unsupportedMarker.length).trim()
                runCatching { conn.close() }
                return DirectUsbOpenResult.Unavailable(
                    reason = reason.ifEmpty { "Unsupported USB audio descriptor" },
                    device = info,
                    detachedKernel = false,
                )
            }
        }

        // Deduplicate USB Audio Class interfaces by interface number (id), prioritizing AudioControl
        // and AudioStreaming interfaces so `claimInterface(..., force = true)` detaches snd-usb-audio.
        val audioInterfaces = collectUniqueAudioInterfaces(dev)
        if (audioInterfaces.isEmpty()) {
            runCatching { conn.close() }
            return DirectUsbOpenResult.Unavailable("No USB_CLASS_AUDIO interfaces on ${info.vidPidHex}", info)
        }

        val claimed = ArrayList<UsbInterface>(audioInterfaces.size)
        val summaryParts = ArrayList<String>(audioInterfaces.size)
        var streamingClaimFailed: String? = null
        for (intf in audioInterfaces) {
            val ok = runCatching { conn.claimInterface(intf, true) }.getOrDefault(false)
            summaryParts.add("if${intf.id}(sc=${intf.interfaceSubclass}):${if (ok) "ok" else "fail"}")
            if (ok) {
                claimed.add(intf)
            } else if (intf.interfaceSubclass == USB_SUBCLASS_AUDIO_STREAMING) {
                streamingClaimFailed = "claimInterface failed on AudioStreaming if${intf.id}"
            }
        }

        if (streamingClaimFailed != null) {
            val didDetach = claimed.isNotEmpty()
            releaseAndClose(conn, fd, claimed)
            return DirectUsbOpenResult.Unavailable(
                reason = "$streamingClaimFailed [${summaryParts.joinToString(",")}]",
                device = info,
                detachedKernel = didDetach,
            )
        }

        val handle = object : DirectUsbConnectionHandle {
            private val closed = AtomicBoolean(false)
            override val fd: Int = fd
            override val rawDescriptors: ByteArray = rawDesc
            override val device: DirectUsbDeviceInfo = info
            override val claimedInterfacesSummary: String = summaryParts.joinToString(",")

            override fun close() {
                if (!closed.compareAndSet(false, true)) return
                releaseAndClose(conn, fd, claimed)
            }
        }
        return DirectUsbOpenResult.Opened(handle)
    }

    override fun requestPermission(deviceId: Int, onResult: (granted: Boolean) -> Unit) {
        val mgr = usbManager
        if (mgr == null) {
            onResult(false)
            return
        }
        val dev = mgr.deviceList.values.firstOrNull { it.deviceId == deviceId }
        if (dev == null) {
            onResult(false)
            return
        }
        if (mgr.hasPermission(dev)) {
            onResult(true)
            return
        }

        synchronized(receiverLock) {
            permReceiver?.let { old ->
                runCatching { appContext.unregisterReceiver(old) }
                permReceiver = null
            }
            val receiver = object : BroadcastReceiver() {
                override fun onReceive(context: Context?, intent: Intent?) {
                    if (intent?.action != permAction) return
                    val extraDev: UsbDevice? = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                        intent.getParcelableExtra(UsbManager.EXTRA_DEVICE, UsbDevice::class.java)
                    } else {
                        @Suppress("DEPRECATION")
                        intent.getParcelableExtra(UsbManager.EXTRA_DEVICE)
                    }
                    if (extraDev != null && extraDev.deviceId != deviceId) return
                    val granted = intent.getBooleanExtra(UsbManager.EXTRA_PERMISSION_GRANTED, false)
                    synchronized(receiverLock) {
                        if (permReceiver === this) {
                            runCatching { appContext.unregisterReceiver(this) }
                            permReceiver = null
                        }
                    }
                    onResult(granted || runCatching { mgr.hasPermission(dev) }.getOrDefault(false))
                }
            }
            permReceiver = receiver
            ContextCompat.registerReceiver(
                appContext,
                receiver,
                IntentFilter(permAction),
                ContextCompat.RECEIVER_NOT_EXPORTED,
            )
        }

        // Android 14+ requires FLAG_MUTABLE PendingIntents passed to UsbManager.requestPermission
        // to use an explicit Intent (with package set) so the system can safely populate extras.
        val intent = Intent(permAction).setPackage(appContext.packageName)
        val flags = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            PendingIntent.FLAG_MUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
        } else {
            PendingIntent.FLAG_UPDATE_CURRENT
        }
        val pi = PendingIntent.getBroadcast(appContext, deviceId and 0x7FFF, intent, flags)
        runCatching { mgr.requestPermission(dev, pi) }.onFailure {
            synchronized(receiverLock) {
                permReceiver?.let { old ->
                    runCatching { appContext.unregisterReceiver(old) }
                    permReceiver = null
                }
            }
            onResult(false)
        }
    }

    override fun startDetachMonitoring(onDetached: (deviceId: Int) -> Unit) {
        synchronized(receiverLock) {
            stopDetachMonitoringLocked()
            val receiver = object : BroadcastReceiver() {
                override fun onReceive(context: Context?, intent: Intent?) {
                    if (intent?.action != UsbManager.ACTION_USB_DEVICE_DETACHED) return
                    val dev: UsbDevice? = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                        intent.getParcelableExtra(UsbManager.EXTRA_DEVICE, UsbDevice::class.java)
                    } else {
                        @Suppress("DEPRECATION")
                        intent.getParcelableExtra(UsbManager.EXTRA_DEVICE)
                    }
                    onDetached(dev?.deviceId ?: -1)
                }
            }
            detachReceiver = receiver
            ContextCompat.registerReceiver(
                appContext,
                receiver,
                IntentFilter(UsbManager.ACTION_USB_DEVICE_DETACHED),
                ContextCompat.RECEIVER_EXPORTED,
            )
        }
    }

    override fun stopDetachMonitoring() {
        synchronized(receiverLock) {
            stopDetachMonitoringLocked()
        }
    }

    private fun stopDetachMonitoringLocked() {
        detachReceiver?.let { old ->
            runCatching { appContext.unregisterReceiver(old) }
            detachReceiver = null
        }
    }

    private fun releaseAndClose(
        conn: UsbDeviceConnection,
        fd: Int,
        claimed: List<UsbInterface>,
    ) {
        for (intf in claimed) {
            runCatching { conn.releaseInterface(intf) }
        }
        if (NativeAmpBridge.isAvailable && fd >= 0) {
            for (intf in claimed) {
                runCatching { NativeAmpBridge.nativeReconnectUsbKernelDriver(fd, intf.id) }
            }
        }
        runCatching { conn.close() }
    }

    private fun selectUsbAudioDevice(mgr: UsbManager, preferredNameHint: String?): UsbDevice? {
        val candidates = mgr.deviceList.values.filter { collectUniqueAudioInterfaces(it).isNotEmpty() }
        if (candidates.isEmpty()) return null
        val hint = preferredNameHint?.trim()?.lowercase(Locale.ROOT).orEmpty()
        if (hint.isNotEmpty()) {
            candidates.firstOrNull { dev ->
                val prod = dev.productName?.trim()?.lowercase(Locale.ROOT).orEmpty()
                prod.isNotEmpty() && (hint.contains(prod) || prod.contains(hint))
            }?.let { return it }
        }
        // Prefer full-duplex audio interfaces (>= 2 AudioStreaming interfaces: IN + OUT).
        return candidates.maxByOrNull { dev ->
            val intfs = collectUniqueAudioInterfaces(dev)
            val streamingCount = intfs.count { it.interfaceSubclass == USB_SUBCLASS_AUDIO_STREAMING }
            streamingCount * 10 + intfs.size
        }
    }

    private fun collectUniqueAudioInterfaces(dev: UsbDevice): List<UsbInterface> {
        val byId = LinkedHashMap<Int, UsbInterface>()
        for (i in 0 until dev.interfaceCount) {
            val intf = dev.getInterface(i)
            if (intf.interfaceClass == UsbConstants.USB_CLASS_AUDIO &&
                (intf.interfaceSubclass == USB_SUBCLASS_AUDIO_CONTROL ||
                    intf.interfaceSubclass == USB_SUBCLASS_AUDIO_STREAMING)
            ) {
                byId.putIfAbsent(intf.id, intf)
            }
        }
        return byId.values.toList()
    }

    private fun toDeviceInfo(mgr: UsbManager, dev: UsbDevice): DirectUsbDeviceInfo {
        val prod = dev.productName?.trim()?.takeIf { it.isNotEmpty() }
            ?: dev.manufacturerName?.trim()?.takeIf { it.isNotEmpty() }
            ?: "USB Audio (${String.format(Locale.US, "%04x:%04x", dev.vendorId, dev.productId)})"
        return DirectUsbDeviceInfo(
            deviceId = dev.deviceId,
            deviceName = dev.deviceName,
            productName = prod,
            vendorId = dev.vendorId,
            productId = dev.productId,
            hasPermission = runCatching { mgr.hasPermission(dev) }.getOrDefault(false),
            audioInterfaceCount = collectUniqueAudioInterfaces(dev).size,
        )
    }

    companion object {
        private const val USB_SUBCLASS_AUDIO_CONTROL = 1
        private const val USB_SUBCLASS_AUDIO_STREAMING = 2
    }
}
