@file:OptIn(androidx.compose.material3.ExperimentalMaterial3Api::class)

package com.miniplayer.app.ui.tone

import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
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
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.AutoAwesome
import androidx.compose.material.icons.outlined.Check
import androidx.compose.material.icons.outlined.Close
import androidx.compose.material.icons.outlined.ContentCopy
import androidx.compose.material.icons.outlined.Download
import androidx.compose.material.icons.outlined.ExpandLess
import androidx.compose.material.icons.outlined.ExpandMore
import androidx.compose.material.icons.outlined.Key
import androidx.compose.material.icons.outlined.Layers
import androidx.compose.material.icons.outlined.Public
import androidx.compose.material.icons.outlined.Search
import androidx.compose.material.icons.outlined.WarningAmber
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.miniplayer.app.core.tone.GuitarRigController
import com.miniplayer.app.core.tone.Tone3000Client
import com.miniplayer.app.core.tone.Tone3000Feed
import com.miniplayer.app.core.tone.Tone3000GearFilter
import com.miniplayer.app.core.tone.Tone3000ModelVariant
import com.miniplayer.app.core.tone.Tone3000ToneSummary
import com.miniplayer.app.core.tone.ToneAssetDescriptor
import com.miniplayer.app.core.tone.ToneAssetKind
import com.miniplayer.app.core.tone.ToneAssetSource
import com.miniplayer.app.ui.LocalAppStrings
import com.miniplayer.app.ui.components.ToneAssetArtwork
import com.miniplayer.app.ui.theme.tnum
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

private data class QuickSearchChip(
    val label: String,
    val query: String,
    val gear: Tone3000GearFilter,
)

private val CURATED_QUICK_SEARCHES = listOf(
    QuickSearchChip("JCM900", "JCM900", Tone3000GearFilter.AMP),
    QuickSearchChip("Two-Rock", "Two-Rock", Tone3000GearFilter.AMP),
    QuickSearchChip("Vibroverb", "Vibroverb", Tone3000GearFilter.FULL_RIG),
    QuickSearchChip("Dumble SSS", "Steel String Singer", Tone3000GearFilter.AMP),
    QuickSearchChip("Super Reverb", "Super Reverb", Tone3000GearFilter.AMP),
    QuickSearchChip("1959 Plexi", "1959 Plexi", Tone3000GearFilter.AMP),
    QuickSearchChip("Boss BD-2", "Boss BD-2", Tone3000GearFilter.PEDAL),
    QuickSearchChip("Fuzz Face", "Fuzz Face", Tone3000GearFilter.PEDAL),
    QuickSearchChip("ProCo RAT", "ProCo RAT", Tone3000GearFilter.PEDAL),
    QuickSearchChip("Klon", "Klon", Tone3000GearFilter.PEDAL),
)

