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
import android.text.Layout
import android.text.StaticLayout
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
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asImageBitmap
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
import com.aevis.android.core.HongguoClient
import com.aevis.android.core.HongguoDrama
import com.aevis.android.core.HongguoDramaDetail
import com.aevis.android.core.I18n.tr
import com.aevis.android.data.Api
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.io.File
import java.io.FileOutputStream

/**
 * 红果短剧小卡片分享（风格对齐同目录 `MusicShareSheet.kt`）：
 *  · 墨靛蓝渐变底 + 磨砂白卡 + 封面 + 剧名 + 简介 + 集数 + 官网链接；
 *  · 用 Android Canvas 合成 9:16 分享卡片 PNG（720×1280，标题/简介自动换行不溢出）；
 *  · 底部三个真实动作：保存图片到相册（MediaStore）、复制分享文案、系统分享（FileProvider）。
 *
 * 文案与卡片只引用官网公开可见信息与官网详情页链接，不含任何伪造内容。
 */
@Composable
fun HongguoShareSheet(
    drama: HongguoDrama,
    detail: HongguoDramaDetail? = null,
    onClose: () -> Unit
) {
    val ctx = LocalContext.current
    val clipboard = LocalClipboardManager.current
    val title = detail?.name?.ifEmpty { drama.title } ?: drama.title
    val cover = detail?.cover?.ifEmpty { drama.cover } ?: drama.cover
    val intro = detail?.intro?.ifEmpty { drama.intro } ?: drama.intro
    val total = detail?.episodeCount ?: drama.episodeCount
    val playable = detail?.episodes?.count { it.playable } ?: 0
    val officialUrl = "${HongguoClient.BASE}/detail?series_id=${drama.id}"
    val shareText = buildString {
        append("《$title》")
        if (total > 0) append(" · 共 $total 集")
        if (detail != null && playable > 0) append("（官网公开试看 $playable 集）")
        append("\n")
        if (intro.isNotEmpty()) {
            append(intro.take(110))
            if (intro.length > 110) append("…")
            append("\n")
        }
        append("红果短剧官网：$officialUrl")
    }

    var coverBmp by remember(cover) { mutableStateOf<Bitmap?>(HongguoCoverCache.get(cover)) }
    LaunchedEffect(cover) {
        if (cover.isBlank() || coverBmp != null) return@LaunchedEffect
        val loaded = withContext(Dispatchers.IO) {
            HongguoCoverCache.get(cover) ?: runCatching { Api.fetchImage(cover, 720) }
                .getOrNull()?.also { HongguoCoverCache.put(cover, it) }
        }
        coverBmp = loaded
    }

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
                        tr("取消"), fontSize = 13.5.sp, color = V2.textSecondary,
                        modifier = Modifier.tapable(onClick = onClose).padding(vertical = 4.dp)
                    )
                    Spacer(Modifier.weight(1f))
                    Text(
                        tr("分享这部剧"), fontSize = 16.sp,
                        fontWeight = FontWeight.SemiBold, color = V2.textPrimary
                    )
                    Spacer(Modifier.weight(1f))
                    Spacer(Modifier.width(32.dp))
                }
                Spacer(Modifier.height(14.dp))

                // 9:16 小卡片预览：墨靛蓝渐变 + 磨砂白卡 + 封面 + 剧名 + 简介 + 集数
                Box(
                    Modifier.fillMaxWidth(0.64f).aspectRatio(9f / 16f)
                        .clip(squircle(20.dp))
                        .background(Brush.verticalGradient(listOf(V2.accent, V2.bgDark)))
                        .border(1.dp, Color.White.copy(alpha = 0.16f), squircle(20.dp))
                        .padding(12.dp),
                    contentAlignment = Alignment.Center
                ) {
                    Column(
                        Modifier.fillMaxWidth().hongguoShareGlass().padding(12.dp),
                        horizontalAlignment = Alignment.CenterHorizontally
                    ) {
                        Box(
                            Modifier.fillMaxWidth().aspectRatio(3f / 4f)
                                .clip(squircle(12.dp))
                                .background(V2.brandSoft),
                            contentAlignment = Alignment.Center
                        ) {
                            val b = coverBmp
                            if (b != null) {
                                Image(
                                    bitmap = b.asImageBitmap(),
                                    contentDescription = title,
                                    contentScale = ContentScale.Crop,
                                    modifier = Modifier.fillMaxSize()
                                )
                            } else {
                                Text("▶", fontSize = 24.sp, color = V2.textSecondary.copy(alpha = 0.45f))
                            }
                        }
                        Spacer(Modifier.height(10.dp))
                        Text(
                            title,
                            fontSize = 14.sp,
                            fontWeight = FontWeight.Bold,
                            color = V2.textPrimary,
                            maxLines = 2,
                            overflow = TextOverflow.Ellipsis,
                            textAlign = TextAlign.Center,
                            lineHeight = 18.sp
                        )
                        if (intro.isNotEmpty()) {
                            Spacer(Modifier.height(5.dp))
                            Text(
                                intro,
                                fontSize = 10.sp,
                                color = V2.textSecondary,
                                maxLines = 3,
                                overflow = TextOverflow.Ellipsis,
                                lineHeight = 14.sp
                            )
                        }
                        Spacer(Modifier.height(8.dp))
                        val epLine = buildString {
                            if (total > 0) append("共 $total 集")
                            if (detail != null && playable > 0) {
                                if (isNotEmpty()) append(" · ")
                                append("官网试看 $playable 集")
                            }
                        }
                        if (epLine.isNotEmpty()) {
                            Text(epLine, fontSize = 10.sp, color = V2.accentDeep, maxLines = 1)
                        }
                        Spacer(Modifier.height(6.dp))
                        Text(
                            "hongguoduanju.com",
                            fontSize = 9.sp,
                            color = V2.textSecondary,
                            maxLines = 1
                        )
                    }
                }
                Spacer(Modifier.height(16.dp))
                Text(tr("分享到"), fontSize = 12.sp, fontWeight = FontWeight.Medium, color = V2.textSecondary)
                Spacer(Modifier.height(8.dp))
                Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    HongguoShareAction(
                        label = tr("保存图片"), icon = R.drawable.ic_import, modifier = Modifier.weight(1f)
                    ) {
                        val bmp = buildHongguoShareCard(title, intro, total, playable, officialUrl, coverBmp)
                        val ok = saveHongguoCardToGallery(ctx, bmp, title)
                        Toast.makeText(
                            ctx,
                            if (ok) tr("已保存到相册") else tr("保存失败，请稍后重试"),
                            Toast.LENGTH_SHORT
                        ).show()
                    }
                    HongguoShareAction(
                        label = tr("复制分享文案"), icon = R.drawable.ic_row_listen, modifier = Modifier.weight(1f)
                    ) {
                        runCatching {
                            clipboard.setText(AnnotatedString(shareText))
                            Toast.makeText(ctx, tr("已复制分享文案"), Toast.LENGTH_SHORT).show()
                        }.onFailure { Toast.makeText(ctx, tr("复制失败"), Toast.LENGTH_SHORT).show() }
                    }
                    HongguoShareAction(
                        label = tr("系统分享"), icon = R.drawable.ic_export, modifier = Modifier.weight(1f)
                    ) {
                        val uri = runCatching {
                            val bmp = buildHongguoShareCard(title, intro, total, playable, officialUrl, coverBmp)
                            val file = File(ctx.cacheDir, "aevis_hongguo_share.png")
                            FileOutputStream(file).use { bmp.compress(Bitmap.CompressFormat.PNG, 100, it) }
                            FileProvider.getUriForFile(ctx, "${ctx.packageName}.fileprovider", file)
                        }.getOrNull()
                        val intent = Intent(Intent.ACTION_SEND).apply {
                            if (uri != null) {
                                type = "image/png"
                                putExtra(Intent.EXTRA_STREAM, uri)
                                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                            } else type = "text/plain"
                            putExtra(Intent.EXTRA_SUBJECT, "Aevis · $title")
                            putExtra(Intent.EXTRA_TEXT, shareText)
                        }
                        runCatching { ctx.startActivity(Intent.createChooser(intent, tr("分享剧集"))) }
                            .onFailure { Toast.makeText(ctx, tr("没有可用的分享应用"), Toast.LENGTH_SHORT).show() }
                    }
                }
                Spacer(Modifier.height(6.dp))
                Text(
                    tr("卡片含官网公开封面、剧名、简介与官网链接；全集需到红果官方 App。"),
                    fontSize = 10.5.sp, color = V2.textSecondary,
                    modifier = Modifier.fillMaxWidth(), textAlign = TextAlign.Center
                )
                Spacer(Modifier.height(4.dp))
            }
        }
    }
}

