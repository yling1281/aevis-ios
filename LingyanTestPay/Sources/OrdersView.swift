import SwiftUI

/// 账号数据：订单列表（本账号相关订单 + 状态）。
struct OrdersView: View {
    @ObservedObject private var cfg = Config.shared
    @State private var items: [[String: Any]] = []
    @State private var msg = ""
    @State private var busy = false

    var body: some View {
        NavigationStack {
            Group {
                if items.isEmpty && !busy {
                    VStack(spacing: 12) {
                        Image(systemName: "tray").font(.system(size: 44)).foregroundStyle(.secondary)
                        Text(msg.isEmpty ? "暂无订单数据" : msg).font(.footnote).foregroundStyle(.secondary)
                        Button("重新加载") { Task { await load() } }
                    }
                } else {
                    List {
                        ForEach(items.indices, id: \.self) { i in
                            let it = items[i]
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Text(it["order_no"] as? String ?? "—")
                                        .font(.system(.body, design: .monospaced))
                                    Spacer()
                                    StatusBadge(status: it["status"] as? String ?? "")
                                }
                                Text(it["plan_name"] as? String ?? it["plan"] as? String ?? "")
                                    .font(.caption).foregroundStyle(.secondary)
                                if let code = it["verify_code"] as? String, !code.isEmpty {
                                    Text("激活码：\(code)").font(.caption).foregroundStyle(.green)
                                }
                            }
                            .padding(.vertical, 4)
                        }
                    }
                }
            }
            .navigationTitle("账号数据")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button { Task { await load() } } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                }
            }
            .task { await load() }
            .overlay {
                if busy { ProgressView() }
            }
        }
    }

    private func load() async {
        busy = true
        do {
            items = try await API.shared.orders(cfg.token)
            msg = ""
        } catch {
            msg = error.localizedDescription
            items = []
        }
        busy = false
    }
}

struct StatusBadge: View {
    let status: String
    var body: some View {
        let (text, color): (String, Color) = {
            switch status {
            case "done": return ("已发码", .green)
            case "paid": return ("已付款", .blue)
            case "pending": return ("待付款", .orange)
            case "canceled": return ("已取消", .gray)
            default: return (status.isEmpty ? "—" : status, .secondary)
            }
        }()
        Text(text).font(.caption2.weight(.semibold))
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(color.opacity(0.15), in: Capsule())
            .foregroundStyle(color)
    }
}
