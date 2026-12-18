@file:OptIn(androidx.compose.material3.ExperimentalMaterial3Api::class)

package com.miniplayer.app.ui.tone

import android.net.Uri
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Cable
import androidx.compose.material.icons.outlined.CheckCircle
import androidx.compose.material.icons.outlined.Close
import androidx.compose.material.icons.outlined.ContentCopy
import androidx.compose.material.icons.outlined.DeleteOutline
import androidx.compose.material.icons.outlined.Download
import androidx.compose.material.icons.outlined.Edit
import androidx.compose.material.icons.outlined.FolderOpen
import androidx.compose.material.icons.outlined.Headphones
import androidx.compose.material.icons.outlined.Lock
import androidx.compose.material.icons.outlined.Public
import androidx.compose.material.icons.outlined.RadioButtonUnchecked
import androidx.compose.material.icons.outlined.Search
import androidx.compose.material.icons.outlined.Share
import androidx.compose.material.icons.outlined.Tune
import androidx.compose.material.icons.outlined.Usb
import androidx.compose.material.icons.outlined.WarningAmber
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Surface
import androidx.compose.material3.Switch
import androidx.compose.material3.SwitchDefaults
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.miniplayer.app.core.tone.AndroidInputPreset
import com.miniplayer.app.core.tone.AudioInterfacePreset
import com.miniplayer.app.core.tone.AudioMeterMath
import com.miniplayer.app.core.tone.GuitarRigController
import com.miniplayer.app.core.tone.ToneAssetDescriptor
import com.miniplayer.app.core.tone.ToneAssetFamily
import com.miniplayer.app.core.tone.ToneAssetKind
import com.miniplayer.app.core.tone.ToneDriveMode
import com.miniplayer.app.core.tone.TonePackCatalog
import com.miniplayer.app.core.tone.TonePreset
import com.miniplayer.app.ui.LocalAppStrings
import com.miniplayer.app.ui.LocalResolvedLanguage
import com.miniplayer.app.ui.components.ToneAssetArtwork
import com.miniplayer.app.ui.theme.tnum
import java.util.Locale
import kotlin.math.abs
import kotlin.math.roundToInt
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch

// MARK: - 1. Tabbed Tone Preset Picker Sheet (Built-in Read-Only vs Custom Editable)

