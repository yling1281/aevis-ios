package com.aevis.android.ui

import androidx.annotation.DrawableRes
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInVertically
import androidx.compose.animation.slideOutVertically
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.Slider
import androidx.compose.material3.SliderDefaults
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.rotate
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.asAndroidBitmap
import androidx.compose.ui.graphics.lerp
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.aevis.android.R
import com.aevis.android.core.I18n.tr
import kotlin.math.abs

/**
 * 全屏播放页（对齐 iOS `MusicPlayerView.swift` 的竖屏贴底版式 + Aevis 苹果风）：
 *  · 顶栏：左 44 圆形玻璃收起键；右「歌词 / 队列 / 分享」三颗圆形玻璃键（分享在最右）；
 *  · 标题行：居中歌名 + 歌手；
 *  · 中部舞台：默认滚动歌词（当前句高亮放大居中、前后句淡出模糊、随进度自动滚动、点句跳转），
 *    点「封面」切到封面视图，点封面回到歌词；
 *  · 底部：进度条、播控、「歌词 / 队列 / 分享」次行；
 *  · 队列仍以淡入上浮 sheet 呈现，点空白收起。
 */
private val ColorPrincipal = Color.White
private val ColorSecundario = Color.White.copy(alpha = 0.68f)
private val ColorPistaInactiva = Color.White.copy(alpha = 0.28f)

/** 适配层：把我们的播放状态喂给全屏播放页。 */
@Composable
fun AppleMusicPlayerScreen(
    title: String,
    artist: String,
    cover: ImageBitmap?,
    reproduciendo: Boolean,
    posicion: Float,
    duracion: Float,
    onPlayPause: () -> Unit,
    onPosicionCambia: (Float) -> Unit,
    onAnterior: () -> Unit,
    onSiguiente: () -> Unit,
    onLetra: () -> Unit = {},
    onCola: () -> Unit = {},
    onMore: () -> Unit = {},
    onClose: () -> Unit = {},
    showLyrics: Boolean = true,
    lyricsContent: (@Composable () -> Unit)? = null,
    showQueue: Boolean = false,
    queueContent: (@Composable () -> Unit)? = null,
    subtitle: String = "",
    // 真实歌词数据（毫秒 → 文本）与点击跳转
    lyrics: List<Pair<Int, String>> = emptyList(),
    lineIdx: Int = 0,
    onSeekMs: (Int) -> Unit = {},
    // 右上角分享入口
    onShare: () -> Unit = {}
) {
    val (colorArriba, colorAbajo) = coloresDePortada(cover)
    val veil = lerp(colorArriba, colorAbajo, 0.5f)

    Column(
        modifier = Modifier
            .fillMaxSize()
            .background(Brush.verticalGradient(listOf(colorArriba, colorAbajo)))
            // 父级 Scaffold 已加 statusBarsPadding，这里只补底部导航条避让
            .navigationBarsPadding()
            .padding(horizontal = 16.dp, vertical = 10.dp)
    ) {
        // ── 顶栏：左收起，右「歌词 / 队列 / 分享」（顺序与 iOS 对齐，分享在最右）──
        Row(
            modifier = Modifier.fillMaxWidth().height(46.dp),
            verticalAlignment = Alignment.CenterVertically
        ) {
            PlayerGlassButton(
                size = 44.dp,
                label = tr("收起播放页"),
                onClick = onClose
            ) {
                Icon(
                    painter = painterResource(R.drawable.ic_chevron),
                    contentDescription = null,
                    tint = ColorPrincipal,
                    modifier = Modifier.size(19.dp).rotate(90f)
                )
            }
            Spacer(Modifier.weight(1f))
            Text(
                text = tr("正在播放"),
                color = ColorSecundario,
                fontSize = 12.sp,
                fontWeight = FontWeight.Medium
            )
            Spacer(Modifier.weight(1f))
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                PlayerGlassButton(
                    size = 36.dp, label = tr("歌词"), active = showLyrics,
                    onClick = onLetra
                ) {
                    Icon(
                        painter = painterResource(R.drawable.baseline_format_quote_24),
                        contentDescription = null, tint = ColorPrincipal,
                        modifier = Modifier.size(17.dp)
                    )
                }
                PlayerGlassButton(
                    size = 36.dp, label = tr("队列"), active = showQueue,
                    onClick = onCola
                ) {
                    Icon(
                        painter = painterResource(R.drawable.baseline_format_list_bulleted_24),
                        contentDescription = null, tint = ColorPrincipal,
                        modifier = Modifier.size(17.dp)
                    )
                }
                PlayerGlassButton(
                    size = 36.dp, label = tr("分享"), onClick = onShare
                ) {
                    Icon(
                        painter = painterResource(R.drawable.ic_export),
                        contentDescription = null, tint = ColorPrincipal,
                        modifier = Modifier.size(17.dp)
                    )
                }
            }
        }

        Spacer(Modifier.height(10.dp))

        // ── 标题行（iOS soloTitleRow）──
        Column(
            Modifier.fillMaxWidth(),
            horizontalAlignment = Alignment.CenterHorizontally
        ) {
            Text(
                text = title, color = ColorPrincipal,
                fontSize = 17.sp, fontWeight = FontWeight.SemiBold,
                maxLines = 1, overflow = TextOverflow.Ellipsis
            )
            Text(
                text = artist, color = ColorSecundario.copy(alpha = 0.82f),
                fontSize = 12.sp, modifier = Modifier.padding(top = 2.dp),
                maxLines = 1, overflow = TextOverflow.Ellipsis
            )
        }

        Spacer(Modifier.height(12.dp))

        // ── 中部舞台：歌词 ⇄ 封面 ──
        Box(Modifier.weight(1f).fillMaxWidth()) {
            if (showLyrics) {
                LyricStage(
                    cover = cover, lyrics = lyrics, lineIdx = lineIdx,
                    veil = veil, subtitle = subtitle,
                    onToggleStage = onLetra, onSeekMs = onSeekMs
                )
            } else {
                CoverStage(
                    cover = cover, subtitle = subtitle,
                    onToggleStage = onLetra
                )
            }
        }

        Spacer(Modifier.height(12.dp))
        BarraDuracion(
            posicion = posicion,
            duracion = duracion.coerceAtLeast(1f),
            onPosicionCambia = onPosicionCambia
        )
        Spacer(Modifier.height(12.dp))
        ControlesReproduccion(
            reproduciendo = reproduciendo,
            onPlayPause = onPlayPause,
            onAnterior = onAnterior,
            onSiguiente = onSiguiente
        )
        Spacer(Modifier.height(8.dp))
        BotonesInferiores(
            onLetra = onLetra, onCola = onCola, onShare = onShare,
            showLyrics = showLyrics, showQueue = showQueue
        )
    }

    if (showQueue && queueContent != null) {
        SheetDismiss(onDismiss = onCola, alpha = 0.78f, content = queueContent)
    }
}

