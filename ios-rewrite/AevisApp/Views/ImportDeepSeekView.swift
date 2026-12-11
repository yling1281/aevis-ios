import SwiftUI

/// 导入 DeepSeek（主页「服务」宫格入口，2026-12-11 用户要求）。
///
/// ⚠️ 占位页：能 push、能返回，**不做假的导入流程**（不放输入框、不放「导入成功」）。
/// 真接入时走服务端导入接口，本页只负责收集参数。
struct ImportDeepSeekView: View {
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
        .navigationTitle("导入 DeepSeek")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .toolbar(.hidden, for: .tabBar)
        .hidesCapsuleDock()
    }
}