@Composable
private fun HongguoShareAction(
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
        Icon(painterResource(icon), contentDescription = null, tint = V2.accent, modifier = Modifier.size(20.dp))
        Spacer(Modifier.height(5.dp))
        Text(label, fontSize = 11.5.sp, color = V2.textPrimary, maxLines = 1)
    }
}

private fun Modifier.hongguoShareGlass(): Modifier =
    this.clip(squircle(16.dp))
        .background(Color.White.copy(alpha = 0.92f))
        .border(1.dp, V2.cardStroke, squircle(16.dp))

/** 生成 9:16（720×1280）分享卡片 PNG：墨靛蓝渐变 + 磨砂白卡 + 3:4 封面 + 自动换行标题/简介。 */
private fun buildHongguoShareCard(
    title: String,
    intro: String,
    episodeCount: Int,
    playableCount: Int,
    officialUrl: String,
    cover: Bitmap?
): Bitmap {
    val w = 720
    val h = 1280
    val out = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
    val c = Canvas(out)

    // 墨靛蓝渐变底
    val bg = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        shader = LinearGradient(0f, 0f, 0f, h.toFloat(),
            intArrayOf(0xFF2F3A56.toInt(), 0xFF141A26.toInt()), null, Shader.TileMode.CLAMP)
    }
    c.drawRect(0f, 0f, w.toFloat(), h.toFloat(), bg)

    // 磨砂白卡
    val cardRect = RectF(48f, 56f, w - 48f, h - 56f)
    val cardPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = 0xF5FFFFFF.toInt() }
    c.drawRoundRect(cardRect, 36f, 36f, cardPaint)
    val stroke = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = 0x40EAE5DB.toInt(); style = Paint.Style.STROKE; strokeWidth = 2f
    }
    c.drawRoundRect(cardRect, 36f, 36f, stroke)

    // 3:4 封面（居中裁剪，不拉伸）
    val coverW = 528f
    val coverH = 704f
    val left = (w - coverW) / 2f
    val top = 88f
    val cp = Paint(Paint.ANTI_ALIAS_FLAG)
    if (cover != null && !cover.isRecycled && cover.width > 0 && cover.height > 0) {
        val scale = maxOf(coverW / cover.width, coverH / cover.height)
        val m = Matrix().apply {
            setScale(scale, scale)
            postTranslate(left + (coverW - cover.width * scale) / 2f, top + (coverH - cover.height * scale) / 2f)
        }
        val bsh = BitmapShader(cover, Shader.TileMode.CLAMP, Shader.TileMode.CLAMP)
        bsh.setLocalMatrix(m)
        cp.shader = bsh
    } else {
        cp.color = 0xFFEAEDF4.toInt()
    }
    c.drawRoundRect(RectF(left, top, left + coverW, top + coverH), 24f, 24f, cp)

    val textLeft = 72f
    val textWidth = w - 144f
    var y = top + coverH + 40f

    val titlePaint = TextPaint(Paint.ANTI_ALIAS_FLAG).apply {
        color = 0xFF1C2231.toInt()
        textSize = 44f
        typeface = Typeface.DEFAULT_BOLD
    }
    val titleBlock = wrapText(title.ifEmpty { "红果短剧" }, titlePaint, textWidth, 2)
    titleBlock.forEach { line ->
        c.drawText(line, textLeft, y + titlePaint.fontMetrics.ascent * -1f, titlePaint)
        y += 56f
    }
    y += 6f

    val epText = buildString {
        if (episodeCount > 0) append("共 $episodeCount 集")
        if (playableCount > 0) {
            if (isNotEmpty()) append(" · ")
            append("官网公开试看 $playableCount 集")
        }
        if (isEmpty()) append("红果短剧官网公开剧目")
    }
    val epPaint = TextPaint(Paint.ANTI_ALIAS_FLAG).apply {
        color = 0xFF2F3A56.toInt()
        textSize = 26f
        typeface = Typeface.DEFAULT_BOLD
    }
    c.drawText(TextUtils.ellipsize(epText, epPaint, textWidth, TextUtils.TruncateAt.END).toString(),
        textLeft, y + epPaint.fontMetrics.ascent * -1f, epPaint)
    y += 42f

    if (intro.isNotEmpty()) {
        val introPaint = TextPaint(Paint.ANTI_ALIAS_FLAG).apply {
            color = 0xFF6B7183.toInt()
            textSize = 23f
        }
        wrapText(intro, introPaint, textWidth, 3).forEach { line ->
            c.drawText(line, textLeft, y + introPaint.fontMetrics.ascent * -1f, introPaint)
            y += 32f
        }
    }

    val urlPaint = TextPaint(Paint.ANTI_ALIAS_FLAG).apply {
        color = 0xFF6B7183.toInt()
        textSize = 20f
    }
    c.drawText(TextUtils.ellipsize(officialUrl, urlPaint, textWidth, TextUtils.TruncateAt.END).toString(),
        textLeft, h - 152f, urlPaint)
    val brandPaint = TextPaint(Paint.ANTI_ALIAS_FLAG).apply {
        color = 0xFF2F3A56.toInt()
        textSize = 22f
        typeface = Typeface.DEFAULT_BOLD
    }
    c.drawText("Aevis · 红果短剧", textLeft, h - 104f, brandPaint)
    return out
}