/** 顶部/底部圆形玻璃小按钮。 */
@Composable
private fun PlayerGlassButton(
    size: Dp,
    label: String,
    active: Boolean = false,
    onClick: () -> Unit,
    content: @Composable () -> Unit
) {
    Box(
        Modifier.size(size)
            .clip(CircleShape)
            .background(
                Color.White.copy(alpha = if (active) 0.34f else 0.18f)
            )
            .border(
                0.8.dp, Color.White.copy(alpha = if (active) 0.45f else 0.20f), CircleShape
            )
            .tapable(onClick = onClick),
        contentAlignment = Alignment.Center
    ) { content() }
}

/** 滚动歌词舞台：当前句高亮放大居中，前后句淡出+模糊，随进度自动滚动，点击歌词跳转。 */
@Composable
private fun LyricStage(
    cover: ImageBitmap?,
    lyrics: List<Pair<Int, String>>,
    lineIdx: Int,
    veil: Color,
    subtitle: String,
    onToggleStage: () -> Unit,
    onSeekMs: (Int) -> Unit
) {
    val list = rememberLazyListState()
    LaunchedEffect(lineIdx, lyrics.size) {
        if (lyrics.isEmpty()) return@LaunchedEffect
        val i = lineIdx.coerceIn(0, lyrics.lastIndex)
        val vp = list.layoutInfo.viewportSize.height
        val itemH = list.layoutInfo.visibleItemsInfo.firstOrNull { it.index == i }?.size ?: 96
        val offset = -((vp - itemH) / 2).coerceAtLeast(0)
        runCatching { list.animateScrollToItem(i, offset) }
    }

    Box(Modifier.fillMaxSize().clip(squircle(22.dp))) {
        if (lyrics.isEmpty()) {
            Column(
                Modifier.fillMaxSize(),
                verticalArrangement = Arrangement.Center,
                horizontalAlignment = Alignment.CenterHorizontally
            ) {
                Icon(
                    painter = painterResource(R.drawable.ic_row_music),
                    contentDescription = null,
                    tint = Color.White.copy(alpha = 0.42f),
                    modifier = Modifier.size(34.dp)
                )
                Spacer(Modifier.height(10.dp))
                Text(
                    tr("暂无歌词"), fontSize = 14.sp,
                    color = Color.White.copy(alpha = 0.60f)
                )
                if (subtitle.isNotBlank()) {
                    Spacer(Modifier.height(4.dp))
                    Text(
                        subtitle, fontSize = 11.5.sp,
                        color = Color.White.copy(alpha = 0.40f),
                        maxLines = 1, overflow = TextOverflow.Ellipsis
                    )
                }
                Spacer(Modifier.height(16.dp))
                Text(
                    tr("点「封面」查看专辑图"), fontSize = 11.sp,
                    color = Color.White.copy(alpha = 0.40f)
                )
            }
        } else {
            LazyColumn(
                state = list,
                modifier = Modifier.fillMaxSize(),
                contentPadding = PaddingValues(vertical = 120.dp),
                horizontalAlignment = Alignment.CenterHorizontally
            ) {
                itemsIndexed(lyrics) { i, row ->
                    val d = abs(i - lineIdx)
                    val active = i == lineIdx
                    val alpha = (0.92f - d * 0.17f).coerceIn(0.24f, 0.92f)
                    val blur = if (d in 1..3) (d * 1.1f).dp else 0.dp
                    Text(
                        text = row.second,
                        fontSize = if (active) 22.sp else 18.sp,
                        fontWeight = if (active) FontWeight.Bold else FontWeight.Normal,
                        color = Color.White.copy(alpha = alpha),
                        textAlign = TextAlign.Center,
                        lineHeight = if (active) 30.sp else 25.sp,
                        modifier = Modifier
                            .fillMaxWidth()
                            .blurIf(blur)
                            .clip(squircle(12.dp))
                            .tapable { onSeekMs(row.first) }
                            .padding(horizontal = 16.dp, vertical = 8.dp)
                    )
                }
            }
            // 上下渐隐（与 iOS lyricFade 同口径）
            Box(
                Modifier.fillMaxWidth().height(64.dp).align(Alignment.TopCenter)
                    .background(Brush.verticalGradient(listOf(veil, Color.Transparent)))
            )
            Box(
                Modifier.fillMaxWidth().height(72.dp).align(Alignment.BottomCenter)
                    .background(Brush.verticalGradient(listOf(Color.Transparent, veil)))
            )
        }
        // 右上角「封面」切换胶囊
        Box(
            Modifier.align(Alignment.TopEnd).padding(top = 4.dp, end = 2.dp)
                .clip(RoundedCornerShape(50))
                .background(Color.Black.copy(alpha = 0.30f))
                .tapable(onClick = onToggleStage)
                .padding(horizontal = 11.dp, vertical = 5.dp)
        ) {
            Text(tr("封面"), fontSize = 11.sp, color = Color.White.copy(alpha = 0.86f))
        }
    }
}