@Composable
fun TonePresetPickerSheet(
    controller: GuitarRigController,
    onDismiss: () -> Unit,
    onImportInterchangeUri: (Uri) -> Unit,
    initialCustomTab: Boolean = false,
    selectedPresetId: String? = null,
    onSelectPreset: ((TonePreset) -> Unit)? = null,
) {
    val s = LocalAppStrings.current
    val lang = LocalResolvedLanguage.current
    val state by controller.uiState.collectAsState()
    val context = LocalContext.current
    val sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)

    var selectedTabIndex by remember { mutableIntStateOf(if (initialCustomTab) 1 else 0) }
    var saveAsSource by remember { mutableStateOf<TonePreset?>(null) }
    var saveAsInput by remember { mutableStateOf("") }
    var renameTarget by remember { mutableStateOf<TonePreset?>(null) }
    var renameInput by remember { mutableStateOf("") }
    var deleteTarget by remember { mutableStateOf<TonePreset?>(null) }

    val importLauncher = rememberLauncherForActivityResult(
        contract = ActivityResultContracts.OpenDocument(),
    ) { uri ->
        if (uri != null) {
            onImportInterchangeUri(uri)
            selectedTabIndex = 1
        }
    }

    val effectiveSelectedId = TonePackCatalog.canonicalUuid(selectedPresetId ?: state.editingPreset.id)

    ModalBottomSheet(
        onDismissRequest = onDismiss,
        sheetState = sheetState,
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .heightIn(max = 640.dp)
                .padding(horizontal = 16.dp)
                .padding(bottom = 24.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            // Header
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Text(
                    text = s.tonePresetPickerTitle,
                    style = MaterialTheme.typography.titleLarge,
                    fontWeight = FontWeight.Bold,
                )
                TextButton(onClick = onDismiss) {
                    Text(s.close)
                }
            }

            // 2-Tab Segmented Switcher: Built-in / Custom
            Surface(
                shape = RoundedCornerShape(16.dp),
                color = MaterialTheme.colorScheme.surfaceContainerHigh,
                modifier = Modifier.fillMaxWidth(),
            ) {
                Row(
                    modifier = Modifier.padding(4.dp),
                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                ) {
                    PresetTabChip(
                        title = s.tonePresetTabBuiltIn,
                        count = state.builtInPresets.size,
                        selected = selectedTabIndex == 0,
                        icon = Icons.Outlined.Lock,
                        onClick = { selectedTabIndex = 0 },
                        modifier = Modifier.weight(1f),
                    )
                    PresetTabChip(
                        title = s.tonePresetTabCustom,
                        count = state.customPresets.size,
                        selected = selectedTabIndex == 1,
                        icon = Icons.Outlined.Tune,
                        onClick = { selectedTabIndex = 1 },
                        modifier = Modifier.weight(1f),
                    )
                }
            }

            if (selectedTabIndex == 0) {
                // Built-in Read-Only Tab
                Surface(
                    shape = RoundedCornerShape(12.dp),
                    color = MaterialTheme.colorScheme.surfaceContainerHigh,
                    modifier = Modifier.fillMaxWidth(),
                ) {
                    Row(
                        modifier = Modifier.padding(horizontal = 12.dp, vertical = 8.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        Icon(
                            imageVector = Icons.Outlined.Lock,
                            contentDescription = null,
                            tint = ToneAccent.accentText(),
                            modifier = Modifier.size(16.dp),
                        )
                        Text(
                            text = s.tonePresetPickerBuiltInNotice,
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    }
                }

                LazyColumn(
                    modifier = Modifier.weight(1f, fill = false),
                    verticalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    items(state.builtInPresets, key = { it.id }) { preset ->
                        PresetListCard(
                            preset = preset,
                            isActive = TonePackCatalog.canonicalUuid(preset.id) == effectiveSelectedId,
                            chainSummary = buildSignalChainSummary(preset, controller),
                            description = preset.description(lang),
                            onSelect = {
                                if (onSelectPreset != null) {
                                    onSelectPreset(preset)
                                } else {
                                    controller.selectPreset(preset.id)
                                }
                                onDismiss()
                            },
                            onDuplicate = {
                                val src = if (TonePackCatalog.canonicalUuid(preset.id) ==
                                    TonePackCatalog.canonicalUuid(state.editingPreset.id)
                                ) {
                                    state.editingPreset
                                } else {
                                    preset
                                }
                                saveAsSource = src
                                saveAsInput = "${src.name} Custom"
                            },
                            onRename = null,
                            onExport = {
                                controller.exportPresetsToCacheFile(
                                    onlyCurrent = false,
                                    embedCustomAssets = false,
                                )?.let { shareExportedToneFile(context, it) }
                            },
                            onDelete = null,
                        )
                    }
                }
            } else {
                // Custom Presets Tab
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    Button(
                        onClick = {
                            saveAsSource = state.editingPreset
                            saveAsInput = "${state.editingPreset.name} Custom"
                        },
                        colors = ButtonDefaults.buttonColors(containerColor = ToneAccent.Coral),
                        modifier = Modifier.weight(1f),
                        contentPadding = PaddingValues(horizontal = 10.dp, vertical = 10.dp),
                    ) {
                        Icon(Icons.Outlined.ContentCopy, contentDescription = null, modifier = Modifier.size(16.dp))
                        Spacer(Modifier.width(6.dp))
                        Text(
                            text = s.tonePresetSaveCurrentAsCustom,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                            style = MaterialTheme.typography.labelMedium,
                        )
                    }
                    OutlinedButton(
                        onClick = { importLauncher.launch(arrayOf("*/*")) },
                        contentPadding = PaddingValues(horizontal = 12.dp, vertical = 10.dp),
                    ) {
                        Icon(Icons.Outlined.Download, contentDescription = null, modifier = Modifier.size(16.dp))
                        Spacer(Modifier.width(4.dp))
                        Text(s.toneImportLocalFile, style = MaterialTheme.typography.labelMedium)
                    }
                }

                if (state.customPresets.isEmpty()) {
                    Surface(
                        shape = RoundedCornerShape(16.dp),
                        color = MaterialTheme.colorScheme.surfaceContainerLow,
                        modifier = Modifier.fillMaxWidth(),
                    ) {
                        Column(
                            modifier = Modifier
                                .fillMaxWidth()
                                .padding(horizontal = 20.dp, vertical = 28.dp),
                            horizontalAlignment = Alignment.CenterHorizontally,
                            verticalArrangement = Arrangement.spacedBy(8.dp),
                        ) {
                            Icon(
                                imageVector = Icons.Outlined.Tune,
                                contentDescription = null,
                                tint = MaterialTheme.colorScheme.onSurfaceVariant,
                                modifier = Modifier.size(32.dp),
                            )
                            Text(
                                text = s.tonePresetCustomEmptyTitle,
                                style = MaterialTheme.typography.titleSmall,
                                fontWeight = FontWeight.Bold,
                            )
                            Text(
                                text = s.tonePresetCustomEmptyHint,
                                style = MaterialTheme.typography.bodySmall,
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                                textAlign = TextAlign.Center,
                            )
                        }
                    }
                } else {
                    LazyColumn(
                        modifier = Modifier.weight(1f, fill = false),
                        verticalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        items(state.customPresets, key = { it.id }) { preset ->
                            PresetListCard(
                                preset = preset,
                                isActive = TonePackCatalog.canonicalUuid(preset.id) == effectiveSelectedId,
                                chainSummary = buildSignalChainSummary(preset, controller),
                                description = preset.description(lang),
                                onSelect = {
                                    if (onSelectPreset != null) {
                                        onSelectPreset(preset)
                                    } else {
                                        controller.selectPreset(preset.id)
                                    }
                                    onDismiss()
                                },
                                onDuplicate = {
                                    saveAsSource = preset
                                    saveAsInput = "${preset.name} Copy"
                                },
                                onRename = {
                                    renameTarget = preset
                                    renameInput = preset.name
                                },
                                onExport = {
                                    controller.selectPreset(preset.id)
                                    controller.exportPresetsToCacheFile(
                                        onlyCurrent = true,
                                        embedCustomAssets = true,
                                    )?.let { shareExportedToneFile(context, it) }
                                },
                                onDelete = { deleteTarget = preset },
                            )
                        }
                    }
                }
            }
        }
    }

    // Save As Dialog
    saveAsSource?.let { source ->
        AlertDialog(
            onDismissRequest = { saveAsSource = null },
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
                        val trimmed = saveAsInput.trim()
                        if (trimmed.isNotEmpty()) {
                            controller.duplicatePreset(source, trimmed)
                            selectedTabIndex = 1
                            saveAsSource = null
                        }
                    },
                    enabled = saveAsInput.isNotBlank(),
                ) { Text(s.save) }
            },
            dismissButton = {
                TextButton(onClick = { saveAsSource = null }) { Text(s.cancel) }
            },
        )
    }

    // Rename Dialog (Custom only)
    renameTarget?.let { target ->
        AlertDialog(
            onDismissRequest = { renameTarget = null },
            title = { Text(s.rename) },
            text = {
                OutlinedTextField(
                    value = renameInput,
                    onValueChange = { renameInput = it },
                    placeholder = { Text(s.tonePresetSaveAsPlaceholder) },
                    singleLine = true,
                    modifier = Modifier.fillMaxWidth(),
                )
            },
            confirmButton = {
                Button(
                    onClick = {
                        val trimmed = renameInput.trim()
                        if (trimmed.isNotEmpty()) {
                            controller.renamePreset(target.id, trimmed)
                            renameTarget = null
                        }
                    },
                    enabled = renameInput.isNotBlank(),
                ) { Text(s.save) }
            },
            dismissButton = {
                TextButton(onClick = { renameTarget = null }) { Text(s.cancel) }
            },
        )
    }

    // Delete Confirmation Dialog (Custom only)
    deleteTarget?.let { target ->
        AlertDialog(
            onDismissRequest = { deleteTarget = null },
            title = { Text(s.fmt(s.tonePresetDeleteConfirmTitleTpl, target.name)) },
            text = { Text(s.tonePresetDeleteConfirmMsg) },
            confirmButton = {
                Button(
                    onClick = {
                        controller.deletePreset(target.id)
                        deleteTarget = null
                    },
                    colors = ButtonDefaults.buttonColors(containerColor = MaterialTheme.colorScheme.error),
                ) { Text(s.delete) }
            },
            dismissButton = {
                TextButton(onClick = { deleteTarget = null }) { Text(s.cancel) }
            },
        )
    }
}

