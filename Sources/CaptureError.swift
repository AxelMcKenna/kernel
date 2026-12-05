import Foundation

enum CaptureError: LocalizedError {
    case noAudioProcess
    case unsupportedFormat
    case formatChanged
    case bufferInterrupted
    case wavLimit
    case coreAudio(String, Int32)
    case file(String)

    var errorDescription: String? {
        switch self {
        case .noAudioProcess:
            "Play audio in Rekordbox, then try recording again."
        case .unsupportedFormat:
            "Rekordbox is using an audio format the recorder can’t read. Select a stereo output and try again."
        case .formatChanged:
            "Rekordbox’s audio format changed. Check your Bluetooth connection before starting a new recording."
        case .bufferInterrupted:
            "Audio capture was interrupted. Check the audio output and available disk space before recording again."
        case .wavLimit:
            "This recording reached the WAV file size limit. Start a new recording to continue."
        case let .coreAudio(step, status):
            "\(step) failed (\(status)). Check System Audio Recording access in System Settings, then try again."
        case let .file(message):
            message
        }
    }
}
