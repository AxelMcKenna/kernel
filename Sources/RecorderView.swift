import AppKit
import SwiftUI

struct RecorderView: View {
    let model: RecorderModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            header
            display
            controls
            feedback
        }
        .padding(24)
        .frame(minWidth: 390, minHeight: 380, alignment: .topLeading)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var header: some View {
        HStack(spacing: 12) {
            Image(systemName: "waveform")
                .font(.system(size: 19, weight: .semibold))
                .frame(width: 40, height: 40)
                .background(.quaternary, in: .rect(cornerRadius: 11))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("Rekordbox")
                    .font(.headline)
                Text(model.sourceAvailable ? "Audio source available" : "Open Rekordbox to record")
                    .foregroundStyle(.secondary)
                    .font(.subheadline)
            }
            Spacer()
            Text("32-bit float WAV")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
    }

    private var display: some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack(alignment: .firstTextBaseline) {
                Text(duration)
                    .font(.system(size: 41, weight: .medium, design: .monospaced))
                    .contentTransition(reduceMotion ? .identity : .numericText())
                    .accessibilityLabel("Recorded duration")
                    .accessibilityValue(duration)
                Spacer(minLength: 12)
                Label(phaseLabel, systemImage: phaseIcon)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(model.phase == .recording ? .red : .secondary)
                    .lineLimit(1)
            }
            meter("Left", shortLabel: "L", level: model.status.left)
            meter("Right", shortLabel: "R", level: model.status.right)
        }
        .padding(18)
        .background(.quaternary.opacity(0.45), in: .rect(cornerRadius: 14))
    }

    private var controls: some View {
        HStack(spacing: 12) {
            if model.phase == .recording {
                Button(action: { model.stop() }) {
                    Label("Stop and Save", systemImage: "stop.fill")
                        .frame(minWidth: 108)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .keyboardShortcut("r", modifiers: .command)
            } else {
                Button(action: model.record) {
                    Label("Record", systemImage: "record.circle")
                        .frame(minWidth: 108)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .tint(.red)
                .disabled(!model.canRecord)
                .keyboardShortcut("r", modifiers: .command)
            }
            if model.phase == .starting || model.phase == .saving {
                ProgressView()
                    .controlSize(.small)
                    .accessibilityHidden(true)
            }
            Spacer()
            if let completion = model.completion {
                let files = completion.files + completion.partialFiles
                if !files.isEmpty {
                    Button("Reveal in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting(files)
                    }
                }
            }
        }
    }

    private var feedback: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let savedLabel {
                Label(savedLabel, systemImage: "checkmark.circle")
                    .font(.subheadline.weight(.medium))
                    .textSelection(.enabled)
            }
            if let message = feedbackMessage {
                Text(message)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if model.startupError != nil || (model.phase == .recording && !model.status.hasSignal) {
                Button("Open Privacy & Security Settings") {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension")!)
                }
                .controlSize(.small)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func meter(_ name: String, shortLabel: String, level: Float) -> some View {
        let db = 20 * log10(Double(level))
        let fraction = CGFloat(min(max((db + 60) / 60, 0), 1))
        return HStack(spacing: 8) {
            Text(shortLabel)
                .font(.system(.caption, design: .monospaced).weight(.semibold))
                .foregroundStyle(.secondary)
                .frame(width: 12)
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Capsule().fill(.quaternary)
                    Capsule()
                        .fill(level >= 1 ? Color.red : Color.accentColor)
                        .frame(width: geometry.size.width * fraction)
                }
            }
            .frame(height: 6)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(name) channel")
        .accessibilityValue(level == 0 ? "Silent" : "\(Int(db.rounded())) dBFS")
    }

    private var duration: String {
        let seconds = Int(model.status.seconds)
        return String(format: "%02d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60)
    }

    private var phaseLabel: String {
        switch model.phase {
        case .idle:
            if savedLabel != nil { return "Saved" }
            return model.sourceAvailable ? "Ready" : "Waiting"
        case .starting: return "Starting"
        case .recording: return "Recording"
        case .saving: return "Saving"
        }
    }

    private var phaseIcon: String {
        switch model.phase {
        case .idle: savedLabel == nil ? "circle" : "checkmark.circle.fill"
        case .starting: "circle.dotted"
        case .recording: "circle.fill"
        case .saving: "arrow.down.circle"
        }
    }

    private var savedLabel: String? {
        guard let files = model.completion?.files, let first = files.first else { return nil }
        return files.count == 1 ? first.lastPathComponent : "\(files.count) WAV files saved"
    }

    private var feedbackMessage: String? {
        switch model.phase {
        case .starting:
            return "Allow system audio recording if macOS asks for access."
        case .recording:
            if !model.status.hasSignal {
                return "Waiting for audio. Play a track in Rekordbox and check that both meters move."
            }
            return model.status.quiet ? "No recent signal. Check your Rekordbox output if music is playing." : nil
        case .saving:
            return "Finishing your recording."
        case .idle:
            if let error = model.startupError { return error }
            if let completion = model.completion {
                if !completion.partialFiles.isEmpty {
                    return ["Some audio remains in partial files. Use Reveal in Finder to locate them.",
                            completion.message].compactMap { $0 }.joined(separator: " ")
                }
                if !completion.files.isEmpty { return completion.message }
                if let message = completion.message { return "\(message) No audio was saved." }
                return "No audio was saved. Check the meters and macOS System Audio Recording permission before trying again."
            }
            return "Recordings are saved in Music › DJ Set Recordings."
        }
    }
}
