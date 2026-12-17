# 群聊：需要后端补的接口清单（iOS 侧 2026-12）

> 客户端现状：**群聊已经能用了，但完全在本地**。
> `GroupStore`（群 + 成员 + 公告 + 头像）与 `ChatStore`（群的消息，拿群 id 当会话 key）
> 都只写这台手机的 Application Support 目录；`GroupChatService` 在本机让成员轮流回复。
>
> 也就是说：**换台手机登录同一个账号，群是空的**。要跨设备，需要下面这些接口。
> 客户端**没有**为此编造任何网络调用 —— `GroupSettingsView.swift` 末尾的
> `TODO(backend)` 段落标了每一处接入点。

## 0. 约定（沿用现有后端）

| 项 | 值 |
|---|---|
| 基址 | `https://aevis.cn/prod-api/aevis`（`AevisHosts.accountBase`） |
| 身份 | 请求头 `X-Account: <登录邮箱小写>`（跟 `/v1/sync/*`、`/v1/emoji/list` 一致；**不是** Bearer） |
| 响应 | `{"code":0,"data":{...}}`，非 0 即失败，`message` 给人看 |
| 时间 | 毫秒时间戳（与 `/v1/sync/messages` 的 `ts` 同口径） |
| 幂等 | 所有写接口接受 `client_id`（客户端 UUID），重复提交返回同一条 |

现有可直接复用的：`/v1/sync/messages`（推/拉）、`/v1/sync/conversations`、
`/v1/sync/read`、`/v1/sync/typing`。群聊只需把其中的 `peer` 从"联系人 UUID"
换成"群 UUID"，**不建议另开一套消息同步**。

## 1. 群 CRUD

### `POST /v1/group/create`
建群。客户端在 `GroupStore.create` 成功后调用；返回的 `group_id` 回填到
`ChatGroup`（本地 `id` 继续当主键，另存 `serverID`）。

```json
// 请求
{
  "client_id": "4B0E…-UUID",      // 幂等键，客户端生成
  "name": "季焚时、左见、load",     // 可空；空则服务端按成员名拼接
  "member_ids": ["p_1021", "p_1044", "p_1088"],  // 2~12 个
  "avatar_url": "",               // 可空，见 §2 头像
  "created_at": 1765670400000
}
// 响应
{ "code": 0, "data": { "group_id": "g_9f31", "name": "…", "member_count": 3 } }
```

### `GET /v1/group/list`
拉这个账号下所有群（用于登录后恢复 / 多端一致）。

```json
{ "code": 0, "data": { "rows": [ {
  "group_id": "g_9f31", "name": "…", "member_ids": ["p_1021"],
  "announcement": "…", "avatar_url": "", "member_count": 3,
  "created_at": 1765670400000, "updated_at": 1765671000000,
  "last_message": { "text": "…", "speaker": "左见", "ts": 1765671000000 },
  "unread": 0, "deleted": false
} ] } }
```

### `PATCH /v1/group/{group_id}`
改名 / 换头像 / 换成员 / 改公告都走它（只传要改的字段）。

```json
{ "name": "新群名", "member_ids": ["p_1021","p_1044"], "announcement": "…" }
```

### `DELETE /v1/group/{group_id}`
删群（软删，`deleted=true`）。**群里的消息保留**，否则另一台设备拉历史会突然少一段。

## 2. 群头像

- 客户端现在把头像压成 512×512 JPEG 存在本地（`GroupStore.setAvatar`）。
- 上云建议两步：`POST /v1/upload`（现有的通用上传，返回 `url`）→
  `PATCH /v1/group/{id}` 传 `avatar_url`。
- 列表接口必须回 `avatar_url`（iOS 用 `AsyncImage` 直接显示，不必再走本地文件）。

## 3. 成员管理

| 方法 | 路径 | 说明 |
|---|---|---|
| `POST` | `/v1/group/{id}/members` | `{"member_ids":[…],"client_id":"…"}`；服务端校验 **≤12**，超出返回 `code=4003, message="群最多 12 人"` |
| `DELETE` | `/v1/group/{id}/members` | `{"member_ids":[…]}`；删到只剩 1 人时服务端应拒绝（`4004`），客户端也拦（`ChatGroup.memberLimit` 只管上限） |

