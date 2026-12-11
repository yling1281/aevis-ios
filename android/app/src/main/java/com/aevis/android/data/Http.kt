package com.aevis.android.data

import java.util.concurrent.TimeUnit
import okhttp3.Call
import okhttp3.ConnectionPool
import okhttp3.EventListener
import okhttp3.Handshake
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Protocol
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody

/**
 * 全局唯一的 HTTP 客户端（2026-11-29）。
 *
 * 为什么要换掉 `HttpURLConnection`：
 * - 之前 `callOnce()` 在 `finally` 里**无论成功失败都调 `disconnect()`** —— 这一下就把
 *   keep-alive 连接掐死了，于是每个请求都是「DNS + TCP + TLS」（实测 60–70ms 全是握手），
 *   服务器明明只有 20ms 也被看成「线路慢」。
 * - 现在一个进程只有一个 [client]，[ConnectionPool] 留 5 条连接 5 分钟；
 *   同一个 `host:port` 的第二个请求直接复用，省掉两次 RTT。
 *
 * 规矩：
 * - **不要 new 第二个 client**。要改超时用 [probeClient]（同一个池、只是超时更短）。
 * - `HTTP_2` 优先，服务端不支持会自动回落 `HTTP_1_1`（`protocols` 只是声明候选）。
 * - 这里只负责「发出去 + 量时间」，业务语义留给 `Api`。
 */
object Http {

    private val JSON = "application/json; charset=utf-8".toMediaType()

    /** 唯一的客户端。所有业务请求都走它。*/
    val client: OkHttpClient by lazy {
        OkHttpClient.Builder()
            .connectionPool(ConnectionPool(5, 5, TimeUnit.MINUTES))
            .retryOnConnectionFailure(true)
            // 明确声明协议优先级：能 h2 就 h2，不行退 1.1（不写死 1.1，否则 h2 永远用不上）
            .protocols(listOf(Protocol.HTTP_2, Protocol.HTTP_1_1))
            .connectTimeout(8, TimeUnit.SECONDS)
            .readTimeout(20, TimeUnit.SECONDS)
            .writeTimeout(20, TimeUnit.SECONDS)
            .build()
    }

    /**
     * 探测专用（超时更短）。**共享同一个连接池** —— 它打通的连接业务请求直接能用，
     * 所以「测速」不再是一次独立握手。
     */
    val probeClient: OkHttpClient by lazy {
        client.newBuilder()
            .connectTimeout(4, TimeUnit.SECONDS)
            .readTimeout(6, TimeUnit.SECONDS)
            .writeTimeout(6, TimeUnit.SECONDS)
            .build()
    }

    /**
     * 抢时间的请求专用（1.1.120）：天气这种「有就用、没有就算」的东西
     * 不能拖住发消息，超时必须压到 2s 以内。
     */
    val quickClient: OkHttpClient by lazy {
        client.newBuilder()
            .connectTimeout(2, TimeUnit.SECONDS)
            .readTimeout(2, TimeUnit.SECONDS)
            .writeTimeout(2, TimeUnit.SECONDS)
            .callTimeout(2, TimeUnit.SECONDS)
            .build()
    }

    /**
     * 轮询专用（2026-12-11）：前台每 2 秒拉一次云端引导快照，超时必须压到 3 秒，
     * 不然一个卡住的请求就把后面的节拍全堵死。同样是**共享连接池**的派生 client。
     */
    val pollClient: OkHttpClient by lazy {
        client.newBuilder()
            .connectTimeout(3, TimeUnit.SECONDS)
            .readTimeout(3, TimeUnit.SECONDS)
            .writeTimeout(3, TimeUnit.SECONDS)
            .callTimeout(3, TimeUnit.SECONDS)
            .build()
    }

    /**
     * 一次请求的结果。
     *
     * - [code] <= 0 表示网络层就失败了（没拿到 HTTP 状态码）。
     * - [rttMs] 是这一趟的总耗时（**连接已复用时 ≈ 真实 RTT**）。
     * - [handshakeMs] 是其中「TCP 建连 + TLS 握手」的部分；复用了连接就是 0。
     * - [reused] 标记这一次有没有吃连接池。
     */
    data class Resp(
        val code: Int,
        val body: String,
        val rttMs: Long,
        val handshakeMs: Long,
        val reused: Boolean
    )

