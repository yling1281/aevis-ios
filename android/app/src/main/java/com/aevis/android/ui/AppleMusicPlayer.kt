package com.aevis.android.ui

import androidx.annotation.DrawableRes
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
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.Slider
import androidx.compose.material3.SliderDefaults
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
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
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.aevis.android.R

/**
 * 直接搬自 GitHub: javiitc/pantalla_apple_music (Reproductor.kt)
 * 「Apple Music — Pantalla de reproducción en Jetpack Compose」
 * 只改了：把写死的歌曲/封面/进度换成参数（适配层 AppleMusicPlayerScreen 在上面）。
 */

private val ColorPrincipal = Color.White
private val ColorSecundario = Color.White.copy(alpha = 0.6f)
private val ColorPistaInactiva = Color.White.copy(alpha = 0.3f)

/** 适配层：把我们的播放状态喂给原版 Apple Music 播放页。 */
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
            Row(
                modifier = Modifier.fillMaxWidth().padding(bottom = 4.dp),
                verticalAlignment = Alignment.CenterVertically
            ) {
                Text(
                    text = "⌄",
                    color = ColorPrincipal,
                    fontSize = 26.sp,
                    modifier = Modifier
                        .clip(CircleShape)
                        .background(Color.White.copy(alpha = 0.12f))
                        .tapable { onClose() }
                        .padding(horizontal = 12.dp, vertical = 2.dp)
                )
                Spacer(Modifier.weight(1f))
            }
            Spacer(Modifier.height(4.dp))
            if (cover != null) {
                Image(
                    bitmap = cover,
                    contentDescription = "Imagen de portada",
                    contentScale = ContentScale.Crop,
                    modifier = Modifier
                        .fillMaxWidth()
                        .aspectRatio(1f)
                        .clip(RoundedCornerShape(12.dp))
                )
            } else {
                Box(
                    modifier = Modifier
                        .fillMaxWidth()
                        .aspectRatio(1f)
                        .clip(RoundedCornerShape(12.dp))
                        .background(Color.White.copy(alpha = 0.12f))
                )
            }

            Spacer(modifier = Modifier.height(32.dp))

            Row(verticalAlignment = Alignment.CenterVertically) {
                Column(modifier = Modifier.weight(1f)) {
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
                        modifier = Modifier.padding(top = 2.dp),
                        fontSize = 18.sp,
                        fontWeight = FontWeight.Normal,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis
                    )
                }
            }

            Spacer(Modifier.height(16.dp))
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

            Spacer(Modifier.weight(1f))
            BarraVolumen()

            Spacer(Modifier.height(24.dp))
            BotonesInferiores(onLetra = onLetra, onCola = onCola)
        }

        if (showLyrics && lyricsContent != null) {
            Box(
                Modifier
                    .fillMaxSize()
                    .background(Color.Black.copy(alpha = 0.72f))
                    .pointerInput(Unit) {
                        awaitPointerEventScope {
                            while (true) {
                                val ev = awaitPointerEvent()
                                ev.changes.forEach { it.consume() }
                                if (ev.type == androidx.compose.ui.input.pointer.PointerEventType.Release) onLetra()
                            }
                        }
                    }
                    .padding(horizontal = 18.dp, vertical = 60.dp)
            ) { lyricsContent() }
        }

        if (showQueue && queueContent != null) {
            Box(
                Modifier
                    .fillMaxSize()
                    .background(Color.Black.copy(alpha = 0.78f))
                    .pointerInput(Unit) {
                        awaitPointerEventScope {
                            while (true) {
                                val ev = awaitPointerEvent()
                                ev.changes.forEach { it.consume() }
                                if (ev.type == androidx.compose.ui.input.pointer.PointerEventType.Release) onCola()
                            }
                        }
                    }
                    .padding(horizontal = 18.dp, vertical = 60.dp)
            ) { queueContent() }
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
        BotonControl(R.drawable.baseline_skip_previous_24, "Anterior", 44.dp, onAnterior)
        BotonControl(
            icono = if (reproduciendo) R.drawable.baseline_pause_24 else R.drawable.baseline_play_arrow_24,
            descripcion = if (reproduciendo) "Pausa" else "Reproducir",
            tamano = 64.dp,
            onClick = onPlayPause
        )
        BotonControl(R.drawable.baseline_skip_next_24, "Siguiente", 44.dp, onSiguiente)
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
        BotonControl(R.drawable.baseline_format_quote_24, "歌词", 24.dp, onLetra, ColorSecundario)
        BotonControl(R.drawable.baseline_format_list_bulleted_24, "播放队列", 24.dp, onCola, ColorSecundario)
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun BarraVolumen() {
    val coloresVolumen = SliderDefaults.colors(
        activeTrackColor = ColorPrincipal,
        inactiveTrackColor = ColorPistaInactiva
    )
    var volumen by remember { mutableFloatStateOf(50f) }

    Row(
        modifier = Modifier.fillMaxWidth(),
        verticalAlignment = Alignment.CenterVertically
    ) {
        Icon(
            painter = painterResource(R.drawable.baseline_volume_down_24),
            contentDescription = "Bajar volumen",
            tint = ColorSecundario,
            modifier = Modifier.size(20.dp)
        )
        Spacer(Modifier.width(8.dp))
        Slider(
            value = volumen,
            onValueChange = { volumen = it },
            valueRange = 0f..100f,
            modifier = Modifier.weight(1f),
            thumb = {},
            track = { estado ->
                SliderDefaults.Track(
                    sliderState = estado,
                    colors = coloresVolumen,
                    modifier = Modifier.height(6.dp),
                    thumbTrackGapSize = 0.dp,
                    drawStopIndicator = null
                )
            }
        )
        Spacer(Modifier.width(8.dp))
        Icon(
            painter = painterResource(R.drawable.baseline_volume_up_24),
            contentDescription = "Subir volumen",
            tint = ColorSecundario,
            modifier = Modifier.size(20.dp)
        )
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
    val tiempoRestante = "-${tiempo(duracion.toInt() - posicion.toInt())}"

    Column(modifier = Modifier.fillMaxWidth()) {
        Slider(
            value = posicion,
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
            Text(text = tiempoTranscurrido, fontSize = 12.sp, color = ColorSecundario)
            Text(text = tiempoRestante, fontSize = 12.sp, color = ColorSecundario)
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
