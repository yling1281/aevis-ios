package com.aevis.android.ui

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.PathEffect
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.aevis.android.R
import com.aevis.android.core.I18n.tr
import com.aevis.android.core.LocalPersonaStore
import com.aevis.android.core.ModelPrefs
import com.aevis.android.core.PersonaPicStore
import com.aevis.android.data.Api
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/**
 * 创建 / 编辑人设（2026-11-16 建；2026-12-12 按用户截图重排成「添加」表单）。
 *
 * 用户给的原型：顶栏 `取消 / 添加人设 / 添加`，中间一个大圆头像（奶油底 + 品牌狗头线稿）
 * 右下角一个相机，下面 `名字`、`人设`、`模型`、`形象图` 四段。
 *
 * 这一版与旧版的差异（都是用户逐条点的）：
 *   · **人设正文无字数上限**：以前 `FieldBox` 卡死高度、后台还 `take(2000)` 截断，全砍掉；
 *   · 不再有 `xx/800` 计数、不再分隔「性格 / 说话风格」两栏 —— 一段话写完；
 *   · 头像不再是「首字色块」，改成按官网 logo 重绘的线稿狗头（见 [AevisMascotMark]）；
 *   · `形象图` 三格参考图，**只存这台设备**（[PersonaPicStore]）。
 *
 * 数据口径没变：创建 / 保存 **只写 `LocalPersonaStore`，一个网络请求都不发**；
 * id 用 `LocalPersonaStore.newId()`，在 `remember` 里**只生成一次** ——
 * 头像/形象图的文件名都用它做 key，重新生成会把刚存的图变成孤儿。
 */
