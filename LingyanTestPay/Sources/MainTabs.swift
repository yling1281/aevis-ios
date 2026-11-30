import SwiftUI

struct MainTabs: View {
    var body: some View {
        TabView {
            ScanPayView()
                .tabItem { Label("扫一扫", systemImage: "camera.viewfinder") }
            VirtualPayView()
                .tabItem { Label("虚拟支付", systemImage: "banknote") }
            AggQRView()
                .tabItem { Label("聚合码", systemImage: "qrcode") }
            OrdersView()
                .tabItem { Label("账号数据", systemImage: "chart.bar.fill") }
            SettingsView()
                .tabItem { Label("我的", systemImage: "person.circle") }
        }
    }
}
