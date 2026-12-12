import SwiftUI
import JardasCore

@main
struct JardascastApp: App {
    init() {
        Crypto.install()
        RelayServer.shared.tvApkPath = Bundle.main.path(forResource: "jardascast-tv", ofType: "apk")
        AdBlockManager.shared.start()
        let nav = UINavigationBarAppearance()
        nav.configureWithOpaqueBackground()
        nav.backgroundColor = UIColor(Theme.bg)
        nav.titleTextAttributes = [.foregroundColor: UIColor(Theme.text)]
        nav.largeTitleTextAttributes = [.foregroundColor: UIColor(Theme.text)]
        UINavigationBar.appearance().standardAppearance = nav
        UINavigationBar.appearance().scrollEdgeAppearance = nav
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .preferredColorScheme(.dark)
                .tint(Theme.accent)
                .onOpenURL { u in
                    // jardascast://open?url=… (from the share sheet or a shortcut)
                    if let c = URLComponents(url: u, resolvingAgainstBaseURL: false),
                       let target = c.queryItems?.first(where: { $0.name == "url" })?.value { AppModel.shared.newTab(target) }
                    else if u.scheme == "http" || u.scheme == "https" { AppModel.shared.newTab(u.absoluteString) }
                }
        }
    }
}
