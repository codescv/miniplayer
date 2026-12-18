package com.miniplayer.app.ui.components

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.MaterialTheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.PathFillType
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.graphics.vector.path
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import com.miniplayer.app.core.tone.ToneAssetDescriptor
import com.miniplayer.app.core.tone.ToneAssetKind
import java.io.File
import java.net.HttpURLConnection
import java.net.URL
import java.util.Locale
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

/**
 * Custom 24x24dp flat vector guitar amp head & cabinet icon matching iOS `AmpCabinetVectorIcon`
 * (strictly zero emojis). Used on the 3-tab bottom navigation bar, Signal Chain NAM block, and
 * Practice Mode live guitar strip.
 */
val AmpCabinetIcon: ImageVector by lazy {
    ImageVector.Builder(
        name = "AmpCabinetIcon",
        defaultWidth = 24.dp,
        defaultHeight = 24.dp,
        viewportWidth = 24f,
        viewportHeight = 24f,
    ).apply {
        // Outer amp combo cabinet frame (x=3..21, y=4.5..19.5, rounded corners r=3)
        path(
            fill = null,
            stroke = SolidColor(Color.Black),
            strokeLineWidth = 1.8f,
            strokeLineCap = StrokeCap.Round,
            strokeLineJoin = StrokeJoin.Round,
            pathFillType = PathFillType.NonZero,
        ) {
            moveTo(6.0f, 4.5f)
            lineTo(18.0f, 4.5f)
            curveTo(19.66f, 4.5f, 21.0f, 5.84f, 21.0f, 7.5f)
            lineTo(21.0f, 16.5f)
            curveTo(21.0f, 18.16f, 19.66f, 19.5f, 18.0f, 19.5f)
            lineTo(6.0f, 19.5f)
            curveTo(4.34f, 19.5f, 3.0f, 18.16f, 3.0f, 16.5f)
            lineTo(3.0f, 7.5f)
            curveTo(3.0f, 5.84f, 4.34f, 4.5f, 6.0f, 4.5f)
            close()
        }

        // Control faceplate divider line
        path(
            fill = null,
            stroke = SolidColor(Color.Black),
            strokeLineWidth = 1.65f,
            strokeLineCap = StrokeCap.Round,
        ) {
            moveTo(3.2f, 9.8f)
            lineTo(20.8f, 9.8f)
        }

        // Three amp control knobs along top faceplate
        for (kx in floatArrayOf(7.2f, 11.0f, 14.8f)) {
            path(
                fill = SolidColor(Color.Black),
                stroke = null,
            ) {
                moveTo(kx - 0.9f, 7.2f)
                arcTo(0.9f, 0.9f, 0f, isMoreThanHalf = true, isPositiveArc = true, kx + 0.9f, 7.2f)
                arcTo(0.9f, 0.9f, 0f, isMoreThanHalf = true, isPositiveArc = true, kx - 0.9f, 7.2f)
                close()
            }
        }

        // Power jewel indicator dot on top-right
        path(
            fill = SolidColor(Color.Black),
            stroke = null,
        ) {
            moveTo(17.75f, 7.2f)
            arcTo(0.65f, 0.65f, 0f, isMoreThanHalf = true, isPositiveArc = true, 19.05f, 7.2f)
            arcTo(0.65f, 0.65f, 0f, isMoreThanHalf = true, isPositiveArc = true, 17.75f, 7.2f)
            close()
        }

        // Speaker cone ring in lower baffle
        path(
            fill = null,
            stroke = SolidColor(Color.Black),
            strokeLineWidth = 1.75f,
            strokeLineCap = StrokeCap.Round,
        ) {
            moveTo(9.2f, 14.6f)
            arcTo(2.8f, 2.8f, 0f, isMoreThanHalf = true, isPositiveArc = true, 14.8f, 14.6f)
            arcTo(2.8f, 2.8f, 0f, isMoreThanHalf = true, isPositiveArc = true, 9.2f, 14.6f)
            close()
        }
    }.build()
}

private enum class GearPaletteStyle {
    MARSHALL_PLEXI,
    FENDER_BLACKFACE,
    TWEED_GOLD,
    TWO_ROCK_BOUTIQUE,
    MESA_HIGH_GAIN,
    VOX_CHIME,
    PEDAL_OVERDRIVE,
    PEDAL_DISTORTION,
    CABINET_IR,
}