@Composable
private fun PresetTabChip(
    title: String,
    count: Int,
    selected: Boolean,
    icon: androidx.compose.ui.graphics.vector.ImageVector,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
) {
    Surface(
        shape = RoundedCornerShape(12.dp),
        color = if (selected) ToneAccent.Coral else Color.Transparent,
        modifier = modifier
            .height(38.dp)
            .clip(RoundedCornerShape(12.dp))
            .clickable(onClick = onClick),
    ) {
        Row(
            modifier = Modifier.padding(horizontal = 10.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.Center,
        ) {
            Icon(
                imageVector = icon,
                contentDescription = null,
                tint = if (selected) Color.White else MaterialTheme.colorScheme.onSurface,
                modifier = Modifier.size(14.dp),
            )
            Spacer(Modifier.width(6.dp))
            Text(
                text = title,
                style = MaterialTheme.typography.labelLarge,
                fontWeight = FontWeight.Bold,
                color = if (selected) Color.White else MaterialTheme.colorScheme.onSurface,
            )
            Spacer(Modifier.width(6.dp))
            Surface(
                shape = CircleShape,
                color = if (selected) Color.White.copy(alpha = 0.24f) else MaterialTheme.colorScheme.surfaceContainerHighest,
            ) {
                Text(
                    text = count.toString(),
                    style = MaterialTheme.typography.labelSmall.tnum(),
                    fontWeight = FontWeight.Bold,
                    color = if (selected) Color.White else MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.padding(horizontal = 6.dp, vertical = 1.dp),
                )
            }
        }
    }
}

@Composable
private fun PresetListCard(
    preset: TonePreset,
    isActive: Boolean,
    chainSummary: String,
    description: String,
    onSelect: () -> Unit,
    onDuplicate: () -> Unit,
    onRename: (() -> Unit)?,
    onExport: (() -> Unit)?,
    onDelete: (() -> Unit)?,
) {
    val s = LocalAppStrings.current
    val dotColor = if (!preset.isBuiltIn) ToneAccent.Violet else ToneAccent.categoryColor(preset.category)

    Surface(
        shape = RoundedCornerShape(16.dp),
        color = if (isActive) {
            ToneAccent.Coral.copy(alpha = 0.12f)
        } else {
            MaterialTheme.colorScheme.surfaceContainerLow
        },
        border = BorderStroke(
            if (isActive) 1.25.dp else 0.75.dp,
            if (isActive) ToneAccent.Coral.copy(alpha = 0.55f) else MaterialTheme.colorScheme.outlineVariant.copy(alpha = 0.5f),
        ),
        modifier = Modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(16.dp))
            .clickable(onClick = onSelect),
    ) {
        Column(
            modifier = Modifier.padding(12.dp),
            verticalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                ToneBadgeDot(color = dotColor, sizeDp = 8f)
                Column(modifier = Modifier.weight(1f)) {
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(6.dp),
                    ) {
                        Text(
                            text = preset.name,
                            style = MaterialTheme.typography.titleSmall,
                            fontWeight = FontWeight.Bold,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                            modifier = Modifier.weight(1f, fill = false),
                        )
                        if (isActive) {
                            Surface(
                                shape = CircleShape,
                                color = ToneAccent.Coral,
                            ) {
                                Text(
                                    text = s.tonePresetActiveBadge,
                                    fontSize = 9.5.sp,
                                    fontWeight = FontWeight.Bold,
                                    color = Color.White,
                                    modifier = Modifier.padding(horizontal = 6.dp, vertical = 1.dp),
                                )
                            }
                        }
                    }
                    if (chainSummary.isNotBlank()) {
                        Text(
                            text = chainSummary,
                            style = MaterialTheme.typography.labelSmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                        )
                    }
                }

                // Duplicate / Save As (both Built-in and Custom)
                IconButton(onClick = onDuplicate, modifier = Modifier.size(34.dp)) {
                    Icon(
                        imageVector = Icons.Outlined.ContentCopy,
                        contentDescription = s.tonePresetSaveAs,
                        modifier = Modifier.size(17.dp),
                    )
                }
                if (!preset.isBuiltIn && onRename != null) {
                    IconButton(onClick = onRename, modifier = Modifier.size(34.dp)) {
                        Icon(
                            imageVector = Icons.Outlined.Edit,
                            contentDescription = s.rename,
                            modifier = Modifier.size(17.dp),
                        )
                    }
                }
                if (!preset.isBuiltIn && onExport != null) {
                    IconButton(onClick = onExport, modifier = Modifier.size(34.dp)) {
                        Icon(
                            imageVector = Icons.Outlined.Share,
                            contentDescription = s.tonePresetExportCurrent,
                            modifier = Modifier.size(17.dp),
                        )
                    }
                }
                if (!preset.isBuiltIn && onDelete != null) {
                    IconButton(onClick = onDelete, modifier = Modifier.size(34.dp)) {
                        Icon(
                            imageVector = Icons.Outlined.DeleteOutline,
                            contentDescription = s.delete,
                            tint = MaterialTheme.colorScheme.error,
                            modifier = Modifier.size(17.dp),
                        )
                    }
                }
            }

            if (description.isNotBlank()) {
                Text(
                    text = description,
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
        }
    }
}

private fun buildSignalChainSummary(preset: TonePreset, controller: GuitarRigController): String {
    val parts = ArrayList<String>(3)
    if (preset.driveEnabled) {
        when (preset.driveMode) {
            ToneDriveMode.BUILT_IN_TS808 -> parts.add("TS808")
            ToneDriveMode.BUILT_IN_BD2 -> parts.add("BD-2")
            ToneDriveMode.BUILT_IN_RAT -> parts.add("RAT 2")
            ToneDriveMode.BUILT_IN_CLEAN_BOOST -> parts.add("Boost")
            ToneDriveMode.PEDAL_NAM -> controller.asset(preset.pedalNamAssetId)?.let { parts.add(it.name) }
        }
    }
    if (preset.ampEnabled) {
        controller.asset(preset.ampNamAssetId)?.let { parts.add(it.name) }
    }
    if (preset.cabEnabled) {
        controller.asset(preset.cabIrAssetId)?.let { parts.add(it.name) }
    }
    return parts.joinToString(" → ")
}

// MARK: - 2. Grouped Gear Family Asset Picker Sheet

