package com.aevis.android.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.sp
import com.aevis.android.core.AvatarStore
import kotlin.math.abs

/**
 * 人设头像的**唯一解析入口**（1.1.120）。
 *
 * 用户报的问题：「头像本地弄好后接口没连通导致错乱」。根因是各页面各写一套判断：
 * 有人直接读 `item.avatar`、有人读 `AvatarStore`、有人自己 `startsWith("/")` 判断本地路径
 * —— 于是同一个角色在列表 / 聊天 / 群成员里能显示成三张不同的图（或者一个有图一个首字母）。
 *
 * 现在顺序**写死一处**（跟 iOS 同口径）：
 *   1. **本地头像文件**（`item.avatar` 存的绝对路径，编辑页刚选的那张）；
 *   2. **本地头像库**（`AvatarStore`：`files/avatars/<id>.jpg`，历史数据 / 从别的入口换的头像）；
 *   3. **远程 URL**（`/v1/media/…`，直接创建时没本地图的场景）；
 *   4. 都没有 → **首字 + 哈希色**（[Avatar] 的兜底，同一个 id 永远同一个颜色）。
 *
 * ⚠️ 已知坑（上一版真踩过）：本地头像文件名用 `id` 当 key。id 一旦变（云端 id → 本地
 *    `local-xxxxxxxx`），旧文件按旧 key 留在盘上，新 id 读不到 → 串图 / 丢图。
 *    所以创建人设的 id 在 `PersonaEditScreen` 里 **`remember` 只生成一次**，
 *    编辑只 `update` 不改 id。
 */
internal fun personaAvatarUrl(id: String, avatar: String): String {
    val a = avatar.trim()
    if (a.isNotEmpty() && isLocalFile(a) && runCatching {
            java.io.File(localImagePath(a)).exists()
        }.getOrDefault(false)) return a
    // 本地头像库优先（displayOf 内部：本地文件 > remote）
    return runCatching { AvatarStore.displayOf(id, a) }.getOrDefault(a)
}

/**
 * 人设头像（列表 / 聊天 / 群成员 / 详情**都用这个**，别再用裸 `Avatar(p.avatar, …)`）。
 * 首字兜底用 id 做哈希，同一个人永远是同一个色块，换页面不会变。
 */
@Composable
fun PersonaAvatar(id: String, avatar: String, name: String, size: Dp) {
    Avatar(personaAvatarUrl(id, avatar), name, size, seed = id)
}

/**
 * 首字色块的哈希色（同一 seed 稳定，跨进程也稳 —— 用字符串 hashCode 的绝对值取模）。
 * 只取 6 个低饱和色，跟 V2 的浅色底搭得上。
 */
internal fun avatarSeedColor(seed: String): Color {
    if (seed.isBlank()) return V2.accent
    val palette = listOf(
        Color(0xFF8E7BE8), Color(0xFF6FA8DC), Color(0xFF7FBF9B),
        Color(0xFFD9908A), Color(0xFFC79B5E), Color(0xFF9C8FB8)
    )
    val h = abs(seed.hashCode())
    return palette[h % palette.size]
}

/** 兜底首字块（没有图的时候用）。和 [Avatar] 内的兜底同观感，只是多了稳定配色。*/
@Composable
internal fun SeedInitialAvatar(seed: String, name: String, size: Dp) {
    val initial = name.trim().take(1)
    if (initial.isBlank()) return
    val c = avatarSeedColor(seed)
    Box(
        Modifier.size(size).clip(CircleShape).background(c.copy(alpha = 0.18f)),
        contentAlignment = Alignment.Center
    ) {
        Text(
            initial, fontSize = (size.value * 0.40f).sp, color = c,
            fontWeight = FontWeight.Medium
        )
    }
}