private fun resolveGearPaletteStyle(asset: ToneAssetDescriptor?): GearPaletteStyle {
    if (asset == null) return GearPaletteStyle.MARSHALL_PLEXI
    if (asset.kind == ToneAssetKind.IR) return GearPaletteStyle.CABINET_IR
    val text = "${asset.name} ${asset.familyName.orEmpty()} ${asset.tags.joinToString(" ")}".lowercase(Locale.ROOT)
    if (asset.kind == ToneAssetKind.PEDAL) {
        return if (text.contains("rat") || text.contains("fuzz") || text.contains("metal") || text.contains("dist")) {
            GearPaletteStyle.PEDAL_DISTORTION
        } else {
            GearPaletteStyle.PEDAL_OVERDRIVE
        }
    }
    return when {
        text.contains("marshall") || text.contains("jcm") || text.contains("plexi") || text.contains("1959") ->
            GearPaletteStyle.MARSHALL_PLEXI
        text.contains("two-rock") || text.contains("dumble") || text.contains("steel string") || text.contains("trio") ->
            GearPaletteStyle.TWO_ROCK_BOUTIQUE
        text.contains("fender") || text.contains("twin") || text.contains("vibro") || text.contains("super reverb") || text.contains("jc-120") ->
            GearPaletteStyle.FENDER_BLACKFACE
        text.contains("vox") || text.contains("ac30") || text.contains("matchless") ->
            GearPaletteStyle.VOX_CHIME
        text.contains("mesa") || text.contains("5150") || text.contains("diezel") || text.contains("bogner") || text.contains("friedman") || text.contains("soldano") ->
            GearPaletteStyle.MESA_HIGH_GAIN
        else -> GearPaletteStyle.TWEED_GOLD
    }
}

/**
 * Hardware amp/pedal/cab faceplate emblem with automatic local cached photo & optional remote
 * HTTPS thumbnail loading (zero emojis, matches iOS `ToneAssetArtworkView`).
 */
@Composable
fun ToneAssetArtwork(
    asset: ToneAssetDescriptor?,
    localImageFile: File? = null,
    remoteImageUrl: String? = null,
    size: Dp = 46.dp,
    modifier: Modifier = Modifier,
) {
    val cornerRadius = if (size >= 52.dp) 13.dp else 11.dp
    val shape = RoundedCornerShape(cornerRadius)

    var loadedBitmap by remember(localImageFile?.absolutePath, remoteImageUrl) {
        mutableStateOf<Bitmap?>(null)
    }

    LaunchedEffect(localImageFile?.absolutePath, remoteImageUrl) {
        loadedBitmap = withContext(Dispatchers.IO) {
            if (localImageFile != null && localImageFile.isFile) {
                runCatching { BitmapFactory.decodeFile(localImageFile.absolutePath) }.getOrNull()
            } else if (!remoteImageUrl.isNullOrBlank() && remoteImageUrl.startsWith("https://")) {
                runCatching {
                    val conn = (URL(remoteImageUrl).openConnection() as HttpURLConnection).apply {
                        connectTimeout = 6_000
                        readTimeout = 8_000
                        instanceFollowRedirects = true
                    }
                    try {
                        if (conn.responseCode in 200..299) {
                            conn.inputStream.use { BitmapFactory.decodeStream(it) }
                        } else {
                            null
                        }
                    } finally {
                        conn.disconnect()
                    }
                }.getOrNull()
            } else {
                null
            }
        }
    }

    Box(
        modifier = modifier
            .size(size)
            .clip(shape)
            .border(0.75.dp, MaterialTheme.colorScheme.outlineVariant.copy(alpha = 0.5f), shape),
        contentAlignment = Alignment.Center,
    ) {
        val bmp = loadedBitmap
        if (bmp != null) {
            Image(
                bitmap = bmp.asImageBitmap(),
                contentDescription = null,
                contentScale = ContentScale.Crop,
                modifier = Modifier.size(size),
            )
        } else {
            HardwareFaceplateCanvas(
                style = resolveGearPaletteStyle(asset),
                kind = asset?.kind ?: ToneAssetKind.AMP,
                modifier = Modifier.size(size),
            )
        }
    }
}

