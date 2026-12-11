package com.aevis.android.ui

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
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
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.luminance
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.aevis.android.core.I18n.tr
import com.aevis.android.data.Api
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/**
 * 小程序配对码登录（2026-12-10）。
 *
 * 为什么要有这一页：**微信不允许小程序跳到外部 App**，所以「点小程序里的按钮直接拉起
 * Aevis」这条路本来就通不了。换成两端各出一个 6 位码、互相看一眼确认：
 *
 * ```
 *  home ──「用小程序登录」──→ init（大字显示我的码，去小程序里输入）
 *   │                              │ 状态等到的对方码
 *   └──「我有小程序的码」──→ join（输入小程序上的码）→ 显示我的新码 + 对方设备
 *                                  │
 *                                  ↓
 *                            confirm（对方码 + 设备名 →「确认」/「不是我」）
 *                                  │
 *                                  ↓
 *                            approved → 写登录态 → 回首页
 * ```
 *
 * 轮询 2 秒一次，全部走 `LaunchedEffect` + `delay` —— 一离开页面就自动取消，
 * 不留在后台空转。返回 / 取消都会告诉服务端 `cancel`，别让对端干等。
 */

// 页面阶段（字符串，跟后端 status 区分开：这里多了 home / join_wait / dead 三个本地态）
private const val PG_HOME = "home"
private const val PG_INIT = "init"
private const val PG_JOIN = "join"
private const val PG_JOIN_WAIT = "join_wait"
private const val PG_CONFIRM = "confirm"
private const val PG_DEAD = "dead"

/** 默认有效期：后端没给 expireSeconds 时按 2 分钟算（后端口径也是 2 分钟）。*/
private const val DEFAULT_EXPIRE = 120

