import SwiftUI

@main
struct EjectNyaApp: App {
    var body: some Scene {
        WindowGroup {
            ContentView()
        }
        .defaultSize(width: 920, height: 680)
        .windowResizability(.automatic)
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button("EjectNya について") {
                    NotificationCenter.default.post(name: .ejectNyaShowAbout, object: nil)
                }
            }
            CommandGroup(after: .appInfo) {
                Button("安全について…") {
                    NotificationCenter.default.post(name: .ejectNyaShowSafety, object: nil)
                }
                Button("利用条件…") {
                    NotificationCenter.default.post(name: .ejectNyaShowTerms, object: nil)
                }
            }
        }
    }
}
