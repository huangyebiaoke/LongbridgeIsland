import SwiftUI

@main
struct LongbridgeIslandApp: App {
    @StateObject private var model = AppModel()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(model)
                .preferredColorScheme(.dark)
                .task {
                    await model.bootstrap()
                }
                .onChange(of: scenePhase) { _, phase in
                    // 进后台启动静音保活，否则轮询被挂起、灵动岛停止刷新
                    model.handleScenePhase(phase)
                }
        }
    }
}
