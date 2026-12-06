import AppKit
import Foundation
import Observation

@MainActor
@Observable
final class RecorderModel {
    enum Phase {
        case idle, starting, recording, saving
    }

    private static let bundleIdentifier = "com.pioneerdj.rekordboxdj"
    let folder = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
        .appendingPathComponent("Music/DJ Set Recordings", isDirectory: true)

    private(set) var phase = Phase.idle
    private(set) var sourceAvailable = false
    private(set) var status = CaptureSession.Status()
    private(set) var completion: CaptureSession.Completion?
    private(set) var startupError: String?

    private var source: NSRunningApplication?
    private var session: CaptureSession?
    private var transition: Task<Void, Never>?
    private var monitor: Task<Void, Never>?

    init() {
        updateSource()
        monitor = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refresh()
                let active = self?.phase == .recording
                try? await Task.sleep(for: .milliseconds(active ? 100 : 400))
            }
        }
    }

    var canRecord: Bool { phase == .idle && sourceAvailable }
    var isBusy: Bool { phase != .idle }

    func record() {
        guard canRecord, let source, !source.isTerminated else { return }
        phase = .starting
        completion = nil
        startupError = nil
        status = CaptureSession.Status()

        transition = Task {
            defer { transition = nil }
            do {
                session = try await CaptureSession.start(pid: source.processIdentifier, folder: folder)
                phase = .recording
            } catch {
                startupError = error.localizedDescription
                phase = .idle
            }
        }
    }

    func stop(message: String? = nil) {
        guard phase == .recording, let session else { return }
        phase = .saving
        transition = Task {
            defer { transition = nil }
            completed(await session.stop(message: message))
        }
    }

    func finishBeforeQuitting() async {
        await transition?.value
        stop()
        await transition?.value
    }

    private func refresh() async {
        if phase == .idle {
            updateSource()
            return
        }
        guard phase == .recording, let session else { return }
        if source?.isTerminated != false {
            stop(message: "Rekordbox closed during the recording.")
            return
        }

        let snapshot = await session.poll()
        guard phase == .recording, self.session === session else { return }
        status = snapshot
        if let completion = snapshot.completion {
            completed(completion)
        }
    }

    private func completed(_ result: CaptureSession.Completion) {
        completion = result
        status = CaptureSession.Status(seconds: result.seconds)
        session = nil
        phase = .idle
        updateSource()
    }

    private func updateSource() {
        source = NSRunningApplication.runningApplications(withBundleIdentifier: Self.bundleIdentifier)
            .first { !$0.isTerminated }
        sourceAvailable = source != nil
    }
}
