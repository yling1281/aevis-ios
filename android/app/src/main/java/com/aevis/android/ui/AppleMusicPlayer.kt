package com.aevis.android.ui

import androidx.annotation.DrawableRes
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInVertically
import androidx.compose.animation.slideOutVertically
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.systemBarsPadding
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.Slider
import androidx.compose.material3.SliderDefaults
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.input.pointer.pointerInput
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

/**
 * 全屏播放页（2026-12-27 精简重排，对齐 Aevis 苹果风）：
 *  · 去掉原版移植过来、只改本地 state 的**假音量滑杆**（`BarraVolumen` 已删除）；
 *  · 去掉两个 `weight(1f)` 黏出来的空档，信息层级收成「封面 → 歌名/歌手 → 进度 → 播控 → 辅助」；
 *  · 歌词 / 队列面板从硬切改成淡入上浮 sheet，点空白收起；
 *  · 封面进场淡入微缩放，返回胶囊与底部辅助按钮补按压反馈。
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
    showLyrics: Boolean = false,
    lyricsContent: (@Composable () -> Unit)? = null,
    showQueue: Boolean = false,
    queueContent: (@Composable () -> Unit)? = null,
    subtitle: String = ""
) {
    val (colorArriba, colorAbajo) = coloresDePortada(cover)

    Box(
        modifier = Modifier
            .fillMaxSize()
            .background(Brush.verticalGradient(listOf(colorArriba, colorAbajo)))
    ) {
        Column(
            modifier = Modifier
                .fillMaxSize()
                .systemBarsPadding()
                .padding(horizontal = 24.dp, vertical = 16.dp)
        ) {
            // 顶栏：返回胶囊 + 「正在播放」层级标题
            Row(
                modifier = Modifier.fillMaxWidth().padding(bottom = 10.dp),
                verticalAlignment = Alignment.CenterVertically
            ) {
                Box(
                    Modifier.clip(CircleShape)
                        .background(Color.White.copy(alpha = 0.14f))
                        .tapable { onClose() }
                        .padding(horizontal = 12.dp, vertical = 4.dp)
                ) {
                    Text(
                        text = "⌄",
                        color = ColorPrincipal,
                        fontSize = 24.sp,
                        fontWeight = FontWeight.Medium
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
                Spacer(Modifier.size(36.dp))
            }

            Spacer(Modifier.height(8.dp))

            // 封面：连续圆角 + 入场淡入微缩放
            Box(
                Modifier.fillMaxWidth()
                    .aspectRatio(1f)
                    .clip(squircle(18.dp))
                    .motionAppear(
                        fromBlur = 0.dp, fromScale = 0.96f,
                        fromOffsetYDp = 12f, durationMillis = 320
                    )
            ) {
                if (cover != null) {
                    Image(
                        bitmap = cover,
                        contentDescription = title,
                        contentScale = ContentScale.Crop,
                        modifier = Modifier.fillMaxSize()
                    )
                } else {
                    Box(Modifier.fillMaxSize().background(Color.White.copy(alpha = 0.12f)))
                }
            }

            Spacer(Modifier.height(26.dp))

            // 信息层级：歌名 22 粗 / 歌手 15 / 专辑或音源 11.5 淡
            Column(Modifier.fillMaxWidth()) {
                Text(
                    text = title,
                    color = ColorPrincipal,
                    fontSize = 22.sp,
                    fontWeight = FontWeight.Bold,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis
                )
                Text(
                    text = artist,
                    color = ColorSecundario,
                    modifier = Modifier.padding(top = 3.dp),
                    fontSize = 15.sp,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis
                )
                if (subtitle.isNotBlank()) {
                    Text(
                        text = subtitle,
                        color = ColorSecundario.copy(alpha = 0.72f),
                        modifier = Modifier.padding(top = 2.dp),
                        fontSize = 11.5.sp,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis
                    )
                }
            }

            Spacer(Modifier.height(20.dp))
            BarraDuracion(
                posicion = posicion,
                duracion = duracion.coerceAtLeast(1f),
                onPosicionCambia = onPosicionCambia
            )

            Spacer(Modifier.weight(1f))
            ControlesReproduccion(
                reproduciendo = reproduciendo,
                onPlayPause = onPlayPause,
                onAnterior = onAnterior,
                onSiguiente = onSiguiente
            )
            Spacer(Modifier.height(20.dp))
            BotonesInferiores(onLetra = onLetra, onCola = onCola)
        }

        if (showLyrics && lyricsContent != null) {
            SheetDismiss(onDismiss = onLetra, alpha = 0.78f, content = lyricsContent)
        }

        if (showQueue && queueContent != null) {
            SheetDismiss(onDismiss = onCola, alpha = 0.84f, content = queueContent)
        }
    }
}

/** 歌词 / 队列临时面板：淡入上浮，点空白收起（不再硬切盖上去）。*/
@Composable
private fun SheetDismiss(
    onDismiss: () -> Unit,
    alpha: Float,
    content: @Composable () -> Unit
) {
    AnimatedVisibility(
        visible = true,
        enter = fadeIn() + slideInVertically { it / 6 },
        exit = fadeOut() + slideOutVertically { it / 6 }
    ) {
        Box(
            Modifier
                .fillMaxSize()
                .background(Color.Black.copy(alpha = alpha))
                .pointerInput(Unit) {
                    awaitPointerEventScope {
                        while (true) {
                            val ev = awaitPointerEvent()
                            ev.changes.forEach { it.consume() }
                            if (ev.type == androidx.compose.ui.input.pointer.PointerEventType.Release) onDismiss()
                        }
                    }
                }
                .padding(horizontal = 18.dp, vertical = 60.dp)
        ) { content() }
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
        BotonControl(R.drawable.baseline_skip_previous_24, "上一首", 44.dp, onAnterior)
        BotonControl(
            icono = if (reproduciendo) R.drawable.baseline_pause_24 else R.drawable.baseline_play_arrow_24,
            descripcion = if (reproduciendo) "暂停" else "播放",
            tamano = 64.dp,
            onClick = onPlayPause
        )
        BotonControl(R.drawable.baseline_skip_next_24, "下一首", 44.dp, onSiguiente)
    }
}

