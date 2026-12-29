package com.aevis.android.ui

import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.BitmapShader
import android.graphics.Canvas
import android.graphics.LinearGradient
import android.graphics.Matrix
import android.graphics.Paint
import android.graphics.RectF
import android.graphics.Shader
import android.graphics.Typeface
import android.os.Build
import android.os.Environment
import android.provider.MediaStore
import android.text.TextPaint
import android.text.TextUtils
import android.widget.Toast
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.asAndroidBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalClipboardManager
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import androidx.core.content.FileProvider
import com.aevis.android.R
import com.aevis.android.core.I18n.tr
import java.io.File
import java.io.FileOutputStream

/**
 * 音乐分享页（对齐 iOS `MusicShareCard.swift` / `MusicSheets.swift` 的「分享这首歌」）：
 *  · 顶部是「取消 / 分享这首歌」标题栏；
 *  · 中间是带封面、歌名、歌手、音源与 Aevis 品牌标识的卡片预览；
 *  · 底部三个真实动作：系统分享（ACTION_SEND，带卡片图 + 文案）、保存图片到相册、复制文案。
 *
 * 全程中文文案，V2 token + squircle + 弹簧上浮，不做假按钮。
 */
@Composable
fun MusicShareSheet(
    songName: String,
    artist: String,
    coverUrl: String = "",
    coverBitmap: ImageBitmap? = null,
    sourceTitle: String = "网易云",
    onClose: () -> Unit
) {
    val ctx = LocalContext.current
    val clipboard = LocalClipboardManager.current
    val ink = MaterialTheme.colorScheme.onSurface
    val safeName = songName.ifBlank { "这首歌" }
    val safeArtist = artist.ifBlank { "未知歌手" }
    val shareText = "「$safeName」· $safeArtist\n来自 Aevis · $sourceTitle"

    Dialog(
        onDismissRequest = onClose,
        properties = DialogProperties(usePlatformDefaultWidth = false)
    ) {
        Box(
            Modifier.fillMaxSize()
                .background(Color.Black.copy(alpha = 0.62f))
                .tapable(onClick = onClose),
            contentAlignment = Alignment.BottomCenter
        ) {
            Column(
                Modifier.fillMaxWidth()
                    .motionAppear(
                        fromBlur = 0.dp, fromScale = 1f,
                        fromOffsetYDp = 40f, durationMillis = 300
                    )
                    .clip(RoundedCornerShape(topStart = 24.dp, topEnd = 24.dp))
                    .background(MaterialTheme.colorScheme.background)
                    .tapable {}
                    .verticalScroll(rememberScrollState())
                    .padding(horizontal = V2.gutter, vertical = 16.dp)
                    .navigationBarsPadding()
            ) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text(
                        tr("取消"), fontSize = 13.5.sp, color = ink.copy(alpha = 0.6f),
                        modifier = Modifier.tapable(onClick = onClose).padding(vertical = 4.dp)
                    )
                    Spacer(Modifier.weight(1f))
                    Text(
                        tr("分享这首歌"), fontSize = 16.sp,
                        fontWeight = FontWeight.SemiBold, color = ink
                    )
                    Spacer(Modifier.weight(1f))
                    Spacer(Modifier.width(32.dp))
                }
                Spacer(Modifier.height(14.dp))

                // 卡片预览：深墨渐变 + 音源色点 + Aevis 品牌标识
                Box(
                    Modifier.fillMaxWidth()
                        .clip(squircle(22.dp))
                        .background(
                            Brush.verticalGradient(
                                listOf(V2.accent, V2.bgDark)
                            )
                        )
                        .border(1.dp, Color.White.copy(alpha = 0.16f), squircle(22.dp))
                        .padding(horizontal = 20.dp, vertical = 22.dp)
                ) {
                    Column(
                        Modifier.fillMaxWidth(),
                        horizontalAlignment = Alignment.CenterHorizontally
                    ) {
                        Box(
                            Modifier.size(136.dp)
                                .clip(squircle(16.dp))
                                .background(Color.White.copy(alpha = 0.12f)),
                            contentAlignment = Alignment.Center
                        ) {
                            when {
                                coverBitmap != null -> Image(
                                    bitmap = coverBitmap,
                                    contentDescription = safeName,
                                    contentScale = ContentScale.Crop,
                                    modifier = Modifier.fillMaxSize()
                                )
                                coverUrl.isNotBlank() -> BigImage(
                                    coverOf(coverUrl, 300), safeName, Modifier.fillMaxSize()
                                )
                                else -> Icon(
                                    painter = painterResource(R.drawable.ic_row_music),
                                    contentDescription = null,
                                    tint = Color.White.copy(alpha = 0.65f),
                                    modifier = Modifier.size(38.dp)
                                )
                            }
                        }
                        Spacer(Modifier.height(14.dp))
                        Text(
                            safeName, fontSize = 18.sp, fontWeight = FontWeight.SemiBold,
                            color = Color.White, maxLines = 2, overflow = TextOverflow.Ellipsis,
                            textAlign = TextAlign.Center
                        )
                        Spacer(Modifier.height(4.dp))
                        Text(
                            safeArtist, fontSize = 13.sp,
                            color = Color.White.copy(alpha = 0.68f),
                            maxLines = 1, overflow = TextOverflow.Ellipsis,
                            textAlign = TextAlign.Center
                        )
                        Spacer(Modifier.height(14.dp))
                        Row(verticalAlignment = Alignment.CenterVertically) {
                            Icon(
                                painter = painterResource(R.drawable.ic_brand_aevis),
                                contentDescription = null,
                                tint = Color.White,
                                modifier = Modifier.size(18.dp)
                            )
                            Spacer(Modifier.width(6.dp))
                            Text(
                                "Aevis · $sourceTitle",
                                fontSize = 12.sp, color = Color.White.copy(alpha = 0.78f)
                            )
                        }
                    }
                }
                Spacer(Modifier.height(16.dp))
                Text(
                    tr("分享到"), fontSize = 12.sp, fontWeight = FontWeight.Medium,
                    color = V2.textSecondary
                )
                Spacer(Modifier.height(8.dp))
                Row(
                    Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.spacedBy(8.dp)
                ) {
                    ShareAction(
                        label = tr("系统分享"),
                        icon = R.drawable.ic_export,
                        modifier = Modifier.weight(1f)
                    ) {
                        val cover = coverBitmap?.asAndroidBitmap()
                        val uri = runCatching {
                            shareCardCache(ctx, safeName, safeArtist, sourceTitle, cover)
                        }.getOrNull()
                        val intent = Intent(Intent.ACTION_SEND).apply {
                            if (uri != null) {
                                type = "image/png"
                                putExtra(Intent.EXTRA_STREAM, uri)
                                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                            } else {
                                type = "text/plain"
                            }
                            putExtra(Intent.EXTRA_SUBJECT, "Aevis · $safeName")
                            putExtra(Intent.EXTRA_TEXT, shareText)
                        }
                        runCatching {
                            ctx.startActivity(Intent.createChooser(intent, tr("分享歌曲")))
                        }.onFailure {
                            Toast.makeText(ctx, tr("没有可用的分享应用"), Toast.LENGTH_SHORT).show()
                        }
                    }
                    ShareAction(
                        label = tr("保存图片"),
                        icon = R.drawable.ic_import,
                        modifier = Modifier.weight(1f)
                    ) {
                        val bmp = buildShareCardBitmap(
                            safeName, safeArtist, sourceTitle, coverBitmap?.asAndroidBitmap()
                        )
                        val ok = saveBitmapToGallery(ctx, bmp, safeName)
                        Toast.makeText(
                            ctx,
                            if (ok) tr("已保存到相册") else tr("保存失败，请稍后重试"),
                            Toast.LENGTH_SHORT
                        ).show()
                    }
                    ShareAction(
                        label = tr("复制文案"),
                        icon = R.drawable.ic_row_listen,
                        modifier = Modifier.weight(1f)
                    ) {
                        runCatching {
                            clipboard.setText(AnnotatedString(shareText))
                            Toast.makeText(ctx, tr("已复制分享文案"), Toast.LENGTH_SHORT).show()
                        }.onFailure {
                            Toast.makeText(ctx, tr("复制失败"), Toast.LENGTH_SHORT).show()
                        }
                    }
                }
                Spacer(Modifier.height(6.dp))
                Text(
                    tr("卡片含封面、歌名、歌手与 Aevis 标识；可直接发给朋友。"),
                    fontSize = 10.5.sp, color = V2.textSecondary,
                    modifier = Modifier.fillMaxWidth(), textAlign = TextAlign.Center
                )
                Spacer(Modifier.height(4.dp))
            }
        }
    }
}

