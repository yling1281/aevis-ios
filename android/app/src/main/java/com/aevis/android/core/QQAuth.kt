package com.aevis.android.core

import android.app.Activity
import com.tencent.tauth.IUiListener
import com.tencent.tauth.Tencent
import com.tencent.tauth.UiError
import org.json.JSONObject

/**
 * 原生 QQ 登录（2026-12-19）：用 QQ SDK（open_sdk 3.5.20 lite）直接拉起 QQ 授权页，
 * 授权完由 QQ 回调到 MainActivity.onActivityResult → Tencent.onActivityResultData。
 * 没装 QQ 时 SDK 自己弹它的网页登录页，不需要我们跳浏览器。
 *
 * AppID 与服务端 .env 的 AEVIS_QQ_APP_ID 一致（1906403793）。
 */
object QQAuth {
    private const val APP_ID = "1906403793"
    private const val SCOPE = "all"

    data class Result(
        val accessToken: String = "",
        val openid: String = "",
        val cancelled: Boolean = false,
        val error: String = ""
    )

    private var pending: ((Result) -> Unit)? = null

    private val listener = object : IUiListener {
        override fun onComplete(response: Any?) {
            val cb = pending
            pending = null
            val obj = response as? JSONObject
            val token = obj?.optString("access_token") ?: ""
            val openid = obj?.optString("openid") ?: ""
            if (token.isNotEmpty() && openid.isNotEmpty()) {
                cb?.invoke(Result(accessToken = token, openid = openid))
            } else {
                cb?.invoke(Result(error = "QQ 授权返回不完整，请重试"))
            }
        }

        override fun onError(e: UiError?) {
            val cb = pending
            pending = null
            cb?.invoke(Result(error = "QQ 登录失败（" + (e?.errorCode ?: -1) + "）：" + (e?.errorMessage ?: "未知错误")))
        }

        override fun onCancel() {
            val cb = pending
            pending = null
            cb?.invoke(Result(cancelled = true))
        }

        override fun onWarning(code: Int) {}
    }

    /**
     * 2026-12-19：手机上的 QQ 是否支持 SSO（SDK 判断）。false 时 SDK 会弹「请下载最新版 QQ」，
     * 这时我们回退到网页授权（Api.qqAuthUrl + CustomTabs），不再让用户卡死。
     */
    fun isSsoSupported(activity: Activity): Boolean = runCatching {
        Tencent.setIsPermissionGranted(true, android.os.Build.MODEL)
        val authority = activity.packageName + ".fileprovider"
        val tencent = Tencent.createInstance(APP_ID, activity.applicationContext, authority)
        tencent.isSupportSSOLogin(activity)
    }.getOrDefault(false)

    /** 拉起 QQ 授权；返回 false 表示 SDK 初始化/启动失败。回调在主线程。 */
    fun login(activity: Activity, onResult: (Result) -> Unit): Boolean = runCatching {
        pending = onResult
        // 必调：QQ SDK 3.5.7+ 在用户同意隐私/设备信息授权前会直接失败（-6 / 用户未授权）
        Tencent.setIsPermissionGranted(true, android.os.Build.MODEL)
        val authority = activity.packageName + ".fileprovider"
        val tencent = Tencent.createInstance(APP_ID, activity.applicationContext, authority)
        tencent.login(activity, SCOPE, listener)
        true
    }.getOrElse {
        pending = null
        false
    }

    /** MainActivity.onActivityResult 转发。 */
    fun onActivityResult(requestCode: Int, resultCode: Int, data: android.content.Intent?) {
        if (pending == null) return
        // 2026-12-19：只接 QQ 登录的 requestCode（11101），别的回调不转给 SDK（避免被当成取消）
        if (requestCode != 11101) return
        runCatching { Tencent.onActivityResultData(requestCode, resultCode, data, listener) }
    }
}