@Composable
fun ToneAssetPickerSheet(
    slot: ToneAssetKind,
    controller: GuitarRigController,
    onOpenTone3000: () -> Unit,
    onDismiss: () -> Unit,
) {
    val s = LocalAppStrings.current
    val lang = LocalResolvedLanguage.current
    val state by controller.uiState.collectAsState()
    val scope = rememberCoroutineScope()
    val sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)

    var searchQuery by remember { mutableStateOf("") }

    val importLocalLauncher = rememberLauncherForActivityResult(
        contract = ActivityResultContracts.OpenDocument(),
    ) { uri ->
        if (uri != null) {
            scope.launch {
                controller.importLocalToneUri(uri = uri, targetSlot = slot)
                onDismiss()
            }
        }
    }

    val title = when (slot) {
        ToneAssetKind.AMP, ToneAssetKind.FULL_RIG -> s.toneAssetPickerAmpTitle
        ToneAssetKind.PEDAL -> s.toneAssetPickerPedalTitle
        ToneAssetKind.IR -> s.toneAssetPickerIrTitle
    }

    val selectedAssetId = when (slot) {
        ToneAssetKind.AMP, ToneAssetKind.FULL_RIG -> state.editingPreset.ampNamAssetId
        ToneAssetKind.PEDAL -> state.editingPreset.pedalNamAssetId
        ToneAssetKind.IR -> state.editingPreset.cabIrAssetId
    }

    fun filterFamilies(raw: List<ToneAssetDescriptor>): List<ToneAssetFamily> {
        val families = ToneAssetFamily.group(raw)
        val q = searchQuery.trim().lowercase(Locale.ROOT)
        if (q.isEmpty()) return families
        return families.filter { fam ->
            fam.name.lowercase(Locale.ROOT).contains(q) ||
                fam.author.lowercase(Locale.ROOT).contains(q) ||
                fam.stages.any { a ->
                    a.name.lowercase(Locale.ROOT).contains(q) ||
                        a.displayStageLabel.lowercase(Locale.ROOT).contains(q) ||
                        a.summary(lang).lowercase(Locale.ROOT).contains(q) ||
                        a.tags.any { it.lowercase(Locale.ROOT).contains(q) }
                }
        }
    }

    val builtInRaw = remember(slot) {
        when (slot) {
            ToneAssetKind.AMP, ToneAssetKind.FULL_RIG -> TonePackCatalog.builtInAmps
            ToneAssetKind.PEDAL -> TonePackCatalog.builtInPedals
            ToneAssetKind.IR -> TonePackCatalog.builtInIRs
        }
    }
    val customRaw = remember(state.customAssets, slot) {
        state.customAssets.filter { asset ->
            when (slot) {
                ToneAssetKind.AMP, ToneAssetKind.FULL_RIG ->
                    asset.kind == ToneAssetKind.AMP || asset.kind == ToneAssetKind.FULL_RIG
                ToneAssetKind.PEDAL -> asset.kind == ToneAssetKind.PEDAL
                ToneAssetKind.IR -> asset.kind == ToneAssetKind.IR
            }
        }
    }

    val builtInFamilies = remember(builtInRaw, searchQuery, lang) { filterFamilies(builtInRaw) }
    val customFamilies = remember(customRaw, searchQuery, lang) { filterFamilies(customRaw) }

    ModalBottomSheet(
        onDismissRequest = onDismiss,
        sheetState = sheetState,
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .heightIn(max = 660.dp)
                .padding(horizontal = 16.dp)
                .padding(bottom = 24.dp),
            verticalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Text(
                    text = title,
                    style = MaterialTheme.typography.titleLarge,
                    fontWeight = FontWeight.Bold,
                )
                TextButton(onClick = onDismiss) { Text(s.close) }
            }

            OutlinedTextField(
                value = searchQuery,
                onValueChange = { searchQuery = it },
                placeholder = { Text(s.tone3000SearchPlaceholder) },
                leadingIcon = { Icon(Icons.Outlined.Search, contentDescription = null) },
                trailingIcon = if (searchQuery.isNotEmpty()) {
                    {
                        IconButton(onClick = { searchQuery = "" }) {
                            Icon(Icons.Outlined.Close, contentDescription = s.clear)
                        }
                    }
                } else {
                    null
                },
                singleLine = true,
                shape = RoundedCornerShape(14.dp),
                modifier = Modifier.fillMaxWidth(),
            )

            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                Button(
                    onClick = {
                        onDismiss()
                        onOpenTone3000()
                    },
                    colors = ButtonDefaults.buttonColors(containerColor = ToneAccent.Coral),
                    modifier = Modifier.weight(1f),
                ) {
                    Icon(Icons.Outlined.Public, contentDescription = null, modifier = Modifier.size(16.dp))
                    Spacer(Modifier.width(6.dp))
                    Text(s.toneOpenTone3000, maxLines = 1, overflow = TextOverflow.Ellipsis)
                }
                OutlinedButton(
                    onClick = { importLocalLauncher.launch(arrayOf("*/*")) },
                    modifier = Modifier.weight(1f),
                ) {
                    Icon(Icons.Outlined.FolderOpen, contentDescription = null, modifier = Modifier.size(16.dp))
                    Spacer(Modifier.width(6.dp))
                    Text(s.toneImportLocalFile, maxLines = 1, overflow = TextOverflow.Ellipsis)
                }
            }

            LazyColumn(
                modifier = Modifier.weight(1f, fill = false),
                verticalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                if (customFamilies.isNotEmpty()) {
                    item(key = "hdr_custom") {
                        Text(
                            text = s.toneAssetSectionCustom,
                            style = MaterialTheme.typography.labelLarge,
                            fontWeight = FontWeight.Bold,
                            color = MaterialTheme.colorScheme.primary,
                            modifier = Modifier.padding(top = 4.dp, bottom = 2.dp),
                        )
                    }
                    items(customFamilies, key = { "custom_${it.id}_${it.kind}" }) { family ->
                        GearFamilyCard(
                            family = family,
                            slot = slot,
                            selectedAssetId = selectedAssetId,
                            deletable = true,
                            controller = controller,
                            onSelectStage = { stage ->
                                val targetSlot = if (slot == ToneAssetKind.AMP || slot == ToneAssetKind.FULL_RIG) {
                                    stage.kind
                                } else {
                                    slot
                                }
                                controller.selectStage(stage, targetSlot)
                                onDismiss()
                            },
                            onDeleteFamily = {
                                family.stages.forEach { st -> controller.removeCustomAsset(st.id) }
                            },
                        )
                    }
                }

                item(key = "hdr_builtin") {
                    Text(
                        text = s.toneAssetSectionBuiltIn,
                        style = MaterialTheme.typography.labelLarge,
                        fontWeight = FontWeight.Bold,
                        color = MaterialTheme.colorScheme.primary,
                        modifier = Modifier.padding(top = 6.dp, bottom = 2.dp),
                    )
                }
                items(builtInFamilies, key = { "builtin_${it.id}_${it.kind}" }) { family ->
                    GearFamilyCard(
                        family = family,
                        slot = slot,
                        selectedAssetId = selectedAssetId,
                        deletable = false,
                        controller = controller,
                        onSelectStage = { stage ->
                            val targetSlot = if (slot == ToneAssetKind.AMP || slot == ToneAssetKind.FULL_RIG) {
                                stage.kind
                            } else {
                                slot
                            }
                            controller.selectStage(stage, targetSlot)
                            onDismiss()
                        },
                        onDeleteFamily = {},
                    )
                }
            }
        }
    }
}

