import Foundation

/// 人设的**唯一入口**（2026-12-10 2.70）。
///
/// 2.70 起人设彻底本地化：创建、编辑、删除、读取全部走这里，
/// 不再有云端人设广场接口。底层复用 `LocalStore.savePersonas/loadPersonas`
/// （`Documents/aevis-personas.json`），保证升级用户已有的本地缓存直接可用。
///
/// 通知只保留一种：`.personaStoreChanged`。任何写盘之后发一次，
/// 聊天列表、聊天页标题、角色设置都订阅它刷新 —— **不要**再发第二套旧通知。
enum PersonaStore {
    /// 人设数据变化通知（增 / 删 / 改 / 迁移）。
    static let changed = Notification.Name("aevisPersonaUpdated")

    // MARK: - 读

    static func all() -> [Persona] {
        LocalStore.loadPersonas()
    }

    static func get(id: String) -> Persona? {
        all().first { $0.id == id }
    }

    /// 新角色的 id：`local-<8位>`，和云端 id 不冲突。
    static func newID() -> String {
        "local-" + UUID().uuidString.prefix(8)
    }

    // MARK: - 写

    /// 追加一个角色并落盘，返回写入后的对象（便于调用方拿 id 跳转）。
    @discardableResult
    static func add(_ persona: Persona) -> Persona {
        var list = all()
        if let i = list.firstIndex(where: { $0.id == persona.id }) {
            list[i] = persona
        } else {
            list.append(persona)
        }
        persist(list)
        return persona
    }

    /// 有则改，无则加。
    static func upsert(_ persona: Persona) {
        var list = all()
        if let i = list.firstIndex(where: { $0.id == persona.id }) {
            list[i] = persona
        } else {
            list.append(persona)
        }
        persist(list)
    }

    /// 按 id 原地修改；找不到返回 nil（不改、不通知）。
    @discardableResult
    static func update(id: String, _ mutate: (inout Persona) -> Void) -> Persona? {
        var list = all()
        guard let i = list.firstIndex(where: { $0.id == id }) else { return nil }
        mutate(&list[i])
        let out = list[i]
        persist(list)
        return out
    }

    static func remove(id: String) {
        var list = all()
        let before = list.count
        list.removeAll { $0.id == id }
        guard list.count != before else { return }
        persist(list)
    }

    // MARK: - 迁移（2.70 一次性）

    /// 把旧版「名字 / 头像 UserDefaults 覆盖」合并进 Persona，然后清掉旧 key。
    ///
    /// 旧版做法是 `aevisPersonaName_<id>` / `aevisPersonaAvatar_<id>` 两个键覆盖显示，
    /// 2.70 直接改 Persona 本体。这里在启动时跑一次：能合进去的合，合不进去的丢掉，
    /// 避免同一份改名在界面上「一会儿有一会儿没有」。
    static func migrateLegacyOverridesIfNeeded() {
        let d = UserDefaults.standard
        let namePrefix = "aevisPersonaName_"
        let avatarPrefix = "aevisPersonaAvatar_"
        let snapshot = d.dictionaryRepresentation()

        var didChange = false
        for (key, value) in snapshot {
            let isName = key.hasPrefix(namePrefix)
            let isAvatar = key.hasPrefix(avatarPrefix)
            guard isName || isAvatar else { continue }
            let id = String(key.dropFirst((isName ? namePrefix : avatarPrefix).count))
            defer { d.removeObject(forKey: key); didChange = true }
            guard !id.isEmpty, let s = value as? String,
                  !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            // 角色不在本地库里就不硬造 —— 旧覆盖是附属信息，不能凭空多出一个人。
            _ = update(id: id) { p in
                if isName { p.name = s } else { p.avatar = s }
            }
        }
        _ = didChange
    }

    // MARK: - 私有

    private static func persist(_ list: [Persona]) {
        LocalStore.savePersonas(list)
        NotificationCenter.default.post(name: changed, object: nil)
    }
}
