package com.aevis.android.call

import android.Manifest
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.media.MediaPlayer
import android.os.Handler
import android.os.Looper
import android.speech.RecognitionListener
import android.speech.RecognizerIntent
import android.speech.SpeechRecognizer
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.core.content.ContextCompat
import com.aevis.android.core.LocalPersonaStore
import com.aevis.android.core.ModelPrefs
import com.aevis.android.data.Api
import org.json.JSONObject
import java.io.File
import java.util.Locale
import java.util.concurrent.Executors

/**
 * 语音通话（2026-12-19，对齐 iOS `CallSession.swift`；2026-12-30 修稳识别与播报）。
 *
 * 链路：系统 SpeechRecognizer（我方字幕）→ `/v1/llm/chat` 取角色回复（对方字幕）→
 * MiniMax TTS（用户自己的 Key）或系统中文 TTS 兜底 → MediaPlayer / TextToSpeech 播放 → 循环。
 *
 * 只有一条全局通话（和 iOS 一样 `CallSession.shared`）：`phase` 0 空闲 / 1 通话中。
 * 通话记录写进聊天会话（skip=true，不喂给模型），聊天页画成「通话气泡」点一下重拨。
 *
 * 关键约束：
 *  1. 发起通话前必须校验 RECORD_AUDIO，没权限就停在「权限未开」，绝不静默重试。
 *  2. SpeechRecognizer 全局只创建一个；所有 startListening 都经 [scheduleListening] 单线程序列化，
 *     避免重复调用导致「识别启动失败」/ ERROR_RECOGNIZER_BUSY。
 *  3. 播报期间停掉麦克风识别，播完再恢复，避免自己播的话被识别成用户说话而自问自答。
 */
object CallManager {

    const val PHASE_IDLE = 0
    const val PHASE_CONNECTED = 1

    // 通话页状态（直接展示给用户）
    const val STATUS_IDLE = "通话中"
    const val STATUS_LISTENING = "正在听"
    const val STATUS_THINKING = "思考中"
    const val STATUS_SPEAKING = "正在说话"
    const val STATUS_NO_PERMISSION = "权限未开"
    const val STATUS_RECOGNIZER_UNAVAILABLE = "识别不可用"
    const val STATUS_MUTED = "已静音"
    const val STATUS_ERROR = "通话异常"

    const val PERM_ERROR = "没开麦克风权限，听不到你说话。点「去授权」开启后即可通话。"
    const val NO_RECOGNIZER_ERROR = "这台手机的系统语音识别不可用，无法听懂你说话"

    data class Caption(val speaker: Int, val text: String) // 0 = 我, 1 = 对方

    var phase by mutableStateOf(PHASE_IDLE)
        private set
    var personaId by mutableStateOf("")
        private set
    var personaName by mutableStateOf("Aevis")
        private set
    var personaAvatar by mutableStateOf("")
        private set
    val captions = mutableStateListOf<Caption>()
    var connectedAt by mutableLongStateOf(0L)
        private set
    var speaking by mutableStateOf(false)
        private set
    var listening by mutableStateOf(false)
        private set
    var muted by mutableStateOf(false)
        private set
    var stage by mutableStateOf("")
        private set
    var errorText by mutableStateOf("")
        private set
    var minimized by mutableStateOf(false)

    /** 清晰状态：正在听 / 思考中 / 正在说话 / 识别不可用 / 权限未开 / 已静音。 */
    var status by mutableStateOf(STATUS_IDLE)
        private set

    /** 当前实际语音输出引擎：「MiniMax 音色」或「系统语音」。 */
    var ttsEngine by mutableStateOf("系统语音")
        private set

    /** 正在识别中的实时文字，通话页字幕区直接显示。 */
    var partialText by mutableStateOf("")
        private set

    var micPermissionOk by mutableStateOf(true)
        private set

    private val main = Handler(Looper.getMainLooper())
    private val io = Executors.newSingleThreadExecutor()
    private val history = mutableListOf<Api.Msg>()