@Composable
fun PairLoginScreen(onBack: () -> Unit, onLoggedIn: () -> Unit) {
    val ink = MaterialTheme.colorScheme.onSurface
    val secondary = ink.copy(alpha = 0.55f)
    val tertiary = ink.copy(alpha = 0.35f)
    // 跟登录页同一个强调色口径（浅 墨靛深 / 深 提亮蓝）
    val accent = if (MaterialTheme.colorScheme.surface.luminance() < 0.5f) V2.accentDark
    else V2.accent
    val scope = rememberCoroutineScope()

    var page by remember { mutableStateOf(PG_HOME) }
    var pairId by remember { mutableStateOf("") }
    /** 我这边要显示给对方输入的码 */
    var myCode by remember { mutableStateOf("") }
    /** 对方那边的码（confirm 用） */
    var peerCode by remember { mutableStateOf("") }
    var peerDevice by remember { mutableStateOf("") }
    /** join 时用户手填的码 */
    var codeIn by remember { mutableStateOf("") }
    var note by remember { mutableStateOf("") }
    var busy by remember { mutableStateOf(false) }
    var remain by remember { mutableIntStateOf(0) }

    /** 退出：有进行中的配对就先告诉服务端，再回上一页。 */
    fun quit() {
        val pid = pairId
        if (pid.isNotEmpty()) {
            scope.launch { withContext(Dispatchers.IO) { Api.pairCancel(pid) } }
        }
        onBack()
    }

    fun reset() {
        pairId = ""
        myCode = ""
        peerCode = ""
        peerDevice = ""
        codeIn = ""
        remain = 0
        note = ""
        page = PG_HOME
    }

    fun goInit() {
        if (busy) return
        busy = true
        note = ""
        scope.launch {
            val r = withContext(Dispatchers.IO) { runCatching { Api.pairInit() }.getOrNull() }
            busy = false
            if (r == null || !r.ok) {
                note = r?.err?.ifEmpty { "拿不到配对码，检查一下网络" } ?: "拿不到配对码，检查一下网络"
                return@launch
            }
            pairId = r.pairId
            myCode = r.code
            peerCode = ""
            peerDevice = ""
            remain = if (r.expireSeconds > 0) r.expireSeconds else DEFAULT_EXPIRE
            page = PG_INIT
        }
    }

    fun goJoin() {
        if (busy) return
        val c = codeIn.trim()
        busy = true
        note = ""
        scope.launch {
            val r = withContext(Dispatchers.IO) { runCatching { Api.pairJoin(c) }.getOrNull() }
            busy = false
            if (r == null || !r.ok) {
                note = r?.err?.ifEmpty { "这串码用不了，检查一下再试" } ?: "这串码用不了，检查一下再试"
                return@launch
            }
            pairId = r.pairId
            myCode = r.code
            peerDevice = r.peerDevice
            remain = DEFAULT_EXPIRE
            page = PG_JOIN_WAIT
        }
    }

    fun approve(ok: Boolean) {
        if (busy) return
        val pid = pairId
        if (!ok) {
            // 「不是我」= 直接取消这一单，别让对端以为还在等
            scope.launch {
                withContext(Dispatchers.IO) { Api.pairCancel(pid) }
                note = "已经取消了，重新拿一个码再试"
                reset()
            }
            return
        }
        busy = true
        note = ""
        scope.launch {
            val (done, why) = withContext(Dispatchers.IO) {
                runCatching { Api.pairConfirm(pid, true) }
                    .getOrElse { false to "网络异常，检查一下网络再试" }
            }
            busy = false
            if (done) {
                // 确认完不用改页面：轮询那边拿到 approved 会自己收尾
                note = "已确认，等对方也点确认…"
            } else {
                note = why.ifEmpty { "确认没发出去，再点一次试试" }
            }
        }
    }

    // ---------- 轮询（2 秒一次；离开页面 / 阶段变化自动取消）----------
    LaunchedEffect(page, pairId) {
        if (pairId.isEmpty()) return@LaunchedEffect
        if (page != PG_INIT && page != PG_JOIN_WAIT && page != PG_CONFIRM) return@LaunchedEffect
        var tick = 0
        while (true) {
            delay(1000)
            tick++
            if (remain > 0) {
                remain -= 1
                if (remain == 0) {
                    note = "配对码过期了，重新来一次"
                    page = PG_DEAD
                    return@LaunchedEffect
                }
            }
            if (tick % 2 != 0) continue
            val st = withContext(Dispatchers.IO) {
                runCatching { Api.pairStatus(pairId) }.getOrNull()
            } ?: continue
            // 这一次没问成（网络抖动）→ 只提示，不当作配对失败
            if (st.msg.isNotEmpty()) {
                note = st.msg
                continue
            }
            if (st.expireSeconds > 0 && st.expireSeconds < remain) remain = st.expireSeconds
            if (st.peerCode.isNotEmpty()) peerCode = st.peerCode
            if (st.peerDevice.isNotEmpty()) peerDevice = st.peerDevice
            when (st.status) {
                "approved" -> {
                    if (st.token.isNotEmpty()) {
                        Api.save(st.token, st.email, st.uid)
                        page = PG_HOME
                        onLoggedIn()
                        return@LaunchedEffect
                    }
                    note = "对方已确认，但没拿到登录凭据，重新来一次"
                    page = PG_DEAD
                    return@LaunchedEffect
                }
                "rejected" -> {
                    note = "对方点了「不是我」，重新拿一个码再试"
                    page = PG_DEAD
                    return@LaunchedEffect
                }
                "expired" -> {
                    note = "配对码过期了，重新来一次"
                    page = PG_DEAD
                    return@LaunchedEffect
                }
                "waiting_confirm" -> {
                    // 看到对方的码就要人眼确认一次（两边都确认才算数）
                    if (!st.myApproved && peerCode.isNotEmpty() && page != PG_CONFIRM) {
                        page = PG_CONFIRM
                        note = ""
                    }
                }
            }
        }
    }

    BackHandler { quit() }

    Column(
        Modifier.fillMaxSize()
            .background(MaterialTheme.colorScheme.background)
            .statusBarsPadding()
    ) {
        SubPageHeader(title = "小程序登录", onBack = { quit() })

        Column(
            Modifier.fillMaxSize().verticalScroll(rememberScrollState())
                .padding(horizontal = V2.gutter)
                .padding(top = 6.dp, bottom = 30.dp)
        ) {
            when (page) {
                PG_HOME -> HomeBody(
                    busy = busy, note = note, accent = accent,
                    onInit = { goInit() },
                    onJoin = {
                        note = ""
                        codeIn = ""
                        page = PG_JOIN
                    }
                )

                PG_INIT -> {
                    SectionTitle("在小程序里输入这串码", ink)
                    Spacer(Modifier.height(6.dp))
                    Text(
                        "打开 Aevis 小程序 → 登录 → 小程序配对，把这 6 位数字输进去。",
                        fontSize = 12.5.sp, color = secondary, lineHeight = 19.sp
                    )
                    Spacer(Modifier.height(18.dp))
                    BigCode(myCode, accent)
                    Spacer(Modifier.height(10.dp))
                    Countdown(remain, tertiary)
                    Spacer(Modifier.height(20.dp))
                    WaitingHint(secondary, tertiary)
                    if (note.isNotEmpty()) NoteText(note)
                    Spacer(Modifier.height(22.dp))
                    GhostButton("取消，换一个码") { quit() }
                }

                PG_JOIN -> {
                    SectionTitle("输入小程序上的码", ink)
                    Spacer(Modifier.height(6.dp))
                    Text(
                        "小程序里会显示 6 位数字，填进来就能把两台设备连上。",
                        fontSize = 12.5.sp, color = secondary, lineHeight = 19.sp
                    )
                    Spacer(Modifier.height(18.dp))
                    CodeInput(codeIn, { codeIn = it }, accent, ink)
                    if (note.isNotEmpty()) NoteText(note)
                    Spacer(Modifier.height(20.dp))
                    PrimaryButton(
                        label = if (busy) "连接中…" else "连接这两台设备",
                        enabled = codeIn.trim().length >= 6 && !busy,
                        accent = accent
                    ) { goJoin() }
                    Spacer(Modifier.height(10.dp))
                    GhostButton("返回") {
                        note = ""
                        page = PG_HOME
                    }
                }

                PG_JOIN_WAIT -> {
                    SectionTitle("已经连上了，等对方确认", ink)
                    Spacer(Modifier.height(6.dp))
                    Text(
                        "这串码是「你这台设备」的，让对方在小程序里核对后点确认。",
                        fontSize = 12.5.sp, color = secondary, lineHeight = 19.sp
                    )
                    Spacer(Modifier.height(18.dp))
                    BigCode(myCode, accent)
                    Spacer(Modifier.height(10.dp))
                    if (peerDevice.isNotEmpty()) {
                        Text(
                            "对方设备：$peerDevice",
                            fontSize = 12.sp, color = secondary, textAlign = TextAlign.Center,
                            modifier = Modifier.fillMaxWidth()
                        )
                        Spacer(Modifier.height(4.dp))
                    }
                    Countdown(remain, tertiary)
                    if (note.isNotEmpty()) NoteText(note)
                    Spacer(Modifier.height(20.dp))
                    WaitingHint(secondary, tertiary)
                    Spacer(Modifier.height(22.dp))
                    GhostButton("取消，换一个码") { quit() }
                }

                PG_CONFIRM -> {
                    SectionTitle("确认是这台设备吗", ink)
                    Spacer(Modifier.height(6.dp))
                    Text(
                        "下面这串码来自对方设备。对得上就点「确认」，对不上点「不是我」。",
                        fontSize = 12.5.sp, color = secondary, lineHeight = 19.sp
                    )
                    Spacer(Modifier.height(18.dp))
                    BigCode(peerCode.ifEmpty { "------" }, accent)
                    if (peerDevice.isNotEmpty()) {
                        Spacer(Modifier.height(10.dp))
                        V2Card {
                            Column(Modifier.fillMaxWidth()) {
                                Text("对方设备", fontSize = 11.sp, color = tertiary)
                                Spacer(Modifier.height(3.dp))
                                Text(
                                    peerDevice, fontSize = 14.sp, fontWeight = FontWeight.Medium,
                                    color = ink
                                )
                            }
                        }
                    }
                    if (myCode.isNotEmpty()) {
                        Spacer(Modifier.height(10.dp))
                        Text(
                            "你自己那串码：$myCode",
                            fontSize = 11.5.sp, color = tertiary,
                            modifier = Modifier.fillMaxWidth(), textAlign = TextAlign.Center
                        )
                    }
                    if (note.isNotEmpty()) NoteText(note)
                    Spacer(Modifier.height(22.dp))
                    PrimaryButton(
                        label = if (busy) "确认中…" else "确认，就是我",
                        enabled = !busy, accent = accent
                    ) { approve(true) }
                    Spacer(Modifier.height(10.dp))
                    GhostButton("不是我，取消") { approve(false) }
                }

                else -> {
                    // rejected / expired / 拿不到凭据 —— 都给原因 + 重试
                    SectionTitle("这次没成", ink)
                    Spacer(Modifier.height(8.dp))
                    Text(
                        note.ifEmpty { "配对没完成，重新来一次就行。" },
                        fontSize = 13.sp, color = secondary, lineHeight = 20.sp
                    )
                    Spacer(Modifier.height(22.dp))
                    PrimaryButton("重新拿一个码", true, accent) {
                        reset()
                        goInit()
                    }
                    Spacer(Modifier.height(10.dp))
                    GhostButton("回到上一页") {
                        reset()
                    }
                }
            }
        }
    }
}