@Composable
private fun ShareAction(
    label: String,
    icon: Int,
    modifier: Modifier,
    onClick: () -> Unit
) {
    Column(
        modifier.clip(squircle(14.dp))
            .background(V2.cardLight)
            .border(1.dp, V2.cardStroke, squircle(14.dp))
            .tapable(onClick = onClick)
            .padding(vertical = 12.dp),
        horizontalAlignment = Alignment.CenterHorizontally
    ) {
        Icon(
            painter = painterResource(icon), contentDescription = null,
            tint = V2.accent, modifier = Modifier.size(20.dp)
        )
        Spacer(Modifier.height(5.dp))
        Text(label, fontSize = 11.5.sp, color = V2.textPrimary)
    }
}

/** 生成卡片 PNG（720×960），不依赖 Compose 绘制，保存与系统分享共用。 */
private fun buildShareCardBitmap(
    songName: String,
    artist: String,
    sourceTitle: String,
    cover: Bitmap?
): Bitmap {
    val w = 720
    val h = 960
    val out = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
    val c = Canvas(out)
    val bg = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        shader = LinearGradient(
            0f, 0f, 0f, h.toFloat(),
            intArrayOf(0xFF2F3A56.toInt(), 0xFF141A26.toInt()), null, Shader.TileMode.CLAMP
        )
    }
    c.drawRect(0f, 0f, w.toFloat(), h.toFloat(), bg)

    val side = 480f
    val left = (w - side) / 2f
    val top = 150f
    val cp = Paint(Paint.ANTI_ALIAS_FLAG)
    if (cover != null && !cover.isRecycled && cover.width > 0 && cover.height > 0) {
        val scale = maxOf(side / cover.width, side / cover.height)
        val m = Matrix().apply {
            setScale(scale, scale)
            postTranslate(left + (side - cover.width * scale) / 2f, top + (side - cover.height * scale) / 2f)
        }
        val bsh = BitmapShader(cover, Shader.TileMode.CLAMP, Shader.TileMode.CLAMP)
        bsh.setLocalMatrix(m)
        cp.shader = bsh
    } else {
        cp.color = 0x22FFFFFF.toInt()
    }
    c.drawRoundRect(RectF(left, top, left + side, top + side), 36f, 36f, cp)

    val titlePaint = TextPaint(Paint.ANTI_ALIAS_FLAG).apply {
        color = android.graphics.Color.WHITE
        textSize = 46f
        typeface = Typeface.DEFAULT_BOLD
        textAlign = Paint.Align.CENTER
    }
    val title = TextUtils.ellipsize(songName, titlePaint, w - 120f, TextUtils.TruncateAt.END).toString()
    c.drawText(title, w / 2f, top + side + 96f, titlePaint)

    val artistPaint = TextPaint(Paint.ANTI_ALIAS_FLAG).apply {
        color = 0xB3FFFFFF.toInt()
        textSize = 28f
        textAlign = Paint.Align.CENTER
    }
    val artistLine = TextUtils.ellipsize(artist, artistPaint, w - 120f, TextUtils.TruncateAt.END).toString()
    c.drawText(artistLine, w / 2f, top + side + 148f, artistPaint)

    val sourcePaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = 0x99FFFFFF.toInt()
        textSize = 22f
        textAlign = Paint.Align.CENTER
    }
    c.drawText("$sourceTitle · 分享", w / 2f, h - 142f, sourcePaint)

    val brandPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = android.graphics.Color.WHITE
        textSize = 28f
        typeface = Typeface.DEFAULT_BOLD
        textAlign = Paint.Align.CENTER
    }
    c.drawText("Aevis", w / 2f, h - 78f, brandPaint)
    return out
}