    private var ctxRef: Context? = null
    private var recognizer: SpeechRecognizer? = null
    private var player: MediaPlayer? = null
    private var restartRunnable: Runnable? = null
    private var listeningActive = false // 已调 startListening 且尚未收到 onResults/onError
    private var internalCancel = false // 主动 cancel 时忽略系统回调的 ERROR_CLIENT
    @Volatile private var turnRunning = false

    fun hasMicPermission(ctx: Context): Boolean =
        ContextCompat.checkSelfPermission(
            ctx.applicationContext, Manifest.permission.RECORD_AUDIO
        ) == PackageManager.PERMISSION_GRANTED

    /** 拨出 / 接听。已经有通话时忽略；没麦克风权限时返回 false 并给出可操作提示。 */
    fun start(ctx: Context, pid: String, name: String, avatar: String): Boolean {
        if (phase == PHASE_CONNECTED) return true
        val app = ctx.applicationContext
        ctxRef = app
        personaId = pid
        personaName = name.ifBlank { "Aevis" }
        personaAvatar = avatar
        errorText = ""
        captions.clear()
        partialText = ""
        history.clear()
        muted = false
        minimized = false
        speaking = false
        listening = false
        listeningActive = false
        turnRunning = false
        ttsEngine = MiniMaxVoice.engineLabel()
        cancelRestart()
        connectedAt = System.currentTimeMillis()
        CallNotifier.ensureChannel(app)

        if (!hasMicPermission(app)) {
            micPermissionOk = false
            status = STATUS_NO_PERMISSION
            stage = "麦克风权限未开"
            errorText = PERM_ERROR
            return false
        }
        micPermissionOk = true
        phase = PHASE_CONNECTED
        status = STATUS_LISTENING
        stage = "正在接通…"
        scheduleListening(0)
        return true
    }

    /** 权限刚被授予：清掉错误提示，通话中则立刻恢复监听。 */
    fun onMicPermissionGranted(ctx: Context) {
        val app = ctx.applicationContext
        ctxRef = app
        if (!hasMicPermission(app)) return
        micPermissionOk = true
        if (errorText == PERM_ERROR) errorText = ""
        if (phase == PHASE_CONNECTED && !muted && !speaking) {
            status = STATUS_LISTENING
            stage = "正在听你说…"
            scheduleListening(0)
        }
    }

    /** 挂断（并把通话记录写进聊天）。 */
    fun end() {
        if (phase != PHASE_CONNECTED) return
        val dur = if (connectedAt > 0) ((System.currentTimeMillis() - connectedAt) / 1000L).toInt() else 0
        val pid = personaId
        phase = PHASE_IDLE
        turnRunning = false
        cancelRestart()
        stopListeningForSpeech()
        SystemVoice.stop()
        runCatching { recognizer?.destroy() }
        recognizer = null
        runCatching { player?.stop(); player?.release() }
        player = null
        speaking = false
        listening = false
        partialText = ""
        status = STATUS_IDLE
        stage = ""
        errorText = ""
        minimized = false
        connectedAt = 0L
        ctxRef?.let { runCatching { CallNotifier.onCallEnded(it) } }
        if (pid.isNotBlank()) recordCall(pid, dur)
    }

    /** 通话记录气泡：挂断后往聊天里插一条「已取消 / 通话时长 mm:ss」，点它可以直接再打。 */
    private fun recordCall(pid: String, seconds: Int) {
        val statusText = if (seconds < 2) "已取消" else String.format(
            Locale.US, "通话时长 %02d:%02d", seconds / 60, seconds % 60
        )
        val info = JSONObject().put("status", statusText).put("seconds", seconds).toString()
        runCatching {
            val msgs = Api.loadConv(pid).toMutableList()
            msgs.add(Api.Msg("assistant", statusText, skip = true, call = info))
            // 用 Overlay 版保存：会 bump 外部刷新，正在开着的聊天页立刻看到这条记录
            Api.saveConvFromOverlay(pid, msgs)
        }
    }

