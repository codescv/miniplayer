@file:OptIn(
    androidx.compose.foundation.ExperimentalFoundationApi::class,
    androidx.compose.material3.ExperimentalMaterial3Api::class,
)

package com.miniplayer.app.ui.tone

import android.net.Uri
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.Undo
import androidx.compose.material.icons.automirrored.outlined.VolumeOff
import androidx.compose.material.icons.automirrored.outlined.VolumeUp
import androidx.compose.material.icons.outlined.AutoAwesome
import androidx.compose.material.icons.outlined.Cable
import androidx.compose.material.icons.outlined.ContentCopy
import androidx.compose.material.icons.outlined.DeleteOutline
import androidx.compose.material.icons.outlined.Download
import androidx.compose.material.icons.outlined.Edit
import androidx.compose.material.icons.outlined.Equalizer
import androidx.compose.material.icons.outlined.ExpandMore
import androidx.compose.material.icons.outlined.GraphicEq
import androidx.compose.material.icons.outlined.LocalFireDepartment
import androidx.compose.material.icons.outlined.MoreHoriz
import androidx.compose.material.icons.outlined.PlayArrow
import androidx.compose.material.icons.outlined.Public
import androidx.compose.material.icons.outlined.Share
import androidx.compose.material.icons.outlined.Shield
import androidx.compose.material.icons.outlined.Speaker
import androidx.compose.material.icons.outlined.Stop
import androidx.compose.material.icons.outlined.WarningAmber
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Slider
import androidx.compose.material3.SliderDefaults
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.miniplayer.app.core.tone.AndroidInputPreset
import com.miniplayer.app.core.tone.AudioMeterMath
import com.miniplayer.app.core.tone.GuitarRigController
import com.miniplayer.app.core.tone.GuitarRigUiState
import com.miniplayer.app.core.tone.ToneAssetKind
import com.miniplayer.app.core.tone.ToneAuditionMode
import com.miniplayer.app.core.tone.ToneDriveMode
import com.miniplayer.app.ui.LocalAppStrings
import com.miniplayer.app.ui.LocalResolvedLanguage
import com.miniplayer.app.ui.components.AmpCabinetIcon
import com.miniplayer.app.ui.theme.tnum
import java.util.Locale
import kotlin.math.abs
import kotlin.math.roundToInt
import kotlinx.coroutines.launch

/**
 * Full Amp Studio screen matching MiniPlayer iOS v1.4.3:
 * - Top bar with USB Audio Route / Latency pill, Chromatic Tuner toggle, and Live Monitor pill
 * - Feedback Safety warning card & collapsible isolated 30 Hz Chromatic YIN Tuner
 * - Preset Name Picker pill (`预置`/`自定义`) + Overflow menu + Revert / Save / Save As +
 *   localized notes + isolated 30 Hz IN/OUT dBFS level meters
 * - Interactive 6-block signal chain (`Gate -> Drive -> Amp -> Cab IR -> EQ -> Space`)
 * - Focused per-block inspector covering all 52 `TonePreset` parameters & inline Gear Family stages
 * - Guitar / Backing Mix 0–150% quick balance card
 * - Hands-Free DI Audition Looper (4 MIT studio riffs + 15 s live DI recorder)
 */
