import SwiftUI

/// 邀请好友（主页「服务」宫格入口，2026-12-11 用户要求）。
///
/// ⚠️ 占位页：能 push、能返回，**不写假邀请码、不放假按钮**。
/// 邀请码的既有逻辑在 `GrowthView`（受 `invite` 开关约束），真接入时优先复用它，
/// 不要把邀请码逻辑复制第二份。
struct InviteView: View {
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
        .navigationTitle("邀请好友")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .toolbar(.hidden, for: .tabBar)
        .hidesCapsuleDock()
    }
}
