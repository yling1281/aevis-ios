package com.aevis.android.call

import android.content.Context
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.speech.tts.TextToSpeech
import android.speech.tts.UtteranceProgressListener
import com.aevis.android.core.ChatPrefs
import com.aevis.android.data.Http
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.MultipartBody
import okhttp3.Request
import okhttp3.RequestBody.Companion.asRequestBody
import okhttp3.RequestBody.Companion.toRequestBody
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.util.Locale
import java.util.concurrent.TimeUnit

/**
 * MiniMax 语音（2026-12-19，对齐 iOS `MiniMaxVoice.swift`）。
 *
 * 用户自己填 MiniMax API Key + GroupId → 直接打 MiniMax（花用户自己的额度）；
 * 没填 / 合成失败时由 [SystemVoice] 兜底系统中文 TTS，不会静默不说话。
 *
 * 存储：SharedPreferences `aevis_minimax`（key / group / model / voice）、
 * `aevisVoice_<personaID>`（按角色选音色）、`aevisClonedVoices`（已克隆音色列表）。
 */
object MiniMaxVoice {

    private const val P = "aevis_minimax"
    const val DEFAULT_VOICE = "female-shaonv"
    const val DEFAULT_MODEL = "speech-02-hd"

    private fun prefs(ctx: Context = ChatPrefs.appCtx) =
        ctx.applicationContext.getSharedPreferences(P, Context.MODE_PRIVATE)

    var apiKey: String
        get() = (prefs().getString("key", "") ?: "").trim()
        set(v) = prefs().edit().putString("key", v.trim()).apply()

    var groupId: String
        get() = (prefs().getString("group", "") ?: "").trim()
        set(v) = prefs().edit().putString("group", v.trim()).apply()

    var model: String
        get() = prefs().getString("model", DEFAULT_MODEL)?.trim().takeIf { !it.isNullOrEmpty() } ?: DEFAULT_MODEL
        set(v) = prefs().edit().putString("model", v.trim()).apply()

    var voiceId: String
        get() = prefs().getString("voice", DEFAULT_VOICE)?.trim().takeIf { !it.isNullOrEmpty() } ?: DEFAULT_VOICE
        set(v) = prefs().edit().putString("voice", v.trim()).apply()

    val directConfigured: Boolean
        get() = apiKey.isNotEmpty() && groupId.isNotEmpty()

    /** 通话页 / 设置页如实展示当前用的哪一路语音输出。 */
    fun engineLabel(): String = if (directConfigured) "MiniMax 音色" else "系统语音"

    /** 这个角色打电话时用的音色：按角色存的优先，没选过回落到全局默认。 */
    fun voiceFor(ctx: Context, personaId: String): String {
        val v = prefs(ctx).getString("persona_voice_" + personaId, "")?.trim().orEmpty()
        return v.ifEmpty { prefs(ctx).getString("voice", DEFAULT_VOICE)?.trim().takeIf { !it.isNullOrEmpty() } ?: DEFAULT_VOICE }
    }

    fun setVoiceFor(personaId: String, voice: String) {
        prefs().edit().putString("persona_voice_" + personaId, voice.trim()).apply()
    }

    /** 已克隆音色 id 列表（本机存；克隆成功/启用时追加）。 */
    fun clonedVoices(): List<String> = runCatching {
        val raw = prefs().getString("cloned", "") ?: return emptyList()
        if (raw.isBlank()) return emptyList()
        val arr = JSONArray(raw)
        (0 until arr.length()).mapNotNull { arr.optString(it).takeIf { s -> s.isNotBlank() } }
    }.getOrDefault(emptyList())

    fun addClonedVoice(id: String) {
        if (id.isBlank()) return
        val list = clonedVoices().toMutableList()
        if (!list.contains(id)) {
            list.add(id)
            prefs().edit().putString("cloned", JSONArray(list).toString()).apply()
        }
    }

    private fun client() = Http.client.newBuilder()
        .connectTimeout(15, TimeUnit.SECONDS)
        .readTimeout(120, TimeUnit.SECONDS)
        .writeTimeout(120, TimeUnit.SECONDS)
        .build()

    private fun voiceError(msg: String): RuntimeException = RuntimeException(msg)

    private fun baseErr(json: JSONObject): String {
        val br = json.optJSONObject("base_resp") ?: return ""
        val code = br.optInt("status_code", 0)
        if (code == 0) return ""
        return br.optString("status_msg").ifBlank { "MiniMax 拒绝（$code）" }
    }

