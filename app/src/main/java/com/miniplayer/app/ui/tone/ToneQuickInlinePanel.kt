@file:OptIn(androidx.compose.foundation.ExperimentalFoundationApi::class)

package com.miniplayer.app.ui.tone

import android.net.Uri
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.ArrowForward
import androidx.compose.material.icons.automirrored.outlined.Undo
import androidx.compose.material.icons.outlined.Close
import androidx.compose.material.icons.outlined.ContentCut
import androidx.compose.material.icons.outlined.Download
import androidx.compose.material.icons.outlined.Edit
import androidx.compose.material.icons.outlined.ExpandLess
import androidx.compose.material.icons.outlined.ExpandMore
import androidx.compose.material.icons.outlined.PushPin
import androidx.compose.material.icons.outlined.Share
import androidx.compose.material.icons.outlined.Timeline
import androidx.compose.material.icons.outlined.Tune
import androidx.compose.material.icons.outlined.WarningAmber
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Surface
import androidx.compose.material3.Switch
import androidx.compose.material3.SwitchDefaults
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.miniplayer.app.core.model.PracticeMath
import com.miniplayer.app.core.tone.GuitarRigController
import com.miniplayer.app.core.tone.SongToneSection
import com.miniplayer.app.core.tone.TonePackCatalog
import com.miniplayer.app.ui.LocalAppStrings
import com.miniplayer.app.ui.LocalResolvedLanguage
import com.miniplayer.app.ui.components.AmpCabinetIcon
import com.miniplayer.app.ui.theme.tnum
import java.util.Locale

/**
 * Compact 36dp Live Guitar Preset Strip inside Practice Mode:
 * `[● Amp Guitar] [Section/Pin + Active Preset Name + X.Xms ▾]`
 */
