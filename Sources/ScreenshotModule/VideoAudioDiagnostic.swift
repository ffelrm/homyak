import Foundation
import CoreAudio
import os

public struct VideoAudioFormatDiagnostic: Equatable, Sendable {
    public let formatID: UInt32
    public let sampleRate: Double
    public let channels: UInt32
    public let bits: UInt32
    public let flags: UInt32
    init(_ description: AudioStreamBasicDescription) {
        formatID = description.mFormatID; sampleRate = description.mSampleRate
        channels = description.mChannelsPerFrame; bits = description.mBitsPerChannel; flags = description.mFormatFlags
    }
}

public struct VideoAudioDiagnostic: Equatable, Sendable {
    public let reason: String
    public let code: Int?
    public let format: VideoAudioFormatDiagnostic?

    func log(to logger: Logger) {
        logger.error("video_audio_disabled reason=\(reason, privacy: .public) code=\(code ?? 0)")
        if let format {
            logger.error("video_audio_format id=\(format.formatID) rate=\(format.sampleRate) channels=\(format.channels) bits=\(format.bits) flags=\(format.flags)")
        }
    }
}