/** 封面舞台：点整块切回滚动歌词（iOS soloStageMode）。 */
@Composable
private fun CoverStage(
    cover: ImageBitmap?,
    subtitle: String,
    onToggleStage: () -> Unit
) {
    BoxWithConstraints(
        Modifier.fillMaxSize().clip(squircle(22.dp)).tapable(onClick = onToggleStage),
        contentAlignment = Alignment.Center
    ) {
        val side = minOf(maxWidth - 28.dp, maxHeight - 64.dp, 300.dp).coerceAtLeast(140.dp)
        Column(horizontalAlignment = Alignment.CenterHorizontally) {
            Box(
                Modifier.size(side)
                    .shadow(22.dp, squircle(24.dp), ambientColor = Color.Black, spotColor = Color.Black)
                    .clip(squircle(24.dp))
                    .motionAppear(
                        fromBlur = 0.dp, fromScale = 0.96f,
                        fromOffsetYDp = 10f, durationMillis = 320
                    )
            ) {
                if (cover != null) {
                    Image(
                        bitmap = cover, contentDescription = null,
                        contentScale = ContentScale.Crop, modifier = Modifier.fillMaxSize()
                    )
                } else {
                    Box(
                        Modifier.fillMaxSize().background(Color.White.copy(alpha = 0.12f)),
                        contentAlignment = Alignment.Center
                    ) {
                        Icon(
                            painter = painterResource(R.drawable.ic_row_music),
                            contentDescription = null, tint = Color.White.copy(alpha = 0.5f),
                            modifier = Modifier.size(48.dp)
                        )
                    }
                }
            }
            Spacer(Modifier.height(14.dp))
            if (subtitle.isNotBlank()) {
                Text(
                    subtitle, fontSize = 12.sp, color = Color.White.copy(alpha = 0.55f),
                    maxLines = 1, overflow = TextOverflow.Ellipsis
                )
                Spacer(Modifier.height(6.dp))
            }
            Text(tr("点封面回到歌词"), fontSize = 11.sp, color = Color.White.copy(alpha = 0.42f))
        }
    }
}