@Composable
fun BotonControl(
    @DrawableRes icono: Int,
    descripcion: String,
    tamano: Dp,
    onClick: () -> Unit,
    color: Color = ColorPrincipal
) {
    IconButton(onClick = onClick, modifier = Modifier.size(tamano + 16.dp)) {
        Icon(
            painter = painterResource(icono),
            contentDescription = descripcion,
            tint = color,
            modifier = Modifier.size(tamano)
        )
    }
}

@Composable
fun BotonesInferiores(onLetra: () -> Unit = {}, onCola: () -> Unit = {}) {
    Row(
        modifier = Modifier.fillMaxWidth(),
        horizontalArrangement = Arrangement.SpaceEvenly
    ) {
        BottomAction(R.drawable.baseline_format_quote_24, tr("歌词"), onLetra)
        BottomAction(R.drawable.baseline_format_list_bulleted_24, tr("队列"), onCola)
    }
}

@Composable
private fun BottomAction(@DrawableRes icono: Int, label: String, onClick: () -> Unit) {
    Column(
        Modifier.clip(squircle(14.dp))
            .tapable(onClick = onClick)
            .padding(horizontal = 24.dp, vertical = 8.dp),
        horizontalAlignment = Alignment.CenterHorizontally
    ) {
        Icon(painterResource(icono), null, tint = ColorSecundario, modifier = Modifier.size(22.dp))
        Spacer(Modifier.height(4.dp))
        Text(label, fontSize = 11.sp, color = ColorSecundario)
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
            Text(text = tiempoRestante, fontSize = 11.5.sp, color = ColorSecundario,
                textAlign = TextAlign.End)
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