/** 写进 cacheDir 并走 FileProvider 产出可分享的 content:// uri。 */
private fun shareCardCache(
    ctx: Context,
    songName: String,
    artist: String,
    sourceTitle: String,
    cover: Bitmap?
): android.net.Uri {
    val file = File(ctx.cacheDir, "aevis_music_share.png")
    FileOutputStream(file).use { out ->
        buildShareCardBitmap(songName, artist, sourceTitle, cover)
            .compress(Bitmap.CompressFormat.PNG, 100, out)
    }
    return FileProvider.getUriForFile(ctx, "${ctx.packageName}.fileprovider", file)
}

/** 保存到系统相册（Android 10+ 走 MediaStore RELATIVE_PATH + IS_PENDING）。 */
private fun saveBitmapToGallery(ctx: Context, bmp: Bitmap, songName: String): Boolean = runCatching {
    val values = ContentValues().apply {
        put(MediaStore.Images.Media.DISPLAY_NAME, "Aevis_${System.currentTimeMillis()}.png")
        put(MediaStore.Images.Media.MIME_TYPE, "image/png")
        put(MediaStore.Images.Media.DESCRIPTION, "Aevis 音乐分享 · $songName")
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            put(MediaStore.Images.Media.RELATIVE_PATH, Environment.DIRECTORY_PICTURES + "/Aevis")
            put(MediaStore.Images.Media.IS_PENDING, 1)
        }
    }
    val uri = ctx.contentResolver.insert(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, values)
        ?: return false
    ctx.contentResolver.openOutputStream(uri)?.use { out ->
        if (!bmp.compress(Bitmap.CompressFormat.PNG, 100, out)) return false
    } ?: return false
    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
        val done = ContentValues().apply { put(MediaStore.Images.Media.IS_PENDING, 0) }
        ctx.contentResolver.update(uri, done, null, null)
    }
    true
}.getOrDefault(false)