@Composable
fun PersonaEditScreen(
    existingId: String?,
    onBack: () -> Unit,
    onSaved: (String) -> Unit
) {
    val ctx = LocalContext.current
    val ink = MaterialTheme.colorScheme.onSurface
    val scope = rememberCoroutineScope()

    // id 只生成一次：头像文件名要用它，重组时重新生成会把刚存的图变成孤儿文件
    val id = remember(existingId) { existingId ?: LocalPersonaStore.newId() }
    // 预填用「进页面那一刻」的本地数据 —— 不跟着列表刷新走，免得边填边被覆盖
    val old = remember(id) { LocalPersonaStore.find(id) }

    var name by remember(id) { mutableStateOf(old?.name.orEmpty()) }
    var avatar by remember(id) { mutableStateOf(old?.avatar.orEmpty()) }
    var persona by remember(id) { mutableStateOf(old?.persona.orEmpty()) }
    // 高级设定展开态（下载来的人设常带一整段系统提示词，默认收起、只读）
    var advOpen by remember(id) { mutableStateOf(false) }
    /**
     * 说话风格：新表单按截图只留「名字 / 人设」，不再给输入框。
     * 但广场下载的人设**自带** style 且群聊还会注入它 —— 保存时原样带回，
     * 绝不能因为换了个表单就把人家的数据清空。
     */
    val style = remember(id) { old?.style.orEmpty() }
    // 形象图：本地图库（文件 + prefs 索引），进页面读一次
    var pics by remember(id) { mutableStateOf(PersonaPicStore.list(ctx, id)) }
    var importing by remember { mutableStateOf(false) }
    var picBusy by remember { mutableStateOf(false) }
    var note by remember { mutableStateOf("") }

    /**
     * 相册选图。用 `PickVisualMedia`（系统照片选择器）而不是 `GetContent`：
     * 前者不申请存储权限、给的是单张图，minSdk 26 上会自动退化成系统文档选择器。
     */
    val picker = rememberLauncherForActivityResult(
        ActivityResultContracts.PickVisualMedia()
    ) { uri ->
        if (uri == null) return@rememberLauncherForActivityResult   // 用户点了取消，什么都不做
        importing = true
        note = ""
        scope.launch {
            // 头像统一存进 AvatarStore（files/avatars/<id>.jpg，512 方图）—— 全 App 只有这一份，
            // 列表 / 聊天 / 群成员都读它，不会三个页面三张图。
            val storePath = withContext(Dispatchers.IO) {
                if (com.aevis.android.core.AvatarStore.import(ctx, id, uri))
                    com.aevis.android.core.AvatarStore.file(id).absolutePath
                else ""
            }
            importing = false
            if (storePath.isEmpty()) {
                note = tr("这张图读不出来，换一张试试")
            } else {
                avatar = storePath
            }
        }
    }

    /** 形象图选图（跟头像分开一条通道：不裁方、存 1024 长边、多张）。*/
    val picPicker = rememberLauncherForActivityResult(
        ActivityResultContracts.PickVisualMedia()
    ) { uri ->
        if (uri == null) return@rememberLauncherForActivityResult
        picBusy = true
        scope.launch {
            val added = withContext(Dispatchers.IO) { PersonaPicStore.add(ctx, id, uri) }
            picBusy = false
            if (added == null) {
                note = tr("这张图没存进来，换一张试试")
            } else {
                pics = PersonaPicStore.list(ctx, id)
            }
        }
    }

    fun openPicker(l: androidx.activity.result.ActivityResultLauncher<PickVisualMediaRequest>) {
        runCatching {
            l.launch(PickVisualMediaRequest(ActivityResultContracts.PickVisualMedia.ImageOnly))
        }
    }

    fun save() {
        val n = name.trim()
        if (n.isEmpty()) return
        if (old == null) {
            // 新建（或者这条本地记录已经被删了）：整条写进去
            LocalPersonaStore.save(
                LocalPersonaStore.Item(
                    id = id,
                    name = n,
                    avatar = avatar,
                    persona = persona.trim(),
                    style = style,
                    origin = "created",
                    updatedAt = 0L   // save() 内部会补成当前时间
                )
            )
        } else {
            // 编辑：只动本地这一份，广场的原始数据不碰
            LocalPersonaStore.update(
                id,
                name = n,
                avatar = avatar,
                persona = persona.trim(),
                style = style
            )
        }
        onSaved(id)
    }

    val canSave = name.trim().isNotEmpty()
    val isNew = existingId == null

    BackHandler { onBack() }

    Column(
        Modifier.fillMaxSize()
            .background(MaterialTheme.colorScheme.background)
            .statusBarsPadding()
    ) {
        // ---------- 顶栏：取消 / 标题 / 添加 ----------
        Row(
            Modifier.fillMaxWidth().padding(horizontal = 8.dp, vertical = 6.dp),
            verticalAlignment = Alignment.CenterVertically
        ) {
            Text(
                tr("取消"),
                fontSize = V2.body, color = ink.copy(alpha = 0.65f),
                modifier = Modifier.clip(squircle(10.dp))
                    .tapable { onBack() }
                    .padding(horizontal = 10.dp, vertical = 6.dp)
            )
            Text(
                if (isNew) tr("添加人设") else tr("编辑人设"),
                fontSize = V2.title, fontWeight = FontWeight.SemiBold, color = ink,
                textAlign = TextAlign.Center,
                modifier = Modifier.weight(1f)
            )
            Text(
                if (isNew) tr("添加") else tr("保存"),
                fontSize = V2.body,
                fontWeight = FontWeight.Medium,
                color = if (canSave) V2.accent else ink.copy(alpha = 0.28f),
                modifier = Modifier.clip(squircle(10.dp))
                    .tapable(enabled = canSave) { save() }
                    .padding(horizontal = 10.dp, vertical = 6.dp)
            )
        }

        Column(
            Modifier.fillMaxWidth().weight(1f)
                .verticalScroll(rememberScrollState())
                .navigationBarsPadding()
        ) {
            // ---------- 大头像（奶油底 + 线稿狗头 + 右下角相机）----------
            Box(
                Modifier.fillMaxWidth().padding(top = 18.dp, bottom = 6.dp),
                contentAlignment = Alignment.Center
            ) {
                Box(contentAlignment = Alignment.Center) {
                    val bmp = rememberLocalBitmap(avatar)
                    Box(
                        Modifier.size(104.dp).clip(CircleShape)
                            .background(MascotCreamBg)
                            .tapable { if (!importing) openPicker(picker) },
                        contentAlignment = Alignment.Center
                    ) {
                        if (bmp != null) {
                            Image(
                                bitmap = bmp.asImageBitmap(), contentDescription = null,
                                contentScale = ContentScale.Crop,
                                modifier = Modifier.fillMaxSize()
                            )
                        } else {
                            AevisMascotMark(size = if (importing) 30.dp else 74.dp)
                        }
                    }
                    // 相机按钮：28dp 圆，压在头像右下角外面一点点
                    Box(
                        Modifier.align(Alignment.BottomEnd)
                            .offset(x = 2.dp, y = 2.dp)
                            .size(28.dp).clip(CircleShape)
                            .background(MaterialTheme.colorScheme.surface)
                            .tapable { if (!importing) openPicker(picker) },
                        contentAlignment = Alignment.Center
                    ) {
                        Icon(
                            painterResource(R.drawable.ic_att_camera), contentDescription = tr("换头像"),
                            tint = V2.accent, modifier = Modifier.size(13.dp)
                        )
                    }
                }
            }
            Text(
                if (importing) tr("正在处理…") else tr("点一下换头像"),
                fontSize = V2.micro, color = ink.copy(alpha = 0.38f),
                textAlign = TextAlign.Center,
                modifier = Modifier.fillMaxWidth()
            )

            // ---------- 名字（必填）----------
            FieldLabel(tr("名字"))
            Row(
                Modifier.fillMaxWidth()
                    .padding(horizontal = V2.gutter)
                    .clip(squircle(14.dp))
                    .background(ink.copy(alpha = 0.05f))
                    .padding(horizontal = 13.dp, vertical = 12.dp),
                verticalAlignment = Alignment.CenterVertically
            ) {
                AevisMascotMark(size = 20.dp, tint = V2.accent.copy(alpha = 0.75f))
                Spacer(Modifier.width(9.dp))
                BasicTextField(
                    value = name,
                    onValueChange = { name = it },
                    singleLine = true,
                    textStyle = TextStyle(fontSize = V2.body, color = ink),
                    cursorBrush = SolidColor(V2.accent),
                    modifier = Modifier.weight(1f),
                    decorationBox = { inner ->
                        Box {
                            if (name.isEmpty()) {
                                Text(
                                    tr("给他起个名字"), fontSize = V2.body,
                                    color = ink.copy(alpha = 0.3f)
                                )
                            }
                            inner()
                        }
                    }
                )
            }

            // ---------- 人设（**无上限**、不计数）----------
            FieldLabel(tr("人设"))
            val split = remember(persona) { splitPersona(persona) }
            Box(
                Modifier.fillMaxWidth()
                    .padding(horizontal = V2.gutter)
                    .clip(squircle(14.dp))
                    .background(ink.copy(alpha = 0.05f))
                    .padding(horizontal = 13.dp, vertical = 11.dp)
            ) {
                BasicTextField(
                    // 只编辑"正文"那部分；改动后用 mergePersona 把系统设定按原下标拼回去
                    value = split.body,
                    onValueChange = { newBody ->
                        persona = mergePersona(newBody, split.advancedParas, split.advancedIdx)
                    },
                    singleLine = false,
                    textStyle = TextStyle(fontSize = V2.body, color = ink, lineHeight = 22.sp),
                    cursorBrush = SolidColor(V2.accent),
                    // 只给**最小**高度：内容多高就多高，不截断、不内部滚动、不显示计数
                    modifier = Modifier.fillMaxWidth().heightIn(min = 170.dp),
                    decorationBox = { inner ->
                        Box {
                            if (split.body.isEmpty()) {
                                Text(
                                    tr("介绍一下你自己：称呼、性别、作息、喜欢什么、不喜欢什么……"),
                                    fontSize = V2.body, lineHeight = 22.sp,
                                    color = ink.copy(alpha = 0.3f)
                                )
                            }
                            inner()
                        }
                    }
                )
            }

            // 高级设定：下载来的人设常带系统提示词模板，默认收起、只读
            if (split.advanced.isNotBlank()) {
                Spacer(Modifier.height(6.dp))
                Text(
                    tr("高级设定（点击展开）"), fontSize = V2.micro, color = V2.accent,
                    modifier = Modifier.padding(horizontal = V2.gutter, vertical = 4.dp)
                        .tapable { advOpen = !advOpen }
                )
                if (advOpen) {
                    Text(
                        split.advanced,
                        fontSize = 11.sp, lineHeight = 17.sp,
                        color = ink.copy(alpha = 0.45f),
                        modifier = Modifier.padding(horizontal = V2.gutter, vertical = 2.dp)
                    )
                }
            }

            // ---------- 模型（只读一行）----------
            FieldLabel(tr("模型"))
            Row(
                Modifier.fillMaxWidth()
                    .padding(horizontal = V2.gutter)
                    .clip(squircle(14.dp))
                    .background(ink.copy(alpha = 0.05f))
                    .tapable {
                        android.widget.Toast.makeText(
                            ctx, tr("模型在「设置」里统一切换，这里只显示当前用的"), android.widget.Toast.LENGTH_SHORT
                        ).show()
                    }
                    .padding(horizontal = 13.dp, vertical = 13.dp),
                verticalAlignment = Alignment.CenterVertically
            ) {
                Text(
                    Api.shortLabel(ModelPrefs.current()),
                    fontSize = V2.body, color = ink
                )
                Spacer(Modifier.weight(1f))
                Text("›", fontSize = 18.sp, color = ink.copy(alpha = 0.3f))
            }

            // ---------- 形象图（三格虚线 + 添加，只存本机）----------
            FieldLabel(tr("形象图"))
            Row(
                Modifier.fillMaxWidth()
                    .horizontalScroll(rememberScrollState())
                    .padding(horizontal = V2.gutter),
                horizontalArrangement = Arrangement.spacedBy(10.dp)
            ) {
                pics.forEach { path ->
                    PicTile(path, onRemove = {
                        PersonaPicStore.remove(ctx, id, path)
                        pics = PersonaPicStore.list(ctx, id)
                    })
                }
                // 一张都没有时先摆三个虚线空位，跟截图一致
                if (pics.isEmpty()) {
                    repeat(3) {
                        DashedSlot(enabled = !picBusy) { if (!picBusy) openPicker(picPicker) }
                    }
                }
                if (pics.size < PersonaPicStore.MAX) {
                    AddTile(
                        label = if (picBusy) tr("处理中…") else tr("添加"),
                        enabled = !picBusy
                    ) { if (!picBusy) openPicker(picPicker) }
                }
            }
            Spacer(Modifier.height(5.dp))
            Text(
                tr("可以放几张参考图：画风、服装、场景都行"),
                fontSize = V2.micro, color = ink.copy(alpha = 0.38f),
                modifier = Modifier.padding(horizontal = V2.gutter)
            )

            if (note.isNotEmpty()) {
                Text(
                    note, fontSize = V2.micro, color = V2.alert,
                    modifier = Modifier.padding(horizontal = V2.gutter, vertical = 6.dp)
                )
            }

            Spacer(Modifier.height(14.dp))
            Text(
                tr("只存在这台设备：不需要联网，也不会上传或送审"),
                fontSize = V2.micro, color = ink.copy(alpha = 0.38f),
                modifier = Modifier.padding(horizontal = V2.gutter)
            )
            Spacer(Modifier.height(28.dp))
        }
    }
}

