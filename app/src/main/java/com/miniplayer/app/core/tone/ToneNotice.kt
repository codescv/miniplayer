package com.miniplayer.app.core.tone

/**
 * Typed domain notices emitted by [GuitarRigController] so Wave 1 core remains completely
 * decoupled from Wave 2 `AppStrings.kt`. UI layers translate these into localized banners/toasts.
 */
sealed class ToneNotice {
    data object MicPermissionDenied : ToneNotice()
    data object MicFgsStartBlocked : ToneNotice()
    data object FileTooLarge : ToneNotice()
    data object UnsupportedToneFile : ToneNotice()
    data object UnsupportedSchema : ToneNotice()
    data class PresetSaved(val name: String) : ToneNotice()
    data class PresetReverted(val name: String) : ToneNotice()
    data class PresetsImported(val count: Int) : ToneNotice()
    data class ArrangementsImported(val count: Int) : ToneNotice()
    data class PackLoaded(val title: String, val count: Int) : ToneNotice()
    data class UsbHotInputAutoTrimApplied(val trimDb: Int) : ToneNotice()
    data class DirectUsbActive(val deviceName: String, val bitDepth: Int, val sampleRateHz: Int) : ToneNotice()
    data class DirectUsbFallback(val reason: String) : ToneNotice()
    data object DirectUsbPermissionDenied : ToneNotice()
    data class RawError(val message: String) : ToneNotice()
}
