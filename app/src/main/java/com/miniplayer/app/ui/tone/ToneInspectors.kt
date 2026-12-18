package com.miniplayer.app.ui.tone

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Cable
import androidx.compose.material.icons.outlined.ChevronRight
import androidx.compose.material.icons.outlined.FolderOpen
import androidx.compose.material.icons.outlined.Info
import androidx.compose.material.icons.outlined.LibraryMusic
import androidx.compose.material.icons.outlined.Public
import androidx.compose.material.icons.outlined.Timer
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Switch
import androidx.compose.material3.SwitchDefaults
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.miniplayer.app.core.tone.DelaySubdivision
import com.miniplayer.app.core.tone.GuitarRigController
import com.miniplayer.app.core.tone.GuitarRigUiState
import com.miniplayer.app.core.tone.NativeNamModelInfo
import com.miniplayer.app.core.tone.ToneAssetDescriptor
import com.miniplayer.app.core.tone.ToneAssetKind
import com.miniplayer.app.core.tone.ToneDriveMode
import com.miniplayer.app.ui.LocalAppStrings
import com.miniplayer.app.ui.LocalResolvedLanguage
import com.miniplayer.app.ui.components.ToneAssetArtwork
import com.miniplayer.app.ui.theme.tnum
import java.util.Locale
import kotlin.math.abs
import kotlin.math.roundToInt

/** Interactive 6-block DSP signal chain matching MiniPlayer iOS v1.4.3. */
enum class ToneSignalBlock {
    GATE,
    DRIVE,
    NAM,
    CAB,
    EQ,
    SPACE,
}

@Composable
internal fun ToneFocusedInspectorCard(
    block: ToneSignalBlock,
    state: GuitarRigUiState,
    controller: GuitarRigController,
    onOpenIoSheet: () -> Unit,
    onOpenAssetPicker: (ToneAssetKind) -> Unit,
    onOpenTone3000: (ToneAssetKind) -> Unit,
    onImportLocalAsset: (ToneAssetKind) -> Unit,
    modifier: Modifier = Modifier,
) {
    Surface(
        shape = RoundedCornerShape(20.dp),
        color = MaterialTheme.colorScheme.surfaceContainerLow,
        border = BorderStroke(0.75.dp, MaterialTheme.colorScheme.outlineVariant.copy(alpha = 0.5f)),
        modifier = modifier.fillMaxWidth(),
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .padding(14.dp),
            verticalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            when (block) {
                ToneSignalBlock.GATE -> GateInspector(
                    state = state,
                    controller = controller,
                    onOpenIoSheet = onOpenIoSheet,
                )
                ToneSignalBlock.DRIVE -> DriveInspector(
                    state = state,
                    controller = controller,
                    onOpenAssetPicker = { onOpenAssetPicker(ToneAssetKind.PEDAL) },
                    onOpenTone3000 = { onOpenTone3000(ToneAssetKind.PEDAL) },
                    onImportLocalAsset = { onImportLocalAsset(ToneAssetKind.PEDAL) },
                )
                ToneSignalBlock.NAM -> NamAmpInspector(
                    state = state,
                    controller = controller,
                    onOpenAssetPicker = { onOpenAssetPicker(ToneAssetKind.AMP) },
                    onOpenTone3000 = { onOpenTone3000(ToneAssetKind.AMP) },
                    onImportLocalAsset = { onImportLocalAsset(ToneAssetKind.AMP) },
                )
                ToneSignalBlock.CAB -> CabIrInspector(
                    state = state,
                    controller = controller,
                    onOpenAssetPicker = { onOpenAssetPicker(ToneAssetKind.IR) },
                    onOpenTone3000 = { onOpenTone3000(ToneAssetKind.IR) },
                    onImportLocalAsset = { onImportLocalAsset(ToneAssetKind.IR) },
                )
                ToneSignalBlock.EQ -> EqCompInspector(
                    state = state,
                    controller = controller,
                )
                ToneSignalBlock.SPACE -> SpaceInspector(
                    state = state,
                    controller = controller,
                )
            }
        }
    }
}