/** 字段标题（比正文小一号，浅色，跟 iOS 的表单标签一个观感）。*/
@Composable
private fun FieldLabel(text: String) {
    Text(
        text, fontSize = V2.micro,
        color = MaterialTheme.colorScheme.onSurface.copy(alpha = 0.42f),
        modifier = Modifier.padding(start = V2.gutter, end = V2.gutter, top = 16.dp, bottom = 7.dp)
    )
}

/** 虚线圆角框（形象图那几格）。`drawBehind` 画，不动 child 的测量。*/
private fun Modifier.dashedBox(radius: Dp, color: Color, width: Float = 1.2f): Modifier =
    drawBehind {
        val r = radius.toPx()
        drawRoundRect(
            color = color,
            topLeft = Offset(width / 2f, width / 2f),
            size = Size(size.width - width, size.height - width),
            cornerRadius = CornerRadius(r, r),
            style = Stroke(
                width = width,
                pathEffect = PathEffect.dashPathEffect(floatArrayOf(7.dp.toPx(), 5.dp.toPx()), 0f)
            )
        )
    }

/** 形象图：已选的一张（右上角 × 删除）。*/
@Composable
private fun PicTile(path: String, onRemove: () -> Unit) {
    val bmp = rememberLocalBitmap(path)
    Box(Modifier.size(96.dp)) {
        Box(
            Modifier.fillMaxSize().clip(squircle(14.dp))
                .background(MaterialTheme.colorScheme.onSurface.copy(alpha = 0.05f))
        ) {
            if (bmp != null) {
                Image(
                    bitmap = bmp.asImageBitmap(), contentDescription = null,
                    contentScale = ContentScale.Crop, modifier = Modifier.fillMaxSize()
                )
            }
        }
        Box(
            Modifier.align(Alignment.TopEnd).offset(x = 5.dp, y = (-5).dp)
                .size(19.dp).clip(CircleShape)
                .background(Color(0xCC1F2D3F))
                .tapable { onRemove() },
            contentAlignment = Alignment.Center
        ) {
            Text("×", fontSize = 12.sp, color = Color.White, fontWeight = FontWeight.Medium)
        }
    }
}