@Composable
private fun HardwareFaceplateCanvas(
    style: GearPaletteStyle,
    kind: ToneAssetKind,
    modifier: Modifier = Modifier,
) {
    val (bgTop, bgBottom, accentColor, knobColor) = when (style) {
        GearPaletteStyle.MARSHALL_PLEXI -> QuadColor(
            Color(0xFF2B2418),
            Color(0xFF15120D),
            Color(0xFFD9A441),
            Color(0xFFF3D27A),
        )
        GearPaletteStyle.FENDER_BLACKFACE -> QuadColor(
            Color(0xFF1D2430),
            Color(0xFF0E1218),
            Color(0xFFC9D6EA),
            Color(0xFFE5EDF9),
        )
        GearPaletteStyle.TWEED_GOLD -> QuadColor(
            Color(0xFF4B371C),
            Color(0xFF281C0E),
            Color(0xFFE8B968),
            Color(0xFFFFE1A8),
        )
        GearPaletteStyle.TWO_ROCK_BOUTIQUE -> QuadColor(
            Color(0xFF1A2538),
            Color(0xFF0E1522),
            Color(0xFF7CB2FF),
            Color(0xFFE6EEF8),
        )
        GearPaletteStyle.MESA_HIGH_GAIN -> QuadColor(
            Color(0xFF271B20),
            Color(0xFF120D10),
            Color(0xFFE85D4A),
            Color(0xFFDCDDE4),
        )
        GearPaletteStyle.VOX_CHIME -> QuadColor(
            Color(0xFF3A1E1E),
            Color(0xFF1D0E0E),
            Color(0xFFE59854),
            Color(0xFFF6D4A8),
        )
        GearPaletteStyle.PEDAL_OVERDRIVE -> QuadColor(
            Color(0xFF163A2E),
            Color(0xFF0D231B),
            Color(0xFF34D399),
            Color(0xFFD1FAE5),
        )
        GearPaletteStyle.PEDAL_DISTORTION -> QuadColor(
            Color(0xFF3A1A26),
            Color(0xFF1F0E15),
            Color(0xFFF97316),
            Color(0xFFFED7AA),
        )
        GearPaletteStyle.CABINET_IR -> QuadColor(
            Color(0xFF252830),
            Color(0xFF14161B),
            Color(0xFFA7B1C2),
            Color(0xFFD9DFE9),
        )
    }

    Canvas(
        modifier = modifier.background(
            Brush.verticalGradient(listOf(bgTop, bgBottom)),
        ),
    ) {
        val w = this.size.width
        val h = this.size.height
        when (kind) {
            ToneAssetKind.PEDAL -> {
                // Pedal enclosure border
                drawRoundRect(
                    color = accentColor.copy(alpha = 0.28f),
                    topLeft = Offset(w * 0.14f, h * 0.12f),
                    size = Size(w * 0.72f, h * 0.76f),
                    cornerRadius = CornerRadius(w * 0.12f, w * 0.12f),
                    style = Stroke(width = w * 0.04f),
                )
                // Top 3 stompbox knobs
                for (frac in floatArrayOf(0.32f, 0.50f, 0.68f)) {
                    drawCircle(
                        color = knobColor,
                        radius = w * 0.068f,
                        center = Offset(w * frac, h * 0.32f),
                    )
                }
                // Status LED
                drawCircle(
                    color = accentColor,
                    radius = w * 0.042f,
                    center = Offset(w * 0.50f, h * 0.50f),
                )
                // Footswitch metal ring
                drawCircle(
                    color = knobColor.copy(alpha = 0.9f),
                    radius = w * 0.11f,
                    center = Offset(w * 0.50f, h * 0.71f),
                    style = Stroke(width = w * 0.045f),
                )
            }
            ToneAssetKind.IR -> {
                // Cabinet grille mesh lines + dual speaker cones
                drawRoundRect(
                    color = accentColor.copy(alpha = 0.25f),
                    topLeft = Offset(w * 0.10f, h * 0.14f),
                    size = Size(w * 0.80f, h * 0.72f),
                    cornerRadius = CornerRadius(w * 0.10f, w * 0.10f),
                    style = Stroke(width = w * 0.04f),
                )
                drawCircle(
                    color = accentColor.copy(alpha = 0.72f),
                    radius = w * 0.22f,
                    center = Offset(w * 0.50f, h * 0.50f),
                    style = Stroke(width = w * 0.045f),
                )
                drawCircle(
                    color = knobColor.copy(alpha = 0.85f),
                    radius = w * 0.075f,
                    center = Offset(w * 0.50f, h * 0.50f),
                )
            }
            ToneAssetKind.AMP, ToneAssetKind.FULL_RIG -> {
                // Amp faceplate metallic bar
                drawRoundRect(
                    color = accentColor.copy(alpha = 0.28f),
                    topLeft = Offset(w * 0.10f, h * 0.16f),
                    size = Size(w * 0.80f, h * 0.26f),
                    cornerRadius = CornerRadius(w * 0.06f, w * 0.06f),
                )
                // Control knobs
                for (frac in floatArrayOf(0.24f, 0.39f, 0.54f, 0.69f)) {
                    drawCircle(
                        color = knobColor,
                        radius = w * 0.052f,
                        center = Offset(w * frac, h * 0.29f),
                    )
                }
                // Pilot jewel LED
                drawCircle(
                    color = if (kind == ToneAssetKind.FULL_RIG) Color(0xFF10B981) else Color(0xFFFB7130),
                    radius = w * 0.045f,
                    center = Offset(w * 0.82f, h * 0.29f),
                )
                // Speaker grille below faceplate
                drawRoundRect(
                    color = accentColor.copy(alpha = 0.22f),
                    topLeft = Offset(w * 0.10f, h * 0.48f),
                    size = Size(w * 0.80f, h * 0.38f),
                    cornerRadius = CornerRadius(w * 0.06f, w * 0.06f),
                    style = Stroke(width = w * 0.035f),
                )
                drawCircle(
                    color = accentColor.copy(alpha = 0.55f),
                    radius = w * 0.14f,
                    center = Offset(w * 0.50f, h * 0.67f),
                    style = Stroke(width = w * 0.038f),
                )
            }
        }
    }
}

private data class QuadColor(
    val c1: Color,
    val c2: Color,
    val c3: Color,
    val c4: Color,
)