@Composable
fun ToneStudioScreen(
    controller: GuitarRigController,
    onImportInterchangeUri: (Uri) -> Unit,
    modifier: Modifier = Modifier,
) {
    val s = LocalAppStrings.current
    val lang = LocalResolvedLanguage.current
    val state by controller.uiState.collectAsState()
    val context = LocalContext.current
    val haptic = LocalHapticFeedback.current
    val scope = rememberCoroutineScope()

    var selectedBlock by remember { mutableStateOf(ToneSignalBlock.NAM) }
    var showPresetPicker by remember { mutableStateOf(false) }
    var showIoSheet by remember { mutableStateOf(false) }
    var assetPickerSlot by remember { mutableStateOf<ToneAssetKind?>(null) }
    var tone3000SlotRequest by remember { mutableStateOf<Pair<Boolean, ToneAssetKind?>>(false to null) }
    var pendingLocalImportSlot by remember { mutableStateOf<ToneAssetKind?>(null) }

    var showOverflowMenu by remember { mutableStateOf(false) }
    var showSaveAsDialog by remember { mutableStateOf(false) }
    var saveAsText by remember { mutableStateOf("") }
    var showRenameDialog by remember { mutableStateOf(false) }
    var renameText by remember { mutableStateOf("") }
    var showDeleteConfirm by remember { mutableStateOf(false) }

    // Enable 30 Hz meter publishing strictly while Amp Studio is mounted
    DisposableEffect(controller) {
        controller.isMeterUIVisible = true
        onDispose { controller.isMeterUIVisible = false }
    }

    val localAssetLauncher = rememberLauncherForActivityResult(
        contract = ActivityResultContracts.OpenDocument(),
    ) { uri ->
        val slot = pendingLocalImportSlot
        pendingLocalImportSlot = null
        if (uri != null && slot != null) {
            scope.launch { controller.importLocalToneUri(uri = uri, targetSlot = slot) }
        }
    }

    val interchangeLauncher = rememberLauncherForActivityResult(
        contract = ActivityResultContracts.OpenDocument(),
    ) { uri ->
        if (uri != null) {
            onImportInterchangeUri(uri)
        }
    }

    Column(
        modifier = modifier
            .fillMaxSize()
            .statusBarsPadding(),
    ) {
        // === Top Bar ===
        ToneStudioTopBar(
            state = state,
            onOpenIoSheet = { showIoSheet = true },
            onToggleTuner = {
                haptic.performHapticFeedback(HapticFeedbackType.TextHandleMove)
                controller.toggleTuner()
            },
            onToggleLiveMonitor = {
                haptic.performHapticFeedback(HapticFeedbackType.LongPress)
                controller.toggleLiveMonitor()
            },
        )

        Column(
            modifier = Modifier
                .weight(1f)
                .fillMaxWidth()
                .verticalScroll(rememberScrollState())
                .padding(horizontal = 14.dp, vertical = 6.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            // === Feedback Safety Warning Banner ===
            AnimatedVisibility(visible = state.feedbackSafetyBlocked) {
                FeedbackSafetyCard(onOpenIo = { showIoSheet = true })
            }

            // === Collapsible Chromatic YIN Tuner (Isolated 30 Hz Consumer) ===
            AnimatedVisibility(visible = state.tunerVisible) {
                ToneChromaticTunerCard(
                    controller = controller,
                    tunerMute = state.tunerMute,
                    onToggleMute = { controller.setTunerMute(!state.tunerMute) },
                )
            }

            // === Preset Picker Pill + Unsaved Controls + Localized Description + 30 Hz Meters ===
            val isBuiltIn = state.editingPreset.isBuiltIn
            Surface(
                shape = RoundedCornerShape(20.dp),
                color = MaterialTheme.colorScheme.surfaceContainerLow,
                border = BorderStroke(0.75.dp, MaterialTheme.colorScheme.outlineVariant.copy(alpha = 0.5f)),
                modifier = Modifier.fillMaxWidth(),
            ) {
                Column(
                    modifier = Modifier.padding(13.dp),
                    verticalArrangement = Arrangement.spacedBy(10.dp),
                ) {
                    // Row 1: Tappable Preset Picker Pill + Overflow Menu
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        Surface(
                            shape = CircleShape,
                            color = MaterialTheme.colorScheme.surfaceContainerHigh,
                            border = BorderStroke(0.75.dp, MaterialTheme.colorScheme.outlineVariant.copy(alpha = 0.6f)),
                            modifier = Modifier
                                .weight(1f)
                                .height(38.dp)
                                .clip(CircleShape)
                                .clickable { showPresetPicker = true },
                        ) {
                            Row(
                                modifier = Modifier.padding(horizontal = 12.dp),
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(6.dp),
                            ) {
                                ToneBadgeDot(
                                    color = if (isBuiltIn) {
                                        ToneAccent.categoryColor(state.editingPreset.category)
                                    } else {
                                        ToneAccent.Violet
                                    },
                                    sizeDp = 7f,
                                )
                                Text(
                                    text = state.editingPreset.name,
                                    style = MaterialTheme.typography.titleSmall,
                                    fontWeight = FontWeight.Bold,
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis,
                                    modifier = Modifier.weight(1f, fill = false),
                                )
                                Surface(
                                    shape = CircleShape,
                                    color = if (isBuiltIn) {
                                        MaterialTheme.colorScheme.surfaceContainerHighest
                                    } else {
                                        ToneAccent.Violet.copy(alpha = 0.18f)
                                    },
                                ) {
                                    Text(
                                        text = if (isBuiltIn) s.tonePresetBuiltInBadge else s.tonePresetCustomBadge,
                                        fontSize = 9.5.sp,
                                        fontWeight = FontWeight.Bold,
                                        color = if (isBuiltIn) {
                                            MaterialTheme.colorScheme.onSurfaceVariant
                                        } else {
                                            ToneAccent.Violet
                                        },
                                        modifier = Modifier.padding(horizontal = 6.dp, vertical = 2.dp),
                                    )
                                }
                                if (state.hasUnsavedChanges) {
                                    ToneBadgeDot(color = ToneAccent.Coral, sizeDp = 6.5f)
                                }
                                Spacer(Modifier.weight(1f))
                                Icon(
                                    imageVector = Icons.Outlined.ExpandMore,
                                    contentDescription = s.tonePresetPickerTitle,
                                    tint = MaterialTheme.colorScheme.onSurfaceVariant,
                                    modifier = Modifier.size(18.dp),
                                )
                            }
                        }

                        Box {
                            Surface(
                                shape = CircleShape,
                                color = MaterialTheme.colorScheme.surfaceContainerHigh,
                                modifier = Modifier
                                    .size(38.dp)
                                    .clip(CircleShape)
                                    .clickable { showOverflowMenu = true },
                            ) {
                                Box(contentAlignment = Alignment.Center) {
                                    Icon(
                                        imageVector = Icons.Outlined.MoreHoriz,
                                        contentDescription = s.moreOptions,
                                        modifier = Modifier.size(20.dp),
                                    )
                                }
                            }
                            DropdownMenu(
                                expanded = showOverflowMenu,
                                onDismissRequest = { showOverflowMenu = false },
                            ) {
                                DropdownMenuItem(
                                    text = { Text(s.tonePresetSaveAs) },
                                    leadingIcon = { Icon(Icons.Outlined.ContentCopy, contentDescription = null) },
                                    onClick = {
                                        showOverflowMenu = false
                                        saveAsText = "${state.editingPreset.name} Custom"
                                        showSaveAsDialog = true
                                    },
                                )
                                if (!isBuiltIn) {
                                    DropdownMenuItem(
                                        text = { Text(s.rename) },
                                        leadingIcon = { Icon(Icons.Outlined.Edit, contentDescription = null) },
                                        onClick = {
                                            showOverflowMenu = false
                                            renameText = state.editingPreset.name
                                            showRenameDialog = true
                                        },
                                    )
                                }
                                DropdownMenuItem(
                                    text = { Text(s.tone3000Title) },
                                    leadingIcon = { Icon(Icons.Outlined.Public, contentDescription = null) },
                                    onClick = {
                                        showOverflowMenu = false
                                        tone3000SlotRequest = true to null
                                    },
                                )
                                DropdownMenuItem(
                                    text = { Text(s.toneIoSheetTitle) },
                                    leadingIcon = { Icon(Icons.Outlined.Cable, contentDescription = null) },
                                    onClick = {
                                        showOverflowMenu = false
                                        showIoSheet = true
                                    },
                                )
                                HorizontalDivider()
                                DropdownMenuItem(
                                    text = { Text(s.tonePresetExportCurrent) },
                                    leadingIcon = { Icon(Icons.Outlined.Share, contentDescription = null) },
                                    onClick = {
                                        showOverflowMenu = false
                                        controller.exportPresetsToCacheFile(
                                            onlyCurrent = true,
                                            embedCustomAssets = true,
                                        )?.let { shareExportedToneFile(context, it) }
                                    },
                                )
                                DropdownMenuItem(
                                    text = { Text(s.tonePresetExportAll) },
                                    leadingIcon = { Icon(Icons.Outlined.Share, contentDescription = null) },
                                    onClick = {
                                        showOverflowMenu = false
                                        controller.exportPresetsToCacheFile(
                                            onlyCurrent = false,
                                            embedCustomAssets = false,
                                        )?.let { shareExportedToneFile(context, it) }
                                    },
                                )
                                DropdownMenuItem(
                                    text = { Text(s.tonePresetImportFile) },
                                    leadingIcon = { Icon(Icons.Outlined.Download, contentDescription = null) },
                                    onClick = {
                                        showOverflowMenu = false
                                        interchangeLauncher.launch(arrayOf("*/*"))
                                    },
                                )
                                if (state.hasUnsavedChanges) {
                                    DropdownMenuItem(
                                        text = { Text(s.tonePresetRevert) },
                                        leadingIcon = { Icon(Icons.AutoMirrored.Outlined.Undo, contentDescription = null) },
                                        onClick = {
                                            showOverflowMenu = false
                                            controller.revertUnsavedChanges()
                                        },
                                    )
                                }
                                if (!isBuiltIn) {
                                    HorizontalDivider()
                                    DropdownMenuItem(
                                        text = { Text(s.delete, color = MaterialTheme.colorScheme.error) },
                                        leadingIcon = {
                                            Icon(
                                                Icons.Outlined.DeleteOutline,
                                                contentDescription = null,
                                                tint = MaterialTheme.colorScheme.error,
                                            )
                                        },
                                        onClick = {
                                            showOverflowMenu = false
                                            showDeleteConfirm = true
                                        },
                                    )
                                }
                            }
                        }
                    }

                    // Row 2: Unsaved/Read-Only Hint + Revert + Save / Save As
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        val statusText = when {
                            isBuiltIn && state.hasUnsavedChanges -> s.tonePresetBuiltInUnsaved
                            isBuiltIn -> s.tonePresetBuiltInReadOnlyHint
                            state.hasUnsavedChanges -> s.tonePresetUnsaved
                            else -> s.tonePresetSavedHint
                        }
                        Text(
                            text = statusText,
                            style = MaterialTheme.typography.labelSmall,
                            fontWeight = FontWeight.SemiBold,
                            color = if (state.hasUnsavedChanges) {
                                ToneAccent.accentText()
                            } else {
                                MaterialTheme.colorScheme.onSurfaceVariant
                            },
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                            modifier = Modifier.weight(1f),
                        )

                        ToneChipPill(
                            text = s.tonePresetRevertShort,
                            active = false,
                            leadingIcon = Icons.AutoMirrored.Outlined.Undo,
                            enabled = state.hasUnsavedChanges,
                            onClick = { controller.revertUnsavedChanges() },
                        )

                        if (isBuiltIn) {
                            ToneChipPill(
                                text = s.tonePresetSaveAsShort,
                                active = state.hasUnsavedChanges,
                                leadingIcon = Icons.Outlined.ContentCopy,
                                onClick = {
                                    saveAsText = "${state.editingPreset.name} Custom"
                                    showSaveAsDialog = true
                                },
                            )
                        } else {
                            ToneChipPill(
                                text = s.save,
                                active = state.hasUnsavedChanges,
                                enabled = state.hasUnsavedChanges,
                                onClick = { controller.saveCurrentPreset() },
                            )
                        }
                    }

                    // Localized Preset Description
                    val desc = state.editingPreset.description(lang)
                    if (desc.isNotBlank()) {
                        Surface(
                            shape = RoundedCornerShape(12.dp),
                            color = MaterialTheme.colorScheme.surfaceContainerHigh,
                            modifier = Modifier.fillMaxWidth(),
                        ) {
                            Text(
                                text = desc,
                                style = MaterialTheme.typography.bodySmall,
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                                modifier = Modifier.padding(horizontal = 10.dp, vertical = 8.dp),
                            )
                        }
                    }

                    // Isolated 30 Hz IN / OUT dBFS Meters
                    ToneDualLevelMeters(
                        controller = controller,
                        inputGainDb = state.ioSettings.inputGainDb,
                        inputPreset = state.ioSettings.inputPreset,
                        onClearClip = { controller.clearInputClipLatch() },
                        onApplyQuickPad = { padDb ->
                            controller.updateIOSettings { it.copy(inputGainDb = padDb) }
                            controller.clearInputClipLatch()
                        },
                        onSwitchToCleanUsb = { controller.switchToCleanUsbInput() },
                        onOpenIoSheet = { showIoSheet = true },
                    )
                }
            }

            // === Interactive 6-Block Signal Chain Strip ===
            SignalChainStrip(
                selectedBlock = selectedBlock,
                state = state,
                controller = controller,
                onSelectBlock = { selectedBlock = it },
                onToggleBlock = { block ->
                    haptic.performHapticFeedback(HapticFeedbackType.LongPress)
                    controller.mutatePreset { p ->
                        when (block) {
                            ToneSignalBlock.GATE -> p.copy(gateEnabled = !p.gateEnabled)
                            ToneSignalBlock.DRIVE -> p.copy(driveEnabled = !p.driveEnabled)
                            ToneSignalBlock.NAM -> p.copy(ampEnabled = !p.ampEnabled)
                            ToneSignalBlock.CAB -> p.copy(cabEnabled = !p.cabEnabled)
                            ToneSignalBlock.EQ -> p.copy(eqEnabled = !p.eqEnabled)
                            ToneSignalBlock.SPACE -> p.copy(spaceEnabled = !p.spaceEnabled)
                        }
                    }
                },
            )

            // === Focused Block Inspector Card ===
            ToneFocusedInspectorCard(
                block = selectedBlock,
                state = state,
                controller = controller,
                onOpenIoSheet = { showIoSheet = true },
                onOpenAssetPicker = { slot -> assetPickerSlot = slot },
                onOpenTone3000 = { slot -> tone3000SlotRequest = true to slot },
                onImportLocalAsset = { slot ->
                    pendingLocalImportSlot = slot
                    localAssetLauncher.launch(arrayOf("*/*"))
                },
            )

            // === Guitar & Backing Output Mix Card (0–150%) ===
            Surface(
                shape = RoundedCornerShape(20.dp),
                color = MaterialTheme.colorScheme.surfaceContainerLow,
                border = BorderStroke(0.75.dp, MaterialTheme.colorScheme.outlineVariant.copy(alpha = 0.5f)),
                modifier = Modifier.fillMaxWidth(),
            ) {
                Column(
                    modifier = Modifier.padding(14.dp),
                    verticalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    ToneMixSliderRow(
                        label = s.tonePracticeGuitarLevel,
                        value = state.ioSettings.guitarMixLevel,
                        onValueChange = { v ->
                            controller.updateIOSettings { it.copy(guitarMixLevel = v) }
                        },
                    )
                    ToneMixSliderRow(
                        label = s.tonePracticeBackingLevel,
                        value = state.ioSettings.backingMixLevel,
                        onValueChange = { v ->
                            controller.updateIOSettings { it.copy(backingMixLevel = v) }
                        },
                    )
                }
            }

            // === Hands-Free DI Audition & 15s Recorder Card ===
            DiAuditionCard(
                state = state,
                controller = controller,
            )

            Spacer(Modifier.height(16.dp))
        }
    }

    // === Modal Sheets ===
    if (showPresetPicker) {
        TonePresetPickerSheet(
            controller = controller,
            onDismiss = { showPresetPicker = false },
            onImportInterchangeUri = onImportInterchangeUri,
            initialCustomTab = !state.editingPreset.isBuiltIn,
        )
    }

    if (showIoSheet) {
        AudioRouteCalibrationSheet(
            controller = controller,
            onDismiss = { showIoSheet = false },
        )
    }

    assetPickerSlot?.let { slot ->
        ToneAssetPickerSheet(
            slot = slot,
            controller = controller,
            onOpenTone3000 = {
                assetPickerSlot = null
                tone3000SlotRequest = true to slot
            },
            onDismiss = { assetPickerSlot = null },
        )
    }

    if (tone3000SlotRequest.first) {
        Tone3000BrowserSheet(
            preferredSlot = tone3000SlotRequest.second,
            controller = controller,
            onDismiss = { tone3000SlotRequest = false to null },
        )
    }

    // === Dialogs ===
    if (showSaveAsDialog) {
        AlertDialog(
            onDismissRequest = { showSaveAsDialog = false },
            title = { Text(s.tonePresetSaveAs) },
            text = {
                OutlinedTextField(
                    value = saveAsText,
                    onValueChange = { saveAsText = it },
                    placeholder = { Text(s.tonePresetSaveAsPlaceholder) },
                    singleLine = true,
                    modifier = Modifier.fillMaxWidth(),
                )
            },
            confirmButton = {
                Button(
                    onClick = {
                        val trimmed = saveAsText.trim()
                        if (trimmed.isNotEmpty()) {
                            controller.saveAsNewPreset(trimmed)
                            showSaveAsDialog = false
                        }
                    },
                    enabled = saveAsText.isNotBlank(),
                ) { Text(s.save) }
            },
            dismissButton = {
                TextButton(onClick = { showSaveAsDialog = false }) { Text(s.cancel) }
            },
        )
    }

    if (showRenameDialog) {
        AlertDialog(
            onDismissRequest = { showRenameDialog = false },
            title = { Text(s.rename) },
            text = {
                OutlinedTextField(
                    value = renameText,
                    onValueChange = { renameText = it },
                    placeholder = { Text(s.tonePresetSaveAsPlaceholder) },
                    singleLine = true,
                    modifier = Modifier.fillMaxWidth(),
                )
            },
            confirmButton = {
                Button(
                    onClick = {
                        val trimmed = renameText.trim()
                        if (trimmed.isNotEmpty()) {
                            controller.renameCurrentPreset(trimmed)
                            showRenameDialog = false
                        }
                    },
                    enabled = renameText.isNotBlank(),
                ) { Text(s.save) }
            },
            dismissButton = {
                TextButton(onClick = { showRenameDialog = false }) { Text(s.cancel) }
            },
        )
    }

    if (showDeleteConfirm) {
        AlertDialog(
            onDismissRequest = { showDeleteConfirm = false },
            title = { Text(s.fmt(s.tonePresetDeleteConfirmTitleTpl, state.editingPreset.name)) },
            text = { Text(s.tonePresetDeleteConfirmMsg) },
            confirmButton = {
                Button(
                    onClick = {
                        controller.deleteCurrentPreset()
                        showDeleteConfirm = false
                    },
                    colors = ButtonDefaults.buttonColors(containerColor = MaterialTheme.colorScheme.error),
                ) { Text(s.delete) }
            },
            dismissButton = {
                TextButton(onClick = { showDeleteConfirm = false }) { Text(s.cancel) }
            },
        )
    }
}

