package com.aevis.android.core

import com.aevis.android.data.Api

/**
 * 「我的角色」这一层的**唯一入口**（2026-11-16 建，2026-12-10 彻底本地化）。
 *
 * 1.1.120 用户原话：「安卓一起改成本地人设」—— 跟 iOS 同一批口径：
 *   · 人设**只在本机**：创建、编辑、头像、说话风格全部写 [LocalPersonaStore]；
 *   · **自家角色不再走云端**：云端"我发布的"列表、投稿两个接口已删除，
 *     带网络的 `merged` / 云端恢复入口也一并删了 —— 以前进列表页就等网络，飞行模式下白屏；
 *   · **广场保留**：`/v1/psquare/list` + 下载计数只是公开资源目录，点「导入」写进本地库，
 *     导入后就是普通本地角色，能编辑、能删、能聊天。
 *
 * 所以「我的角色」这一层只剩**纯本地读**：毫秒级、断网可用、绝不发请求。
 */
object PersonaLib {

    /**
     * 列表页 / 群成员 / 聊天页选人**一律用这个**：
     * 本地库（[LocalPersonaStore]）里有什么就显示什么，一个网络请求都不发。
     */
    fun localList(): List<Api.Persona> = LocalPersonaStore.all().map { toPersona(it) }

    /**
     * 本地一条 → 界面用的 [Api.Persona]。
     *
     * 字段映射是刻意的：
     *   · `tagline` 装 `persona` —— 整个 UI（列表副标题、详情页「性格」）都读 `tagline`，
     *     这样不用给 `Persona` 加字段，也不用改任何一处现有界面；
     *   · `official = false` / `adopt = 0` / `relation = ""` —— 本地这份没有官方标记、
     *     没有广场下载计数、没有服务端关系，**宁可空着也不编一个假的**。
     */
    fun toPersona(item: LocalPersonaStore.Item): Api.Persona = Api.Persona(
        id = item.id,
        name = item.name,
        tagline = item.persona,
        avatar = item.avatar,
        adopt = 0,
        official = false,
        relation = ""
    )

    /** 本地这份（没有创建过返回 null）。*/
    fun localOf(id: String): LocalPersonaStore.Item? = LocalPersonaStore.find(id)

    /**
     * 聊天系统提示词用的「人设」。
     *
     * 优先级：本地 persona → 本地 style → [fallbackTagline]。
     * 为什么带上 style：只写了说话风格、没写性格的角色很常见
     * （用户建角色时就是想「它说话这样」），这种时候至少得把风格喂给模型，
     * 不然它就是个没有特征的通用助手。
     */
    fun personaText(id: String, fallbackTagline: String): String {
        val it = LocalPersonaStore.find(id) ?: return fallbackTagline
        if (it.persona.isNotBlank()) return it.persona
        if (it.style.isNotBlank()) return it.style
        return fallbackTagline
    }

    /** 说话风格（本地才有，服务端没有这个字段）。没有返回空串。*/
    fun styleText(id: String): String =
        LocalPersonaStore.find(id)?.style?.trim().orEmpty()
}