约束（两端必须一致，客户端已按这个口径校验）：

- 建群 / 改成员后 **2 ≤ 人数 ≤ 12**；
- `member_ids` 是**人设 id**（`Persona.id` 的云端映射），不是联系人 UUID；
  需要后端提供 `p_xxx` 与账号下人设的对应表（`GET /v1/persona/list` 已有）。

## 4. 群公告

| 方法 | 路径 | 说明 |
|---|---|---|
| `PUT` | `/v1/group/{id}/announcement` | `{"text":"…"}`；**≤300 字**，超出返回 `4005` 并在 `message` 里说清楚 |

- 公告属于群，不属于某个人；**所有成员可读**，写权限先按"群主/创建者"。
- 客户端已把公告拼进 `GroupChatService.systemPrompt`（"群公告（群里所有成员都遵守）"），
  所以后端只要保证拉下来的 `announcement` 是权威版本，模型那边自动就对齐了。

## 5. 消息同步（复用现有 `/v1/sync/*`）

| 方法 | 路径 | 群聊用法 |
|---|---|---|
| `POST` | `/v1/sync/messages` | `peer = "g_9f31"`，多带 `speaker_id` / `speaker_name`（群成员） |
| `GET` | `/v1/sync/messages?peer=g_9f31&since=<cursor>` | 增量拉 |
| `GET` | `/v1/sync/conversations` | 每行多回 `kind: "group"` + `member_count`，客户端据此画群行 |
| `POST` | `/v1/sync/read` | 群已读（先按"整群一个已读位"做，不做逐成员已读回执） |
| `POST` | `/v1/sync/typing` | 群输入中（可先不做） |

要求：

1. **消息 id 全局唯一**（`msg_id`），客户端已有去重索引（`ChatSyncService.seenIds`）。
2. 同一 `peer` 内按 `ts` 升序返回；`ts` 相同按 `msg_id` 排。
3. `speaker_id` 必填（AI 成员），用户自己发的用 `speaker_id=""`。
4. 群被删后，`GET /v1/sync/messages` 仍能拉到历史（软删）。

## 6. 实时（可选，第二阶段）

现在客户端是"用户发一句 → 本机让成员轮流回"。要做到**多端同时在线、别人发的也能推过来**，
需要一条长连接。最小可用方案：

- `GET /v1/group/{id}/events`（SSE）：`message` / `member_join` / `member_leave` /
  `announcement` / `renamed` / `group_deleted` 六种事件；
- 或复用现有的推送通道（Bark / APNs），事件体与 SSE 一致。

## 7. 客户端接入点（改后端时对着看）

| 客户端位置 | 要接的接口 |
|---|---|
| `Features/Chat/NewGroupView.swift` → `GroupStore.create` | `POST /v1/group/create` |
| `Features/Chat/GroupSettingsView.swift` → 群名 / 头像 / 公告 / 加成员 / 删群 | `PATCH`、`PUT …/announcement`、`POST …/members`、`DELETE /v1/group/{id}` |
| `Core/GroupStore.swift` 的 `load()` | `GET /v1/group/list`（登录后 / 回前台） |
| `Core/ChatStore.swift` 的 `pushToCloud` | `POST /v1/sync/messages`（`peer` 传群 id） |
| `Core/ChatSyncService.swift` | 已经写好，只需把群 id 当 `peer` |

## 8. 现在就能验收的部分（不依赖后端）

- 建群（2~12 人、群名可空 → 成员名拼接）；
- 群设置：群头像（相册 / 恢复默认）、群名、成员横排 + 加人、群公告（≤300）、
  已存消息条数、清空聊天记录、删除群聊（红色 + 二次确认）；
- 群聊里发消息 → 成员按顺序各回一句（本机 `GroupChatService`）；
- 群公告进提示词 —— 成员"看得到"。