@Composable
private fun GearFamilyCard(
    family: ToneAssetFamily,
    slot: ToneAssetKind,
    selectedAssetId: String?,
    deletable: Boolean,
    controller: GuitarRigController,
    onSelectStage: (ToneAssetDescriptor) -> Unit,
    onDeleteFamily: () -> Unit,
) {
    val s = LocalAppStrings.current
    val lang = LocalResolvedLanguage.current
    val selectedStage = family.stages.firstOrNull { it.id == selectedAssetId }
    val isActive = selectedStage != null
    val displayAsset = selectedStage ?: family.representative
    val summary = displayAsset.summary(lang)

    // Accurate displayAsset.kind badge (Full Rig vs Amp/Pedal NAM A2 vs IR WAV)
    val kindBadge = when {
        displayAsset.kind == ToneAssetKind.FULL_RIG -> "Full Rig"
        family.stages.any { it.architecture == "NAM A2" } -> "NAM A2"
        else -> displayAsset.architecture
    }

    val allTags = remember(family) {
        val seen = LinkedHashSet<String>()
        for (st in family.stages) {
            for (tag in st.tags) {
                seen.add(tag)
                if (seen.size >= 4) break
            }
            if (seen.size >= 4) break
        }
        seen.toList()
    }

    Surface(
        shape = RoundedCornerShape(16.dp),
        color = if (isActive) ToneAccent.Coral.copy(alpha = 0.12f) else MaterialTheme.colorScheme.surfaceContainerLow,
        border = BorderStroke(
            if (isActive) 1.25.dp else 0.75.dp,
            if (isActive) ToneAccent.Coral.copy(alpha = 0.55f) else MaterialTheme.colorScheme.outlineVariant.copy(alpha = 0.5f),
        ),
        modifier = Modifier.fillMaxWidth(),
    ) {
        Column(
            modifier = Modifier.padding(12.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .clickable { onSelectStage(displayAsset) },
                verticalAlignment = Alignment.Top,
                horizontalArrangement = Arrangement.spacedBy(10.dp),
            ) {
                Box {
                    ToneAssetArtwork(
                        asset = displayAsset,
                        localImageFile = controller.assetImageFile(displayAsset),
                        remoteImageUrl = displayAsset.remoteImageUrl,
                        size = 44.dp,
                    )
                    if (isActive) {
                        Icon(
                            imageVector = Icons.Outlined.CheckCircle,
                            contentDescription = null,
                            tint = ToneAccent.Coral,
                            modifier = Modifier
                                .size(16.dp)
                                .align(Alignment.BottomEnd),
                        )
                    }
                }

                Column(
                    modifier = Modifier.weight(1f),
                    verticalArrangement = Arrangement.spacedBy(2.dp),
                ) {
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(6.dp),
                    ) {
                        Text(
                            text = family.name,
                            style = MaterialTheme.typography.titleSmall,
                            fontWeight = FontWeight.Bold,
                            color = if (isActive) ToneAccent.accentText() else MaterialTheme.colorScheme.onSurface,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                            modifier = Modifier.weight(1f, fill = false),
                        )
                        if (family.isMultiStage) {
                            Surface(
                                shape = CircleShape,
                                color = ToneAccent.Coral.copy(alpha = 0.16f),
                            ) {
                                Text(
                                    text = s.fmt(s.toneFamilyStageCountTpl, family.stages.size),
                                    fontSize = 9.5.sp,
                                    fontWeight = FontWeight.Bold,
                                    color = ToneAccent.accentText(),
                                    modifier = Modifier.padding(horizontal = 6.dp, vertical = 1.dp),
                                )
                            }
                        }
                    }

                    Text(
                        text = family.author,
                        style = MaterialTheme.typography.labelSmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )

                    if (summary.isNotBlank()) {
                        Text(
                            text = summary,
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    }

                    if (allTags.isNotEmpty()) {
                        Row(horizontalArrangement = Arrangement.spacedBy(5.dp)) {
                            allTags.forEach { tag ->
                                Surface(
                                    shape = CircleShape,
                                    color = MaterialTheme.colorScheme.surfaceContainerHigh,
                                ) {
                                    Text(
                                        text = tag,
                                        fontSize = 9.5.sp,
                                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                                        modifier = Modifier.padding(horizontal = 6.dp, vertical = 2.dp),
                                    )
                                }
                            }
                        }
                    }
                }

                Column(horizontalAlignment = Alignment.End) {
                    Surface(
                        shape = CircleShape,
                        color = if (displayAsset.kind == ToneAssetKind.FULL_RIG) {
                            ToneAccent.Emerald.copy(alpha = 0.18f)
                        } else {
                            MaterialTheme.colorScheme.surfaceContainerHigh
                        },
                    ) {
                        Text(
                            text = kindBadge,
                            fontSize = 9.5.sp,
                            fontWeight = FontWeight.Bold,
                            color = if (displayAsset.kind == ToneAssetKind.FULL_RIG) {
                                ToneAccent.Emerald
                            } else {
                                MaterialTheme.colorScheme.onSurfaceVariant
                            },
                            modifier = Modifier.padding(horizontal = 7.dp, vertical = 3.dp),
                        )
                    }
                    if (deletable) {
                        IconButton(onClick = onDeleteFamily, modifier = Modifier.size(30.dp)) {
                            Icon(
                                imageVector = Icons.Outlined.DeleteOutline,
                                contentDescription = s.delete,
                                tint = MaterialTheme.colorScheme.error,
                                modifier = Modifier.size(16.dp),
                            )
                        }
                    }
                }
            }

            // Inline clickable stage selector strip for multi-stage Gear Families
            if (family.isMultiStage) {
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .horizontalScroll(rememberScrollState()),
                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                ) {
                    family.stages.forEach { stage ->
                        val stageActive = stage.id == selectedAssetId
                        ToneChipPill(
                            text = stage.displayStageLabel,
                            active = stageActive,
                            onClick = { onSelectStage(stage) },
                        )
                    }
                }
            }
        }
    }
}

// MARK: - 3. Audio I/O & Interface Calibration Sheet (incl. OnePlus/ColorOS OTG Hint & RT Perf)