@Composable
private fun ToneStudioTopBar(
    state: GuitarRigUiState,
    onOpenIoSheet: () -> Unit,
    onToggleTuner: () -> Unit,
    onToggleLiveMonitor: () -> Unit,
) {
    val s = LocalAppStrings.current
    val route = state.routeSummary
    val routeDotColor = when {
        route.isUSBInterface -> ToneAccent.Emerald
        route.isWiredSafeOutput -> ToneAccent.Coral
        else -> MaterialTheme.colorScheme.onSurfaceVariant
    }
    val routeLabel = remember(route, s) {
        if (route.isUSBInterface) {
            val lower = "${route.inputName} ${route.outputName}".lowercase(Locale.ROOT)
            val shortName = when {
                lower.contains("id14") -> "iD14"
                lower.contains("ai-1") || lower.contains("rode") || lower.contains("røde") -> "AI-1"
                lower.contains("scarlett") -> "Scarlett"
                else -> "USB"
            }
            if (route.roundTripLatencyMs > 0.1) {
                String.format(Locale.US, "%s · %.1fms", shortName, route.roundTripLatencyMs)
            } else {
                shortName
            }
        } else if (route.isWiredSafeOutput) {
            if (route.roundTripLatencyMs > 0.1) {
                String.format(Locale.US, "%.1fms", route.roundTripLatencyMs)
            } else {
                s.toneRouteWiredShort
            }
        } else {
            s.toneNoInterfaceShort
        }
    }

    Row(
        modifier = Modifier
            .fillMaxWidth()
            .padding(horizontal = 16.dp, vertical = 10.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        Text(
            text = s.toneHeaderTitle,
            style = MaterialTheme.typography.titleLarge,
            fontWeight = FontWeight.Bold,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
            modifier = Modifier.weight(1f),
        )

        // Audio Route / Latency Pill
        Surface(
            shape = CircleShape,
            color = MaterialTheme.colorScheme.surfaceContainerHigh,
            border = BorderStroke(0.75.dp, MaterialTheme.colorScheme.outlineVariant.copy(alpha = 0.6f)),
            modifier = Modifier
                .height(34.dp)
                .clip(CircleShape)
                .clickable(onClick = onOpenIoSheet),
        ) {
            Row(
                modifier = Modifier.padding(horizontal = 10.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(5.dp),
            ) {
                ToneBadgeDot(color = routeDotColor, sizeDp = 7f)
                Text(
                    text = routeLabel,
                    fontSize = 11.sp,
                    fontWeight = FontWeight.Bold,
                    fontFamily = FontFamily.Monospace,
                    maxLines = 1,
                )
            }
        }

        // Chromatic Tuner Toggle Button
        Surface(
            shape = CircleShape,
            color = if (state.tunerVisible) ToneAccent.Coral.copy(alpha = 0.18f) else MaterialTheme.colorScheme.surfaceContainerHigh,
            border = BorderStroke(
                0.75.dp,
                if (state.tunerVisible) ToneAccent.Coral.copy(alpha = 0.55f) else MaterialTheme.colorScheme.outlineVariant.copy(alpha = 0.6f),
            ),
            modifier = Modifier
                .size(34.dp)
                .clip(CircleShape)
                .clickable(onClick = onToggleTuner),
        ) {
            Box(contentAlignment = Alignment.Center) {
                Icon(
                    imageVector = Icons.Outlined.GraphicEq,
                    contentDescription = s.toneTunerTitle,
                    tint = if (state.tunerVisible) ToneAccent.accentText() else MaterialTheme.colorScheme.onSurface,
                    modifier = Modifier.size(18.dp),
                )
            }
        }

        // Live Monitor Emerald Toggle Pill
        Surface(
            shape = CircleShape,
            color = if (state.liveMonitorEnabled) ToneAccent.Emerald else MaterialTheme.colorScheme.surfaceContainerHigh,
            border = BorderStroke(
                0.75.dp,
                if (state.liveMonitorEnabled) Color.White.copy(alpha = 0.3f) else MaterialTheme.colorScheme.outlineVariant.copy(alpha = 0.6f),
            ),
            modifier = Modifier
                .height(34.dp)
                .clip(CircleShape)
                .clickable(onClick = onToggleLiveMonitor),
        ) {
            Row(
                modifier = Modifier.padding(horizontal = 11.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(5.dp),
            ) {
                ToneBadgeDot(
                    color = if (state.liveMonitorEnabled) Color.White else MaterialTheme.colorScheme.onSurfaceVariant,
                    sizeDp = 6.5f,
                )
                Text(
                    text = if (state.liveMonitorEnabled) s.toneLiveOn else s.toneLiveOff,
                    fontSize = 11.5.sp,
                    fontWeight = FontWeight.Bold,
                    color = if (state.liveMonitorEnabled) Color.White else MaterialTheme.colorScheme.onSurface,
                    maxLines = 1,
                )
            }
        }
    }
}

@Composable
private fun FeedbackSafetyCard(onOpenIo: () -> Unit) {
    val s = LocalAppStrings.current
    Surface(
        shape = RoundedCornerShape(16.dp),
        color = ToneAccent.Crimson.copy(alpha = 0.14f),
        border = BorderStroke(1.dp, ToneAccent.Crimson.copy(alpha = 0.45f)),
        modifier = Modifier.fillMaxWidth(),
    ) {
        Row(
            modifier = Modifier.padding(12.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            Icon(
                imageVector = Icons.Outlined.WarningAmber,
                contentDescription = null,
                tint = ToneAccent.Crimson,
                modifier = Modifier.size(20.dp),
            )
            Column(
                modifier = Modifier.weight(1f),
                verticalArrangement = Arrangement.spacedBy(2.dp),
            ) {
                Text(
                    text = s.toneFeedbackGuardTitle,
                    style = MaterialTheme.typography.labelLarge,
                    fontWeight = FontWeight.Bold,
                    color = ToneAccent.Crimson,
                )
                Text(
                    text = s.toneFeedbackGuardMessage,
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurface,
                )
            }
            ToneChipPill(
                text = "I/O",
                active = false,
                onClick = onOpenIo,
            )
        }
    }
}

/** Isolated 30 Hz Chromatic YIN Tuner card (never triggers parent recomposition). */
@Composable
private fun ToneChromaticTunerCard(
    controller: GuitarRigController,
    tunerMute: Boolean,
    onToggleMute: () -> Unit,
) {
    val s = LocalAppStrings.current
    val telemetry by controller.telemetry.collectAsState()
    val inTune = telemetry.tunerValid && abs(telemetry.tunerCents) <= 3.0f
    val clampedCents = telemetry.tunerCents.coerceIn(-50f, 50f)
    val normalized = (clampedCents + 50f) / 100f
    val trackBg = MaterialTheme.colorScheme.surfaceContainerHighest

    Surface(
        shape = RoundedCornerShape(20.dp),
        color = MaterialTheme.colorScheme.surfaceContainerLow,
        border = BorderStroke(0.75.dp, MaterialTheme.colorScheme.outlineVariant.copy(alpha = 0.5f)),
        modifier = Modifier.fillMaxWidth(),
    ) {
        Column(
            modifier = Modifier.padding(13.dp),
            verticalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(10.dp),
            ) {
                Text(
                    text = if (telemetry.tunerValid) telemetry.tunerNoteLabel else "--",
                    fontSize = 28.sp,
                    fontWeight = FontWeight.ExtraBold,
                    fontFamily = FontFamily.Monospace,
                    color = if (inTune) ToneAccent.Emerald else MaterialTheme.colorScheme.onSurface,
                )
                Column(modifier = Modifier.weight(1f)) {
                    if (telemetry.tunerValid) {
                        Text(
                            text = String.format(Locale.US, "%.1f Hz", telemetry.tunerFrequencyHz),
                            style = MaterialTheme.typography.labelLarge.tnum(),
                            fontWeight = FontWeight.Bold,
                        )
                        Text(
                            text = if (inTune) {
                                s.toneTunerInTune
                            } else {
                                String.format(Locale.US, "%+.0f¢", telemetry.tunerCents)
                            },
                            style = MaterialTheme.typography.labelSmall.tnum(),
                            fontWeight = FontWeight.Bold,
                            color = if (inTune) ToneAccent.Emerald else ToneAccent.accentText(),
                        )
                    } else {
                        Text(
                            text = s.toneTunerTitle,
                            style = MaterialTheme.typography.labelLarge,
                            fontWeight = FontWeight.Bold,
                        )
                        Text(
                            text = s.toneTunerWaiting,
                            style = MaterialTheme.typography.labelSmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    }
                }
                ToneChipPill(
                    text = s.toneTunerMute,
                    active = tunerMute,
                    activeColor = ToneAccent.Crimson,
                    leadingIcon = if (tunerMute) Icons.AutoMirrored.Outlined.VolumeOff else Icons.AutoMirrored.Outlined.VolumeUp,
                    onClick = onToggleMute,
                )
            }

            // Cents deviation bar (-50..+50 cents)
            Canvas(
                modifier = Modifier
                    .fillMaxWidth()
                    .height(16.dp),
            ) {
                val w = size.width
                val h = size.height
                val barH = 8.dp.toPx()
                val barY = (h - barH) / 2f
                drawRoundRect(
                    color = trackBg,
                    topLeft = Offset(0f, barY),
                    size = Size(w, barH),
                    cornerRadius = CornerRadius(barH / 2f, barH / 2f),
                )
                // Center 0-cent tick
                drawRect(
                    color = ToneAccent.Emerald.copy(alpha = 0.85f),
                    topLeft = Offset(w * 0.5f - 1.25.dp.toPx(), 1.dp.toPx()),
                    size = Size(2.5.dp.toPx(), h - 2.dp.toPx()),
                )
                if (telemetry.tunerValid) {
                    val markerW = 14.dp.toPx()
                    val markerH = 12.dp.toPx()
                    val mx = (w * normalized - markerW / 2f).coerceIn(0f, (w - markerW).coerceAtLeast(0f))
                    drawRoundRect(
                        color = if (inTune) ToneAccent.Emerald else ToneAccent.Coral,
                        topLeft = Offset(mx, (h - markerH) / 2f),
                        size = Size(markerW, markerH),
                        cornerRadius = CornerRadius(markerH / 2f, markerH / 2f),
                    )
                }
            }
        }
    }
}

/** Isolated 30 Hz IN / OUT logarithmic dBFS meters (never invalidates parent ToneStudioScreen). */
@Composable
private fun ToneDualLevelMeters(
    controller: GuitarRigController,
    inputGainDb: Float,
    inputPreset: AndroidInputPreset,
    onClearClip: () -> Unit,
    onApplyQuickPad: (Float) -> Unit,
    onSwitchToCleanUsb: () -> Unit,
    onOpenIoSheet: () -> Unit,
) {
    val s = LocalAppStrings.current
    val telemetry by controller.telemetry.collectAsState()
    val hasTrim = abs(inputGainDb) >= 0.1f
    val isHalPreClip = telemetry.halPreClipActive
    val isHot = telemetry.inputClipped || isHalPreClip
    val canSwitchFromUnproc = isHalPreClip && inputPreset == AndroidInputPreset.UNPROCESSED
    Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .clickable(onClick = onClearClip),
            horizontalArrangement = Arrangement.spacedBy(10.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            SingleLevelMeter(
                label = "IN",
                level = telemetry.inputLevel,
                peakDb = telemetry.inputPeakDb,
                alertBadge = if (isHot) "CLIP" else null,
                alertColor = ToneAccent.Crimson,
                modifier = Modifier.weight(1f),
            )
            SingleLevelMeter(
                label = "OUT",
                level = telemetry.outputLevel,
                peakDb = telemetry.outputPeakDb,
                alertBadge = if (telemetry.limiterActive) "LIM" else null,
                alertColor = ToneAccent.Gold,
                modifier = Modifier.weight(1f),
            )
        }
        if (isHot || hasTrim) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(6.dp, Alignment.End),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                if (canSwitchFromUnproc) {
                    Surface(
                        shape = CircleShape,
                        color = ToneAccent.Coral.copy(alpha = 0.16f),
                        border = BorderStroke(0.75.dp, ToneAccent.Coral.copy(alpha = 0.55f)),
                        modifier = Modifier
                            .clip(CircleShape)
                            .clickable(onClick = onSwitchToCleanUsb),
                    ) {
                        Text(
                            text = s.toneMeterSwitchGenericBtn,
                            fontSize = 10.sp,
                            fontWeight = FontWeight.SemiBold,
                            color = ToneAccent.Coral,
                            modifier = Modifier.padding(horizontal = 8.dp, vertical = 2.dp),
                        )
                    }
                } else if (isHot && !isHalPreClip && inputGainDb > -12.0f) {
                    Surface(
                        shape = CircleShape,
                        color = ToneAccent.Coral.copy(alpha = 0.16f),
                        border = BorderStroke(0.75.dp, ToneAccent.Coral.copy(alpha = 0.55f)),
                        modifier = Modifier
                            .clip(CircleShape)
                            .clickable { onApplyQuickPad(-18f) },
                    ) {
                        Text(
                            text = s.toneMeterQuickPad18,
                            fontSize = 10.sp,
                            fontWeight = FontWeight.SemiBold,
                            color = ToneAccent.Coral,
                            modifier = Modifier.padding(horizontal = 8.dp, vertical = 2.dp),
                        )
                    }
                }
                val trimFormatted = String.format(Locale.US, "%+.1f dB", inputGainDb)
                val pillText = when {
                    isHalPreClip -> s.toneMeterHalClipAction
                    isHot -> if (hasTrim) "${s.toneMeterInputHotAction} ($trimFormatted)" else s.toneMeterInputHotAction
                    else -> s.fmt(s.toneMeterTrimChipTpl, trimFormatted)
                }
                Surface(
                    shape = CircleShape,
                    color = if (isHot) {
                        ToneAccent.Crimson.copy(alpha = 0.14f)
                    } else {
                        MaterialTheme.colorScheme.surfaceContainerHigh
                    },
                    border = BorderStroke(
                        0.75.dp,
                        if (isHot) {
                            ToneAccent.Crimson.copy(alpha = 0.45f)
                        } else {
                            MaterialTheme.colorScheme.outlineVariant.copy(alpha = 0.55f)
                        },
                    ),
                    modifier = Modifier
                        .clip(CircleShape)
                        .clickable(onClick = onOpenIoSheet),
                ) {
                    Text(
                        text = pillText,
                        fontSize = 10.sp,
                        fontWeight = FontWeight.SemiBold,
                        color = if (isHot) ToneAccent.Crimson else MaterialTheme.colorScheme.onSurfaceVariant,
                        modifier = Modifier.padding(horizontal = 8.dp, vertical = 2.dp),
                    )
                }
            }
        }
    }
}

@Composable
private fun SingleLevelMeter(
    label: String,
    level: Float,
    peakDb: Float,
    alertBadge: String?,
    alertColor: Color,
    modifier: Modifier = Modifier,
) {
    val clamped = level.coerceIn(0f, 1f)
    val trackBg = MaterialTheme.colorScheme.surfaceContainerHighest
    Row(
        modifier = modifier,
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(6.dp),
    ) {
        Text(
            text = label,
            fontSize = 10.sp,
            fontWeight = FontWeight.Bold,
            fontFamily = FontFamily.Monospace,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
            modifier = Modifier.width(24.dp),
        )
        Canvas(
            modifier = Modifier
                .weight(1f)
                .height(8.dp),
        ) {
            val r = size.height / 2f
            drawRoundRect(
                color = trackBg,
                size = size,
                cornerRadius = CornerRadius(r, r),
            )
            if (clamped > 0.002f) {
                val fillW = (size.width * clamped).coerceAtLeast(size.height * 0.5f)
                val gradient = Brush.horizontalGradient(
                    0.0f to ToneAccent.Emerald,
                    0.70f to ToneAccent.Emerald,
                    0.85f to ToneAccent.Gold,
                    0.95f to ToneAccent.Coral,
                    1.0f to ToneAccent.Crimson,
                    startX = 0f,
                    endX = size.width,
                )
                drawRoundRect(
                    brush = gradient,
                    size = Size(fillW, size.height),
                    cornerRadius = CornerRadius(r, r),
                )
            }
        }
        Box(
            modifier = Modifier.width(34.dp),
            contentAlignment = Alignment.CenterEnd,
        ) {
            if (alertBadge != null) {
                Surface(
                    shape = CircleShape,
                    color = alertColor,
                ) {
                    Text(
                        text = alertBadge,
                        fontSize = 8.5.sp,
                        fontWeight = FontWeight.ExtraBold,
                        fontFamily = FontFamily.Monospace,
                        color = Color.White,
                        modifier = Modifier.padding(horizontal = 4.dp, vertical = 1.dp),
                    )
                }
            } else {
                Text(
                    text = AudioMeterMath.formatDb(peakDb),
                    fontSize = 10.sp,
                    fontWeight = FontWeight.SemiBold,
                    fontFamily = FontFamily.Monospace,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    maxLines = 1,
                )
            }
        }
    }
}

@Composable
private fun SignalChainStrip(
    selectedBlock: ToneSignalBlock,
    state: GuitarRigUiState,
    controller: GuitarRigController,
    onSelectBlock: (ToneSignalBlock) -> Unit,
    onToggleBlock: (ToneSignalBlock) -> Unit,
) {
    val s = LocalAppStrings.current
    val p = state.editingPreset
    val blocks = ToneSignalBlock.entries

    Row(
        modifier = Modifier
            .fillMaxWidth()
            .horizontalScroll(rememberScrollState()),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        blocks.forEachIndexed { idx, block ->
            val selected = selectedBlock == block
            val enabled = when (block) {
                ToneSignalBlock.GATE -> p.gateEnabled
                ToneSignalBlock.DRIVE -> p.driveEnabled
                ToneSignalBlock.NAM -> p.ampEnabled
                ToneSignalBlock.CAB -> p.cabEnabled
                ToneSignalBlock.EQ -> p.eqEnabled || p.compEnabled
                ToneSignalBlock.SPACE -> p.spaceEnabled && (p.delayEnabled || p.reverbEnabled)
            }
            val title = when (block) {
                ToneSignalBlock.GATE -> s.toneBlockGate
                ToneSignalBlock.DRIVE -> s.toneBlockDrive
                ToneSignalBlock.NAM -> s.toneBlockNam
                ToneSignalBlock.CAB -> s.toneBlockCab
                ToneSignalBlock.EQ -> s.toneBlockEq
                ToneSignalBlock.SPACE -> s.toneBlockSpace
            }
            val subtitle = when (block) {
                ToneSignalBlock.GATE -> String.format(Locale.US, "%.0fdB", p.gateThresholdDb)
                ToneSignalBlock.DRIVE -> if (!p.driveEnabled) {
                    "OFF"
                } else {
                    when (p.driveMode) {
                        ToneDriveMode.BUILT_IN_TS808 -> "TS808"
                        ToneDriveMode.BUILT_IN_BD2 -> "BD-2"
                        ToneDriveMode.BUILT_IN_RAT -> "RAT"
                        ToneDriveMode.BUILT_IN_CLEAN_BOOST -> "Boost"
                        ToneDriveMode.PEDAL_NAM ->
                            controller.asset(p.pedalNamAssetId)?.stageLabel?.takeIf { it.isNotBlank() } ?: "NAM"
                    }
                }
                ToneSignalBlock.NAM -> {
                    val amp = controller.asset(p.ampNamAssetId)
                    amp?.stageLabel?.takeIf { it.isNotBlank() } ?: amp?.tags?.firstOrNull() ?: "AMP"
                }
                ToneSignalBlock.CAB -> {
                    if (!p.cabEnabled) "BYP"
                    else controller.asset(p.cabIrAssetId)?.tags?.firstOrNull() ?: "IR"
                }
                ToneSignalBlock.EQ -> if (p.compEnabled) "EQ+C" else "4-Band"
                ToneSignalBlock.SPACE -> when {
                    !p.spaceEnabled -> "OFF"
                    p.delayEnabled && p.reverbEnabled -> "Dly+Rev"
                    p.delayEnabled -> "Delay"
                    p.reverbEnabled -> "Reverb"
                    else -> "OFF"
                }
            }
            val icon: ImageVector = when (block) {
                ToneSignalBlock.GATE -> Icons.Outlined.Shield
                ToneSignalBlock.DRIVE -> Icons.Outlined.LocalFireDepartment
                ToneSignalBlock.NAM -> AmpCabinetIcon
                ToneSignalBlock.CAB -> Icons.Outlined.Speaker
                ToneSignalBlock.EQ -> Icons.Outlined.Equalizer
                ToneSignalBlock.SPACE -> Icons.Outlined.AutoAwesome
            }

            Surface(
                shape = RoundedCornerShape(15.dp),
                color = if (selected) {
                    ToneAccent.Coral.copy(alpha = 0.16f)
                } else {
                    MaterialTheme.colorScheme.surfaceContainerLow
                },
                border = BorderStroke(
                    if (selected) 1.5.dp else 0.75.dp,
                    if (selected) ToneAccent.Coral.copy(alpha = 0.65f) else MaterialTheme.colorScheme.outlineVariant.copy(alpha = 0.6f),
                ),
                modifier = Modifier
                    .size(width = 68.dp, height = 70.dp)
                    .alpha(if (enabled) 1f else 0.55f)
                    .clip(RoundedCornerShape(15.dp))
                    .combinedClickable(
                        onClick = { onSelectBlock(block) },
                        onDoubleClick = { onToggleBlock(block) },
                        onLongClick = { onToggleBlock(block) },
                    ),
            ) {
                Column(
                    modifier = Modifier
                        .fillMaxSize()
                        .padding(horizontal = 4.dp, vertical = 6.dp),
                    horizontalAlignment = Alignment.CenterHorizontally,
                    verticalArrangement = Arrangement.SpaceBetween,
                ) {
                    Box(modifier = Modifier.fillMaxWidth()) {
                        Icon(
                            imageVector = icon,
                            contentDescription = title,
                            tint = when {
                                !enabled -> MaterialTheme.colorScheme.onSurfaceVariant
                                selected -> ToneAccent.accentText()
                                else -> MaterialTheme.colorScheme.onSurface
                            },
                            modifier = Modifier
                                .size(20.dp)
                                .align(Alignment.Center),
                        )
                        Box(
                            modifier = Modifier
                                .align(Alignment.TopEnd)
                                .padding(end = 4.dp),
                        ) {
                            ToneBadgeDot(
                                color = if (enabled) ToneAccent.Emerald else MaterialTheme.colorScheme.outline,
                                sizeDp = 6f,
                            )
                        }
                    }
                    Text(
                        text = title,
                        fontSize = 10.5.sp,
                        fontWeight = FontWeight.Bold,
                        color = if (selected) ToneAccent.accentText() else MaterialTheme.colorScheme.onSurface,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                    Text(
                        text = subtitle,
                        fontSize = 8.5.sp,
                        fontFamily = FontFamily.Monospace,
                        fontWeight = FontWeight.SemiBold,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                }
            }

            if (idx < blocks.lastIndex) {
                Box(
                    modifier = Modifier
                        .width(10.dp)
                        .height(2.dp)
                        .background(MaterialTheme.colorScheme.outlineVariant),
                )
            }
        }
    }
}

@Composable
internal fun ToneMixSliderRow(
    label: String,
    value: Float,
    onValueChange: (Float) -> Unit,
    modifier: Modifier = Modifier,
) {
    Row(
        modifier = modifier.fillMaxWidth(),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        Text(
            text = label,
            style = MaterialTheme.typography.labelMedium,
            fontWeight = FontWeight.Bold,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
            modifier = Modifier.width(62.dp),
        )
        Slider(
            value = value.coerceIn(0f, 1.5f),
            onValueChange = onValueChange,
            valueRange = 0f..1.5f,
            colors = SliderDefaults.colors(
                thumbColor = ToneAccent.Coral,
                activeTrackColor = ToneAccent.Coral,
            ),
            modifier = Modifier
                .weight(1f)
                .height(32.dp),
        )
        Text(
            text = "${(value * 100f).roundToInt()}%",
            style = MaterialTheme.typography.labelSmall.tnum(),
            fontWeight = FontWeight.SemiBold,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
            modifier = Modifier.width(38.dp),
        )
    }
}

@Composable
private fun DiAuditionCard(
    state: GuitarRigUiState,
    controller: GuitarRigController,
) {
    val s = LocalAppStrings.current
    val isAuditioning = state.auditionMode != ToneAuditionMode.LIVE_INPUT

    Surface(
        shape = RoundedCornerShape(20.dp),
        color = MaterialTheme.colorScheme.surfaceContainerLow,
        border = BorderStroke(0.75.dp, MaterialTheme.colorScheme.outlineVariant.copy(alpha = 0.5f)),
        modifier = Modifier.fillMaxWidth(),
    ) {
        Column(
            modifier = Modifier.padding(13.dp),
            verticalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                Icon(
                    imageVector = Icons.Outlined.GraphicEq,
                    contentDescription = null,
                    tint = ToneAccent.accentText(),
                    modifier = Modifier.size(18.dp),
                )
                Column(modifier = Modifier.weight(1f)) {
                    Text(
                        text = s.toneAuditionTitle,
                        style = MaterialTheme.typography.labelLarge,
                        fontWeight = FontWeight.Bold,
                    )
                    Text(
                        text = s.toneAuditionSubtitle,
                        style = MaterialTheme.typography.labelSmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                }
                if (isAuditioning) {
                    ToneChipPill(
                        text = s.toneAuditionStop,
                        active = true,
                        activeColor = ToneAccent.Crimson,
                        leadingIcon = Icons.Outlined.Stop,
                        onClick = { controller.setAuditionMode(ToneAuditionMode.LIVE_INPUT) },
                    )
                }
            }

            // 4 Studio DI Riff Buttons (work 100% offline without USB or RECORD_AUDIO!)
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                val riffs = listOf(
                    ToneAuditionMode.BUILT_IN_JROCK to s.toneAuditionJRock,
                    ToneAuditionMode.BUILT_IN_LEAD to s.toneAuditionLead,
                    ToneAuditionMode.BUILT_IN_BLUES to s.toneAuditionBlues,
                    ToneAuditionMode.BUILT_IN_CLEAN to s.toneAuditionClean,
                )
                riffs.forEach { (mode, label) ->
                    val active = state.auditionMode == mode
                    ToneChipPill(
                        text = label,
                        active = active,
                        leadingIcon = if (active) Icons.Outlined.Stop else Icons.Outlined.PlayArrow,
                        onClick = {
                            controller.setAuditionMode(if (active) ToneAuditionMode.LIVE_INPUT else mode)
                        },
                        modifier = Modifier.weight(1f),
                    )
                }
            }

            // Isolated 30 Hz Recorded DI Controls
            ToneRecordedDIRow(
                isRecordingDI = state.isRecordingDI,
                auditionMode = state.auditionMode,
                controller = controller,
            )
        }
    }
}

@Composable
private fun ToneRecordedDIRow(
    isRecordingDI: Boolean,
    auditionMode: ToneAuditionMode,
    controller: GuitarRigController,
) {
    val s = LocalAppStrings.current
    val telemetry by controller.telemetry.collectAsState()
    val hasRecorded = telemetry.recordedDISeconds >= 0.3f
    val playingRec = auditionMode == ToneAuditionMode.RECORDED_DI

    Row(
        modifier = Modifier.fillMaxWidth(),
        horizontalArrangement = Arrangement.spacedBy(8.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Surface(
            shape = RoundedCornerShape(12.dp),
            color = if (isRecordingDI) ToneAccent.Crimson else MaterialTheme.colorScheme.surfaceContainerHigh,
            modifier = Modifier
                .weight(1f)
                .height(38.dp)
                .clip(RoundedCornerShape(12.dp))
                .clickable { controller.toggleRecordDI() },
        ) {
            Row(
                modifier = Modifier.padding(horizontal = 10.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.Center,
            ) {
                ToneBadgeDot(color = if (isRecordingDI) Color.White else ToneAccent.Crimson, sizeDp = 7f)
                Spacer(Modifier.width(6.dp))
                Text(
                    text = if (isRecordingDI) {
                        String.format(Locale.US, "%s %.1fs", s.toneAuditionStopRec, telemetry.recordedDISeconds)
                    } else {
                        s.toneAuditionRecord
                    },
                    style = MaterialTheme.typography.labelMedium.tnum(),
                    fontWeight = FontWeight.Bold,
                    color = if (isRecordingDI) Color.White else MaterialTheme.colorScheme.onSurface,
                    maxLines = 1,
                )
            }
        }

        Surface(
            shape = RoundedCornerShape(12.dp),
            color = if (playingRec) ToneAccent.Coral else MaterialTheme.colorScheme.surfaceContainerHigh,
            modifier = Modifier
                .weight(1f)
                .height(38.dp)
                .alpha(if (hasRecorded) 1f else 0.42f)
                .clip(RoundedCornerShape(12.dp))
                .clickable(enabled = hasRecorded) {
                    controller.setAuditionMode(if (playingRec) ToneAuditionMode.LIVE_INPUT else ToneAuditionMode.RECORDED_DI)
                },
        ) {
            Row(
                modifier = Modifier.padding(horizontal = 10.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.Center,
            ) {
                Icon(
                    imageVector = if (playingRec) Icons.Outlined.Stop else Icons.Outlined.PlayArrow,
                    contentDescription = null,
                    tint = if (playingRec) Color.White else MaterialTheme.colorScheme.onSurface,
                    modifier = Modifier.size(16.dp),
                )
                Spacer(Modifier.width(4.dp))
                Text(
                    text = if (hasRecorded) {
                        String.format(Locale.US, "%s (%.1fs)", s.toneAuditionPlayRec, telemetry.recordedDISeconds)
                    } else {
                        s.toneAuditionPlayRec
                    },
                    style = MaterialTheme.typography.labelMedium.tnum(),
                    fontWeight = FontWeight.Bold,
                    color = if (playingRec) Color.White else MaterialTheme.colorScheme.onSurface,
                    maxLines = 1,
                )
            }
        }

        if (hasRecorded) {
            Surface(
                shape = RoundedCornerShape(12.dp),
                color = MaterialTheme.colorScheme.surfaceContainerHigh,
                modifier = Modifier
                    .size(38.dp)
                    .clip(RoundedCornerShape(12.dp))
                    .clickable { controller.clearRecordedDI() },
            ) {
                Box(contentAlignment = Alignment.Center) {
                    Icon(
                        imageVector = Icons.Outlined.DeleteOutline,
                        contentDescription = s.delete,
                        tint = MaterialTheme.colorScheme.error,
                        modifier = Modifier.size(18.dp),
                    )
                }
            }
        }
    }
}
