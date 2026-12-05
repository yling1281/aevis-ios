package com.aevis.android.core

import android.app.admin.DeviceAdminReceiver
import android.content.Context
import android.content.Intent

/**
 * 设备管理器接收器（2026-12-05，1.1.118）。
 *
 * 只为了 `lockNow()` 存在。`res/xml/device_admin.xml` 里**只声明 `force-lock`**，
 * 所以用户激活时看到的权限就只有「锁屏」一条 —— 不碰密码、不碰擦除。
 *
 * 回调全部空实现：我们不需要知道设备管理器的状态变化，`PhoneLocker.adminActive()`
 * 每次现查就行。
 */
class AevisAdminReceiver : DeviceAdminReceiver() {
    override fun onEnabled(context: Context, intent: Intent) {}
    override fun onDisabled(context: Context, intent: Intent) {}
}