    fun toggleMute() {
        muted = !muted
        if (muted) {
            listening = false
            partialText = ""
            status = STATUS_MUTED
            stage = "已静音"
            stopListeningForSpeech()
        } else {
            errorText = ""
            if (hasMicPermission(ctxRef ?: return)) {
                micPermissionOk = true
                status = STATUS_LISTENING
                stage = "正在听你说…"
                scheduleListening(0)
            } else {
                micPermissionOk = false
                status = STATUS_NO_PERMISSION
                errorText = PERM_ERROR
            }
        }
    }

    fun toggleMinimized(v: Boolean = !minimized) {
        minimized = v
    }

    fun clearError() {
        errorText = ""
    }

    // ---------------- 识别 → 思考 → 合成 → 播放 ----------------

    private fun cancelRestart() {
        restartRunnable?.let { main.removeCallbacks(it) }
        restartRunnable = null
    }

    /** 所有重新监听都走这里：先撤掉旧的重试，保证同一时刻只有一个待执行的 startListening。 */
    private fun scheduleListening(delayMs: Long) {
        cancelRestart()
        val r = Runnable { beginListening() }
        restartRunnable = r
        main.postDelayed(r, delayMs)
    }

    /** 主动停掉识别（开始思考/播报/静音/挂断时），不销毁实例，避免重复创建。 */
    private fun stopListeningForSpeech() {
        cancelRestart()
        listening = false
        listeningActive = false
        partialText = ""
        if (recognizer != null) {
            internalCancel = true
            runCatching { recognizer?.cancel() }
            main.post { internalCancel = false }
        }
    }

