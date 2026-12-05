package com.aevis.android.core

import android.app.admin.DevicePolicyManager
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.os.Build

/**
 * 锁屏（2026-12-05，1.1.118）。
 *
 * ## 两条正规通道，优先设备管理器
 * 1. `DevicePolicyManager.lockNow()` —— 需要用户在系统里**手动**把 Aevis 加为设备管理器。
 *    我们**只声明 `force-lock` 一项策略**（见 `res/xml/device_admin.xml`），
 *    不碰密码、擦除、相机这些敏感策略。
 * 2. 无障碍 `GLOBAL_ACTION_LOCK_SCREEN`（API 28+）—— 用户已经为「AI 操控」开过无障碍，
 *    这条通道零额外授权，作为兜底。
 *
 * 两条都不通 → 返回 false，调用方弹一句「先去授权」，**绝不假装锁上了**。
 */
object PhoneLocker {

    private fun dpm(ctx: Context): DevicePolicyManager? =
        ctx.getSystemService(Context.DEVICE_POLICY_SERVICE) as? DevicePolicyManager

    private fun admin(ctx: Context) =
        ComponentName(ctx, AevisAdminReceiver::class.java)

    /** 设备管理器是否已被用户启用。*/
    fun adminActive(ctx: Context): Boolean = runCatching {
        dpm(ctx)?.isAdminActive(admin(ctx)) == true
    }.getOrDefault(false)

    /** 把用户送到「激活设备管理器」确认页（用户自己点「激活」）。*/
    fun requestAdmin(ctx: Context) {
        runCatching {
            ctx.startActivity(
                Intent(DevicePolicyManager.ACTION_ADD_DEVICE_ADMIN)
                    .putExtra(DevicePolicyManager.EXTRA_DEVICE_ADMIN, admin(ctx))
                    .putExtra(
                        DevicePolicyManager.EXTRA_ADD_EXPLANATION,
                        "只需要「强制锁屏」一项权限，用于悬浮球一键锁屏。"
                    )
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            )
        }
    }

    /** 有没有办法锁屏（设备管理器已激活 或 无障碍已连接且系统 >= 28）。*/
    fun canLock(ctx: Context): Boolean =
        adminActive(ctx) || (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P &&
                AevisAccessibilityService.isConnected())

    /**
     * 锁屏。返回 true = 真的发出去了。
     * @param ctx 任意 Context（内部只取系统服务）
     */
    fun lock(ctx: Context): Boolean {
        // ① 设备管理器（最稳，锁屏后没有「无障碍正在运行」的延迟）
        if (adminActive(ctx)) {
            val ok = runCatching {
                dpm(ctx)?.lockNow()
                true
            }.getOrDefault(false)
            if (ok) return true
        }
        // ② 无障碍全局动作兜底
        AevisAccessibilityService.instance?.let { svc ->
            if (lockWithService(svc)) return true
        }
        return false
    }

    /** 直接用已连接的无障碍服务锁屏（API 28+）。*/
    fun lockWithService(svc: AevisAccessibilityService): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.P) return false
        return runCatching {
            svc.performGlobalAction(android.accessibilityservice.AccessibilityService
                .GLOBAL_ACTION_LOCK_SCREEN)
        }.getOrDefault(false)
    }
}
