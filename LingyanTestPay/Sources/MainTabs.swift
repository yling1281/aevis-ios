import SwiftUI

struct MainTabs: View {
    @ObservedObject private var cfg = Config.shared

    var body: some View {
        TabView {
            VirtualPayView()
                .tabItem { Label("虚拟支付", systemImage: "banknote") }
            AggQRView()
                .tabItem { Label("聚合码", systemImage: "qrcode") }
            ScanLoginView()
                .tabItem { Label("扫码登录", systemImage: "qrcode.viewfinder") }
            OrdersView()
                .tabItem { Label("账号数据", systemImage: "chart.bar.fill") }
            SettingsView()
                .tabItem { Label("我的", systemImage: "person.circle") }
        }
    }
}