/** 形象图空位：虚线方框 + 淡淡的 ＋。*/
@Composable
private fun DashedSlot(enabled: Boolean, onClick: () -> Unit) {
    val ink = MaterialTheme.colorScheme.onSurface
    Box(
        Modifier.size(96.dp)
            .clip(squircle(14.dp))
            .dashedBox(14.dp, ink.copy(alpha = 0.18f))
            .tapable(enabled = enabled) { onClick() },
        contentAlignment = Alignment.Center
    ) {
        Text("＋", fontSize = 22.sp, color = ink.copy(alpha = 0.22f))
    }
}

/** 形象图「添加」格：虚线 + 文字，点一次开相册。*/
@Composable
private fun AddTile(label: String, enabled: Boolean, onClick: () -> Unit) {
    Box(
        Modifier.size(96.dp)
            .clip(squircle(14.dp))
            .dashedBox(14.dp, V2.accent.copy(alpha = if (enabled) 0.42f else 0.16f))
            .tapable(enabled = enabled) { onClick() },
        contentAlignment = Alignment.Center
    ) {
        Column(horizontalAlignment = Alignment.CenterHorizontally) {
            Text("＋", fontSize = 20.sp, color = V2.accent.copy(alpha = if (enabled) 0.85f else 0.3f))
            Spacer(Modifier.height(2.dp))
            Text(
                label, fontSize = V2.micro,
                color = V2.accent.copy(alpha = if (enabled) 0.85f else 0.3f)
            )
        }
    }
}

/**
 * 本地图片路径 → Bitmap（IO 线程解码）。
 *
 * 为什么不复用 `Avatar()`：这里要的是**方形**（头像位是圆、形象图是圆角方），
 * 而且刚选完图要立刻刷新，走一遍网络缓存那套反而绕。
 */
@Composable
private fun rememberLocalBitmap(path: String): Bitmap? {
    var bmp by remember(path) { mutableStateOf<Bitmap?>(null) }
    LaunchedEffect(path) {
        bmp = if (path.isEmpty()) null else withContext(Dispatchers.IO) {
            runCatching {
                // 下载来的角色头像还是**服务端相对路径** `/v1/media/…`：
                // 这种不能 decodeFile（会 null），本地文件才读盘，其余走网络。
                if (isLocalFile(path)) BitmapFactory.decodeFile(localImagePath(path))
                else Api.fetchImage(path)
            }.getOrNull()
        }
    }
    return bmp
}