// ------------------------------------------------------------------ 小件

@Composable
private fun SectionTitle(text: String, ink: Color) {
    Text(tr(text), fontSize = 20.sp, fontWeight = FontWeight.SemiBold, color = ink)
}

/** 6 位码大字：等宽 + 44sp + 字间距，隔着两米也看得清。 */
@Composable
private fun BigCode(code: String, color: Color) {
    val ink = MaterialTheme.colorScheme.onSurface
    Box(
        Modifier.fillMaxWidth()
            .clip(squircle(18.dp))
            .background(ink.copy(alpha = 0.05f))
            .padding(vertical = 22.dp, horizontal = 10.dp),
        contentAlignment = Alignment.Center
    ) {
        Text(
            code.ifEmpty { "------" },
            fontSize = 44.sp,
            fontFamily = FontFamily.Monospace,
            fontWeight = FontWeight.SemiBold,
            letterSpacing = 8.sp,
            color = color,
            maxLines = 1
        )
    }
}

/** 6 位数字输入：等宽大字居中，只收数字，最多 6 位。 */
@Composable
private fun CodeInput(value: String, onChange: (String) -> Unit, accent: Color, ink: Color) {
    Box(
        Modifier.fillMaxWidth()
            .clip(squircle(18.dp))
            .background(ink.copy(alpha = 0.05f))
            .border(1.dp, accent.copy(alpha = 0.35f), squircle(18.dp))
            .padding(vertical = 20.dp, horizontal = 10.dp),
        contentAlignment = Alignment.Center
    ) {
        if (value.isEmpty()) {
            Text(
                "6 位数字", fontSize = 30.sp, fontFamily = FontFamily.Monospace,
                letterSpacing = 8.sp, color = ink.copy(alpha = 0.28f)
            )
        }
        BasicTextField(
            value = value,
            onValueChange = { raw -> onChange(raw.filter { it.isDigit() }.take(6)) },
            singleLine = true,
            textStyle = TextStyle(
                fontSize = 30.sp, fontFamily = FontFamily.Monospace,
                fontWeight = FontWeight.SemiBold, letterSpacing = 8.sp,
                color = ink, textAlign = TextAlign.Center
            ),
            cursorBrush = SolidColor(accent),
            keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Number),
            modifier = Modifier.fillMaxWidth()
        )
    }
}