@Composable
fun AudioRouteCalibrationSheet(
    controller: GuitarRigController,
    onDismiss: () -> Unit,
) {
    val s = LocalAppStrings.current
    val lang = LocalResolvedLanguage.current
    val state by controller.uiState.collectAsState()
    val sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)
    val bufferOptions = remember { listOf(32, 64, 128, 256) }

    LaunchedEffect(Unit) {
        controller.refreshAudioRoute(autoRecognizeInterface = false)
    }

    val route = state.routeSummary
    val io = state.ioSettings
    var nativeStatus by remember { mutableStateOf(controller.ampEngine.getAudioStatus()) }
    LaunchedEffect(state.liveMonitorEnabled, state.routeSummary, io.bufferFrames, io.inputPreset) {
        while (isActive) {
            nativeStatus = controller.ampEngine.getAudioStatus()
            delay(500L)
        }
    }

    ModalBottomSheet(
        onDismissRequest = onDismiss,
        sheetState = sheetState,
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .heightIn(max = 680.dp)
                .verticalScroll(rememberScrollState())
                .padding(horizontal = 16.dp)
                .padding(bottom = 28.dp),
            verticalArrangement = Arrangement.spacedBy(14.dp),
        ) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Text(
                    text = s.toneIoSheetTitle,
                    style = MaterialTheme.typography.titleLarge,
                    fontWeight = FontWeight.Bold,
                )
                TextButton(onClick = onDismiss) { Text(s.toneDone) }
            }

            // Active Route Card
            Surface(
                shape = RoundedCornerShape(18.dp),
                color = MaterialTheme.colorScheme.surfaceContainerLow,
                modifier = Modifier.fillMaxWidth(),
            ) {
                Column(
                    modifier = Modifier.padding(14.dp),
                    verticalArrangement = Arrangement.spacedBy(10.dp),
                ) {
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        Icon(
                            imageVector = if (route.isUSBInterface) Icons.Outlined.Cable else Icons.Outlined.Headphones,
                            contentDescription = null,
                            tint = if (route.isUSBInterface) ToneAccent.Emerald else ToneAccent.accentText(),
                            modifier = Modifier.size(18.dp),
                        )
                        Text(
                            text = s.toneIoRouteHeader,
                            style = MaterialTheme.typography.labelLarge,
                            fontWeight = FontWeight.Bold,
                            modifier = Modifier.weight(1f),
                        )
                        if (route.roundTripLatencyMs > 0.1) {
                            Surface(
                                shape = CircleShape,
                                color = ToneAccent.Emerald.copy(alpha = 0.16f),
                            ) {
                                Text(
                                    text = String.format(Locale.US, "%.1f ms", route.roundTripLatencyMs),
                                    style = MaterialTheme.typography.labelSmall.tnum(),
                                    fontWeight = FontWeight.Bold,
                                    color = ToneAccent.Emerald,
                                    modifier = Modifier.padding(horizontal = 8.dp, vertical = 3.dp),
                                )
                            }
                        }
                    }

                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        RouteMetricTile(
                            label = "IN",
                            value = route.inputName.ifBlank { s.toneNoInterfaceShort },
                            modifier = Modifier.weight(1f),
                        )
                        RouteMetricTile(
                            label = "OUT",
                            value = route.outputName,
                            modifier = Modifier.weight(1f),
                        )
                    }

                    Text(
                        text = String.format(
                            Locale.US,
                            "%.1f kHz · %d ch IN · %d frames",
                            route.sampleRateHz / 1000.0,
                            route.inputChannelCount,
                            io.bufferFrames,
                        ),
                        style = MaterialTheme.typography.labelSmall.tnum(),
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )

                    // Real-Time AAudio Telemetry Readout
                    val perfModeStr = when {
                        nativeStatus.directUsbActive -> "DIRECT_USB"
                        nativeStatus.outputLowLatency -> "LOW_LATENCY"
                        else -> "STANDARD"
                    }
                    val sharingStr = when {
                        nativeStatus.directUsbActive -> "UAC${nativeStatus.directUsbUacVersion}/${nativeStatus.directUsbPacketsPerUrb}ms"
                        nativeStatus.inputSharingExclusive && nativeStatus.outputSharingExclusive -> "EXCL"
                        nativeStatus.inputSharingExclusive -> "EXCL/SH"
                        nativeStatus.outputSharingExclusive -> "SH/EXCL"
                        nativeStatus.inputMMapUsed || nativeStatus.outputMMapUsed -> "MMAP/SH"
                        else -> "SHARED"
                    }
                    Text(
                        text = "${s.toneIoPerfHeader}: " + s.fmt(
                            s.toneIoPerfSummaryTpl,
                            perfModeStr,
                            sharingStr,
                            nativeStatus.outputBurstFrames,
                            nativeStatus.ringUnderruns + nativeStatus.outputXRuns,
                        ),
                        style = MaterialTheme.typography.labelSmall.tnum(),
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                    if (nativeStatus.running) {
                        val fmtText = if (
                            nativeStatus.inputHardwareFormat > 0 &&
                            nativeStatus.inputHardwareFormat != nativeStatus.inputFormatActual
                        ) {
                            "${nativeStatus.inputFormatLabel}(hw:${nativeStatus.inputHardwareFormatLabel})"
                        } else {
                            nativeStatus.inputFormatLabel
                        }
                        val adpfText = if (nativeStatus.adpfActive) "ADPF ON" else "ADPF --"
                        Text(
                            text = s.fmt(
                                s.toneIoCaptureDetailTpl,
                                nativeStatus.inputPresetLabel,
                                fmtText,
                                adpfText,
                            ),
                            style = MaterialTheme.typography.labelSmall.tnum(),
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                        val fxSummary = controller.activeInputEffectsSummary()
                        if (nativeStatus.liveInput && fxSummary.isNotBlank()) {
                            Text(
                                text = fxSummary,
                                style = MaterialTheme.typography.labelSmall.tnum(),
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                            )
                        }
                    }
                }
            }

            // Experimental Tier-0 Direct Kernel USB Audio Card
            Surface(
                shape = RoundedCornerShape(18.dp),
                color = if (state.directUsbActive) {
                    ToneAccent.Emerald.copy(alpha = 0.10f)
                } else {
                    MaterialTheme.colorScheme.surfaceContainerLow
                },
                border = if (state.directUsbActive) {
                    BorderStroke(1.dp, ToneAccent.Emerald.copy(alpha = 0.45f))
                } else {
                    null
                },
                modifier = Modifier.fillMaxWidth(),
            ) {
                Column(
                    modifier = Modifier.padding(14.dp),
                    verticalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .clickable {
                                controller.updateIOSettings { it.copy(experimentalDirectUsb = !it.experimentalDirectUsb) }
                            },
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(10.dp),
                    ) {
                        Icon(
                            imageVector = Icons.Outlined.Usb,
                            contentDescription = null,
                            tint = if (state.directUsbActive) ToneAccent.Emerald else ToneAccent.Coral,
                            modifier = Modifier.size(20.dp),
                        )
                        Column(
                            modifier = Modifier.weight(1f),
                            verticalArrangement = Arrangement.spacedBy(2.dp),
                        ) {
                            Text(
                                text = s.toneIoDirectUsbTitle,
                                style = MaterialTheme.typography.bodyMedium,
                                fontWeight = FontWeight.Bold,
                            )
                            Text(
                                text = s.toneIoDirectUsbSubtitle,
                                style = MaterialTheme.typography.bodySmall,
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                            )
                        }
                        Switch(
                            checked = io.experimentalDirectUsb,
                            onCheckedChange = { checked ->
                                controller.updateIOSettings { it.copy(experimentalDirectUsb = checked) }
                            },
                            colors = SwitchDefaults.colors(
                                checkedThumbColor = Color.White,
                                checkedTrackColor = ToneAccent.Emerald,
                            ),
                        )
                    }

                    val usbDev = state.directUsbDevice
                    if (state.directUsbActive) {
                        Row(
                            modifier = Modifier.fillMaxWidth(),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(8.dp),
                        ) {
                            Surface(
                                shape = CircleShape,
                                color = ToneAccent.Emerald.copy(alpha = 0.2f),
                            ) {
                                Text(
                                    text = s.toneIoDirectUsbActiveBadge,
                                    style = MaterialTheme.typography.labelSmall,
                                    fontWeight = FontWeight.Bold,
                                    color = ToneAccent.Emerald,
                                    modifier = Modifier.padding(horizontal = 8.dp, vertical = 3.dp),
                                )
                            }
                            if (state.directUsbStatusSummary.isNotBlank()) {
                                Text(
                                    text = state.directUsbStatusSummary,
                                    style = MaterialTheme.typography.labelSmall.tnum(),
                                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis,
                                )
                            }
                        }
                        if (io.inputGainDb <= -6f) {
                            Row(
                                modifier = Modifier.fillMaxWidth(),
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(8.dp),
                            ) {
                                Text(
                                    text = s.toneIoDirectUsbResetTrimHint,
                                    style = MaterialTheme.typography.bodySmall,
                                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                                    modifier = Modifier.weight(1f),
                                )
                                OutlinedButton(
                                    onClick = { controller.updateIOSettings { it.copy(inputGainDb = 0f) } },
                                    contentPadding = PaddingValues(horizontal = 10.dp, vertical = 4.dp),
                                ) {
                                    Text(
                                        text = s.toneIoDirectUsbResetTrimBtn,
                                        style = MaterialTheme.typography.labelSmall,
                                    )
                                }
                            }
                        }
                    } else if (io.experimentalDirectUsb && usbDev != null && !usbDev.hasPermission) {
                        Row(
                            modifier = Modifier.fillMaxWidth(),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(8.dp),
                        ) {
                            Text(
                                text = "${usbDev.productName} (${usbDev.vidPidHex})",
                                style = MaterialTheme.typography.labelSmall.tnum(),
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                                modifier = Modifier.weight(1f),
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                            )
                            Button(
                                onClick = { controller.requestDirectUsbPermission(usbDev.deviceId) },
                                colors = ButtonDefaults.buttonColors(containerColor = ToneAccent.Coral),
                                contentPadding = PaddingValues(horizontal = 12.dp, vertical = 6.dp),
                            ) {
                                Text(
                                    text = s.toneIoDirectUsbGrantBtn,
                                    style = MaterialTheme.typography.labelSmall,
                                )
                            }
                        }
                    } else if (io.experimentalDirectUsb && state.directUsbStatusSummary.isNotBlank()) {
                        Text(
                            text = state.directUsbStatusSummary,
                            style = MaterialTheme.typography.labelSmall.tnum(),
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    }
                }
            }

            // OnePlus / ColorOS OTG Connection Hint when no USB audio interface is connected
            if (!route.isUSBInterface) {
                Surface(
                    shape = RoundedCornerShape(16.dp),
                    color = ToneAccent.Amber.copy(alpha = 0.12f),
                    border = BorderStroke(0.75.dp, ToneAccent.Amber.copy(alpha = 0.35f)),
                    modifier = Modifier.fillMaxWidth(),
                ) {
                    Row(
                        modifier = Modifier.padding(12.dp),
                        verticalAlignment = Alignment.Top,
                        horizontalArrangement = Arrangement.spacedBy(10.dp),
                    ) {
                        Icon(
                            imageVector = Icons.Outlined.Usb,
                            contentDescription = null,
                            tint = ToneAccent.Amber,
                            modifier = Modifier.size(20.dp),
                        )
                        Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
                            Text(
                                text = s.toneIoOtgHintTitle,
                                style = MaterialTheme.typography.labelLarge,
                                fontWeight = FontWeight.Bold,
                            )
                            Text(
                                text = s.toneIoOtgHintBody,
                                style = MaterialTheme.typography.bodySmall,
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                            )
                        }
                    }
                }
            }

            // Interface Calibration Presets Card
            Surface(
                shape = RoundedCornerShape(18.dp),
                color = MaterialTheme.colorScheme.surfaceContainerLow,
                modifier = Modifier.fillMaxWidth(),
            ) {
                Column(
                    modifier = Modifier.padding(14.dp),
                    verticalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    Text(
                        text = s.toneIoInterfacePresets,
                        style = MaterialTheme.typography.labelLarge,
                        fontWeight = FontWeight.Bold,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                    AudioInterfacePreset.entries.forEach { preset ->
                        val active = io.interfacePreset == preset
                        Surface(
                            shape = RoundedCornerShape(14.dp),
                            color = if (active) {
                                ToneAccent.Coral.copy(alpha = 0.14f)
                            } else {
                                MaterialTheme.colorScheme.surfaceContainerHigh
                            },
                            border = BorderStroke(
                                1.dp,
                                if (active) ToneAccent.Coral.copy(alpha = 0.45f) else Color.Transparent,
                            ),
                            modifier = Modifier
                                .fillMaxWidth()
                                .clip(RoundedCornerShape(14.dp))
                                .clickable { controller.selectInterfacePreset(preset) },
                        ) {
                            Row(
                                modifier = Modifier.padding(11.dp),
                                verticalAlignment = Alignment.Top,
                                horizontalArrangement = Arrangement.spacedBy(10.dp),
                            ) {
                                Icon(
                                    imageVector = if (active) Icons.Outlined.CheckCircle else Icons.Outlined.RadioButtonUnchecked,
                                    contentDescription = null,
                                    tint = if (active) ToneAccent.Coral else MaterialTheme.colorScheme.onSurfaceVariant,
                                    modifier = Modifier.size(18.dp),
                                )
                                Column(
                                    modifier = Modifier.weight(1f),
                                    verticalArrangement = Arrangement.spacedBy(2.dp),
                                ) {
                                    Row(
                                        modifier = Modifier.fillMaxWidth(),
                                        horizontalArrangement = Arrangement.SpaceBetween,
                                        verticalAlignment = Alignment.CenterVertically,
                                    ) {
                                        Text(
                                            text = preset.displayName,
                                            style = MaterialTheme.typography.titleSmall,
                                            fontWeight = if (active) FontWeight.Bold else FontWeight.SemiBold,
                                        )
                                        if (preset != AudioInterfacePreset.CUSTOM) {
                                            Text(
                                                text = String.format(
                                                    Locale.US,
                                                    "Ch %d · +%.1f dBu",
                                                    preset.defaultChannel + 1,
                                                    preset.defaultDbu,
                                                ),
                                                style = MaterialTheme.typography.labelSmall.tnum(),
                                                color = if (active) ToneAccent.accentText() else MaterialTheme.colorScheme.onSurfaceVariant,
                                            )
                                        }
                                    }
                                    Text(
                                        text = preset.hint(lang),
                                        style = MaterialTheme.typography.bodySmall,
                                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                                    )
                                }
                            }
                        }
                    }
                }
            }

            // Input Channel & Buffer Size Card
            Surface(
                shape = RoundedCornerShape(18.dp),
                color = MaterialTheme.colorScheme.surfaceContainerLow,
                modifier = Modifier.fillMaxWidth(),
            ) {
                Column(
                    modifier = Modifier.padding(14.dp),
                    verticalArrangement = Arrangement.spacedBy(12.dp),
                ) {
                    Text(
                        text = s.toneIoChannelHeader,
                        style = MaterialTheme.typography.labelLarge,
                        fontWeight = FontWeight.Bold,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        val channels = listOf(0 to "Ch 1 (D.I.)", 1 to "Ch 2", 2 to "Ch 1+2")
                        channels.forEach { (idx, label) ->
                            ToneChipPill(
                                text = label,
                                active = io.inputChannel == idx,
                                onClick = { controller.updateIOSettings { it.copy(inputChannel = idx) } },
                                modifier = Modifier.weight(1f),
                            )
                        }
                    }

                    HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant.copy(alpha = 0.5f))

                    Text(
                        text = s.toneIoBufferHeader,
                        style = MaterialTheme.typography.labelLarge,
                        fontWeight = FontWeight.Bold,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        bufferOptions.forEach { frames ->
                            val active = io.bufferFrames == frames
                            val ms = frames / 48.0
                            Surface(
                                shape = RoundedCornerShape(12.dp),
                                color = if (active) ToneAccent.Coral else MaterialTheme.colorScheme.surfaceContainerHigh,
                                modifier = Modifier
                                    .weight(1f)
                                    .clip(RoundedCornerShape(12.dp))
                                    .clickable { controller.updateIOSettings { it.copy(bufferFrames = frames) } },
                            ) {
                                Column(
                                    modifier = Modifier.padding(vertical = 8.dp),
                                    horizontalAlignment = Alignment.CenterHorizontally,
                                ) {
                                    Text(
                                        text = frames.toString(),
                                        style = MaterialTheme.typography.labelLarge.tnum(),
                                        fontWeight = FontWeight.Bold,
                                        color = if (active) Color.White else MaterialTheme.colorScheme.onSurface,
                                    )
                                    Text(
                                        text = String.format(Locale.US, "%.1fms", ms),
                                        style = MaterialTheme.typography.labelSmall.tnum(),
                                        color = if (active) Color.White.copy(alpha = 0.85f) else MaterialTheme.colorScheme.onSurfaceVariant,
                                    )
                                }
                            }
                        }
                    }
                    HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant.copy(alpha = 0.5f))

                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.SpaceBetween,
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Text(
                            text = s.toneIoInputPresetHeader,
                            style = MaterialTheme.typography.labelLarge,
                            fontWeight = FontWeight.Bold,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                            modifier = Modifier.weight(1f),
                        )
                        if (state.liveMonitorEnabled) {
                            LiveRawInputMeterBadge(controller = controller)
                        }
                    }
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .horizontalScroll(rememberScrollState()),
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        AndroidInputPreset.entries.forEach { preset ->
                            ToneChipPill(
                                text = preset.shortLabel,
                                active = io.inputPreset == preset,
                                onClick = { controller.updateIOSettings { it.copy(inputPreset = preset) } },
                            )
                        }
                    }
                    Text(
                        text = s.toneIoInputPresetHint,
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                }
            }

            // dBu & Trim Calibration Card
            Surface(
                shape = RoundedCornerShape(18.dp),
                color = MaterialTheme.colorScheme.surfaceContainerLow,
                modifier = Modifier.fillMaxWidth(),
            ) {
                Column(
                    modifier = Modifier.padding(14.dp),
                    verticalArrangement = Arrangement.spacedBy(10.dp),
                ) {
                    ToneParameterSlider(
                        title = s.toneIoDbuHeader,
                        valueText = String.format(Locale.US, "+%.1f dBu", io.interfaceDbu),
                        value = io.interfaceDbu,
                        valueRange = 4f..24f,
                        onValueChange = { v ->
                            val stepped = (v * 2f).roundToInt() / 2f
                            controller.updateIOSettings {
                                it.copy(interfaceDbu = stepped, interfacePreset = AudioInterfacePreset.CUSTOM)
                            }
                        },
                    )
                    ToneParameterSlider(
                        title = s.toneInputTrim,
                        valueText = String.format(Locale.US, "%+.1f dB", io.inputGainDb),
                        value = io.inputGainDb,
                        valueRange = -30f..18f,
                        onValueChange = { v ->
                            val stepped = (v * 2f).roundToInt() / 2f
                            controller.updateIOSettings { it.copy(inputGainDb = stepped) }
                        },
                    )
                    Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                        Text(
                            text = s.toneIoInputPadHeader,
                            style = MaterialTheme.typography.labelSmall,
                            fontWeight = FontWeight.SemiBold,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                        Row(
                            modifier = Modifier.fillMaxWidth(),
                            horizontalArrangement = Arrangement.spacedBy(6.dp),
                        ) {
                            listOf(-24f, -18f, -12f, -6f, 0f).forEach { padDb ->
                                val active = abs(io.inputGainDb - padDb) < 0.25f
                                Surface(
                                    shape = CircleShape,
                                    color = if (active) ToneAccent.Coral else MaterialTheme.colorScheme.surfaceContainerHigh,
                                    modifier = Modifier
                                        .weight(1f)
                                        .clip(CircleShape)
                                        .clickable { controller.updateIOSettings { it.copy(inputGainDb = padDb) } },
                                ) {
                                    Text(
                                        text = if (padDb == 0f) "0 dB" else "${padDb.toInt()}",
                                        style = MaterialTheme.typography.labelMedium.tnum(),
                                        fontWeight = if (active) FontWeight.Bold else FontWeight.SemiBold,
                                        color = if (active) Color.White else MaterialTheme.colorScheme.onSurface,
                                        textAlign = TextAlign.Center,
                                        maxLines = 1,
                                        modifier = Modifier.padding(horizontal = 4.dp, vertical = 7.dp),
                                    )
                                }
                            }
                        }
                    }

                    HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant.copy(alpha = 0.5f))

                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .clickable {
                                controller.updateIOSettings { it.copy(calibrateToModel = !it.calibrateToModel) }
                            },
                        horizontalArrangement = Arrangement.SpaceBetween,
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Text(
                            text = s.toneIoCalibrateNamToggle,
                            style = MaterialTheme.typography.bodyMedium,
                            modifier = Modifier.weight(1f),
                        )
                        Switch(
                            checked = io.calibrateToModel,
                            onCheckedChange = { checked ->
                                controller.updateIOSettings { it.copy(calibrateToModel = checked) }
                            },
                            colors = SwitchDefaults.colors(
                                checkedThumbColor = Color.White,
                                checkedTrackColor = ToneAccent.Emerald,
                            ),
                        )
                    }
                }
            }

            // Speaker Feedback Safety Override Card
            Surface(
                shape = RoundedCornerShape(18.dp),
                color = MaterialTheme.colorScheme.surfaceContainerLow,
                modifier = Modifier
                    .fillMaxWidth()
                    .clip(RoundedCornerShape(18.dp))
                    .clickable {
                        controller.updateIOSettings { it.copy(allowSpeakerOverride = !it.allowSpeakerOverride) }
                    },
            ) {
                Row(
                    modifier = Modifier.padding(14.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(10.dp),
                ) {
                    Icon(
                        imageVector = Icons.Outlined.WarningAmber,
                        contentDescription = null,
                        tint = ToneAccent.Gold,
                        modifier = Modifier.size(20.dp),
                    )
                    Column(modifier = Modifier.weight(1f)) {
                        Text(
                            text = s.toneIoSpeakerOverride,
                            style = MaterialTheme.typography.bodyMedium,
                            fontWeight = FontWeight.SemiBold,
                        )
                        Text(
                            text = s.toneFeedbackGuardMessage,
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    }
                    Switch(
                        checked = io.allowSpeakerOverride,
                        onCheckedChange = { checked ->
                            controller.updateIOSettings { it.copy(allowSpeakerOverride = checked) }
                        },
                        colors = SwitchDefaults.colors(
                            checkedThumbColor = Color.White,
                            checkedTrackColor = ToneAccent.Crimson,
                        ),
                    )
                }
            }
        }
    }
}

