package com.aevis.android.call

import android.content.Context
import android.content.Intent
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
import com.aevis.android.core.LocalPersonaStore
import com.aevis.android.core.ModelPrefs
import com.aevis.android.data.Api
import org.json.JSONObject
import java.io.File
import java.util.Locale
import java.util.concurrent.Executors

/**
 * 语音通话（2026-12-19，对齐 iOS `CallSession.swift`）。
 *
 * 链路：系统语音识别（我方字幕）→ `/v1/llm/chat` 取角色回复（对方字幕）→
 * MiniMax TTS（用户自己的 Key，合成 mp3）→ MediaPlayer 播放 → 循环。
 *
 * 只有一条全局通话（和 iOS 一样 `CallSession.shared`）：`phase` 0 空闲 / 1 通话中。
 * 通话记录写进聊天会话（skip=true，不喂给模型），聊天页画成「通话气泡」点一下重拨。
 */
object CallManager {

    const val PHASE_IDLE = 0
    const val PHASE_CONNECTED = 1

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

    private val main = Handler(Looper.getMainLooper())
    private val io = Executors.newSingleThreadExecutor()
    private val history = mutableListOf<Api.Msg>()

    private var ctxRef: Context? = null
    private var recognizer: SpeechRecognizer? = null
    private var player: MediaPlayer? = null
    @Volatile private var turnRunning = false

    /** 拨出 / 接听。已经有通话时忽略。 */
    fun start(ctx: Context, pid: String, name: String, avatar: String) {
        if (phase == PHASE_CONNECTED) return
        ctxRef = ctx.applicationContext
        personaId = pid
        personaName = name.ifBlank { "Aevis" }
        personaAvatar = avatar
        errorText = ""
        captions.clear()
        history.clear()
        muted = false
        minimized = false
        speaking = false
        listening = false
        connectedAt = System.currentTimeMillis()
        phase = PHASE_CONNECTED
        stage = "正在接通…"
        CallNotifier.ensureChannel(ctx.applicationContext)
        main.post {
            if (muted) return@post
            beginListening()
        }
    }

    /** 挂断（并把通话记录写进聊天）。 */
    fun end() {
        if (phase != PHASE_CONNECTED) return
        val dur = if (connectedAt > 0) ((System.currentTimeMillis() - connectedAt) / 1000L).toInt() else 0
        val pid = personaId
        phase = PHASE_IDLE
        turnRunning = false
        runCatching { recognizer?.cancel() }
        runCatching { recognizer?.destroy() }
        recognizer = null
        runCatching { player?.stop(); player?.release() }
        player = null
        speaking = false
        listening = false
        stage = ""
        minimized = false
        connectedAt = 0L
        ctxRef?.let { runCatching { CallNotifier.onCallEnded(it) } }
        if (pid.isNotBlank()) recordCall(pid, dur)
    }

    /** 通话记录气泡：挂断后往聊天里插一条「已取消 / 通话时长 mm:ss」，点它可以直接再打。 */
    private fun recordCall(pid: String, seconds: Int) {
        val status = if (seconds < 2) "已取消" else String.format(Locale.US, "通话时长 %02d:%02d", seconds / 60, seconds % 60)
        val info = JSONObject().put("status", status).put("seconds", seconds).toString()
        runCatching {
            val msgs = Api.loadConv(pid).toMutableList()
            msgs.add(Api.Msg("assistant", status, skip = true, call = info))
            // 用 Overlay 版保存：会 bump 外部刷新，正在开着的聊天页立刻看到这条记录
            Api.saveConvFromOverlay(pid, msgs)
        }
    }

    fun toggleMute() {
        muted = !muted
        if (muted) {
            listening = false
            stage = "已静音"
            main.post { runCatching { recognizer?.cancel() } }
        } else {
            errorText = ""
            main.post { beginListening() }
        }
    }

    fun toggleMinimized(v: Boolean = !minimized) {
        minimized = v
    }

    fun clearError() {
        errorText = ""
    }

    // ---------------- 识别 → 思考 → 合成 → 播放 ----------------