    private fun beginListening() {
        restartRunnable = null
        if (phase != PHASE_CONNECTED || muted || speaking || turnRunning) return
        val ctx = ctxRef ?: return
        if (!hasMicPermission(ctx)) {
            micPermissionOk = false
            listening = false
            status = STATUS_NO_PERMISSION
            stage = "麦克风权限未开"
            errorText = PERM_ERROR
            return
        }
        micPermissionOk = true
        if (recognizer == null) {
            val created = runCatching {
                SpeechRecognizer.createSpeechRecognizer(ctx).also {
                    it.setRecognitionListener(listener)
                }
            }.getOrNull()
            if (created == null) {
                listening = false
                status = STATUS_RECOGNIZER_UNAVAILABLE
                stage = "语音识别不可用"
                errorText = NO_RECOGNIZER_ERROR
                return
            }
            recognizer = created
        }
        if (listeningActive) return // 已在监听，绝不重复 startListening
        listeningActive = true
        listening = true
        status = STATUS_LISTENING
        stage = "正在听你说…"

        val intent = Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH).apply {
            putExtra(RecognizerIntent.EXTRA_LANGUAGE_MODEL, RecognizerIntent.LANGUAGE_MODEL_FREE_FORM)
            putExtra(RecognizerIntent.EXTRA_LANGUAGE, Locale.CHINA.toString())
            putExtra(RecognizerIntent.EXTRA_PARTIAL_RESULTS, true)
            putExtra(RecognizerIntent.EXTRA_MAX_RESULTS, 1)
        }
        runCatching { recognizer?.startListening(intent) }.onFailure { t ->
            listeningActive = false
            listening = false
            val msg = t.message.orEmpty()
            if (t is SecurityException || msg.contains("permission", true)) {
                micPermissionOk = false
                status = STATUS_NO_PERMISSION
                stage = "麦克风权限未开"
                errorText = PERM_ERROR
                return
            }
            status = STATUS_LISTENING
            stage = "识别启动失败，正在重试…"
            scheduleListening(1200)
        }
    }

    private val listener = object : RecognitionListener {
        override fun onReadyForSpeech(params: android.os.Bundle?) {}
        override fun onBeginningOfSpeech() {}
        override fun onRmsChanged(rmsdB: Float) {}
        override fun onBufferReceived(buffer: ByteArray?) {}
        override fun onEvent(eventType: Int, params: android.os.Bundle?) {}
        override fun onEndOfSpeech() {
            listening = false
            partialText = ""
        }

        override fun onPartialResults(partialResults: android.os.Bundle?) {
            if (phase != PHASE_CONNECTED || muted || speaking || turnRunning) return
            val part = partialResults?.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)
                ?.firstOrNull().orEmpty().trim()
            if (part.isNotEmpty()) {
                partialText = part
                stage = "听到：${part.take(28)}"
            }
        }

        override fun onResults(results: android.os.Bundle?) {
            listeningActive = false
            listening = false
            partialText = ""
            if (phase != PHASE_CONNECTED || muted || speaking || turnRunning) return
            val text = results?.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)
                ?.firstOrNull().orEmpty().trim()
            if (text.isEmpty()) {
                status = STATUS_LISTENING
                stage = "没听清，再听一次…"
                scheduleListening(400)
            } else {
                onUserText(text)
            }
        }

        override fun onError(error: Int) {
            listeningActive = false
            listening = false
            partialText = ""
            if (internalCancel) return
            if (phase != PHASE_CONNECTED || muted || speaking || turnRunning) return
            if (error == SpeechRecognizer.ERROR_INSUFFICIENT_PERMISSIONS) {
                micPermissionOk = false
                status = STATUS_NO_PERMISSION
                stage = "麦克风权限未开"
                errorText = PERM_ERROR
                return
            }
            // 清掉识别引擎内部残留状态（部分机型超时后不 cancel 就无法再次 startListening）
            internalCancel = true
            runCatching { recognizer?.cancel() }
            main.post { internalCancel = false }
            status = STATUS_LISTENING
            when (error) {
                SpeechRecognizer.ERROR_NO_MATCH,
                SpeechRecognizer.ERROR_SPEECH_TIMEOUT,
                SpeechRecognizer.ERROR_AUDIO,
                SpeechRecognizer.ERROR_CLIENT -> {
                    stage = "没听清，再听一次…"
                    scheduleListening(400)
                }
                SpeechRecognizer.ERROR_RECOGNIZER_BUSY -> {
                    stage = "识别服务忙，正在重连…"
                    scheduleListening(1200)
                }
                else -> {
                    stage = "识别中断，正在重开…"
                    scheduleListening(900)
                }
            }
        }
    }

    private fun onUserText(text: String) {
        if (turnRunning || phase != PHASE_CONNECTED) return
        val ctx = ctxRef ?: return
        turnRunning = true
        stopListeningForSpeech()
        captions.add(Caption(0, text))
        if (captions.size > 30) captions.removeAt(0)
        val pid = personaId
        status = STATUS_THINKING
        stage = "思考中…"
        errorText = ""
        io.execute {
            try {
                val persona = runCatching { LocalPersonaStore.find(pid) }.getOrNull()
                val sys = buildString {
                    if (persona != null && persona.name.isNotBlank()) appendLine("你叫${persona.name}。")
                    if (persona != null && persona.persona.isNotBlank()) appendLine("你的人设：" + persona.persona)
                    appendLine("你现在正在和用户通电话（语音通话）：用口语化、短句回复，像电话里说话那样；" +
                        "不要输出 Markdown、列表、括号动作或表情符号；每次只回两三句话，别长篇大论。")
                }
                val send = history.toMutableList()
                send.add(Api.Msg("user", text))
                val reply = Api.chat(ModelPrefs.current(), send, sys, allowTools = false, ctxLimit = 20)
                if (phase != PHASE_CONNECTED) return@execute
                if (reply.isNullOrBlank()) {
                    errorText = Api.lastChatError.ifBlank { "回复失败，请再试一次" }
                    main.post {
                        turnRunning = false
                        stage = ""
                        if (phase == PHASE_CONNECTED && !muted) scheduleListening(500)
                    }
                    return@execute
                }
                val clean = reply.replace(Regex("\\[\\[状态\\]\\].*"), "").trim()
                if (clean.isEmpty()) {
                    main.post {
                        turnRunning = false
                        stage = ""
                        if (phase == PHASE_CONNECTED && !muted) scheduleListening(400)
                    }
                    return@execute
                }
                history.add(Api.Msg("user", text))
                history.add(Api.Msg("assistant", clean))
                if (history.size > 20) history.subList(0, history.size - 20).clear()

                val useMiniMax = MiniMaxVoice.directConfigured
                val audioRes = if (useMiniMax) {
                    runCatching { MiniMaxVoice.synth(clean, MiniMaxVoice.voiceFor(ctx, pid)) }
                } else null
                main.post {
                    if (phase != PHASE_CONNECTED) return@post
                    turnRunning = false
                    captions.add(Caption(1, clean))
                    if (captions.size > 30) captions.removeAt(0)
                    speaking = true
                    status = STATUS_SPEAKING
                    val audio = audioRes?.getOrNull()
                    if (audio != null) {
                        ttsEngine = "MiniMax 音色"
                        stage = "MiniMax 合成语音…"
                        playAudio(ctx, audio) { ok ->
                            if (!ok) {
                                ttsEngine = "系统语音"
                                stage = "MiniMax 播放失败，改用系统语音"
                                speakSystem(ctx, clean)
                            } else finishSpeaking()
                        }
                    } else {
                        ttsEngine = "系统语音"
                        if (audioRes != null) {
                            // 用户配了 Key 但 MiniMax 合成失败：如实告知并兜底系统语音，不再静默
                            errorText = "MiniMax 不可用（${audioRes.exceptionOrNull()?.message ?: "合成失败"}），已改用系统语音"
                            stage = "改用系统语音播报…"
                        } else {
                            stage = "系统语音播报…"
                        }
                        speakSystem(ctx, clean)
                    }
                }
            } catch (e: Exception) {
                errorText = e.message ?: "通话出错"
                main.post {
                    turnRunning = false
                    speaking = false
                    stage = ""
                    if (phase == PHASE_CONNECTED && !muted) scheduleListening(500)
                }
            } finally {
                turnRunning = false
            }
        }
    }

    /** 系统中文 TTS 兜底：播完再恢复麦克风监听。 */
    private fun speakSystem(ctx: Context, text: String) {
        if (phase != PHASE_CONNECTED) return
        ttsEngine = "系统语音"
        status = STATUS_SPEAKING
        stage = "系统语音播报…"
        SystemVoice.speak(
            ctx, text,
            onStart = {
                if (phase == PHASE_CONNECTED) {
                    speaking = true
                    status = STATUS_SPEAKING
                    stage = "正在说话（系统语音）…"
                }
            },
            onDone = { ok ->
                main.post {
                    if (phase != PHASE_CONNECTED) return@post
                    if (!ok) {
                        errorText = "系统语音播报失败，请检查手机的文字转语音引擎和中文语音包"
                    }
                    finishSpeaking()
                }
            }
        )
    }

    /** MediaPlayer 播放 MiniMax mp3；异步 prepare 不卡主线程，失败时回调 false 以便兜底。 */
    private fun playAudio(ctx: Context, data: ByteArray, onComplete: (Boolean) -> Unit) {
        main.post {
            if (phase != PHASE_CONNECTED) return@post
            var finished = false
            fun done(ok: Boolean) {
                if (finished) return
                finished = true
                onComplete(ok)
            }
            runCatching {
                val tmp = File(ctx.cacheDir, "aevis_call_tts.mp3")
                tmp.writeBytes(data)
                runCatching { player?.release() }
                player = MediaPlayer().apply {
                    setDataSource(tmp.absolutePath)
                    setOnPreparedListener { it.start() }
                    setOnCompletionListener { p ->
                        runCatching { p.release() }
                        player = null
                        done(true)
                    }
                    setOnErrorListener { p, _, _ ->
                        runCatching { p.release() }
                        player = null
                        done(false)
                        true
                    }
                    prepareAsync()
                }
                stage = "播放中（MiniMax 音色）…"
            }.onFailure {
                player = null
                done(false)
            }
        }
    }

    /** 一轮播报结束：停麦状态解除，重新开启识别。 */
    private fun finishSpeaking() {
        speaking = false
        stage = ""
        status = if (muted) STATUS_MUTED else STATUS_LISTENING
        if (phase == PHASE_CONNECTED && !muted) scheduleListening(350)
    }
}