@Composable
private fun LiveRawInputMeterBadge(controller: GuitarRigController) {
    val s = LocalAppStrings.current
    val tel by controller.telemetry.collectAsState()
    val rawLabel = AudioMeterMath.formatDb(tel.rawInputPeakDb)
    val inLabel = AudioMeterMath.formatDb(tel.inputPeakDb)
    val isHot = tel.rawInputPeakDb >= -5.0f
    Surface(
        shape = CircleShape,
        color = if (isHot) ToneAccent.Coral.copy(alpha = 0.16f) else MaterialTheme.colorScheme.surfaceContainerHigh,
    ) {
        Text(
            text = s.fmt(s.toneIoLiveRawMeterTpl, rawLabel, inLabel),
            fontSize = 10.sp,
            fontWeight = FontWeight.SemiBold,
            color = if (isHot) ToneAccent.Coral else MaterialTheme.colorScheme.onSurfaceVariant,
            modifier = Modifier.padding(horizontal = 8.dp, vertical = 2.dp),
        )
    }
}

@Composable
private fun RouteMetricTile(
    label: String,
    value: String,
    modifier: Modifier = Modifier,
) {
    Surface(
        shape = RoundedCornerShape(12.dp),
        color = MaterialTheme.colorScheme.surfaceContainerHigh,
        modifier = modifier,
    ) {
        Column(
            modifier = Modifier.padding(horizontal = 10.dp, vertical = 8.dp),
            verticalArrangement = Arrangement.spacedBy(2.dp),
        ) {
            Text(
                text = label,
                fontSize = 10.sp,
                fontWeight = FontWeight.Bold,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
            Text(
                text = value,
                style = MaterialTheme.typography.labelLarge,
                fontWeight = FontWeight.SemiBold,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
        }
    }
}