@Composable
private fun Countdown(remain: Int, color: Color) {
    if (remain <= 0) return
    val m = remain / 60
    val s = remain % 60
    Text(
        "还有 ${if (m > 0) "${m} 分 " else ""}${s} 秒失效",
        fontSize = 11.5.sp, color = color,
        modifier = Modifier.fillMaxWidth(), textAlign = TextAlign.Center
    )
}

@Composable
private fun WaitingHint(text: Color, tertiary: Color) {
    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
        Box(
            Modifier.width(6.dp).height(6.dp).clip(CircleShape).background(text)
        )
        Spacer(Modifier.width(6.dp))
        Text("正在等另一台设备…（2 秒自动刷新）", fontSize = 11.5.sp, color = tertiary)
    }
}

@Composable
private fun NoteText(note: String) {
    Spacer(Modifier.height(12.dp))
    Text(note, fontSize = 12.5.sp, color = V2.alert, lineHeight = 19.sp)
}

@Composable
private fun PrimaryButton(label: String, enabled: Boolean, accent: Color, onClick: () -> Unit) {
    Box(
        Modifier.fillMaxWidth()
            .height(50.dp)
            .clip(squircle(V2.buttonRadius))
            .background(if (enabled) accent else accent.copy(alpha = 0.35f))
            .tapable(enabled = enabled) { onClick() },
        contentAlignment = Alignment.Center
    ) {
        Text(
            tr(label), fontSize = 16.sp, fontWeight = FontWeight.SemiBold,
            color = if (enabled) Color.White else Color.White.copy(alpha = 0.75f)
        )
    }
}

