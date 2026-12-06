import AppKit
import SwiftUI

@main
struct KernelApp: App {
    @NSApplicationDelegateAdaptor(RecorderAppDelegate.self) private var delegate

    var body: some Scene {
        Window("Kernel", id: "recorder") {
            RecorderView(model: delegate.model)
        }
        .defaultSize(width: 540, height: 410)
        .windowResizability(.contentMinSize)
    }
}

@MainActor
final class RecorderAppDelegate: NSObject, NSApplicationDelegate {
    let model = RecorderModel()

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard model.isBusy else { return .terminateNow }
        Task {
            await model.finishBeforeQuitting()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
