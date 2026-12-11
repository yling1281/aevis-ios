import SwiftUI

/// 宣传活动（主页「服务」宫格入口，2026-12-11 用户要求）。
///
/// ⚠️ 占位页：能 push、能返回，**不写假活动**。
/// 活动数据既有接口在 `GrowthAPI`（`/v1/growth/activities`），真接入时读它，别写死一条活动。
struct PromotionView: View {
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
        .navigationTitle("宣传活动")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .toolbar(.hidden, for: .tabBar)
        .hidesCapsuleDock()
    }
}