/** 中文/英文混排定宽换行，超出行数末行省略号，保证不溢出卡片。 */
private fun wrapText(text: String, paint: TextPaint, maxWidth: Float, maxLines: Int): List<String> {
    val clean = text.replace('\n', ' ').trim()
    if (clean.isEmpty()) return emptyList()
    val layout = StaticLayout.Builder.obtain(clean, 0, clean.length, paint, maxWidth.toInt())
        .setAlignment(Layout.Alignment.ALIGN_NORMAL)
        .setLineSpacing(0f, 1f)
        .setIncludePad(false)
        .setMaxLines(maxLines)
        .setEllipsize(TextUtils.TruncateAt.END)
        .build()
    return (0 until layout.lineCount).map { i ->
        clean.substring(layout.getLineStart(i), layout.getLineEnd(i)).trimEnd()
    }
}

/** 保存卡片 PNG 到系统相册（MediaStore，Android 10+ RELATIVE_PATH + IS_PENDING）。 */
private fun saveHongguoCardToGallery(ctx: Context, bmp: Bitmap, title: String): Boolean = runCatching {
    val values = ContentValues().apply {
        put(MediaStore.Images.Media.DISPLAY_NAME, "Aevis_红果短剧_${System.currentTimeMillis()}.png")
        put(MediaStore.Images.Media.MIME_TYPE, "image/png")
        put(MediaStore.Images.Media.DESCRIPTION, "Aevis 红果短剧分享 · $title")
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            put(MediaStore.Images.Media.RELATIVE_PATH, Environment.DIRECTORY_PICTURES + "/Aevis")
            put(MediaStore.Images.Media.IS_PENDING, 1)
        }
    }
    val uri = ctx.contentResolver.insert(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, values) ?: return false
    ctx.contentResolver.openOutputStream(uri)?.use { out ->
        if (!bmp.compress(Bitmap.CompressFormat.PNG, 100, out)) return false
    } ?: return false
    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
        ctx.contentResolver.update(uri, ContentValues().apply { put(MediaStore.Images.Media.IS_PENDING, 0) }, null, null)
    }
    true
}.getOrDefault(false)