    /** 合成语音 mp3 字节。要求用户已配好自己的 Key + GroupId。 */
    fun synth(text: String, voice: String? = null): ByteArray {
        if (!directConfigured) throw voiceError("请先在「设置 → 语音通话 · MiniMax」填你自己的 API Key 和 GroupId")
        val v = (voice ?: voiceId).trim().ifEmpty { DEFAULT_VOICE }
        val g = java.net.URLEncoder.encode(groupId, "UTF-8")
        val body = JSONObject()
            .put("model", model)
            .put("text", text.take(1200))
            .put("stream", false)
            .put("voice_setting", JSONObject()
                .put("voice_id", v).put("speed", 1.0).put("vol", 1.0).put("pitch", 0))
            .put("audio_setting", JSONObject()
                .put("sample_rate", 32000).put("bitrate", 128000).put("format", "mp3"))
        val req = Request.Builder()
            .url("https://api.minimax.chat/v1/t2a_v2?GroupId=$g")
            .header("Authorization", "Bearer " + apiKey)
            .post(body.toString().toRequestBody("application/json; charset=utf-8".toMediaType()))
            .build()
        client().newCall(req).execute().use { resp ->
            val raw = resp.body?.string().orEmpty()
            if (!resp.isSuccessful) throw voiceError("MiniMax TTS 失败（HTTP ${resp.code}）")
            val json = runCatching { JSONObject(raw) }.getOrElse { throw voiceError("MiniMax TTS 返回无法解析") }
            baseErr(json).let { if (it.isNotEmpty()) throw voiceError("MiniMax：$it") }
            val hex = json.optJSONObject("data")?.optString("audio").orEmpty()
            val bytes = hexToBytes(hex) ?: throw voiceError("MiniMax 没返回音频")
            if (bytes.isEmpty()) throw voiceError("MiniMax 没返回音频")
            return bytes
        }
    }

    /** 上传人声样本（multipart），返回 file_id。 */
    fun uploadSample(file: File): String {
        if (!directConfigured) throw voiceError("先填 MiniMax API Key 和 GroupId")
        if (!file.exists()) throw voiceError("音频文件不存在")
        val g = java.net.URLEncoder.encode(groupId, "UTF-8")
        val mime = when {
            file.name.endsWith(".wav", true) -> "audio/wav"
            file.name.endsWith(".m4a", true) -> "audio/mp4"
            else -> "audio/mpeg"
        }
        val multipart = MultipartBody.Builder()
            .setType(MultipartBody.FORM)
            .addFormDataPart("purpose", "voice_clone")
            .addFormDataPart("file", file.name, file.asRequestBody(mime.toMediaType()))
            .build()
        val req = Request.Builder()
            .url("https://api.minimax.chat/v1/files/upload?GroupId=$g")
            .header("Authorization", "Bearer " + apiKey)
            .post(multipart)
            .build()
        client().newCall(req).execute().use { resp ->
            val raw = resp.body?.string().orEmpty()
            val json = runCatching { JSONObject(raw) }.getOrNull() ?: throw voiceError("上传失败（HTTP ${resp.code}）")
            val fid = json.optString("file_id").ifBlank { json.optJSONObject("data")?.optString("file_id").orEmpty() }
            if (fid.isNotEmpty()) return fid
            val msg = json.optJSONObject("base_resp")?.optString("status_msg").orEmpty()
            throw voiceError("样本上传失败：" + msg.ifBlank { "HTTP ${resp.code}" })
        }
    }

    /** 用 file_id 克隆音色（预览试听不扣 9.9；9.9 在首次真正 T2A 时由 MiniMax 扣）。 */
    fun cloneVoice(fileId: String, voiceId: String, sampleText: String = ""): Pair<String, String> {
        if (!directConfigured) throw voiceError("先填 MiniMax API Key 和 GroupId")
        val g = java.net.URLEncoder.encode(groupId, "UTF-8")
        val body = JSONObject()
            .put("file_id", fileId.toLongOrNull() ?: fileId)
            .put("voice_id", voiceId)
            .put("text", "你好呀，我是你的伙伴。今天想聊点什么？")
            .put("model", model)
            .put("need_noise_reduction", false)
            .put("need_volume_normalization", false)
            .put("aigc_watermark", false)
        if (sampleText.isNotBlank()) {
            body.put("text_validation", sampleText.take(200)).put("accuracy", 0.6)
        }
        val req = Request.Builder()
            .url("https://api.minimax.chat/v1/voice_clone?GroupId=$g")
            .header("Authorization", "Bearer " + apiKey)
            .post(body.toString().toRequestBody("application/json; charset=utf-8".toMediaType()))
            .build()
        client().newCall(req).execute().use { resp ->
            val raw = resp.body?.string().orEmpty()
            val json = runCatching { JSONObject(raw) }.getOrNull() ?: throw voiceError("克隆失败（HTTP ${resp.code}）")
            if (!resp.isSuccessful) {
                val msg = json.optJSONObject("base_resp")?.optString("status_msg").orEmpty()
                throw voiceError("克隆失败：" + msg.ifBlank { "HTTP ${resp.code}" })
            }
            baseErr(json).let { if (it.isNotEmpty()) throw voiceError("克隆失败：$it") }
            return voiceId to json.optString("demo_audio").orEmpty()
        }
    }

