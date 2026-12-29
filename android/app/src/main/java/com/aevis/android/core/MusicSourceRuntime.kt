package com.aevis.android.core

import android.content.Context
import com.aevis.android.data.Api
import org.json.JSONObject

/**
 * 音源路由：UI 只按当前音源问这一层，不直接碰各家的接口。
 *
 * 未接入的音源（酷狗 / 汽水）绝不回落到网易云数据，而是明确抛出「尚未接入」，
 * 由界面如实提示，保证不拿别家的歌冒充。
 */
object MusicSourceRuntime {

    data class MineList(val id: String, val name: String, val cover: String, val count: Int)
    data class Account(val loggedIn: Boolean, val uid: String, val nickname: String, val avatar: String)

    fun account(ctx: Context, source: MusicSource): Account = when (source) {
        MusicSource.NETEASE -> Account(
            NeteaseAuth.loggedIn(ctx), NeteaseAuth.uid(ctx),
            NeteaseAuth.nickName(ctx).ifEmpty { "网易云用户" }, ""
        )
        MusicSource.QQ -> {
            val nick = QqMusicAuth.nickName(ctx)
            Account(
                QqMusicAuth.loggedIn(ctx), QqMusicAuth.uid(ctx),
                nick.ifEmpty { "QQ音乐用户" }, QqMusicAuth.avatar(ctx)
            )
        }
        else -> Account(false, "", "", "")
    }

    fun logout(ctx: Context, source: MusicSource) {
        when (source) {
            MusicSource.NETEASE -> NeteaseAuth.logout(ctx)
            MusicSource.QQ -> QqMusicAuth.logout(ctx)
            else -> Unit
        }
    }

    /** 刷新可拿到的昵称 / 头像，失败静默（不阻断歌单加载）。 */
    fun refreshProfile(ctx: Context, source: MusicSource): Account {
        if (source == MusicSource.QQ && QqMusicAuth.loggedIn(ctx)) {
            runCatching { QqMusicAuth.mineProfile(ctx) }.getOrNull()?.let { p ->
                val nick = p.nickname.ifEmpty { QqMusicAuth.nickName(ctx) }
                val av = p.avatar.ifEmpty { QqMusicAuth.avatar(ctx) }
                if (nick != QqMusicAuth.nickName(ctx) || av != QqMusicAuth.avatar(ctx)) {
                    QqMusicAuth.saveLogin(ctx, QqMusicAuth.cookie(ctx), p.uid.ifEmpty { QqMusicAuth.uid(ctx) }, nick, av)
                }
            }
        } else if (source == MusicSource.NETEASE && NeteaseAuth.loggedIn(ctx)) {
            runCatching { NeteaseAuth.ensureAccount(ctx) }
        }
        return account(ctx, source)
    }

    private fun unavailable(source: MusicSource): Nothing =
        throw IllegalStateException("「${source.title}」曲库尚未接入，暂不提供内容")

    fun search(ctx: Context, source: MusicSource, keyword: String): List<Api.Track> = when (source) {
        MusicSource.NETEASE -> Api.searchMusic(keyword)
        MusicSource.QQ -> QqMusicAuth.search(ctx, keyword)
        else -> unavailable(source)
    }

    fun hotSongs(ctx: Context, source: MusicSource): List<Api.Track> = when (source) {
        MusicSource.NETEASE -> Api.musicHotList()?.let { Api.parseTrackList(it) } ?: emptyList()
        MusicSource.QQ -> QqMusicAuth.recommendSongs(ctx, 20)
        else -> unavailable(source)
    }

    fun recommendPlaylists(ctx: Context, source: MusicSource): List<MineList> = when (source) {
        MusicSource.NETEASE -> Api.neteaseRecommendPlaylists(ctx).map { it.toMineList() }
        MusicSource.QQ -> QqMusicAuth.recommendPlaylists(ctx, 12).map {
            MineList(it.id, it.name, it.cover, it.count)
        }
        else -> unavailable(source)
    }

    fun recommendSongs(ctx: Context, source: MusicSource): List<Api.Track> = when (source) {
        MusicSource.NETEASE -> Api.neteaseNewSongs(ctx)
        MusicSource.QQ -> QqMusicAuth.recommendSongs(ctx, 12)
        else -> unavailable(source)
    }

    fun playlistTracks(ctx: Context, source: MusicSource, pid: String): List<Api.Track> = when (source) {
        MusicSource.NETEASE -> Api.neteasePlaylistTracks(ctx, pid)
        MusicSource.QQ -> QqMusicAuth.playlistTracks(ctx, pid)
        else -> unavailable(source)
    }

    /** 「我的歌单」：只打当前音源的上游，不做任何跨源冒充。 */
    fun minePlaylists(ctx: Context, source: MusicSource): List<MineList> = when (source) {
        MusicSource.NETEASE -> Api.neteasePlaylists(ctx).map { it.toMineList() }
        MusicSource.QQ -> QqMusicAuth.minePlaylists(ctx).map {
            MineList(it.id, it.name, it.cover, it.count)
        }
        else -> unavailable(source)
    }

    fun songUrl(ctx: Context, track: Api.Track): String? =
        if (track.source == MusicSource.QQ) QqMusicAuth.songUrl(ctx, track.id)
        else Api.musicUrl(track.id)

    fun lyric(ctx: Context, track: Api.Track): String =
        if (track.source == MusicSource.QQ) QqMusicAuth.lyric(ctx, track.id)
        else Api.musicLyric(track.id).first

    private fun JSONObject.toMineList(): MineList = MineList(
        id = optString("id"),
        name = optString("name"),
        cover = optString("coverImgUrl").ifEmpty { optString("picUrl") },
        count = optInt("trackCount")
    )
}