@Composable
fun Tone3000BrowserSheet(
    preferredSlot: ToneAssetKind?,
    controller: GuitarRigController,
    onDismiss: () -> Unit,
) {
    val s = LocalAppStrings.current
    val state by controller.uiState.collectAsState()
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)

    var keyInput by remember(state.tone3000PublishableKey) { mutableStateOf(state.tone3000PublishableKey) }
    var showKeySetup by remember { mutableStateOf(state.tone3000PublishableKey.isBlank()) }
    var copiedRedirect by remember { mutableStateOf(false) }

    var query by remember { mutableStateOf("") }
    var feed by remember { mutableStateOf(Tone3000Feed.TRENDING) }
    var gear by remember(preferredSlot) {
        mutableStateOf(
            when (preferredSlot) {
                ToneAssetKind.AMP -> Tone3000GearFilter.AMP
                ToneAssetKind.FULL_RIG -> Tone3000GearFilter.FULL_RIG
                ToneAssetKind.PEDAL -> Tone3000GearFilter.PEDAL
                ToneAssetKind.IR -> Tone3000GearFilter.IR
                null -> Tone3000GearFilter.ALL
            },
        )
    }

    var expandedToneId by remember { mutableStateOf<String?>(null) }
    val variantsByToneId = remember { mutableStateMapOf<String, List<Tone3000ModelVariant>>() }
    var loadingVariantsToneId by remember { mutableStateOf<String?>(null) }
    var downloadingVariantId by remember { mutableStateOf<String?>(null) }
    var downloadingPackToneId by remember { mutableStateOf<String?>(null) }
    var packProgress by remember { mutableStateOf(0 to 0) }
    var selectedWebTone by remember { mutableStateOf<Tone3000ToneSummary?>(null) }
    var localError by remember { mutableStateOf<String?>(null) }
    var feedJob by remember { mutableStateOf<Job?>(null) }
    var downloadJob by remember { mutableStateOf<Job?>(null) }

    fun reloadFeed() {
        feedJob?.cancel()
        val f = feed
        val q = query
        val g = gear
        feedJob = scope.launch {
            localError = null
            controller.fetchTone3000Catalog(feed = f, query = q, gear = g)
        }
    }

    fun loadVariantsIfNeeded(toneId: String) {
        if (variantsByToneId.containsKey(toneId)) return
        loadingVariantsToneId = toneId
        scope.launch {
            try {
                val list = controller.fetchTone3000Models(toneId)
                variantsByToneId[toneId] = list
            } catch (e: CancellationException) {
                throw e
            } catch (t: Throwable) {
                localError = t.message
            } finally {
                if (loadingVariantsToneId == toneId) loadingVariantsToneId = null
            }
        }
    }

    LaunchedEffect(state.tone3000SignedIn) {
        if (state.tone3000SignedIn && state.tone3000Results.isEmpty()) {
            reloadFeed()
        } else if (!state.tone3000SignedIn) {
            feedJob?.cancel()
            feedJob = null
            selectedWebTone = null
            expandedToneId = null
        }
    }

    // Consume pending tone selected via TONE3000 Select Flow web picker
    LaunchedEffect(state.pendingWebSelectedToneId, state.tone3000SignedIn) {
        if (state.tone3000SignedIn && state.pendingWebSelectedToneId != null) {
            val toneId = controller.consumePendingWebSelectedToneId() ?: return@LaunchedEffect
            runCatching { controller.fetchTone3000Detail(toneId) }
                .onSuccess { detail ->
                    selectedWebTone = detail
                    expandedToneId = detail.id
                    loadVariantsIfNeeded(detail.id)
                }
                .onFailure { localError = it.message }
        }
    }

    DisposableEffect(Unit) {
        onDispose {
            feedJob?.cancel()
            downloadJob?.cancel()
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
                .padding(horizontal = 16.dp)
                .padding(bottom = 24.dp),
            verticalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            // Header
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.SpaceBetween,
            ) {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                ) {
                    if (state.tone3000PublishableKey.isNotBlank()) {
                        IconButton(
                            onClick = { showKeySetup = !showKeySetup },
                            modifier = Modifier.size(34.dp),
                        ) {
                            Icon(
                                imageVector = Icons.Outlined.Key,
                                contentDescription = s.tone3000SetupTitle,
                                tint = if (showKeySetup) ToneAccent.Coral else MaterialTheme.colorScheme.onSurfaceVariant,
                                modifier = Modifier.size(18.dp),
                            )
                        }
                    }
                    Text(
                        text = s.tone3000Title,
                        style = MaterialTheme.typography.titleLarge,
                        fontWeight = FontWeight.Bold,
                    )
                }
                TextButton(onClick = onDismiss) { Text(s.close) }
            }

            LazyColumn(
                modifier = Modifier.weight(1f, fill = false),
                verticalArrangement = Arrangement.spacedBy(10.dp),
            ) {
                // Publishable Key Setup Card
                if (state.tone3000PublishableKey.isBlank() || showKeySetup) {
                    item(key = "key_setup") {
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
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                                ) {
                                    Icon(
                                        imageVector = Icons.Outlined.Key,
                                        contentDescription = null,
                                        tint = ToneAccent.accentText(),
                                        modifier = Modifier.size(18.dp),
                                    )
                                    Text(
                                        text = s.tone3000SetupTitle,
                                        style = MaterialTheme.typography.titleSmall,
                                        fontWeight = FontWeight.Bold,
                                    )
                                }
                                Text(
                                    text = s.tone3000SetupSubtitle,
                                    style = MaterialTheme.typography.bodySmall,
                                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                                )
                                Surface(
                                    shape = RoundedCornerShape(12.dp),
                                    color = MaterialTheme.colorScheme.surfaceContainerHigh,
                                    modifier = Modifier.fillMaxWidth(),
                                ) {
                                    Row(
                                        modifier = Modifier.padding(horizontal = 10.dp, vertical = 8.dp),
                                        verticalAlignment = Alignment.CenterVertically,
                                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                                    ) {
                                        Text(
                                            text = Tone3000Client.REDIRECT_URI,
                                            fontSize = 11.5.sp,
                                            fontFamily = FontFamily.Monospace,
                                            maxLines = 1,
                                            overflow = TextOverflow.Ellipsis,
                                            modifier = Modifier.weight(1f),
                                        )
                                        ToneChipPill(
                                            text = if (copiedRedirect) s.toneCopied else s.tone3000CopyRedirect,
                                            active = copiedRedirect,
                                            leadingIcon = if (copiedRedirect) Icons.Outlined.Check else Icons.Outlined.ContentCopy,
                                            onClick = {
                                                val cm = context.getSystemService(Context.CLIPBOARD_SERVICE) as? ClipboardManager
                                                cm?.setPrimaryClip(
                                                    ClipData.newPlainText("TONE3000 Redirect URI", Tone3000Client.REDIRECT_URI),
                                                )
                                                copiedRedirect = true
                                                scope.launch {
                                                    delay(2000L)
                                                    copiedRedirect = false
                                                }
                                            },
                                        )
                                    }
                                }

                                Row(
                                    modifier = Modifier.fillMaxWidth(),
                                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                                    verticalAlignment = Alignment.CenterVertically,
                                ) {
                                    OutlinedTextField(
                                        value = keyInput,
                                        onValueChange = { keyInput = it },
                                        placeholder = { Text(s.tone3000KeyPlaceholder) },
                                        singleLine = true,
                                        modifier = Modifier.weight(1f),
                                    )
                                    Button(
                                        onClick = {
                                            controller.saveTone3000PublishableKey(keyInput)
                                            showKeySetup = false
                                        },
                                        enabled = keyInput.isNotBlank(),
                                        colors = ButtonDefaults.buttonColors(containerColor = ToneAccent.Coral),
                                    ) { Text(s.save) }
                                }
                            }
                        }
                    }
                }

                // OAuth Sign-In / Select Tone Flow Card
                if (state.tone3000PublishableKey.isNotBlank()) {
                    item(key = "auth_card") {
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
                                    ToneBadgeDot(
                                        color = if (state.tone3000SignedIn) ToneAccent.Emerald else MaterialTheme.colorScheme.outline,
                                        sizeDp = 8f,
                                    )
                                    Text(
                                        text = if (state.tone3000SignedIn) s.tone3000Connected else s.tone3000SignIn,
                                        style = MaterialTheme.typography.titleSmall,
                                        fontWeight = FontWeight.Bold,
                                        modifier = Modifier.weight(1f),
                                    )
                                    if (state.tone3000SignedIn) {
                                        TextButton(
                                            onClick = {
                                                feedJob?.cancel()
                                                feedJob = null
                                                selectedWebTone = null
                                                expandedToneId = null
                                                variantsByToneId.clear()
                                                localError = null
                                                controller.signOutTone3000()
                                            },
                                        ) {
                                            Text(s.tone3000SignOut, color = MaterialTheme.colorScheme.error)
                                        }
                                    }
                                }

                                Row(
                                    modifier = Modifier.fillMaxWidth(),
                                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                                ) {
                                    if (!state.tone3000SignedIn) {
                                        Button(
                                            onClick = { controller.startTone3000OAuth(selectToneFlow = false) },
                                            colors = ButtonDefaults.buttonColors(containerColor = ToneAccent.Coral),
                                            modifier = Modifier.weight(1f),
                                        ) {
                                            Text(s.tone3000SignIn, maxLines = 1, overflow = TextOverflow.Ellipsis)
                                        }
                                    }
                                    val webFmt = if (preferredSlot == ToneAssetKind.IR) "ir" else "nam"
                                    if (state.tone3000SignedIn) {
                                        Button(
                                            onClick = {
                                                controller.startTone3000OAuth(selectToneFlow = true, format = webFmt)
                                            },
                                            colors = ButtonDefaults.buttonColors(containerColor = ToneAccent.Coral),
                                            modifier = Modifier.weight(1f),
                                        ) {
                                            Icon(Icons.Outlined.Public, contentDescription = null, modifier = Modifier.size(16.dp))
                                            Spacer(Modifier.width(6.dp))
                                            Text(s.tone3000WebPicker, maxLines = 1, overflow = TextOverflow.Ellipsis)
                                        }
                                    } else {
                                        OutlinedButton(
                                            onClick = {
                                                controller.startTone3000OAuth(selectToneFlow = true, format = webFmt)
                                            },
                                            modifier = Modifier.weight(1f),
                                        ) {
                                            Icon(Icons.Outlined.Public, contentDescription = null, modifier = Modifier.size(16.dp))
                                            Spacer(Modifier.width(6.dp))
                                            Text(s.tone3000WebPicker, maxLines = 1, overflow = TextOverflow.Ellipsis)
                                        }
                                    }
                                }
                            }
                        }
                    }
                }

                // Error Banner
                val errText = localError ?: state.tone3000Error
                if (!errText.isNullOrBlank()) {
                    item(key = "err_banner") {
                        Surface(
                            shape = RoundedCornerShape(14.dp),
                            color = ToneAccent.Crimson.copy(alpha = 0.14f),
                            modifier = Modifier.fillMaxWidth(),
                        ) {
                            Row(
                                modifier = Modifier.padding(12.dp),
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(8.dp),
                            ) {
                                Icon(
                                    imageVector = Icons.Outlined.WarningAmber,
                                    contentDescription = null,
                                    tint = ToneAccent.Crimson,
                                    modifier = Modifier.size(18.dp),
                                )
                                Text(
                                    text = errText,
                                    style = MaterialTheme.typography.bodySmall,
                                    color = ToneAccent.Crimson,
                                )
                            }
                        }
                    }
                }

                // Highlighted Web-Selected Tone
                selectedWebTone?.let { picked ->
                    item(key = "web_picked_${picked.id}") {
                        Tone3000ResultRow(
                            tone = picked,
                            isHighlighted = true,
                            expanded = expandedToneId == picked.id,
                            variants = variantsByToneId[picked.id],
                            isLoadingVariants = loadingVariantsToneId == picked.id,
                            downloadingVariantId = downloadingVariantId,
                            downloadingPackToneId = downloadingPackToneId,
                            packProgress = packProgress,
                            onToggleExpand = {
                                if (expandedToneId == picked.id) {
                                    expandedToneId = null
                                } else {
                                    expandedToneId = picked.id
                                    loadVariantsIfNeeded(picked.id)
                                }
                            },
                            onDownloadVariant = { variant ->
                                if (downloadingVariantId != null || downloadingPackToneId != null) return@Tone3000ResultRow
                                downloadingVariantId = variant.id
                                downloadJob = scope.launch {
                                    try {
                                        controller.downloadAndApplyTone3000Variant(picked, variant, preferredSlot)
                                        onDismiss()
                                    } catch (e: CancellationException) {
                                        throw e
                                    } catch (t: Throwable) {
                                        localError = t.message
                                    } finally {
                                        downloadingVariantId = null
                                    }
                                }
                            },
                            onDownloadPack = { variants ->
                                if (downloadingVariantId != null || downloadingPackToneId != null) return@Tone3000ResultRow
                                downloadingPackToneId = picked.id
                                packProgress = 0 to minOf(variants.size, 6)
                                downloadJob = scope.launch {
                                    try {
                                        val saved = controller.downloadAndApplyTone3000Pack(
                                            tone = picked,
                                            variants = variants,
                                            preferredSlot = preferredSlot,
                                        ) { done, total -> packProgress = done to total }
                                        if (saved.isNotEmpty()) onDismiss()
                                    } catch (e: CancellationException) {
                                        throw e
                                    } catch (t: Throwable) {
                                        localError = t.message
                                    } finally {
                                        downloadingPackToneId = null
                                    }
                                }
                            },
                        )
                    }
                }

                // Search, Feeds, Gear Filter & Bocchi/Mayer Quick Chips (when Signed In)
                if (state.tone3000SignedIn) {
                    item(key = "search_bar") {
                        Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                            OutlinedTextField(
                                value = query,
                                onValueChange = { query = it },
                                placeholder = { Text(s.tone3000SearchPlaceholder) },
                                leadingIcon = { Icon(Icons.Outlined.Search, contentDescription = null) },
                                trailingIcon = if (query.isNotEmpty()) {
                                    {
                                        IconButton(onClick = {
                                            query = ""
                                            reloadFeed()
                                        }) {
                                            Icon(Icons.Outlined.Close, contentDescription = s.clear)
                                        }
                                    }
                                } else {
                                    null
                                },
                                singleLine = true,
                                keyboardOptions = KeyboardOptions(imeAction = ImeAction.Search),
                                keyboardActions = KeyboardActions(onSearch = { reloadFeed() }),
                                shape = RoundedCornerShape(14.dp),
                                modifier = Modifier.fillMaxWidth(),
                            )

                            // Feed Chips
                            Row(
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .horizontalScroll(rememberScrollState()),
                                horizontalArrangement = Arrangement.spacedBy(6.dp),
                            ) {
                                val feeds = listOf(
                                    Tone3000Feed.TRENDING to s.tone3000FeedTrending,
                                    Tone3000Feed.LATEST to s.tone3000FeedLatest,
                                    Tone3000Feed.FAVORITED to s.tone3000FeedFavorites,
                                    Tone3000Feed.DOWNLOADED to s.tone3000FeedDownloaded,
                                )
                                feeds.forEach { (f, label) ->
                                    ToneChipPill(
                                        text = label,
                                        active = feed == f && query.isBlank(),
                                        onClick = {
                                            feed = f
                                            query = ""
                                            reloadFeed()
                                        },
                                    )
                                }
                            }

                            // Gear Filter Chips
                            Row(
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .horizontalScroll(rememberScrollState()),
                                horizontalArrangement = Arrangement.spacedBy(6.dp),
                            ) {
                                val gears = listOf(
                                    Tone3000GearFilter.ALL to s.toneFilterAll,
                                    Tone3000GearFilter.AMP to s.toneFilterAmp,
                                    Tone3000GearFilter.FULL_RIG to s.toneFilterFullRig,
                                    Tone3000GearFilter.PEDAL to s.toneFilterPedal,
                                    Tone3000GearFilter.IR to s.toneFilterIR,
                                )
                                gears.forEach { (g, label) ->
                                    ToneChipPill(
                                        text = label,
                                        active = gear == g,
                                        activeColor = ToneAccent.Indigo,
                                        onClick = {
                                            gear = g
                                            reloadFeed()
                                        },
                                    )
                                }
                            }

                            // Curated Bocchi the Rock! & John Mayer Quick-Search Chips
                            Text(
                                text = s.tone3000QuickSearchHeader,
                                style = MaterialTheme.typography.labelSmall,
                                fontWeight = FontWeight.Bold,
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                            )
                            Row(
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .horizontalScroll(rememberScrollState()),
                                horizontalArrangement = Arrangement.spacedBy(6.dp),
                            ) {
                                CURATED_QUICK_SEARCHES.forEach { chip ->
                                    val isHit = query.equals(chip.query, ignoreCase = true)
                                    ToneChipPill(
                                        text = chip.label,
                                        active = isHit,
                                        leadingIcon = Icons.Outlined.AutoAwesome,
                                        onClick = {
                                            query = chip.query
                                            gear = chip.gear
                                            reloadFeed()
                                        },
                                    )
                                }
                            }
                        }
                    }

                    if (state.tone3000Loading && state.tone3000Results.isEmpty()) {
                        item(key = "loading_indicator") {
                            Box(
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .padding(vertical = 28.dp),
                                contentAlignment = Alignment.Center,
                            ) {
                                CircularProgressIndicator(color = ToneAccent.Coral)
                            }
                        }
                    } else {
                        items(state.tone3000Results, key = { it.id }) { tone ->
                            Tone3000ResultRow(
                                tone = tone,
                                isHighlighted = false,
                                expanded = expandedToneId == tone.id,
                                variants = variantsByToneId[tone.id],
                                isLoadingVariants = loadingVariantsToneId == tone.id,
                                downloadingVariantId = downloadingVariantId,
                                downloadingPackToneId = downloadingPackToneId,
                                packProgress = packProgress,
                                onToggleExpand = {
                                    if (expandedToneId == tone.id) {
                                        expandedToneId = null
                                    } else {
                                        expandedToneId = tone.id
                                        loadVariantsIfNeeded(tone.id)
                                    }
                                },
                                onDownloadVariant = { variant ->
                                    if (downloadingVariantId != null || downloadingPackToneId != null) return@Tone3000ResultRow
                                    downloadingVariantId = variant.id
                                    downloadJob = scope.launch {
                                        try {
                                            controller.downloadAndApplyTone3000Variant(tone, variant, preferredSlot)
                                            onDismiss()
                                        } catch (e: CancellationException) {
                                            throw e
                                        } catch (t: Throwable) {
                                            localError = t.message
                                        } finally {
                                            downloadingVariantId = null
                                        }
                                    }
                                },
                                onDownloadPack = { variants ->
                                    if (downloadingVariantId != null || downloadingPackToneId != null) return@Tone3000ResultRow
                                    downloadingPackToneId = tone.id
                                    packProgress = 0 to minOf(variants.size, 6)
                                    downloadJob = scope.launch {
                                        try {
                                            val saved = controller.downloadAndApplyTone3000Pack(
                                                tone = tone,
                                                variants = variants,
                                                preferredSlot = preferredSlot,
                                            ) { done, total -> packProgress = done to total }
                                            if (saved.isNotEmpty()) onDismiss()
                                        } catch (e: CancellationException) {
                                            throw e
                                        } catch (t: Throwable) {
                                            localError = t.message
                                        } finally {
                                            downloadingPackToneId = null
                                        }
                                    }
                                },
                            )
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun Tone3000ResultRow(
    tone: Tone3000ToneSummary,
    isHighlighted: Boolean,
    expanded: Boolean,
    variants: List<Tone3000ModelVariant>?,
    isLoadingVariants: Boolean,
    downloadingVariantId: String?,
    downloadingPackToneId: String?,
    packProgress: Pair<Int, Int>,
    onToggleExpand: () -> Unit,
    onDownloadVariant: (Tone3000ModelVariant) -> Unit,
    onDownloadPack: (List<Tone3000ModelVariant>) -> Unit,
) {
    val s = LocalAppStrings.current
    val previewDescriptor = remember(tone) {
        ToneAssetDescriptor(
            id = "t3k.preview.${tone.id}",
            name = tone.title,
            author = tone.creator,
            kind = tone.inferredKind,
            architecture = if (tone.isIR) "IR WAV" else "NAM",
            source = ToneAssetSource.Imported(""),
            remoteImageUrl = tone.primaryImageUrl,
        )
    }

    Surface(
        shape = RoundedCornerShape(16.dp),
        color = if (isHighlighted) ToneAccent.Coral.copy(alpha = 0.12f) else MaterialTheme.colorScheme.surfaceContainerLow,
        border = BorderStroke(
            1.dp,
            if (isHighlighted) ToneAccent.Coral.copy(alpha = 0.5f) else MaterialTheme.colorScheme.outlineVariant.copy(alpha = 0.5f),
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
                    .clickable(onClick = onToggleExpand),
                verticalAlignment = Alignment.Top,
                horizontalArrangement = Arrangement.spacedBy(10.dp),
            ) {
                ToneAssetArtwork(
                    asset = previewDescriptor,
                    remoteImageUrl = tone.primaryImageUrl,
                    size = 54.dp,
                )
                Column(
                    modifier = Modifier.weight(1f),
                    verticalArrangement = Arrangement.spacedBy(2.dp),
                ) {
                    Text(
                        text = tone.title,
                        style = MaterialTheme.typography.titleSmall,
                        fontWeight = FontWeight.Bold,
                        maxLines = 2,
                        overflow = TextOverflow.Ellipsis,
                    )
                    Text(
                        text = buildString {
                            append(tone.creator)
                            append(" · ")
                            append(tone.gear.uppercase())
                            if (tone.downloadsCount > 0) {
                                append(" · ")
                                append(tone.downloadsCount)
                                append(" ↓")
                            }
                        },
                        style = MaterialTheme.typography.labelSmall.tnum(),
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                    if (tone.description.isNotBlank()) {
                        Text(
                            text = tone.description,
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                            maxLines = if (expanded) 5 else 2,
                            overflow = TextOverflow.Ellipsis,
                        )
                    }
                }
                Icon(
                    imageVector = if (expanded) Icons.Outlined.ExpandLess else Icons.Outlined.ExpandMore,
                    contentDescription = null,
                    tint = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }

            if (expanded) {
                HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant.copy(alpha = 0.5f))
                if (isLoadingVariants) {
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        CircularProgressIndicator(strokeWidth = 2.dp, color = ToneAccent.Coral, modifier = Modifier.size(16.dp))
                        Text(
                            text = s.tone3000LoadingVariants,
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    }
                } else if (!variants.isNullOrEmpty()) {
                    val anyBusy = downloadingVariantId != null || downloadingPackToneId != null
                    if (variants.size >= 2) {
                        val packCount = minOf(variants.size, 6)
                        val isPackBusy = downloadingPackToneId == tone.id
                        Button(
                            onClick = { onDownloadPack(variants) },
                            enabled = !anyBusy,
                            colors = ButtonDefaults.buttonColors(containerColor = ToneAccent.Coral),
                            modifier = Modifier.fillMaxWidth(),
                        ) {
                            if (isPackBusy) {
                                CircularProgressIndicator(strokeWidth = 2.dp, color = Color.White, modifier = Modifier.size(14.dp))
                                Spacer(Modifier.width(8.dp))
                                Text(s.fmt(s.tone3000DownloadingPackProgressTpl, packProgress.first, packProgress.second))
                            } else {
                                Icon(Icons.Outlined.Layers, contentDescription = null, modifier = Modifier.size(16.dp))
                                Spacer(Modifier.width(6.dp))
                                Text(s.fmt(s.tone3000DownloadPackTpl, packCount))
                            }
                        }
                    }

                    variants.forEach { variant ->
                        val isBusy = downloadingVariantId == variant.id
                        Surface(
                            shape = RoundedCornerShape(11.dp),
                            color = MaterialTheme.colorScheme.surfaceContainerHigh,
                            modifier = Modifier.fillMaxWidth(),
                        ) {
                            Row(
                                modifier = Modifier.padding(horizontal = 10.dp, vertical = 7.dp),
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(8.dp),
                            ) {
                                Column(modifier = Modifier.weight(1f)) {
                                    Text(
                                        text = variant.name,
                                        style = MaterialTheme.typography.labelMedium,
                                        fontWeight = FontWeight.SemiBold,
                                        maxLines = 1,
                                        overflow = TextOverflow.Ellipsis,
                                    )
                                    Text(
                                        text = "${variant.sizeLabel} · ${variant.architecture}",
                                        style = MaterialTheme.typography.labelSmall,
                                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                                    )
                                }
                                Surface(
                                    shape = CircleShape,
                                    color = if (anyBusy && !isBusy) {
                                        MaterialTheme.colorScheme.surfaceContainerHighest
                                    } else {
                                        ToneAccent.Coral
                                    },
                                    modifier = Modifier
                                        .clip(CircleShape)
                                        .clickable(enabled = !anyBusy) { onDownloadVariant(variant) },
                                ) {
                                    Row(
                                        modifier = Modifier.padding(horizontal = 11.dp, vertical = 6.dp),
                                        verticalAlignment = Alignment.CenterVertically,
                                        horizontalArrangement = Arrangement.spacedBy(4.dp),
                                    ) {
                                        if (isBusy) {
                                            CircularProgressIndicator(
                                                strokeWidth = 2.dp,
                                                color = Color.White,
                                                modifier = Modifier.size(12.dp),
                                            )
                                        } else {
                                            Icon(
                                                imageVector = Icons.Outlined.Download,
                                                contentDescription = null,
                                                tint = Color.White,
                                                modifier = Modifier.size(13.dp),
                                            )
                                        }
                                        Text(
                                            text = if (isBusy) s.tone3000Downloading else s.tone3000LoadVariant,
                                            fontSize = 11.sp,
                                            fontWeight = FontWeight.Bold,
                                            color = Color.White,
                                        )
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}