    /** 计时用的 EventListener（每次请求一个，用完丢）。*/
    private class Timing : EventListener() {
        @Volatile private var tcpStart = 0L
        @Volatile private var tcpEnd = 0L
        @Volatile private var tlsStart = 0L
        @Volatile private var tlsEnd = 0L

        override fun connectStart(
            call: Call,
            inetSocketAddress: java.net.InetSocketAddress,
            proxy: java.net.Proxy
        ) {
            tcpStart = System.nanoTime()
        }

        override fun connectEnd(
            call: Call,
            inetSocketAddress: java.net.InetSocketAddress,
            proxy: java.net.Proxy,
            protocol: Protocol?
        ) {
            tcpEnd = System.nanoTime()
        }

        override fun secureConnectStart(call: Call) {
            tlsStart = System.nanoTime()
        }

        override fun secureConnectEnd(call: Call, handshake: Handshake?) {
            tlsEnd = System.nanoTime()
        }

        /** 一次 `connectStart` 都没触发 = 这条连接是从池里拿的。*/
        fun reused(): Boolean = tcpStart == 0L

        /** 建连 + 握手耗时（ms）；复用连接返回 0。*/
        fun handshakeMs(): Long {
            if (tcpStart == 0L) return 0L
            val tcp = if (tcpEnd > tcpStart) (tcpEnd - tcpStart) / 1_000_000L else 0L
            val tls = if (tlsEnd > tlsStart && tlsStart > 0L) (tlsEnd - tlsStart) / 1_000_000L else 0L
            return tcp + tls
        }
    }

    /**
     * 发一个请求。
     *
     * @param method `GET` / `POST` / `DELETE`
     * @param url 绝对地址（调用方自己拼 host）
     * @param body JSON 字符串；GET 传 null
     * @param headers 额外请求头（`Authorization` / `X-Account` 这类）
     * @param probe 用 [probeClient]（超时 4s/6s）而不是 [client]
     * @param quick 用 [quickClient]（硬超时 2s），天气这类"可选项"专用
     * @param poll 用 [pollClient]（硬超时 3s），2 秒节拍的引导快照专用
     */
    fun exec(
        method: String,
        url: String,
        body: String? = null,
        headers: Map<String, String> = emptyMap(),
        probe: Boolean = false,
        quick: Boolean = false,
        poll: Boolean = false
    ): Resp {
        val timing = Timing()
        val c = (if (poll) pollClient
                 else if (quick) quickClient
                 else if (probe) probeClient
                 else client).newBuilder()
            .eventListener(timing)
            .build()
        val reqBody =
            if (method == "GET" || method == "HEAD") null
            else (body ?: "").toRequestBody(JSON)
        val builder = Request.Builder().url(url).method(method, reqBody)
        for ((k, v) in headers) if (v.isNotEmpty()) builder.header(k, v)
        val request = builder.build()
        val t0 = System.nanoTime()
        return try {
            c.newCall(request).execute().use { r ->
                // 读 body 一定在读超时之前，读完才 disconnect（OkHttp 不 disconnect 才进池）
                val text = runCatching { r.body?.string().orEmpty() }.getOrDefault("")
                Resp(
                    code = r.code,
                    body = text,
                    rttMs = (System.nanoTime() - t0) / 1_000_000L,
                    handshakeMs = timing.handshakeMs(),
                    reused = timing.reused()
                )
            }
        } catch (e: Exception) {
            Resp(-1, e.message ?: "网络异常", (System.nanoTime() - t0) / 1_000_000L, 0L, false)
        }
    }

    /** GET 原始字节（图片 / 音频）。失败返回 null。*/
    fun bytes(url: String, connectMs: Int = 8000, readMs: Int = 20000): ByteArray? {
        val c = client.newBuilder()
            .connectTimeout(connectMs.toLong(), TimeUnit.MILLISECONDS)
            .readTimeout(readMs.toLong(), TimeUnit.MILLISECONDS)
            .build()
        return runCatching {
            c.newCall(Request.Builder().url(url).get().build()).execute().use { r ->
                if (r.code !in 200..299) null else r.body?.bytes()
            }
        }.getOrNull()
    }
}