@Composable
private fun GateInspector(
    state: GuitarRigUiState,
    controller: GuitarRigController,
    onOpenIoSheet: () -> Unit,
) {
    val s = LocalAppStrings.current
    val p = state.editingPreset

    ToneInspectorHeader(
        title = s.toneGateTitle,
        enabled = p.gateEnabled,
        onToggle = { controller.mutatePreset { it.copy(gateEnabled = !it.gateEnabled) } },
    )
    ToneParameterSlider(
        title = s.toneGateThreshold,
        valueText = String.format(Locale.US, "%.0f dB", p.gateThresholdDb),
        value = p.gateThresholdDb,
        valueRange = -80f..-20f,
        dimmed = !p.gateEnabled,
        onValueChange = { v -> controller.mutatePreset { it.copy(gateThresholdDb = v.roundToInt().toFloat()) } },
    )
    ToneParameterSlider(
        title = s.toneGateRelease,
        valueText = String.format(Locale.US, "%.0f ms", p.gateReleaseMs),
        value = p.gateReleaseMs,
        valueRange = 20f..300f,
        dimmed = !p.gateEnabled,
        onValueChange = { v ->
            val stepped = ((v / 5f).roundToInt() * 5).toFloat()
            controller.mutatePreset { it.copy(gateReleaseMs = stepped) }
        },
    )

    HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant.copy(alpha = 0.5f))

    Surface(
        shape = RoundedCornerShape(12.dp),
        color = MaterialTheme.colorScheme.surfaceContainerHigh,
        modifier = Modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(12.dp))
            .clickable(onClick = onOpenIoSheet),
    ) {
        Row(
            modifier = Modifier.padding(horizontal = 12.dp, vertical = 10.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            Icon(
                imageVector = Icons.Outlined.Cable,
                contentDescription = null,
                tint = ToneAccent.accentText(),
                modifier = Modifier.size(18.dp),
            )
            Column(modifier = Modifier.weight(1f)) {
                Text(
                    text = s.toneCalibrateLink,
                    style = MaterialTheme.typography.labelLarge,
                    fontWeight = FontWeight.Bold,
                )
                Text(
                    text = "${state.ioSettings.interfacePreset.displayName} · +${String.format(Locale.US, "%.1f", state.ioSettings.interfaceDbu)} dBu",
                    style = MaterialTheme.typography.labelSmall.tnum(),
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
            Icon(
                imageVector = Icons.Outlined.ChevronRight,
                contentDescription = null,
                tint = MaterialTheme.colorScheme.onSurfaceVariant,
                modifier = Modifier.size(18.dp),
            )
        }
    }
}

@Composable
private fun DriveInspector(
    state: GuitarRigUiState,
    controller: GuitarRigController,
    onOpenAssetPicker: () -> Unit,
    onOpenTone3000: () -> Unit,
    onImportLocalAsset: () -> Unit,
) {
    val s = LocalAppStrings.current
    val p = state.editingPreset
    val activePedal = controller.asset(p.pedalNamAssetId)

    ToneInspectorHeader(
        title = s.toneDriveTitle,
        enabled = p.driveEnabled,
        onToggle = { controller.mutatePreset { it.copy(driveEnabled = !it.driveEnabled) } },
    )

    // 5-way Drive mode selector: TS808 / BD-2 / RAT 2 / Boost / Pedal NAM
    Row(
        modifier = Modifier.fillMaxWidth(),
        horizontalArrangement = Arrangement.spacedBy(5.dp),
    ) {
        val modes = listOf(
            ToneDriveMode.BUILT_IN_TS808 to s.toneDriveModeTS808,
            ToneDriveMode.BUILT_IN_BD2 to s.toneDriveModeBD2,
            ToneDriveMode.BUILT_IN_RAT to s.toneDriveModeRAT,
            ToneDriveMode.BUILT_IN_CLEAN_BOOST to s.toneDriveModeCleanBoost,
            ToneDriveMode.PEDAL_NAM to s.toneDriveModePedalNam,
        )
        modes.forEach { (mode, label) ->
            val active = p.driveMode == mode
            Surface(
                shape = RoundedCornerShape(10.dp),
                color = if (active) ToneAccent.Coral else MaterialTheme.colorScheme.surfaceContainerHigh,
                modifier = Modifier
                    .weight(1f)
                    .height(34.dp)
                    .clip(RoundedCornerShape(10.dp))
                    .clickable {
                        controller.mutatePreset { cur ->
                            cur.copy(
                                driveMode = mode,
                                pedalNamAssetId = if (mode == ToneDriveMode.PEDAL_NAM && cur.pedalNamAssetId == null) {
                                    "builtin.pedal.ts9_mid"
                                } else {
                                    cur.pedalNamAssetId
                                },
                            )
                        }
                    },
            ) {
                Row(
                    modifier = Modifier.padding(horizontal = 4.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.Center,
                ) {
                    Text(
                        text = label,
                        fontSize = 10.5.sp,
                        fontWeight = FontWeight.Bold,
                        color = if (active) Color.White else MaterialTheme.colorScheme.onSurface,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                }
            }
        }
    }

    if (p.driveMode == ToneDriveMode.PEDAL_NAM) {
        AssetBannerCard(
            asset = activePedal,
            fallbackTitle = s.tonePickBuiltInPedal,
            info = state.activePedalInfo,
            isLoading = state.isLoadingAssets,
            pickLibraryLabel = s.tonePickBuiltInPedal,
            controller = controller,
            onOpenAssetPicker = onOpenAssetPicker,
            onOpenTone3000 = onOpenTone3000,
            onImportLocalAsset = onImportLocalAsset,
        )
        GearStageStrip(
            asset = activePedal,
            slot = ToneAssetKind.PEDAL,
            dimmed = !p.driveEnabled,
            controller = controller,
        )
        ToneParameterSlider(
            title = s.tonePedalNamInput,
            valueText = String.format(Locale.US, "%+.1f dB", p.pedalNamInputDb),
            value = p.pedalNamInputDb,
            valueRange = -12f..12f,
            dimmed = !p.driveEnabled,
            onValueChange = { v ->
                val stepped = (v * 2f).roundToInt() / 2f
                controller.mutatePreset { it.copy(pedalNamInputDb = stepped) }
            },
        )
        val tonePct = (p.pedalNamTone * 100f).roundToInt()
        val toneLabel = if (abs(p.pedalNamTone - 0.5f) < 0.015f) "50% · 0 dB" else "$tonePct%"
        ToneParameterSlider(
            title = s.tonePedalNamTone,
            valueText = toneLabel,
            value = p.pedalNamTone,
            valueRange = 0f..1f,
            dimmed = !p.driveEnabled,
            onValueChange = { v ->
                val snapped = if (abs(v - 0.5f) < 0.015f) 0.5f else v
                controller.mutatePreset { it.copy(pedalNamTone = snapped) }
            },
        )
        ToneParameterSlider(
            title = s.tonePedalNamMix,
            valueText = "${(p.pedalNamMix * 100f).roundToInt()}%",
            value = p.pedalNamMix,
            valueRange = 0f..1f,
            dimmed = !p.driveEnabled,
            onValueChange = { v ->
                val stepped = (v * 100f).roundToInt() / 100f
                controller.mutatePreset { it.copy(pedalNamMix = stepped) }
            },
        )
    } else {
        ToneParameterSlider(
            title = s.toneDriveAmount,
            valueText = "${(p.driveAmount * 100f).roundToInt()}%",
            value = p.driveAmount,
            valueRange = 0f..1f,
            dimmed = !p.driveEnabled,
            onValueChange = { v -> controller.mutatePreset { it.copy(driveAmount = v) } },
        )
        if (p.driveMode != ToneDriveMode.BUILT_IN_CLEAN_BOOST) {
            ToneParameterSlider(
                title = s.toneDriveTone,
                valueText = "${(p.driveTone * 100f).roundToInt()}%",
                value = p.driveTone,
                valueRange = 0f..1f,
                dimmed = !p.driveEnabled,
                onValueChange = { v -> controller.mutatePreset { it.copy(driveTone = v) } },
            )
        }
    }

    ToneParameterSlider(
        title = s.toneDriveLevel,
        valueText = String.format(Locale.US, "%+.1f dB", p.driveLevelDb),
        value = p.driveLevelDb,
        valueRange = -12f..12f,
        dimmed = !p.driveEnabled,
        onValueChange = { v ->
            val stepped = (v * 2f).roundToInt() / 2f
            controller.mutatePreset { it.copy(driveLevelDb = stepped) }
        },
    )
}

@Composable
private fun NamAmpInspector(
    state: GuitarRigUiState,
    controller: GuitarRigController,
    onOpenAssetPicker: () -> Unit,
    onOpenTone3000: () -> Unit,
    onImportLocalAsset: () -> Unit,
) {
    val s = LocalAppStrings.current
    val p = state.editingPreset
    val activeAmp = controller.asset(p.ampNamAssetId)

    ToneInspectorHeader(
        title = s.toneNamTitle,
        enabled = p.ampEnabled,
        onToggle = { controller.mutatePreset { it.copy(ampEnabled = !it.ampEnabled) } },
    )

    AssetBannerCard(
        asset = activeAmp,
        fallbackTitle = s.tonePickBuiltInAmp,
        info = state.activeAmpInfo,
        isLoading = state.isLoadingAssets,
        pickLibraryLabel = s.tonePickBuiltInAmp,
        controller = controller,
        onOpenAssetPicker = onOpenAssetPicker,
        onOpenTone3000 = onOpenTone3000,
        onImportLocalAsset = onImportLocalAsset,
    )

    GearStageStrip(
        asset = activeAmp,
        slot = ToneAssetKind.AMP,
        dimmed = !p.ampEnabled,
        controller = controller,
    )

    ToneParameterSlider(
        title = s.toneInputTrim,
        valueText = String.format(Locale.US, "%+.1f dB", p.ampInputTrimDb),
        value = p.ampInputTrimDb,
        valueRange = -12f..18f,
        dimmed = !p.ampEnabled,
        onValueChange = { v ->
            val stepped = (v * 2f).roundToInt() / 2f
            controller.mutatePreset { it.copy(ampInputTrimDb = stepped) }
        },
    )

    ToneParameterSlider(
        title = s.toneOutputLevel,
        valueText = String.format(Locale.US, "%+.1f dB", p.ampOutputDb),
        value = p.ampOutputDb,
        valueRange = -24f..12f,
        dimmed = !p.ampEnabled,
        onValueChange = { v ->
            val stepped = (v * 2f).roundToInt() / 2f
            controller.mutatePreset { it.copy(ampOutputDb = stepped) }
        },
    )

    if (state.activeAmpInfo?.isSlimmable == true) {
        ToneParameterSlider(
            title = s.toneSlimQuality,
            valueText = "${(p.ampSlimRatio * 100f).roundToInt()}%",
            value = p.ampSlimRatio,
            valueRange = 0.25f..1.0f,
            dimmed = !p.ampEnabled,
            onValueChange = { v -> controller.mutatePreset { it.copy(ampSlimRatio = v) } },
        )
    }
}

@Composable
private fun CabIrInspector(
    state: GuitarRigUiState,
    controller: GuitarRigController,
    onOpenAssetPicker: () -> Unit,
    onOpenTone3000: () -> Unit,
    onImportLocalAsset: () -> Unit,
) {
    val s = LocalAppStrings.current
    val p = state.editingPreset
    val ampIsFullRig = controller.asset(p.ampNamAssetId)?.kind == ToneAssetKind.FULL_RIG

    ToneInspectorHeader(
        title = s.toneCabTitle,
        enabled = p.cabEnabled,
        onToggle = { controller.mutatePreset { it.copy(cabEnabled = !it.cabEnabled) } },
    )

    if (ampIsFullRig) {
        Surface(
            shape = RoundedCornerShape(12.dp),
            color = ToneAccent.Indigo.copy(alpha = 0.14f),
            border = BorderStroke(0.75.dp, ToneAccent.Indigo.copy(alpha = 0.35f)),
            modifier = Modifier.fillMaxWidth(),
        ) {
            Row(
                modifier = Modifier.padding(10.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                Icon(
                    imageVector = Icons.Outlined.Info,
                    contentDescription = null,
                    tint = ToneAccent.Indigo,
                    modifier = Modifier.size(16.dp),
                )
                Text(
                    text = s.toneCabFullRigHint,
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurface,
                )
            }
        }
    }

    AssetBannerCard(
        asset = controller.asset(p.cabIrAssetId),
        fallbackTitle = s.tonePickBuiltInIr,
        info = null,
        isLoading = state.isLoadingAssets,
        pickLibraryLabel = s.tonePickBuiltInIr,
        controller = controller,
        onOpenAssetPicker = onOpenAssetPicker,
        onOpenTone3000 = onOpenTone3000,
        onImportLocalAsset = onImportLocalAsset,
    )

    ToneParameterSlider(
        title = s.toneCabHpf,
        valueText = String.format(Locale.US, "%.0f Hz", p.cabHpfHz),
        value = p.cabHpfHz,
        valueRange = 20f..250f,
        dimmed = !p.cabEnabled,
        onValueChange = { v ->
            val stepped = ((v / 5f).roundToInt() * 5).toFloat()
            controller.mutatePreset { it.copy(cabHpfHz = stepped) }
        },
    )

    ToneParameterSlider(
        title = s.toneCabLpf,
        valueText = String.format(Locale.US, "%.0f Hz", p.cabLpfHz),
        value = p.cabLpfHz,
        valueRange = 3500f..16000f,
        dimmed = !p.cabEnabled,
        onValueChange = { v ->
            val stepped = ((v / 100f).roundToInt() * 100).toFloat()
            controller.mutatePreset { it.copy(cabLpfHz = stepped) }
        },
    )

    Row(
        modifier = Modifier
            .fillMaxWidth()
            .clickable { controller.mutatePreset { it.copy(cabSteepLpf = !it.cabSteepLpf) } }
            .padding(vertical = 2.dp),
        horizontalArrangement = Arrangement.SpaceBetween,
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Text(
            text = s.toneCabSteepLpf,
            style = MaterialTheme.typography.labelLarge,
            color = MaterialTheme.colorScheme.onSurface,
        )
        Switch(
            checked = p.cabSteepLpf,
            onCheckedChange = { checked -> controller.mutatePreset { it.copy(cabSteepLpf = checked) } },
            colors = SwitchDefaults.colors(
                checkedThumbColor = Color.White,
                checkedTrackColor = ToneAccent.Coral,
            ),
        )
    }

    ToneParameterSlider(
        title = s.toneCabLevel,
        valueText = String.format(Locale.US, "%+.1f dB", p.cabLevelDb),
        value = p.cabLevelDb,
        valueRange = -12f..12f,
        dimmed = !p.cabEnabled,
        onValueChange = { v ->
            val stepped = (v * 2f).roundToInt() / 2f
            controller.mutatePreset { it.copy(cabLevelDb = stepped) }
        },
    )
}

@Composable
private fun EqCompInspector(
    state: GuitarRigUiState,
    controller: GuitarRigController,
) {
    val s = LocalAppStrings.current
    val p = state.editingPreset

    ToneInspectorHeader(
        title = s.toneEqTitle,
        enabled = p.eqEnabled,
        onToggle = { controller.mutatePreset { it.copy(eqEnabled = !it.eqEnabled) } },
    )

    ToneParameterSlider(
        title = s.toneEqBass,
        valueText = String.format(Locale.US, "%+.1f dB", p.eqBassDb),
        value = p.eqBassDb,
        valueRange = -12f..12f,
        dimmed = !p.eqEnabled,
        onValueChange = { v -> controller.mutatePreset { it.copy(eqBassDb = (v * 2f).roundToInt() / 2f) } },
    )
    ToneParameterSlider(
        title = s.toneEqMid,
        valueText = String.format(Locale.US, "%+.1f dB", p.eqMidDb),
        value = p.eqMidDb,
        valueRange = -12f..12f,
        dimmed = !p.eqEnabled,
        onValueChange = { v -> controller.mutatePreset { it.copy(eqMidDb = (v * 2f).roundToInt() / 2f) } },
    )
    ToneParameterSlider(
        title = s.toneEqTreble,
        valueText = String.format(Locale.US, "%+.1f dB", p.eqTrebleDb),
        value = p.eqTrebleDb,
        valueRange = -12f..12f,
        dimmed = !p.eqEnabled,
        onValueChange = { v -> controller.mutatePreset { it.copy(eqTrebleDb = (v * 2f).roundToInt() / 2f) } },
    )
    ToneParameterSlider(
        title = s.toneEqPresence,
        valueText = String.format(Locale.US, "%+.1f dB", p.eqPresenceDb),
        value = p.eqPresenceDb,
        valueRange = -12f..12f,
        dimmed = !p.eqEnabled,
        onValueChange = { v -> controller.mutatePreset { it.copy(eqPresenceDb = (v * 2f).roundToInt() / 2f) } },
    )

    HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant.copy(alpha = 0.5f))

    Row(
        modifier = Modifier
            .fillMaxWidth()
            .clickable { controller.mutatePreset { it.copy(compEnabled = !it.compEnabled) } }
            .padding(vertical = 2.dp),
        horizontalArrangement = Arrangement.SpaceBetween,
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Text(
            text = s.toneCompEnable,
            style = MaterialTheme.typography.labelLarge,
            fontWeight = FontWeight.Bold,
        )
        Switch(
            checked = p.compEnabled,
            onCheckedChange = { checked -> controller.mutatePreset { it.copy(compEnabled = checked) } },
            colors = SwitchDefaults.colors(
                checkedThumbColor = Color.White,
                checkedTrackColor = ToneAccent.Emerald,
            ),
        )
    }

    if (p.compEnabled) {
        ToneParameterSlider(
            title = s.toneCompThreshold,
            valueText = String.format(Locale.US, "%.0f dB", p.compThresholdDb),
            value = p.compThresholdDb,
            valueRange = -36f..0f,
            onValueChange = { v -> controller.mutatePreset { it.copy(compThresholdDb = v.roundToInt().toFloat()) } },
        )
        ToneParameterSlider(
            title = s.toneCompRatio,
            valueText = String.format(Locale.US, "%.1f:1", p.compRatio),
            value = p.compRatio,
            valueRange = 1.5f..10.0f,
            onValueChange = { v -> controller.mutatePreset { it.copy(compRatio = (v * 2f).roundToInt() / 2f) } },
        )
    }
}

@Composable
private fun SpaceInspector(
    state: GuitarRigUiState,
    controller: GuitarRigController,
) {
    val s = LocalAppStrings.current
    val p = state.editingPreset
    val effDelayMs = p.effectiveDelayMs(state.currentTrackBpm)

    ToneInspectorHeader(
        title = s.toneSpaceTitle,
        enabled = p.spaceEnabled,
        onToggle = { controller.mutatePreset { it.copy(spaceEnabled = !it.spaceEnabled) } },
    )

    // Delay Header Row
    Row(
        modifier = Modifier.fillMaxWidth(),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        Text(
            text = s.toneDelayEnable,
            style = MaterialTheme.typography.labelLarge,
            fontWeight = FontWeight.Bold,
            modifier = Modifier.weight(1f),
        )
        ToneChipPill(
            text = s.toneDelayPingPong,
            active = p.delayPingPong && p.delayEnabled,
            onClick = { controller.mutatePreset { it.copy(delayPingPong = !it.delayPingPong) } },
        )
        Switch(
            checked = p.delayEnabled,
            onCheckedChange = { checked -> controller.mutatePreset { it.copy(delayEnabled = checked) } },
            colors = SwitchDefaults.colors(
                checkedThumbColor = Color.White,
                checkedTrackColor = ToneAccent.Emerald,
            ),
        )
    }

    if (p.delayEnabled) {
        Row(
            modifier = Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            ToneChipPill(
                text = s.toneDelaySyncBpm,
                active = p.delaySyncBpm,
                leadingIcon = Icons.Outlined.Timer,
                onClick = { controller.mutatePreset { it.copy(delaySyncBpm = !it.delaySyncBpm) } },
            )
            if (p.delaySyncBpm) {
                DelaySubdivision.entries.forEach { sub ->
                    ToneChipPill(
                        text = sub.shortLabel,
                        active = p.delaySubdivision == sub,
                        onClick = { controller.mutatePreset { it.copy(delaySubdivision = sub) } },
                    )
                }
                Spacer(Modifier.weight(1f))
                Text(
                    text = String.format(Locale.US, "%.0fms", effDelayMs),
                    style = MaterialTheme.typography.labelSmall.tnum(),
                    fontWeight = FontWeight.Bold,
                    color = ToneAccent.accentText(),
                )
            }
        }

        if (!p.delaySyncBpm) {
            ToneParameterSlider(
                title = s.toneDelayTime,
                valueText = String.format(Locale.US, "%.0f ms", p.delayTimeMs),
                value = p.delayTimeMs,
                valueRange = 40f..1000f,
                dimmed = !p.spaceEnabled,
                onValueChange = { v ->
                    val stepped = ((v / 5f).roundToInt() * 5).toFloat()
                    controller.mutatePreset { it.copy(delayTimeMs = stepped) }
                },
            )
        }

        ToneParameterSlider(
            title = s.toneDelayFeedback,
            valueText = "${(p.delayFeedback * 100f).roundToInt()}%",
            value = p.delayFeedback,
            valueRange = 0f..0.85f,
            dimmed = !p.spaceEnabled,
            onValueChange = { v -> controller.mutatePreset { it.copy(delayFeedback = v) } },
        )
        ToneParameterSlider(
            title = s.toneDelayTone,
            valueText = String.format(Locale.US, "%.0f Hz", p.delayToneHz),
            value = p.delayToneHz,
            valueRange = 1200f..10000f,
            dimmed = !p.spaceEnabled,
            onValueChange = { v ->
                val stepped = ((v / 100f).roundToInt() * 100).toFloat()
                controller.mutatePreset { it.copy(delayToneHz = stepped) }
            },
        )
        ToneParameterSlider(
            title = s.toneDelayMix,
            valueText = "${(p.delayMix * 100f).roundToInt()}%",
            value = p.delayMix,
            valueRange = 0f..0.65f,
            dimmed = !p.spaceEnabled,
            onValueChange = { v -> controller.mutatePreset { it.copy(delayMix = v) } },
        )
    }

    HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant.copy(alpha = 0.5f))

    // Reverb Header Row
    Row(
        modifier = Modifier.fillMaxWidth(),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.SpaceBetween,
    ) {
        Text(
            text = s.toneReverbEnable,
            style = MaterialTheme.typography.labelLarge,
            fontWeight = FontWeight.Bold,
        )
        Switch(
            checked = p.reverbEnabled,
            onCheckedChange = { checked -> controller.mutatePreset { it.copy(reverbEnabled = checked) } },
            colors = SwitchDefaults.colors(
                checkedThumbColor = Color.White,
                checkedTrackColor = ToneAccent.Emerald,
            ),
        )
    }

    if (p.reverbEnabled) {
        ToneParameterSlider(
            title = s.toneReverbDecay,
            valueText = "${(p.reverbDecay * 100f).roundToInt()}%",
            value = p.reverbDecay,
            valueRange = 0.10f..0.92f,
            dimmed = !p.spaceEnabled,
            onValueChange = { v -> controller.mutatePreset { it.copy(reverbDecay = v) } },
        )
        ToneParameterSlider(
            title = s.toneReverbDamping,
            valueText = "${(p.reverbDamping * 100f).roundToInt()}%",
            value = p.reverbDamping,
            valueRange = 0f..0.90f,
            dimmed = !p.spaceEnabled,
            onValueChange = { v -> controller.mutatePreset { it.copy(reverbDamping = v) } },
        )
        ToneParameterSlider(
            title = s.toneReverbMix,
            valueText = "${(p.reverbMix * 100f).roundToInt()}%",
            value = p.reverbMix,
            valueRange = 0f..0.65f,
            dimmed = !p.spaceEnabled,
            onValueChange = { v -> controller.mutatePreset { it.copy(reverbMix = v) } },
        )
    }
}

@Composable
private fun GearStageStrip(
    asset: ToneAssetDescriptor?,
    slot: ToneAssetKind,
    dimmed: Boolean,
    controller: GuitarRigController,
) {
    val stages = controller.familyStages(asset, slot)
    if (asset == null || stages.size < 2) return
    val s = LocalAppStrings.current

    Surface(
        shape = RoundedCornerShape(14.dp),
        color = MaterialTheme.colorScheme.surfaceContainerHigh,
        border = BorderStroke(0.75.dp, MaterialTheme.colorScheme.outlineVariant.copy(alpha = 0.5f)),
        modifier = Modifier
            .fillMaxWidth()
            .alpha(if (dimmed) 0.55f else 1f),
    ) {
        Column(
            modifier = Modifier.padding(10.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Text(
                    text = s.toneGearStagesHeader,
                    style = MaterialTheme.typography.labelSmall,
                    fontWeight = FontWeight.Bold,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
                Text(
                    text = asset.displayFamilyName,
                    style = MaterialTheme.typography.labelSmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
            }

            if (stages.size <= 4) {
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                ) {
                    stages.forEach { stage ->
                        StagePillButton(
                            stage = stage,
                            active = stage.id == asset.id,
                            onClick = {
                                val targetSlot = if (slot == ToneAssetKind.AMP || slot == ToneAssetKind.FULL_RIG) {
                                    stage.kind
                                } else {
                                    slot
                                }
                                controller.selectStage(stage, targetSlot)
                            },
                            modifier = Modifier.weight(1f),
                        )
                    }
                }
            } else {
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .horizontalScroll(rememberScrollState()),
                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                ) {
                    stages.forEach { stage ->
                        StagePillButton(
                            stage = stage,
                            active = stage.id == asset.id,
                            onClick = {
                                val targetSlot = if (slot == ToneAssetKind.AMP || slot == ToneAssetKind.FULL_RIG) {
                                    stage.kind
                                } else {
                                    slot
                                }
                                controller.selectStage(stage, targetSlot)
                            },
                        )
                    }
                }
            }
        }
    }
}

@Composable
private fun StagePillButton(
    stage: ToneAssetDescriptor,
    active: Boolean,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
) {
    Surface(
        shape = RoundedCornerShape(10.dp),
        color = if (active) ToneAccent.Coral else MaterialTheme.colorScheme.surfaceContainerLow,
        border = BorderStroke(
            0.75.dp,
            if (active) Color.White.copy(alpha = 0.25f) else MaterialTheme.colorScheme.outlineVariant.copy(alpha = 0.6f),
        ),
        modifier = modifier
            .height(32.dp)
            .clip(RoundedCornerShape(10.dp))
            .clickable(onClick = onClick),
    ) {
        Row(
            modifier = Modifier.padding(horizontal = 10.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.Center,
        ) {
            Text(
                text = stage.displayStageLabel,
                fontSize = 11.sp,
                fontWeight = if (active) FontWeight.Bold else FontWeight.SemiBold,
                color = if (active) Color.White else MaterialTheme.colorScheme.onSurface,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
        }
    }
}

@Composable
private fun AssetBannerCard(
    asset: ToneAssetDescriptor?,
    fallbackTitle: String,
    info: NativeNamModelInfo?,
    isLoading: Boolean,
    pickLibraryLabel: String,
    controller: GuitarRigController,
    onOpenAssetPicker: () -> Unit,
    onOpenTone3000: () -> Unit,
    onImportLocalAsset: () -> Unit,
) {
    val s = LocalAppStrings.current
    val lang = LocalResolvedLanguage.current

    Surface(
        shape = RoundedCornerShape(14.dp),
        color = MaterialTheme.colorScheme.surfaceContainerHigh,
        border = BorderStroke(0.75.dp, MaterialTheme.colorScheme.outlineVariant.copy(alpha = 0.5f)),
        modifier = Modifier.fillMaxWidth(),
    ) {
        Column(
            modifier = Modifier.padding(11.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.Top,
                horizontalArrangement = Arrangement.spacedBy(10.dp),
            ) {
                ToneAssetArtwork(
                    asset = asset,
                    localImageFile = controller.assetImageFile(asset),
                    remoteImageUrl = asset?.remoteImageUrl,
                    size = 48.dp,
                )
                Column(
                    modifier = Modifier.weight(1f),
                    verticalArrangement = Arrangement.spacedBy(2.dp),
                ) {
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(6.dp),
                    ) {
                        Text(
                            text = asset?.name ?: fallbackTitle,
                            style = MaterialTheme.typography.titleSmall,
                            fontWeight = FontWeight.Bold,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                            modifier = Modifier.weight(1f, fill = false),
                        )
                        if (asset?.kind == ToneAssetKind.FULL_RIG) {
                            Surface(
                                shape = RoundedCornerShape(999.dp),
                                color = ToneAccent.Emerald.copy(alpha = 0.16f),
                            ) {
                                Text(
                                    text = "Full Rig",
                                    fontSize = 9.5.sp,
                                    fontWeight = FontWeight.Bold,
                                    color = ToneAccent.Emerald,
                                    modifier = Modifier.padding(horizontal = 6.dp, vertical = 1.dp),
                                )
                            }
                        }
                        if (isLoading) {
                            CircularProgressIndicator(
                                strokeWidth = 2.dp,
                                color = ToneAccent.Coral,
                                modifier = Modifier.size(14.dp),
                            )
                        }
                    }

                    if (asset != null) {
                        val meta = buildList {
                            if (asset.author.isNotBlank()) add(asset.author)
                            if (info != null) {
                                add(info.architecture)
                                if (info.hasInputLevelDbu) {
                                    add(String.format(Locale.US, "+%.1f dBu", info.inputLevelDbu))
                                }
                            } else {
                                add(asset.architecture)
                            }
                        }.joinToString(" · ")
                        Text(
                            text = meta,
                            style = MaterialTheme.typography.labelSmall.tnum(),
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                        )
                    }
                }
            }

            val summary = asset?.summary(lang).orEmpty()
            if (summary.isNotBlank()) {
                Text(
                    text = summary,
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }

            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                ToneChipPill(
                    text = pickLibraryLabel,
                    active = true,
                    leadingIcon = Icons.Outlined.LibraryMusic,
                    onClick = onOpenAssetPicker,
                )
                ToneChipPill(
                    text = "TONE3000",
                    active = false,
                    leadingIcon = Icons.Outlined.Public,
                    onClick = onOpenTone3000,
                )
                ToneChipPill(
                    text = s.toneImportLocalFile,
                    active = false,
                    leadingIcon = Icons.Outlined.FolderOpen,
                    onClick = onImportLocalAsset,
                )
            }
        }
    }
}