    private fun hexToBytes(hex: String): ByteArray? {
        if (hex.isEmpty() || hex.length % 2 != 0) return null
        return try {
            val out = ByteArray(hex.length / 2)
            for (i in out.indices) out[i] = hex.substring(i * 2, i * 2 + 2).toInt(16).toByte()
            out
        } catch (e: Exception) {
            null
        }
    }
}

/**
 * 系统中文 TTS 兜底（没配 MiniMax Key / MiniMax 失败时使用）。
 *
 * 复用同一个 TextToSpeech 实例，异步等待初始化完成；播完通过
 * [UtteranceProgressListener] 回调，CallManager 再恢复麦克风监听。
 */
object SystemVoice {

    private val main = Handler(Looper.getMainLooper())
    private var tts: TextToSpeech? = null
    private var ready = false
    private var initializing = false
    private var langChecked = false
    private val waiters = mutableListOf<(Boolean) -> Unit>()

    private fun ensure(ctx: Context, cb: (Boolean) -> Unit) {
        synchronized(this) {
            if (ready && tts != null) {
                main.post { cb(true) }
                return
            }
            waiters.add(cb)
            if (initializing) return
            initializing = true
        }
        val instance = runCatching {
            TextToSpeech(ctx.applicationContext) { status ->
                finishInit(status == TextToSpeech.SUCCESS)
            }
        }.getOrNull()
        synchronized(this) { tts = instance }
        if (instance == null) finishInit(false)
    }

    private fun finishInit(ok: Boolean) {
        val list: List<(Boolean) -> Unit>
        synchronized(this) {
            ready = ok
            initializing = false
            list = waiters.toList()
            waiters.clear()
        }
        main.post { list.forEach { it(ok) } }
    }

    fun speak(ctx: Context, text: String, onStart: () -> Unit, onDone: (Boolean) -> Unit) {
        ensure(ctx) { ok ->
            val engine = tts
            if (!ok || engine == null) {
                onDone(false)
                return@ensure
            }
            if (!langChecked) {
                langChecked = true
                val langRes = engine.setLanguage(Locale.CHINA)
                if (langRes == TextToSpeech.LANG_MISSING_DATA ||
                    langRes == TextToSpeech.LANG_NOT_SUPPORTED
                ) {
                    shutdown()
                    onDone(false)
                    return@ensure
                }
            }
            val id = "aevis_call_" + System.currentTimeMillis()
            var finished = false
            fun finish(success: Boolean) {
                if (finished) return
                finished = true
                onDone(success)
            }
            engine.setOnUtteranceProgressListener(object : UtteranceProgressListener() {
                override fun onStart(utteranceId: String?) = onStart()
                override fun onDone(utteranceId: String?) = finish(true)
                override fun onError(utteranceId: String?) = finish(false)
                override fun onStop(utteranceId: String?, interrupted: Boolean) = finish(false)
            })
            val params = Bundle().apply {
                putString(TextToSpeech.Engine.KEY_PARAM_UTTERANCE_ID, id)
            }
            val res = runCatching {
                engine.speak(text.take(1200), TextToSpeech.QUEUE_FLUSH, params, id)
            }.getOrDefault(TextToSpeech.ERROR)
            if (res != TextToSpeech.SUCCESS) finish(false)
        }
    }

    /** 挂断 / 通话页退出时立刻停掉播报，避免声音继续放。 */
    fun stop() {
        runCatching { tts?.stop() }
    }

    fun shutdown() {
        runCatching { tts?.shutdown() }
        synchronized(this) {
            tts = null
            ready = false
            initializing = false
            langChecked = false
        }
    }
}