@Composable
private fun GhostButton(label: String, onClick: () -> Unit) {
    val ink = MaterialTheme.colorScheme.onSurface
    Box(
        Modifier.fillMaxWidth()
            .height(46.dp)
            .clip(squircle(V2.buttonRadius))
            .border(1.dp, ink.copy(alpha = 0.12f), squircle(V2.buttonRadius))
            .tapable { onClick() },
        contentAlignment = Alignment.Center
    ) {
        Text(tr(label), fontSize = 14.5.sp, color = ink.copy(alpha = 0.7f))
    }
}

@Composable
private fun HomeBody(
    busy: Boolean,
    note: String,
    accent: Color,
    onInit: () -> Unit,
    onJoin: () -> Unit
) {
    val ink = MaterialTheme.colorScheme.onSurface
    val secondary = ink.copy(alpha = 0.55f)
    val tertiary = ink.copy(alpha = 0.35f)

    SectionTitle("用小程序登录", ink)
    Spacer(Modifier.height(6.dp))
    Text(
        "微信不允许小程序直接跳回 App，所以改成「两端各出一个码、互相确认」：" +
            "码对上了才登录，任何一边点「不是我」都不会登进去。",
        fontSize = 12.5.sp, color = secondary, lineHeight = 19.sp
    )
    Spacer(Modifier.height(18.dp))

    ChoiceCard(
        title = "用小程序登录",
        hint = "App 这边出一个码，去小程序里输入",
        accent = accent, enabled = !busy, onClick = onInit
    )
    Spacer(Modifier.height(10.dp))
    ChoiceCard(
        title = "我有小程序的码",
        hint = "把小程序上那 6 位数字填进来",
        accent = accent, enabled = !busy, onClick = onJoin
    )

    if (note.isNotEmpty()) NoteText(note)

    Spacer(Modifier.height(18.dp))
    Text(
        "配对码 2 分钟内有效 · 全程不用在小程序里输密码，确认前请不要把码告诉别人",
        fontSize = 11.sp, color = tertiary, lineHeight = 17.sp
    )
}

/** 首页两颗大按钮：白卡 + 标题/副标题 + 右侧箭头，跟二级页的卡片一个材质。 */
@Composable
private fun ChoiceCard(
    title: String,
    hint: String,
    accent: Color,
    enabled: Boolean,
    onClick: () -> Unit
) {
    val ink = MaterialTheme.colorScheme.onSurface
    V2Card(
        Modifier.tapable(enabled = enabled) { onClick() }
    ) {
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
            Box(
                Modifier.width(4.dp).height(34.dp).clip(squircle(2.dp))
                    .background(accent.copy(alpha = 0.85f))
            )
            Spacer(Modifier.width(12.dp))
            Column(Modifier.weight(1f)) {
                Text(tr(title), fontSize = 15.5.sp, fontWeight = FontWeight.SemiBold, color = ink)
                Spacer(Modifier.height(3.dp))
                Text(tr(hint), fontSize = 11.5.sp, color = ink.copy(alpha = 0.45f))
            }
            Text("›", fontSize = 20.sp, color = ink.copy(alpha = 0.25f))
        }
    }
}