    private fun beginListening() {
        if (phase != PHASE_CONNECTED || muted || speaking || turnRunning) return
        val ctx = ctxRef ?: return
        if (recognizer == null) {
            recognizer = runCatching {
                SpeechRecognizer.createSpeechRecognizer(ctx).also { it.setRecognitionListener(listener) }
            }.getOrNull()
        }
        val r = recognizer
        if (r == null) {
            stage = "语音识别不可用"
            return
        }
        val intent = Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH).apply {
            putExtra(RecognizerIntent.EXTRA_LANGUAGE_MODEL, RecognizerIntent.LANGUAGE_MODEL_FREE_FORM)
            putExtra(RecognizerIntent.EXTRA_LANGUAGE, Locale.CHINA.toString())
            putExtra(RecognizerIntent.EXTRA_PARTIAL_RESULTS, false)
            putExtra(RecognizerIntent.EXTRA_MAX_RESULTS, 1)
        }
        listening = true
        stage = "正在听你说…"
        runCatching { r.startListening(intent) }.onFailure {
            listening = false
            stage = "语音识别启动失败"
            main.postDelayed({ if (phase == PHASE_CONNECTED && !muted) beginListening() }, 1200)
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
        }

        override fun onPartialResults(partialResults: android.os.Bundle?) {}

        override fun onResults(results: android.os.Bundle?) {
            listening = false
            if (phase != PHASE_CONNECTED || muted) return
            val text = results?.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)
                ?.firstOrNull().orEmpty().trim()
            if (text.isEmpty()) {
                main.postDelayed({ if (phase == PHASE_CONNECTED && !muted && !speaking) beginListening() }, 500)
            } else {
                onUserText(text)
            }
        }

        override fun onError(error: Int) {
            listening = false
            if (phase != PHASE_CONNECTED || muted || speaking) return
            // 没听清 / 超时 / 忙：稍等再听；权限类错误只提示不刷屏
            if (error == SpeechRecognizer.ERROR_INSUFFICIENT_PERMISSIONS) {
                stage = "未授权麦克风，无法通话"
                return
            }
            stage = "没听清，再试一次…"
            main.postDelayed({ if (phase == PHASE_CONNECTED && !muted && !speaking) beginListening() }, 700)
        }
    }

    private fun onUserText(text: String) {
        if (turnRunning || phase != PHASE_CONNECTED) return
        turnRunning = true
        captions.add(Caption(0, text))
        if (captions.size > 30) captions.removeAt(0)
        val pid = personaId
        val ctx = ctxRef ?: return
        stage = "思考中…"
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
                        stage = ""
                        if (phase == PHASE_CONNECTED && !muted) beginListening()
                    }
                    return@execute
                }
                val clean = reply.replace(Regex("\\[\\[状态\\]\\].*"), "").trim()
                if (clean.isEmpty()) return@execute
                history.add(Api.Msg("user", text))
                history.add(Api.Msg("assistant", clean))
                if (history.size > 20) history.subList(0, history.size - 20).clear()
                main.post {
                    if (phase != PHASE_CONNECTED) return@post
                    captions.add(Caption(1, clean))
                    if (captions.size > 30) captions.removeAt(0)
                    speaking = true
                    stage = "MiniMax 合成语音…"
                }
                val audioRes = runCatching { MiniMaxVoice.synth(clean, MiniMaxVoice.voiceFor(ctx, pid)) }
                val audio = audioRes.getOrNull()
                if (audio == null) {
                    val msg = audioRes.exceptionOrNull()?.message ?: "语音合成失败"
                    errorText = msg
                    main.post {
                        speaking = false
                        stage = ""
                        if (phase == PHASE_CONNECTED && !muted) beginListening()
                    }
                } else {
                    playAudio(ctx, audio)
                }
            } catch (e: Exception) {
                errorText = e.message ?: "通话出错"
                main.post {
                    speaking = false
                    stage = ""
                    if (phase == PHASE_CONNECTED && !muted) beginListening()
                }
            } finally {
                turnRunning = false
            }
        }
    }

    private fun playAudio(ctx: Context, data: ByteArray) {
        main.post {
            if (phase != PHASE_CONNECTED) return@post
            runCatching {
                val tmp = File(ctx.cacheDir, "aevis_call_tts.mp3")
                tmp.writeBytes(data)
                player?.release()
                player = MediaPlayer().apply {
                    setDataSource(tmp.absolutePath)
                    setOnCompletionListener { p ->
                        runCatching { p.release() }
                        player = null
                        main.post {
                            speaking = false
                            stage = ""
                            if (phase == PHASE_CONNECTED && !muted) beginListening()
                        }
                    }
                    setOnErrorListener { p, _, _ ->
                        runCatching { p.release() }
                        player = null
                        main.post {
                            speaking = false
                            errorText = "音频播放失败"
                            if (phase == PHASE_CONNECTED && !muted) beginListening()
                        }
                        true
                    }
                    prepare()
                    start()
                }
                stage = "播放中…"
            }.onFailure {
                speaking = false
                errorText = "音频播放失败"
                if (phase == PHASE_CONNECTED && !muted) beginListening()
            }
        }
    }
}