/** 歌词 / 队列临时面板：淡入上浮底部卡片，点空白收起。 */
@Composable
private fun SheetDismiss(
    onDismiss: () -> Unit,
    alpha: Float,
    content: @Composable () -> Unit
) {
    Box(
        Modifier.fillMaxSize()
            .background(Color.Black.copy(alpha = alpha))
            .tapable(onClick = onDismiss),
        contentAlignment = Alignment.BottomCenter
    ) {
        AnimatedVisibility(
            visible = true,
            enter = fadeIn() + slideInVertically { it / 6 },
            exit = fadeOut() + slideOutVertically { it / 6 }
        ) {
            Column(
                Modifier.fillMaxWidth()
                    .clip(RoundedCornerShape(topStart = 22.dp, topEnd = 22.dp))
                    .background(Color(0xFF1B1F2B))
                    .tapable {}
                    .padding(horizontal = 18.dp, vertical = 16.dp)
                    .navigationBarsPadding()
            ) { content() }
        }
    }
}

@Composable
fun ControlesReproduccion(
    reproduciendo: Boolean,
    onPlayPause: () -> Unit,
    onAnterior: () -> Unit,
    onSiguiente: () -> Unit
) {
    Row(
        modifier = Modifier.fillMaxWidth(),
        horizontalArrangement = Arrangement.SpaceEvenly,
        verticalAlignment = Alignment.CenterVertically
    ) {
        BotonControl(R.drawable.baseline_skip_previous_24, "上一首", 34.dp, onAnterior)
        BotonControl(
            icono = if (reproduciendo) R.drawable.baseline_pause_24 else R.drawable.baseline_play_arrow_24,
            descripcion = if (reproduciendo) "暂停" else "播放",
            tamano = 30.dp,
            onClick = onPlayPause,
            whiteCircle = true
        )
        BotonControl(R.drawable.baseline_skip_next_24, "下一首", 34.dp, onSiguiente)
    }
}

@Composable
fun BotonControl(
    @DrawableRes icono: Int,
    descripcion: String,
    tamano: Dp,
    onClick: () -> Unit,
    color: Color = ColorPrincipal,
    whiteCircle: Boolean = false
) {
    if (whiteCircle) {
        Box(
            Modifier.size(64.dp).clip(CircleShape).background(Color.White)
                .tapable(onClick = onClick),
            contentAlignment = Alignment.Center
        ) {
            Icon(
                painter = painterResource(icono), contentDescription = descripcion,
                tint = Color(0xFF141A26), modifier = Modifier.size(tamano)
            )
        }
    } else {
        IconButton(onClick = onClick, modifier = Modifier.size(tamano + 16.dp)) {
            Icon(
                painter = painterResource(icono),
                contentDescription = descripcion,
                tint = color,
                modifier = Modifier.size(tamano)
            )
        }
    }
}