@Composable
fun PracticeToneStrip(
    controller: GuitarRigController,
    expanded: Boolean,
    onToggleExpanded: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val s = LocalAppStrings.current
    val state by controller.uiState.collectAsState()

    Row(
        modifier = modifier.fillMaxWidth(),
        horizontalArrangement = Arrangement.spacedBy(7.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        // 1-tap Live Guitar Monitoring toggle
        Surface(
            shape = CircleShape,
            color = if (state.liveMonitorEnabled) ToneAccent.Emerald else MaterialTheme.colorScheme.surfaceContainerHigh,
            border = BorderStroke(
                0.75.dp,
                if (state.liveMonitorEnabled) Color.White.copy(alpha = 0.28f) else MaterialTheme.colorScheme.outlineVariant.copy(alpha = 0.6f),
            ),
            modifier = Modifier
                .height(36.dp)
                .clip(CircleShape)
                .clickable { controller.toggleLiveMonitor() },
        ) {
            Row(
                modifier = Modifier.padding(horizontal = 10.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(5.dp),
            ) {
                ToneBadgeDot(
                    color = when {
                        state.liveMonitorEnabled -> Color.White
                        state.feedbackSafetyBlocked -> ToneAccent.Crimson
                        else -> MaterialTheme.colorScheme.onSurfaceVariant
                    },
                    sizeDp = 6.5f,
                )
                Icon(
                    imageVector = AmpCabinetIcon,
                    contentDescription = null,
                    tint = if (state.liveMonitorEnabled) Color.White else MaterialTheme.colorScheme.onSurface,
                    modifier = Modifier.size(14.dp),
                )
                Text(
                    text = if (state.liveMonitorEnabled) s.tonePracticeGuitarOn else s.tonePracticeGuitarOff,
                    fontSize = 11.sp,
                    fontWeight = FontWeight.Bold,
                    color = if (state.liveMonitorEnabled) Color.White else MaterialTheme.colorScheme.onSurface,
                    maxLines = 1,
                )
            }
        }

        // Preset & Inline Panel Toggle Pill
        Surface(
            shape = CircleShape,
            color = if (expanded) {
                ToneAccent.Coral.copy(alpha = 0.16f)
            } else {
                MaterialTheme.colorScheme.surfaceContainerHigh
            },
            border = BorderStroke(
                0.75.dp,
                if (expanded) ToneAccent.Coral.copy(alpha = 0.5f) else MaterialTheme.colorScheme.outlineVariant.copy(alpha = 0.6f),
            ),
            modifier = Modifier
                .weight(1f)
                .height(36.dp)
                .clip(CircleShape)
                .clickable(onClick = onToggleExpanded),
        ) {
            Row(
                modifier = Modifier.padding(horizontal = 11.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                val activeSec = state.activeArrangementSection
                if (activeSec != null) {
                    Surface(shape = CircleShape, color = ToneAccent.Coral) {
                        Text(
                            text = activeSec.label,
                            fontSize = 9.5.sp,
                            fontWeight = FontWeight.Bold,
                            color = Color.White,
                            maxLines = 1,
                            modifier = Modifier.padding(horizontal = 6.dp, vertical = 1.dp),
                        )
                    }
                } else if (state.isActivePresetBoundToCurrentTrack) {
                    Icon(
                        imageVector = Icons.Outlined.PushPin,
                        contentDescription = null,
                        tint = ToneAccent.accentText(),
                        modifier = Modifier.size(12.dp),
                    )
                }

                Text(
                    text = state.editingPreset.name,
                    fontSize = 11.5.sp,
                    fontWeight = FontWeight.Bold,
                    color = if (expanded) ToneAccent.accentText() else MaterialTheme.colorScheme.onSurface,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.weight(1f),
                )

                if (state.liveMonitorEnabled && state.routeSummary.roundTripLatencyMs > 0.1) {
                    Text(
                        text = String.format(Locale.US, "%.1fms", state.routeSummary.roundTripLatencyMs),
                        fontSize = 10.sp,
                        fontWeight = FontWeight.Bold,
                        fontFamily = FontFamily.Monospace,
                        color = ToneAccent.Emerald,
                    )
                }

                Icon(
                    imageVector = if (expanded) Icons.Outlined.ExpandLess else Icons.Outlined.ExpandMore,
                    contentDescription = null,
                    tint = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.size(16.dp),
                )
            }
        }
    }
}

/**
 * Expandable Practice Mode Guitar Tone & Song Arrangement inline panel:
 * - Preset picker pill -> `TonePresetPickerSheet`
 * - Quick Open Amp Studio button
 * - Unsaved changes banner (Revert + Save / Save As)
 * - Feedback safety warning
 * - Guitar & Backing Mix 0–150% sliders
 * - Pin active tone preset to track toggle
 * - Song Tone Arrangement timeline (auto-switch, per-section jump/tone picker/rename/merge-delete,
 *   Split Here button, `.playarr` import & export)
 */
@Composable
fun ToneQuickInlinePanel(
    controller: GuitarRigController,
    currentPositionMs: Long,
    durationMs: Long,
    onOpenAmpStudio: () -> Unit,
    onImportInterchangeUri: (Uri, Boolean) -> Unit,
    onEmitMessage: (String) -> Unit,
    modifier: Modifier = Modifier,
) {
    val s = LocalAppStrings.current
    val lang = LocalResolvedLanguage.current
    val state by controller.uiState.collectAsState()
    val context = LocalContext.current

    var showPresetPicker by remember { mutableStateOf(false) }
    var pickingToneForSection by remember { mutableStateOf<SongToneSection?>(null) }
    var renamingSection by remember { mutableStateOf<SongToneSection?>(null) }
    var renameSectionInput by remember { mutableStateOf("") }
    var showSaveAsDialog by remember { mutableStateOf(false) }
    var saveAsInput by remember { mutableStateOf("") }

    val importArrangementLauncher = rememberLauncherForActivityResult(
        contract = ActivityResultContracts.OpenDocument(),
    ) { uri ->
        if (uri != null) {
            onImportInterchangeUri(uri, true)
        }
    }

    val isBuiltIn = state.editingPreset.isBuiltIn
    val arrangement = state.currentTrackArrangement
    val sections = arrangement?.sections.orEmpty()
    val autoSwitchOn = arrangement?.autoSwitchEnabled ?: false
    val canSplit = controller.canSplitSectionAt(currentPositionMs, durationMs)

    Surface(
        shape = RoundedCornerShape(18.dp),
        color = MaterialTheme.colorScheme.surfaceContainerHigh,
        border = BorderStroke(0.75.dp, MaterialTheme.colorScheme.outlineVariant.copy(alpha = 0.5f)),
        modifier = modifier.fillMaxWidth(),
    ) {
        Column(
            modifier = Modifier.padding(12.dp),
            verticalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            // Top Row: Preset Picker Pill + Open Amp Studio Button
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                Surface(
                    shape = CircleShape,
                    color = MaterialTheme.colorScheme.surfaceContainerLow,
                    border = BorderStroke(0.75.dp, MaterialTheme.colorScheme.outlineVariant.copy(alpha = 0.6f)),
                    modifier = Modifier
                        .weight(1f, fill = false)
                        .clip(CircleShape)
                        .clickable { showPresetPicker = true },
                ) {
                    Row(
                        modifier = Modifier.padding(horizontal = 10.dp, vertical = 6.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(5.dp),
                    ) {
                        ToneBadgeDot(
                            color = if (state.liveMonitorEnabled) ToneAccent.Emerald else ToneAccent.Coral,
                            sizeDp = 7f,
                        )
                        Text(
                            text = state.editingPreset.name,
                            style = MaterialTheme.typography.labelLarge,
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
                                fontSize = 9.sp,
                                fontWeight = FontWeight.Bold,
                                color = if (isBuiltIn) MaterialTheme.colorScheme.onSurfaceVariant else ToneAccent.Violet,
                                modifier = Modifier.padding(horizontal = 5.dp, vertical = 1.dp),
                            )
                        }
                        Icon(
                            imageVector = Icons.Outlined.ExpandMore,
                            contentDescription = s.tonePresetPickerTitle,
                            tint = MaterialTheme.colorScheme.onSurfaceVariant,
                            modifier = Modifier.size(15.dp),
                        )
                    }
                }

                Spacer(Modifier.weight(1f))

                ToneChipPill(
                    text = s.tonePracticeOpenStudio,
                    active = false,
                    leadingIcon = Icons.AutoMirrored.Outlined.ArrowForward,
                    onClick = onOpenAmpStudio,
                )
            }

            // Unsaved Edits Banner
            if (state.hasUnsavedChanges) {
                Surface(
                    shape = RoundedCornerShape(12.dp),
                    color = ToneAccent.Coral.copy(alpha = 0.12f),
                    modifier = Modifier.fillMaxWidth(),
                ) {
                    Row(
                        modifier = Modifier.padding(horizontal = 10.dp, vertical = 6.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(6.dp),
                    ) {
                        ToneBadgeDot(color = ToneAccent.Coral, sizeDp = 6f)
                        Text(
                            text = if (isBuiltIn) s.tonePresetBuiltInUnsaved else s.tonePresetUnsaved,
                            style = MaterialTheme.typography.labelSmall,
                            fontWeight = FontWeight.SemiBold,
                            color = ToneAccent.accentText(),
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                            modifier = Modifier.weight(1f),
                        )
                        ToneChipPill(
                            text = s.tonePresetRevertShort,
                            active = false,
                            leadingIcon = Icons.AutoMirrored.Outlined.Undo,
                            onClick = { controller.revertUnsavedChanges() },
                        )
                        if (isBuiltIn) {
                            ToneChipPill(
                                text = s.tonePresetSaveAsShort,
                                active = true,
                                onClick = {
                                    saveAsInput = "${state.editingPreset.name} Custom"
                                    showSaveAsDialog = true
                                },
                            )
                        } else {
                            ToneChipPill(
                                text = s.save,
                                active = true,
                                onClick = { controller.saveCurrentPreset() },
                            )
                        }
                    }
                }
            }

            // Feedback Safety Guard Warning
            if (state.feedbackSafetyBlocked) {
                Surface(
                    shape = RoundedCornerShape(10.dp),
                    color = ToneAccent.Crimson.copy(alpha = 0.14f),
                    modifier = Modifier.fillMaxWidth(),
                ) {
                    Row(
                        modifier = Modifier.padding(8.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        Icon(
                            imageVector = Icons.Outlined.WarningAmber,
                            contentDescription = null,
                            tint = ToneAccent.Crimson,
                            modifier = Modifier.size(16.dp),
                        )
                        Text(
                            text = s.toneFeedbackGuardMessage,
                            style = MaterialTheme.typography.bodySmall,
                            color = ToneAccent.Crimson,
                        )
                    }
                }
            }

            // Short Preset Description
            val desc = state.editingPreset.description(lang)
            if (desc.isNotBlank()) {
                Text(
                    text = desc,
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    maxLines = 2,
                    overflow = TextOverflow.Ellipsis,
                )
            }

            HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant.copy(alpha = 0.5f))

            // Guitar & Backing Mix 0–150%
            Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                ToneMixSliderRow(
                    label = s.tonePracticeGuitarLevel,
                    value = state.ioSettings.guitarMixLevel,
                    onValueChange = { v -> controller.updateIOSettings { it.copy(guitarMixLevel = v) } },
                )
                ToneMixSliderRow(
                    label = s.tonePracticeBackingLevel,
                    value = state.ioSettings.backingMixLevel,
                    onValueChange = { v -> controller.updateIOSettings { it.copy(backingMixLevel = v) } },
                )
            }

            // Pin Active Preset to Track Toggle
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .clickable {
                        val wasBound = state.isActivePresetBoundToCurrentTrack
                        controller.toggleBindPresetToCurrentTrack()
                        onEmitMessage(
                            if (wasBound) {
                                s.tonePracticeUnboundBanner
                            } else {
                                s.fmt(s.tonePracticeBoundBannerTpl, state.editingPreset.name)
                            },
                        )
                    },
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                Icon(
                    imageVector = Icons.Outlined.PushPin,
                    contentDescription = null,
                    tint = if (state.isActivePresetBoundToCurrentTrack) {
                        ToneAccent.accentText()
                    } else {
                        MaterialTheme.colorScheme.onSurfaceVariant
                    },
                    modifier = Modifier.size(16.dp),
                )
                Text(
                    text = s.tonePracticeBindTrack,
                    style = MaterialTheme.typography.labelLarge,
                    modifier = Modifier.weight(1f),
                )
                Switch(
                    checked = state.isActivePresetBoundToCurrentTrack,
                    onCheckedChange = {
                        val wasBound = state.isActivePresetBoundToCurrentTrack
                        controller.toggleBindPresetToCurrentTrack()
                        onEmitMessage(
                            if (wasBound) {
                                s.tonePracticeUnboundBanner
                            } else {
                                s.fmt(s.tonePracticeBoundBannerTpl, state.editingPreset.name)
                            },
                        )
                    },
                    colors = SwitchDefaults.colors(
                        checkedThumbColor = Color.White,
                        checkedTrackColor = ToneAccent.Coral,
                    ),
                )
            }

            HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant.copy(alpha = 0.5f))

            // Song Tone Arrangement Section List
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                Icon(
                    imageVector = Icons.Outlined.Timeline,
                    contentDescription = null,
                    tint = ToneAccent.accentText(),
                    modifier = Modifier.size(16.dp),
                )
                Text(
                    text = s.toneArrangementTitle,
                    style = MaterialTheme.typography.labelLarge,
                    fontWeight = FontWeight.Bold,
                    modifier = Modifier.weight(1f),
                )
                Text(
                    text = s.toneArrangementAutoSwitch,
                    style = MaterialTheme.typography.labelSmall,
                    fontWeight = FontWeight.Bold,
                    color = if (autoSwitchOn) ToneAccent.accentText() else MaterialTheme.colorScheme.onSurfaceVariant,
                )
                Switch(
                    checked = autoSwitchOn,
                    onCheckedChange = { controller.toggleArrangementAutoSwitch() },
                    colors = SwitchDefaults.colors(
                        checkedThumbColor = Color.White,
                        checkedTrackColor = ToneAccent.Emerald,
                    ),
                )
            }

            if (sections.isEmpty()) {
                Text(
                    text = s.toneArrangementEmptyHint,
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            } else {
                Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    sections.forEach { sec ->
                        val isCurrent = state.activeArrangementSectionId == sec.id
                        var menuOpen by remember { mutableStateOf(false) }

                        Row(
                            modifier = Modifier.fillMaxWidth(),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(6.dp),
                        ) {
                            Box(modifier = Modifier.weight(1f)) {
                                Surface(
                                    shape = RoundedCornerShape(10.dp),
                                    color = if (isCurrent) ToneAccent.Coral else MaterialTheme.colorScheme.surfaceContainerLow,
                                    modifier = Modifier
                                        .fillMaxWidth()
                                        .height(34.dp)
                                        .clip(RoundedCornerShape(10.dp))
                                        .combinedClickable(
                                            onClick = { controller.jumpToArrangementSection(sec) },
                                            onLongClick = { menuOpen = true },
                                        ),
                                ) {
                                    Row(
                                        modifier = Modifier.padding(horizontal = 10.dp),
                                        verticalAlignment = Alignment.CenterVertically,
                                        horizontalArrangement = Arrangement.spacedBy(6.dp),
                                    ) {
                                        ToneBadgeDot(
                                            color = if (isCurrent) Color.White else ToneAccent.Coral,
                                            sizeDp = 6f,
                                        )
                                        Text(
                                            text = sec.label,
                                            style = MaterialTheme.typography.labelMedium,
                                            fontWeight = FontWeight.Bold,
                                            color = if (isCurrent) Color.White else MaterialTheme.colorScheme.onSurface,
                                            maxLines = 1,
                                            overflow = TextOverflow.Ellipsis,
                                        )
                                        val endText = if (sec.endMs > sec.startMs) {
                                            PracticeMath.formatTimeMs(sec.endMs, includeTenths = true)
                                        } else {
                                            "∞"
                                        }
                                        Text(
                                            text = "${PracticeMath.formatTimeMs(sec.startMs, includeTenths = true)}–$endText",
                                            fontSize = 10.sp,
                                            fontFamily = FontFamily.Monospace,
                                            color = if (isCurrent) {
                                                Color.White.copy(alpha = 0.9f)
                                            } else {
                                                MaterialTheme.colorScheme.onSurfaceVariant
                                            },
                                            maxLines = 1,
                                        )
                                    }
                                }

                                DropdownMenu(
                                    expanded = menuOpen,
                                    onDismissRequest = { menuOpen = false },
                                ) {
                                    DropdownMenuItem(
                                        text = { Text(s.practiceSectionPickToneAction) },
                                        leadingIcon = { Icon(Icons.Outlined.Tune, contentDescription = null) },
                                        onClick = {
                                            menuOpen = false
                                            pickingToneForSection = sec
                                        },
                                    )
                                    DropdownMenuItem(
                                        text = { Text(s.practiceSectionRenameAction) },
                                        leadingIcon = { Icon(Icons.Outlined.Edit, contentDescription = null) },
                                        onClick = {
                                            menuOpen = false
                                            renameSectionInput = sec.label
                                            renamingSection = sec
                                        },
                                    )
                                    DropdownMenuItem(
                                        text = { Text(s.practiceSectionMergeDeleteAction, color = MaterialTheme.colorScheme.error) },
                                        leadingIcon = {
                                            Icon(
                                                Icons.Outlined.Close,
                                                contentDescription = null,
                                                tint = MaterialTheme.colorScheme.error,
                                            )
                                        },
                                        onClick = {
                                            menuOpen = false
                                            controller.deleteArrangementSection(sec.id)
                                        },
                                    )
                                }
                            }

                            // Per-section Preset Pill
                            Surface(
                                shape = RoundedCornerShape(9.dp),
                                color = MaterialTheme.colorScheme.surfaceContainerLow,
                                border = BorderStroke(0.75.dp, MaterialTheme.colorScheme.outlineVariant.copy(alpha = 0.6f)),
                                modifier = Modifier
                                    .height(34.dp)
                                    .clip(RoundedCornerShape(9.dp))
                                    .clickable { pickingToneForSection = sec },
                            ) {
                                Row(
                                    modifier = Modifier.padding(horizontal = 8.dp),
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.spacedBy(3.dp),
                                ) {
                                    Text(
                                        text = sec.presetName.ifBlank { state.editingPreset.name },
                                        fontSize = 10.5.sp,
                                        fontWeight = FontWeight.SemiBold,
                                        maxLines = 1,
                                        overflow = TextOverflow.Ellipsis,
                                    )
                                    Icon(
                                        imageVector = Icons.Outlined.ExpandMore,
                                        contentDescription = s.practiceSectionPickToneAction,
                                        modifier = Modifier.size(13.dp),
                                    )
                                }
                            }

                            // Merge-Remove Section button
                            Surface(
                                shape = RoundedCornerShape(9.dp),
                                color = MaterialTheme.colorScheme.surfaceContainerLow,
                                modifier = Modifier
                                    .size(34.dp)
                                    .clip(RoundedCornerShape(9.dp))
                                    .clickable { controller.deleteArrangementSection(sec.id) },
                            ) {
                                Box(contentAlignment = Alignment.Center) {
                                    Icon(
                                        imageVector = Icons.Outlined.Close,
                                        contentDescription = s.practiceSectionMergeDeleteAction,
                                        tint = MaterialTheme.colorScheme.onSurfaceVariant,
                                        modifier = Modifier.size(15.dp),
                                    )
                                }
                            }
                        }
                    }
                }
            }

            // Arrangement Footer Actions: Split Here + Import / Export .playarr
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                ToneChipPill(
                    text = s.practiceSplitSectionHere,
                    active = canSplit,
                    enabled = canSplit,
                    leadingIcon = Icons.Outlined.ContentCut,
                    onClick = {
                        val created = controller.splitArrangementSectionAtPlayhead(
                            overridePositionMs = currentPositionMs,
                            overrideDurationMs = durationMs,
                        )
                        if (created != null) {
                            onEmitMessage(
                                s.fmt(
                                    s.practiceSplitAddedBannerTpl,
                                    PracticeMath.formatTimeMs(currentPositionMs, includeTenths = true),
                                    created.label,
                                ),
                            )
                        }
                    },
                )
                Spacer(Modifier.weight(1f))
                ToneChipPill(
                    text = s.toneArrangementImport,
                    active = false,
                    leadingIcon = Icons.Outlined.Download,
                    onClick = { importArrangementLauncher.launch(arrayOf("*/*")) },
                )
                ToneChipPill(
                    text = s.toneArrangementExport,
                    active = false,
                    enabled = sections.isNotEmpty(),
                    leadingIcon = Icons.Outlined.Share,
                    onClick = {
                        controller.exportCurrentArrangementToCacheFile()?.let { file ->
                            shareExportedToneFile(context, file)
                        }
                    },
                )
            }
        }
    }

    if (showPresetPicker) {
        TonePresetPickerSheet(
            controller = controller,
            onDismiss = { showPresetPicker = false },
            onImportInterchangeUri = { uri -> onImportInterchangeUri(uri, false) },
            initialCustomTab = !state.editingPreset.isBuiltIn,
        )
    }

    pickingToneForSection?.let { sec ->
        val matched = sec.presetId?.let { id ->
            val norm = TonePackCatalog.canonicalUuid(id)
            state.presets.firstOrNull { TonePackCatalog.canonicalUuid(it.id) == norm }
        }
        TonePresetPickerSheet(
            controller = controller,
            onDismiss = { pickingToneForSection = null },
            onImportInterchangeUri = { uri -> onImportInterchangeUri(uri, false) },
            initialCustomTab = matched?.let { !it.isBuiltIn } ?: false,
            selectedPresetId = sec.presetId,
            onSelectPreset = { preset ->
                controller.updateArrangementSectionPreset(sec.id, preset)
            },
        )
    }

    renamingSection?.let { sec ->
        AlertDialog(
            onDismissRequest = { renamingSection = null },
            title = { Text(s.practiceSectionRenameAction) },
            text = {
                OutlinedTextField(
                    value = renameSectionInput,
                    onValueChange = { renameSectionInput = it },
                    placeholder = { Text(s.practiceSectionRenamePlaceholder) },
                    singleLine = true,
                    modifier = Modifier.fillMaxWidth(),
                )
            },
            confirmButton = {
                Button(
                    onClick = {
                        if (renameSectionInput.isNotBlank()) {
                            controller.renameArrangementSection(sec.id, renameSectionInput.trim())
                            renamingSection = null
                        }
                    },
                    enabled = renameSectionInput.isNotBlank(),
                ) { Text(s.save) }
            },
            dismissButton = {
                TextButton(onClick = { renamingSection = null }) { Text(s.cancel) }
            },
        )
    }

    if (showSaveAsDialog) {
        AlertDialog(
            onDismissRequest = { showSaveAsDialog = false },
            title = { Text(s.tonePresetSaveAs) },
            text = {
                OutlinedTextField(
                    value = saveAsInput,
                    onValueChange = { saveAsInput = it },
                    placeholder = { Text(s.tonePresetSaveAsPlaceholder) },
                    singleLine = true,
                    modifier = Modifier.fillMaxWidth(),
                )
            },
            confirmButton = {
                Button(
                    onClick = {
                        if (saveAsInput.isNotBlank()) {
                            controller.saveAsNewPreset(saveAsInput.trim())
                            showSaveAsDialog = false
                        }
                    },
                    enabled = saveAsInput.isNotBlank(),
                ) { Text(s.save) }
            },
            dismissButton = {
                TextButton(onClick = { showSaveAsDialog = false }) { Text(s.cancel) }
            },
        )
    }
}
