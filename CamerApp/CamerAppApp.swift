import SwiftUI

@main
struct CamerAppApp: App {
    init() {
        Diagnostics.installCrashHandler()
        // Start tracking foreground/background now, while the app is known to be in front.
        _ = ForegroundGate.shared
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .preferredColorScheme(.dark)
                .statusBarHidden()
        }
    }
}