@Composable
fun BotonesInferiores(
    onLetra: () -> Unit = {},
    onCola: () -> Unit = {},
    onShare: () -> Unit = {},
    showLyrics: Boolean = false,
    showQueue: Boolean = false
) {
    Row(
        modifier = Modifier.fillMaxWidth(),
        horizontalArrangement = Arrangement.SpaceEvenly
    ) {
        BottomAction(
            R.drawable.baseline_format_quote_24, tr("歌词"), onLetra,
            active = showLyrics
        )
        BottomAction(
            R.drawable.baseline_format_list_bulleted_24, tr("队列"), onCola,
            active = showQueue
        )
        BottomAction(R.drawable.ic_export, tr("分享"), onShare)
    }
}

@Composable
private fun BottomAction(
    @DrawableRes icono: Int, label: String, onClick: () -> Unit,
    active: Boolean = false
) {
    Column(
        Modifier.clip(squircle(14.dp))
            .tapable(onClick = onClick)
            .padding(horizontal = 24.dp, vertical = 6.dp),
        horizontalAlignment = Alignment.CenterHorizontally
    ) {
        Icon(
            painterResource(icono), null,
            tint = if (active) ColorPrincipal else ColorSecundario,
            modifier = Modifier.size(21.dp)
        )
        Spacer(Modifier.height(3.dp))
        Text(label, fontSize = 11.sp, color = if (active) ColorPrincipal else ColorSecundario)
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun BarraDuracion(
    posicion: Float,
    duracion: Float,
    onPosicionCambia: (Float) -> Unit
) {
    val coloresDuracion = SliderDefaults.colors(
        activeTrackColor = ColorPrincipal,
        inactiveTrackColor = ColorPistaInactiva
    )

    val tiempoTranscurrido = tiempo(posicion.toInt())
    val tiempoRestante = "-${tiempo((duracion.toInt() - posicion.toInt()).coerceAtLeast(0))}"

    Column(modifier = Modifier.fillMaxWidth()) {
        Slider(
            value = posicion.coerceIn(0f, duracion),
            onValueChange = onPosicionCambia,
            valueRange = 0f..duracion,
            thumb = {},
            track = { estado ->
                SliderDefaults.Track(
                    sliderState = estado,
                    colors = coloresDuracion,
                    modifier = Modifier.height(6.dp),
                    thumbTrackGapSize = 0.dp,
                    drawStopIndicator = null
                )
            }
        )
        Row(
            modifier = Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.SpaceBetween
        ) {
            Text(text = tiempoTranscurrido, fontSize = 11.5.sp, color = ColorSecundario)
            Text(
                text = tiempoRestante, fontSize = 11.5.sp, color = ColorSecundario,
                textAlign = TextAlign.End
            )
        }
    }
}

@Composable
fun coloresDePortada(cover: ImageBitmap?): Pair<Color, Color> {
    return remember(cover) {
        if (cover == null) return@remember Pair(Color(0xFF2A2A3A), Color(0xFF101018))
        val bitmap = android.graphics.Bitmap.createScaledBitmap(cover.asAndroidBitmap(), 20, 20, true)
        val arriba = colorMedio(bitmap, 0 until 10)
        val abajo = colorMedio(bitmap, 10 until 20)
        Pair(
            lerp(arriba, Color.Black, 0.25f),
            lerp(abajo, Color.Black, 0.55f)
        )
    }
}

private fun colorMedio(bitmap: android.graphics.Bitmap, filas: IntRange): Color {
    var rojo = 0L
    var verde = 0L
    var azul = 0L
    var total = 0
    for (y in filas) {
        for (x in 0 until bitmap.width) {
            val pixel = bitmap.getPixel(x, y)
            rojo += android.graphics.Color.red(pixel)
            verde += android.graphics.Color.green(pixel)
            azul += android.graphics.Color.blue(pixel)
            total++
        }
    }
    return Color(
        red = (rojo / total).toInt(),
        green = (verde / total).toInt(),
        blue = (azul / total).toInt()
    )
}

fun tiempo(segundosTotales: Int): String {
    val min = segundosTotales / 60
    val segundos = segundosTotales % 60
    return "%d:%02d".format(min, segundos)
}
