import SwiftUI

/// 表情包（主页「服务」宫格入口，2026-12-11 用户要求：主页服务里加东西）。
///
/// ⚠️ 本轮只是**占位页**：真的能 push 进来、能返回，但里面**不写假数据、不放假按钮**。
/// 用户明确要求「没有的功能不要做成能点的样子」，所以这里只有一行状态说明。
/// 接真数据时把 `body` 换成列表即可，入口位置与开关（`stickers`）不用动。
struct EmojiPackView: View {
    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "info.circle")
                .font(.system(size: 30, weight: .regular))
                .foregroundStyle(AE.textSecondary)
            Text("正在接入，稍后开放")
                .font(.system(size: 14))
                .foregroundStyle(AE.textSecondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.clear)
        .navigationTitle("表情包")
        .navigationBarTitleDisplayMode(.inline)
        // 主页那层把导航栏藏了，push 进来要显式要回来（否则没有返回键）
        .toolbar(.visible, for: .navigationBar)
        .toolbar(.hidden, for: .tabBar)
        .hidesCapsuleDock()
    }
}
