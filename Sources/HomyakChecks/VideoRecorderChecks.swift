import Foundation
import AVFoundation
import ScreenCaptureKit
import AppKit
import ScreenshotModule

@MainActor func videoRecorderChecks() throws {
    try recorderAwait {
        let request = VideoCaptureRequest(displayID: 1, sourceRect: CGRect(x: 0, y: 0, width: 1280, height: 720), width: 1280, height: 720, excludedBundleIDs: ["local.pult", "local.pult.brath"])
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mp4")
        let source = RecorderFakeSource(), writer = RecorderFakeWriter()
        let recorder = VideoRecorder(source: source, writer: writer, now: { source.hostTime })
        try await recorder.start(request, temporaryURL: tmp)
        expectEqual(source.startedWith, request)
        try source.feedVideo(seconds: 2, fps: 30)
        let duration = try await recorder.stop()
        check(abs(duration - 2) < 0.05)
        check(writer.audioGaps.isEmpty)
        check(abs(writer.audioCoverage - duration) < 0.05)
        check(writer.audioSamples.allSatisfy { $0 == 0 })
        expectEqual(source.enableMicrophoneCalls, 0)
        check(writer.finished)

        let source2 = RecorderFakeSource(), writer2 = RecorderFakeWriter()
        let second = VideoRecorder(source: source2, writer: writer2, now: { source2.hostTime })
        var levelsWhileOff: [Float] = [], levelsWhileOn: [Float] = []
        var isOn = true
        second.onLevel = { level in
            check(Thread.isMainThread)
            if isOn { levelsWhileOn.append(level) } else { levelsWhileOff.append(level) }
        }
        try await second.start(request, temporaryURL: tmp)
        try await second.setMicrophone(true)
        try await second.setMicrophone(false)
        try await second.setMicrophone(true)
        expectEqual(source2.enableMicrophoneCalls, 1)
        try source2.frame(time: 0)
        try source2.feedAudio(amplitude: 0.5, start: 0, seconds: 0.2)
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue.main.async { continuation.resume() }
        }
        try await second.setMicrophone(false)
        isOn = false
        try source2.feedAudio(amplitude: 0.5, start: 0.2, seconds: 0.2)
        try source2.frame(time: 0.4)
        _ = try await second.stop()
        await Task.yield()
        check(writer2.audioSamples(after: 0.2).allSatisfy { $0 == 0 })
        check(writer2.audioGaps.isEmpty)
        expectEqual(levelsWhileOff.count, 0)
        let expected = (0..<960).map { Float(0.5 * sin(2 * Double.pi * 1000 * Double($0) / 48000)) }.withUnsafeBufferPointer { VoiceAuraLevel.level(samples: $0) }
        check(!levelsWhileOn.isEmpty)
        check(levelsWhileOn.allSatisfy { abs($0 - expected) < 0.05 })
        check(levelsWhileOn.count <= 12)
        check(writer2.audioFormats.allSatisfy { $0.sampleRate == 48000 && $0.channelCount == 1 && $0.commonFormat == .pcmFormatFloat32 })

        let source3 = RecorderFakeSource(), writer3 = RecorderFakeWriter()
        let third = VideoRecorder(source: source3, writer: writer3, now: { source3.hostTime })
        try await third.start(request, temporaryURL: tmp)
        try source3.frame(time: 0, status: .complete)
        try source3.frame(time: 0.1, status: .idle)
        try source3.frame(time: 0.2, status: .complete)
        expectEqual(writer3.videoCount, 2)
        try source3.frame(time: 0.3, status: nil)
        try source3.frame(time: 0.3, status: .complete)
        try source3.frame(time: 0.1, status: .complete)
        expectEqual(writer3.videoCount, 3)
        _ = try await third.stop()

        let source4 = RecorderFakeSource(), writer4 = RecorderFakeWriter()
        let fourth = VideoRecorder(source: source4, writer: writer4, now: { source4.hostTime })
        try await fourth.start(request, temporaryURL: tmp)
        try await fourth.setMicrophone(true)
        try source4.feedAudio(amplitude: 0.5, start: 0, seconds: 0.5)
        try source4.feedVideo(seconds: 1, fps: 30, start: 1)
        _ = try await fourth.stop()
        check(try require(writer4.audio.first).time >= require(writer4.video.first).presentationTimeStamp.seconds)

        let emptyWriter = RecorderFakeWriter()
        let empty = VideoRecorder(source: RecorderFakeSource(), writer: emptyWriter, now: { .zero })
        try await empty.start(request, temporaryURL: tmp)
        do { _ = try await empty.stop(); check(false) }
        catch { expectEqual(error as? VideoRecorderError, .empty) }
        check(emptyWriter.cancelled)

        let failedStartWriter = RecorderFakeWriter()
        failedStartWriter.rejectStart = true
        let failedStart = VideoRecorder(source: RecorderFakeSource(), writer: failedStartWriter, now: { .zero })
        do { try await failedStart.start(request, temporaryURL: tmp); check(false) }
        catch { expectEqual(error as? VideoRecorderError, .writerFailed) }
        check(failedStartWriter.cancelled)

        let failingSource = RecorderFakeSource(), failingWriter = RecorderFakeWriter()
        let failing = VideoRecorder(source: failingSource, writer: failingWriter, now: { failingSource.hostTime })
        failingWriter.rejectVideo = true
        try await failing.start(request, temporaryURL: tmp)
        try failingSource.frame(time: 0)
        do { _ = try await failing.stop(); check(false) }
        catch { expectEqual(error as? VideoRecorderError, .writerFailed) }
        check(failingWriter.cancelled)

        let interruptedSource = RecorderFakeSource(), interruptedWriter = RecorderFakeWriter()
        let interrupted = VideoRecorder(source: interruptedSource, writer: interruptedWriter, now: { interruptedSource.hostTime })
        var interruptionReported = false
        interrupted.onFailure = { error in
            check(Thread.isMainThread)
            expectEqual(error as? VideoRecorderError, .empty)
            interruptionReported = true
        }
        try await interrupted.start(request, temporaryURL: tmp)
        try interruptedSource.feedVideo(seconds: 0.2, fps: 30)
        interruptedSource.failed?(VideoRecorderError.empty)
        let savedDuration = try await interrupted.stop()
        check(abs(savedDuration - 0.2) < 0.001)
        check(interruptedWriter.finished && !interruptedWriter.cancelled)
        await Task.yield()
        check(interruptionReported)

        let drainingSource = RecorderFakeSource(), drainingWriter = RecorderFakeWriter()
        var drainingClock = CMTime.zero
        let draining = VideoRecorder(source: drainingSource, writer: drainingWriter, now: { drainingClock })
        try await draining.start(request, temporaryURL: tmp)
        try await draining.setMicrophone(true)
        try drainingSource.frame(time: 0)
        drainingSource.onStop = {
            try drainingSource.feedAudio(amplitude: 0.5, start: 0, seconds: 0.02)
            try drainingSource.frame(time: 0.005)
            try drainingSource.frame(time: 0.01)
            try drainingSource.frame(time: 0.02)
            try drainingSource.feedAudio(amplitude: 0.8, start: 0.02, seconds: 0.02)
        }
        drainingClock = CMTime(seconds: 0.01, preferredTimescale: 48000)
        let drainedDuration = try await draining.stop()
        check(abs(drainedDuration - 0.01) < 0.000001, "stop time is the upper session boundary")
        expectEqual(drainingWriter.videoCount, 3)
        expectEqual(drainingWriter.audioSamples.count, 480)
        check(abs(try require(drainingWriter.endTime).seconds - 0.01) < 0.000001)
        check(drainingWriter.audioSamples.contains { abs($0) > 0.1 })
        drainingSource.onStop = nil

        let gatedSource = RecorderGatedSource(), gatedWriter = RecorderFakeWriter()
        let gated = VideoRecorder(source: gatedSource, writer: gatedWriter, now: { .zero })
        let starting = Task { try await gated.start(request, temporaryURL: tmp) }
        await gatedSource.waitUntilStarting()
        let stopping = Task { try await gated.stop() }
        var stoppingEntered = false
        for _ in 0..<1000 {
            do { try await gated.setMicrophone(false) }
            catch { stoppingEntered = true; break }
        }
        check(stoppingEntered)
        await gatedSource.releaseStart()
        try await starting.value
        do { _ = try await stopping.value; check(false) }
        catch { expectEqual(error as? VideoRecorderError, .empty) }
        let sourceStopped = await gatedSource.isStopped
        check(sourceStopped)

        for hasEarlierFrame in [false, true] {
            let cutoffSource = RecorderGatedSource(), cutoffWriter = RecorderFakeWriter()
            var hostTime = CMTime(seconds: 100, preferredTimescale: 48000)
            let cutoff = VideoRecorder(source: cutoffSource, writer: cutoffWriter, now: { hostTime })
            let starting = Task { try await cutoff.start(request, temporaryURL: tmp) }
            await cutoffSource.waitUntilStarting()
            if hasEarlierFrame { try await cutoffSource.frame(time: 100) }
            let commandTime = CMTime(seconds: 100.1, preferredTimescale: 48000)
            cutoff.limitCapture(at: commandTime)
            hostTime = CMTime(seconds: 110, preferredTimescale: 48000)
            try await cutoffSource.frame(time: 105)
            await cutoffSource.releaseStart()
            try await starting.value
            do {
                let duration = try await cutoff.stop(at: commandTime)
                check(hasEarlierFrame)
                check(abs(duration - 0.1) < 0.000001)
                check(abs(try require(cutoffWriter.endTime).seconds - commandTime.seconds) < 0.000001)
            } catch {
                check(!hasEarlierFrame)
                expectEqual(error as? VideoRecorderError, .empty)
                check(cutoffWriter.cancelled)
            }
            expectEqual(cutoffWriter.videoCount, hasEarlierFrame ? 1 : 0)
        }

        let deniedSource = RecorderFakeSource(), deniedWriter = RecorderFakeWriter()
        var deniedDiagnostics: [VideoAudioDiagnostic] = []
        let denied = VideoRecorder(source: deniedSource, writer: deniedWriter, now: { deniedSource.hostTime }, diagnostics: { deniedDiagnostics.append($0) })
        deniedSource.microphoneError = VideoRecorderError.empty
        try await denied.start(request, temporaryURL: tmp)
        do { try await denied.setMicrophone(true); check(false) }
        catch { expectEqual(error as? VideoRecorderError, .empty) }
        try deniedSource.feedVideo(seconds: 0.2, fps: 30)
        _ = try await denied.stop()
        check(deniedWriter.audioSamples.allSatisfy { $0 == 0 })
        check(abs(deniedWriter.audioCoverage - 0.2) < 0.001)
        expectEqual(deniedDiagnostics.map(\.reason), ["microphone"])
        expectEqual(deniedDiagnostics.first?.code, (VideoRecorderError.empty as NSError).code)

        for (microphone, stopTime) in [(true, 105.0), (false, 105.0), (true, 104.0)] {
            let staticSource = RecorderFakeSource(), staticWriter = RecorderFakeWriter()
            var clock = CMTime(seconds: 100, preferredTimescale: 48000)
            let still = VideoRecorder(source: staticSource, writer: staticWriter, now: { clock })
            try await still.start(request, temporaryURL: tmp)
            if microphone { try await still.setMicrophone(true) }
            try staticSource.frame(time: 100)
            for time in 101...104 { try staticSource.frame(time: Double(time), status: .idle) }
            clock = CMTime(seconds: stopTime, preferredTimescale: 48000)
            if microphone { try staticSource.feedAudio(amplitude: 0.5, start: 100, seconds: stopTime - 100) }
            staticSource.onStop = { clock = CMTime(seconds: 110, preferredTimescale: 48000) }
            let staticDuration = try await still.stop()
            check(abs(staticDuration - (stopTime - 100)) < 0.0001)
            expectEqual(staticWriter.videoCount, 1)
            check(abs(try require(staticWriter.endTime).seconds - stopTime) < 0.0001)
            check(abs(staticWriter.audioCoverage - (stopTime - 100)) < 0.0001)
            check(staticWriter.audioGaps.isEmpty)
            expectEqual(staticWriter.audioSamples.count, Int((stopTime - 100) * 48000))
            if microphone {
                check(staticWriter.audioSamples(after: stopTime - 0.02).contains { abs($0) > 0.1 })
            } else {
                check(staticWriter.audioSamples.allSatisfy { $0 == 0 })
            }
            staticSource.onStop = nil
        }

        for channels in [1, 2, 3, 4] {
            for planar in [false, true] {
                for (bits, floating) in [(16, false), (24, false), (32, false), (32, true)] {
                    for rate in [44100.0, 48000.0] {
                        let pcmSource = RecorderFakeSource(), pcmWriter = RecorderFakeWriter()
                        var pcmClock = CMTime.zero
                        let pcmRecorder = VideoRecorder(source: pcmSource, writer: pcmWriter, now: { pcmClock })
                        try await pcmRecorder.start(request, temporaryURL: tmp)
                        try await pcmRecorder.setMicrophone(true)
                        try pcmSource.frame(time: 0)
                        pcmClock = CMTime(seconds: 0.1, preferredTimescale: 48000)
                        pcmSource.audio?(try recorderPCM(channels: channels, bits: bits, planar: planar, rate: rate, floating: floating))
                        try await pcmRecorder.setMicrophone(true)
                        check(pcmWriter.audioSamples.contains { abs($0 - Float(0.5 / Double(channels))) < 0.015 }, "PCM downmix \(channels) \(bits) \(planar) \(rate)")
                        check(pcmWriter.audioFormats.allSatisfy { $0.channelCount == 1 && $0.sampleRate == 48000 })
                        _ = try await pcmRecorder.stop()
                    }
                }
            }
        }

        for (formatID, bits, channels): (AudioFormatID, UInt32, UInt32) in [(kAudioFormatMPEG4AAC, 0, 1), (kAudioFormatLinearPCM, 24, 1), (kAudioFormatLinearPCM, 16, 3), (kAudioFormatLinearPCM, 16, 1)] {
            let unsupportedSource = RecorderFakeSource(), unsupportedWriter = RecorderFakeWriter()
            var clock = CMTime.zero
            var diagnostics: [VideoAudioDiagnostic] = []
            let unsupported = VideoRecorder(source: unsupportedSource, writer: unsupportedWriter, now: { clock }, diagnostics: { diagnostics.append($0) })
            var audioFailed = false
            var audioDisabledEvents = 0
            unsupported.onFailure = { _ in audioFailed = true }
            unsupported.onAudioDisabled = {
                check(Thread.isMainThread)
                audioDisabledEvents += 1
            }
            try await unsupported.start(request, temporaryURL: tmp)
            try await unsupported.setMicrophone(true)
            try unsupportedSource.frame(time: 0)
            clock = CMTime(seconds: 0.02, preferredTimescale: 48000)
            unsupportedSource.audio?(try recorderUnsupportedAudio(time: 0, formatID: formatID, bits: bits, channels: channels))
            do { try await unsupported.setMicrophone(true); check(false, "disabled audio cannot be re-enabled") }
            catch { expectEqual(error as? VideoRecorderError, .audioDisabled) }
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                DispatchQueue.main.async { continuation.resume() }
            }
            expectEqual(audioDisabledEvents, 1)
            try unsupportedSource.feedAudio(amplitude: 0.5, start: 0.02, seconds: 0.02)
            clock = CMTime(seconds: 0.2, preferredTimescale: 48000)
            try unsupportedSource.frame(time: 0.2)
            let duration = try await unsupported.stop()
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                DispatchQueue.main.async { continuation.resume() }
            }
            check(abs(duration - 0.2) < 0.000001)
            check(unsupportedWriter.finished && !unsupportedWriter.cancelled && !audioFailed)
            expectEqual(diagnostics.map(\.reason), ["format"])
            expectEqual(diagnostics.first?.format?.formatID, formatID)
            expectEqual(diagnostics.first?.format?.channels, channels)
            expectEqual(diagnostics.first?.format?.bits, bits)
            check(diagnostics.first?.format?.sampleRate == 48000)
            check(diagnostics.first?.code != nil)
            expectEqual(unsupportedWriter.videoCount, 2)
            expectEqual(unsupportedWriter.audioSamples.count, 9600)
            check(unsupportedWriter.audioSamples.allSatisfy { $0 == 0 })
            expectEqual(audioDisabledEvents, 1)
        }

        let converterSource = RecorderFakeSource(), converterWriter = RecorderFakeWriter()
        var converterDiagnostics: [VideoAudioDiagnostic] = []
        let converterFailure = VideoRecorder(source: converterSource, writer: converterWriter, now: { converterSource.hostTime },
                                             diagnostics: { converterDiagnostics.append($0) }, makeAudioConverter: { _, _ in nil })
        try await converterFailure.start(request, temporaryURL: tmp)
        try await converterFailure.setMicrophone(true)
        try converterSource.frame(time: 0)
        try converterSource.feedAudio(amplitude: 0.5, start: 0, seconds: 0.02)
        try converterSource.frame(time: 0.2)
        _ = try await converterFailure.stop()
        expectEqual(converterDiagnostics.map(\.reason), ["converter"])
        expectEqual(converterDiagnostics.first?.code, (VideoRecorderError.writerFailed as NSError).code)
        check(converterWriter.finished)
        check(converterWriter.audioSamples.allSatisfy { $0 == 0 })

        let lateAudioSource = RecorderFakeSource(), lateAudioWriter = RecorderFakeWriter()
        let lateAudio = VideoRecorder(source: lateAudioSource, writer: lateAudioWriter, now: { lateAudioSource.hostTime })
        var lateAudioDisabled = 0
        lateAudio.onAudioDisabled = { lateAudioDisabled += 1 }
        try await lateAudio.start(request, temporaryURL: tmp)
        try await lateAudio.setMicrophone(true)
        try lateAudioSource.frame(time: 0)
        lateAudioSource.audio?(try recorderUnsupportedAudio(time: 0, formatID: kAudioFormatMPEG4AAC, bits: 0, channels: 1))
        lateAudio.limitCapture(at: .zero)
        _ = try await lateAudio.stop(at: .zero)
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue.main.async { continuation.resume() }
        }
        expectEqual(lateAudioDisabled, 0)

        for offset in [3600.0, -3600.0] {
            let skewedSource = RecorderFakeSource(), skewedWriter = RecorderFakeWriter()
            skewedWriter.audioFrameBudget = 48000
            var clock = CMTime(seconds: 100, preferredTimescale: 48000)
            var diagnostics: [VideoAudioDiagnostic] = []
            let skewed = VideoRecorder(source: skewedSource, writer: skewedWriter, now: { clock }, diagnostics: { diagnostics.append($0) })
            try await skewed.start(request, temporaryURL: tmp)
            try await skewed.setMicrophone(true)
            try skewedSource.frame(time: 100)
            clock = CMTime(seconds: 100.1, preferredTimescale: 48000)
            try skewedSource.feedAudio(amplitude: 0.5, start: 100 + offset, seconds: 0.02)
            do { try await skewed.setMicrophone(true); check(false, "audio clock mismatch disables microphone") }
            catch { expectEqual(error as? VideoRecorderError, .audioDisabled) }
            try skewedSource.feedAudio(amplitude: 0.5, start: 100.1, seconds: 0.02)
            clock = CMTime(seconds: 100.2, preferredTimescale: 48000)
            try skewedSource.frame(time: 100.2)
            do {
                let skewedDuration = try await skewed.stop()
                check(abs(skewedDuration - 0.2) < 0.000001)
            } catch { check(false, "audio clock mismatch must preserve the recording") }
            check(skewedWriter.finished && !skewedWriter.cancelled)
            check(skewedWriter.audioSamples.allSatisfy { $0 == 0 })
            expectEqual(skewedWriter.audioSamples.count, 9600)
            expectEqual(diagnostics.map(\.reason), ["clock"])
        }

        let aheadSource = RecorderFakeSource(), aheadWriter = RecorderFakeWriter()
        var aheadClock = CMTime(seconds: 100, preferredTimescale: 48000)
        let ahead = VideoRecorder(source: aheadSource, writer: aheadWriter, now: { aheadClock })
        try await ahead.start(request, temporaryURL: tmp)
        try await ahead.setMicrophone(true)
        try aheadSource.frame(time: 100)
        aheadClock = CMTime(seconds: 100.1, preferredTimescale: 48000)
        try aheadSource.feedAudio(amplitude: 0.5, start: 100.2, seconds: 0.02)
        expectEqual(aheadWriter.audioSamples.count, 4800)
        check(aheadWriter.audioSamples.allSatisfy { $0 == 0 })
        aheadClock = CMTime(seconds: 100.3, preferredTimescale: 48000)
        try aheadSource.feedAudio(amplitude: 0.5, start: 100.2, seconds: 0.02)
        check(aheadWriter.audioSamples.contains { abs($0) > 0.1 })
        let aheadDuration = try await ahead.stop()
        check(abs(aheadDuration - 0.3) < 0.000001)
        expectEqual(aheadWriter.audioSamples.count, 14400)
        check(aheadWriter.finished && aheadWriter.audioGaps.isEmpty)

        let delayedSource = RecorderFakeSource(), delayedWriter = RecorderFakeWriter()
        var delayedClock = CMTime.zero
        let delayed = VideoRecorder(source: delayedSource, writer: delayedWriter, now: { delayedClock })
        let microphoneGate = RecorderMicrophoneGate()
        delayedSource.onEnableMicrophone = { await microphoneGate.wait() }
        try await delayed.start(request, temporaryURL: tmp)
        try delayedSource.frame(time: 0)
        let enabling = Task { try await delayed.setMicrophone(true) }
        await microphoneGate.waitUntilEntered()
        delayedClock = CMTime(seconds: 0.1, preferredTimescale: 48000)
        let delayedStopping = Task { try await delayed.stop() }
        var delayedStopEntered = false
        for _ in 0..<1000 {
            do { try await delayed.setMicrophone(false) }
            catch { delayedStopEntered = true; break }
        }
        check(delayedStopEntered)
        delayedClock = CMTime(seconds: 10, preferredTimescale: 48000)
        delayedSource.onStop = {
            try delayedSource.frame(time: 10)
            try delayedSource.feedAudio(amplitude: 0.5, start: 10, seconds: 0.02)
        }
        await microphoneGate.release()
        try await enabling.value
        let delayedDuration = try await delayedStopping.value
        check(abs(delayedDuration - 0.1) < 0.000001)
        expectEqual(delayedWriter.videoCount, 1)
        expectEqual(delayedWriter.audioSamples.count, 4800)
        check(delayedWriter.audioSamples.allSatisfy { $0 == 0 })
        check(abs(try require(delayedWriter.endTime).seconds - 0.1) < 0.000001)
        check(delayedWriter.finished)
        delayedSource.onStop = nil

        if CommandLine.arguments.contains("--skip-video-encoding") {
            print("SKIP VideoRecorder encoding: AAC недоступен в песочнице")
            return
        }
        let file = try await recorderSynthetic(seconds: 10, width: 1280, height: 720)
        defer { try? FileManager.default.removeItem(at: file) }
        let asset = AVURLAsset(url: file)
        let videos = try await asset.loadTracks(withMediaType: .video)
        let audios = try await asset.loadTracks(withMediaType: .audio)
        expectEqual(videos.count, 1)
        expectEqual(audios.count, 1)
        let encodedDuration = try await asset.load(.duration).seconds
        check(abs(encodedDuration - 10) < 0.1)
        let size = try require(FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int)
        check(size <= 1_100_000)
        let reader = try AVAssetReader(asset: asset)
        let audioOutput = AVAssetReaderTrackOutput(track: try require(audios.first), outputSettings: [AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMIsFloatKey: true, AVLinearPCMBitDepthKey: 32])
        reader.add(audioOutput)
        check(reader.startReading())
        var decodedFrames = 0
        while let sample = audioOutput.copyNextSampleBuffer() {
            let pcm = try recorderPCM(sample)
            decodedFrames += Int(pcm.frameLength)
            check((0..<Int(pcm.frameLength)).allSatisfy { abs(pcm.floatChannelData![0][$0]) < 0.0001 })
        }
        check(decodedFrames >= 479000)
        print("Synthetic recording: \(size) bytes, \(encodedDuration) seconds, 1280x720")
    }
}

@MainActor private func recorderAwait(_ body: @escaping @MainActor () async throws -> Void) throws {
    var result: Result<Void, Error>?
    let task = Task { @MainActor in
        do { try await body(); result = .success(()) }
        catch { result = .failure(error) }
    }
    for _ in 0..<30000 {
        if let result { try result.get(); return }
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
    }
    task.cancel()
    throw CheckFailure()
}

private final class RecorderFakeSource: VideoStreamSource {
    var startedWith: VideoCaptureRequest?
    var hostTime = CMTime.zero
    var onEnableMicrophone: (() async -> Void)?
    var enableMicrophoneCalls = 0
    var microphoneError: Error?
    var video: ((CMSampleBuffer) -> Void)?
    var audio: ((CMSampleBuffer) -> Void)?
    var failed: ((Error) -> Void)?
    var onStop: (() throws -> Void)?
    func start(_ request: VideoCaptureRequest, video: @escaping (CMSampleBuffer) -> Void, audio: @escaping (CMSampleBuffer) -> Void, failed: @escaping (Error) -> Void) async throws {
        startedWith = request
        self.video = video
        self.audio = audio
        self.failed = failed
    }
    func enableMicrophone() async throws {
        enableMicrophoneCalls += 1
        await onEnableMicrophone?()
        if let microphoneError { throw microphoneError }
    }
    func stop() async { try? onStop?() }
    func frame(time: Double, status: SCFrameStatus? = .complete) throws {
        hostTime = CMTimeMaximum(hostTime, CMTime(seconds: time, preferredTimescale: 48000))
        video?(try recorderFrame(time: time, status: status))
    }
    func feedVideo(seconds: Double, fps: Int, start: Double = 0) throws {
        for frame in 0...Int(seconds * Double(fps)) {
            try self.frame(time: start + Double(frame) / Double(fps))
        }
    }
    func feedAudio(amplitude: Double, start: Double, seconds: Double) throws {
        for block in 0..<Int((seconds * 50).rounded()) {
            let format = try require(AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 48000, channels: 2, interleaved: true))
            let buffer = try require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 960))
            buffer.frameLength = 960
            let samples = try require(buffer.mutableAudioBufferList.pointee.mBuffers.mData).assumingMemoryBound(to: Int16.self)
            for i in 0..<960 {
                let value = Int16(amplitude * 32767 * sin(2 * Double.pi * 1000 * Double(i) / 48000))
                samples[i * 2] = value
                samples[i * 2 + 1] = value
            }
            hostTime = CMTimeMaximum(hostTime, CMTime(seconds: start + Double(block + 1) / 50, preferredTimescale: 48000))
            audio?(try recorderAudio(buffer, time: start + Double(block) / 50))
        }
    }
}

private final class RecorderFakeWriter: VideoSampleWriter {
    var video: [CMSampleBuffer] = []
    var audio: [(time: Double, samples: [Float])] = []
    var audioFormats: [AVAudioFormat] = []
    var endTime: CMTime?
    var cancelled = false, finished = false, rejectVideo = false, rejectStart = false
    var audioFrameBudget = Int.max
    private var writtenAudioFrames = 0
    var videoCount: Int { video.count }
    var audioSamples: [Float] { audio.flatMap(\.samples) }
    var audioCoverage: Double { audio.reduce(0) { $0 + Double($1.samples.count) / 48000 } }
    var audioGaps: [Double] {
        zip(audio, audio.dropFirst()).map { $1.time - ($0.time + Double($0.samples.count) / 48000) }.filter { abs($0) > 0.001 }
    }
    func audioSamples(after time: Double) -> [Float] { audio.filter { $0.time >= time - 0.000001 }.flatMap(\.samples) }
    func start(url: URL, width: Int, height: Int) throws {
        if rejectStart { throw VideoRecorderError.writerFailed }
    }
    func appendVideo(_ sample: CMSampleBuffer) -> Bool {
        if rejectVideo { return false }
        video.append(sample)
        return true
    }
    func appendAudio(_ sample: CMSampleBuffer) -> Bool {
        guard let pcm = try? recorderPCM(sample), let data = pcm.floatChannelData else { return false }
        guard writtenAudioFrames + Int(pcm.frameLength) <= audioFrameBudget else { return false }
        writtenAudioFrames += Int(pcm.frameLength)
        audioFormats.append(pcm.format)
        audio.append((sample.presentationTimeStamp.seconds, Array(UnsafeBufferPointer(start: data[0], count: Int(pcm.frameLength)))))
        return true
    }
    func finish(at end: CMTime) async throws { endTime = end; finished = true }
    func cancel() { cancelled = true }
}

private func recorderFrame(time: Double, status: SCFrameStatus? = .complete, width: Int = 1280, height: Int = 720, text: String? = nil) throws -> CMSampleBuffer {
    var pixel: CVPixelBuffer?
    guard CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_32ARGB, [kCVPixelBufferCGImageCompatibilityKey: true, kCVPixelBufferCGBitmapContextCompatibilityKey: true] as CFDictionary, &pixel) == kCVReturnSuccess else { throw CheckFailure() }
    let image = try require(pixel)
    CVPixelBufferLockBaseAddress(image, [])
    defer { CVPixelBufferUnlockBaseAddress(image, []) }
    let context = try require(CGContext(data: CVPixelBufferGetBaseAddress(image), width: width, height: height, bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(image), space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue))
    context.setFillColor(CGColor(gray: 1, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    if let text {
        context.setFillColor(CGColor(gray: 0.1, alpha: 1))
        context.textMatrix = .identity
        for row in 0..<12 {
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: String(text.dropFirst(row * 80).prefix(80)), attributes: [.font: NSFont.monospacedSystemFont(ofSize: 18, weight: .regular), .foregroundColor: NSColor.black]))
            context.textPosition = CGPoint(x: 30, y: height - 40 - row * 28)
            CTLineDraw(line, context)
        }
    }
    var description: CMVideoFormatDescription?
    guard CMVideoFormatDescriptionCreateForImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: image, formatDescriptionOut: &description) == noErr else { throw CheckFailure() }
    var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 30), presentationTimeStamp: CMTime(seconds: time, preferredTimescale: 48000), decodeTimeStamp: .invalid)
    var sample: CMSampleBuffer?
    guard CMSampleBufferCreateReadyWithImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: image, formatDescription: try require(description), sampleTiming: &timing, sampleBufferOut: &sample) == noErr else { throw CheckFailure() }
    let result = try require(sample)
    if let status, let attachments = CMSampleBufferGetSampleAttachmentsArray(result, createIfNecessary: true) {
        let dictionary = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
        CFDictionarySetValue(dictionary, Unmanaged.passUnretained(SCStreamFrameInfo.status.rawValue as NSString).toOpaque(), Unmanaged.passUnretained(NSNumber(value: status.rawValue)).toOpaque())
    }
    return result
}

private func recorderAudio(_ pcm: AVAudioPCMBuffer, time: Double) throws -> CMSampleBuffer {
    var description: CMAudioFormatDescription?
    guard CMAudioFormatDescriptionCreate(allocator: kCFAllocatorDefault, asbd: pcm.format.streamDescription, layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &description) == noErr else { throw CheckFailure() }
    var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 48000), presentationTimeStamp: CMTime(seconds: time, preferredTimescale: 48000), decodeTimeStamp: .invalid)
    var sample: CMSampleBuffer?
    guard CMSampleBufferCreate(allocator: kCFAllocatorDefault, dataBuffer: nil, dataReady: false, makeDataReadyCallback: nil, refcon: nil, formatDescription: try require(description), sampleCount: Int(pcm.frameLength), sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleSizeEntryCount: 0, sampleSizeArray: nil, sampleBufferOut: &sample) == noErr else { throw CheckFailure() }
    let result = try require(sample)
    guard CMSampleBufferSetDataBufferFromAudioBufferList(result, blockBufferAllocator: kCFAllocatorDefault, blockBufferMemoryAllocator: kCFAllocatorDefault, flags: 0, bufferList: pcm.audioBufferList) == noErr else { throw CheckFailure() }
    guard CMSampleBufferSetDataReady(result) == noErr else { throw CheckFailure() }
    return result
}

private func recorderUnsupportedAudio(time: Double, formatID: AudioFormatID, bits: UInt32, channels: UInt32) throws -> CMSampleBuffer {
    let pcm = formatID == kAudioFormatLinearPCM
    let bytes = pcm ? bits / 8 * channels : 0
    let frames: UInt32 = pcm ? 1 : 1024
    var asbd = AudioStreamBasicDescription(mSampleRate: 48000, mFormatID: formatID, mFormatFlags: pcm ? kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked : 0, mBytesPerPacket: bytes, mFramesPerPacket: frames, mBytesPerFrame: bytes, mChannelsPerFrame: channels, mBitsPerChannel: bits, mReserved: 0)
    var description: CMAudioFormatDescription?
    guard CMAudioFormatDescriptionCreate(allocator: kCFAllocatorDefault, asbd: &asbd, layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &description) == noErr else { throw CheckFailure() }
    var timing = CMSampleTimingInfo(duration: CMTime(value: Int64(frames), timescale: 48000), presentationTimeStamp: CMTime(seconds: time, preferredTimescale: 48000), decodeTimeStamp: .invalid)
    var sample: CMSampleBuffer?
    guard CMSampleBufferCreate(allocator: kCFAllocatorDefault, dataBuffer: nil, dataReady: true, makeDataReadyCallback: nil, refcon: nil, formatDescription: try require(description), sampleCount: 1, sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleSizeEntryCount: 0, sampleSizeArray: nil, sampleBufferOut: &sample) == noErr else { throw CheckFailure() }
    return try require(sample)
}

private func recorderPCM(_ sample: CMSampleBuffer) throws -> AVAudioPCMBuffer {
    let description = try require(sample.formatDescription)
    let format = try require(AVAudioFormat(cmAudioFormatDescription: description))
    let buffer = try require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(sample.numSamples)))
    buffer.frameLength = buffer.frameCapacity
    guard CMSampleBufferCopyPCMDataIntoAudioBufferList(sample, at: 0, frameCount: Int32(sample.numSamples), into: buffer.mutableAudioBufferList) == noErr else { throw CheckFailure() }
    return buffer
}

@MainActor private func recorderSynthetic(seconds: Int, width: Int, height: Int) async throws -> URL {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mp4")
    let source = RecorderFakeSource()
    var clock = CMTime.zero
    let recorder = VideoRecorder(source: source, writer: AssetVideoWriter(), now: { clock })
    try await recorder.start(VideoCaptureRequest(displayID: 1, sourceRect: CGRect(x: 0, y: 0, width: width, height: height), width: width, height: height, excludedBundleIDs: []), temporaryURL: file)
    for frame in 0...seconds * 30 {
        clock = CMTime(seconds: Double(frame) / 30, preferredTimescale: 48000)
        try autoreleasepool {
            let text = String(repeating: "let recording = text + voice;  ", count: 40)
            source.video?(try recorderFrame(time: Double(frame) / 30, width: width, height: height, text: String(text.prefix(frame))))
        }
        await Task.yield()
    }
    _ = try await recorder.stop()
    return file
}

private actor RecorderGatedSource: VideoStreamSource {
    private var gate: CheckedContinuation<Void, Never>?
    private var waiting: CheckedContinuation<Void, Never>?
    private var starting = false
    private var video: ((CMSampleBuffer) -> Void)?
    private(set) var isStopped = true

    func start(_ request: VideoCaptureRequest, video: @escaping (CMSampleBuffer) -> Void, audio: @escaping (CMSampleBuffer) -> Void, failed: @escaping (Error) -> Void) async throws {
        starting = true
        self.video = video
        await withCheckedContinuation { continuation in
            gate = continuation
            waiting?.resume()
            waiting = nil
        }
        isStopped = false
    }

    func waitUntilStarting() async {
        if starting { return }
        await withCheckedContinuation { waiting = $0 }
    }

    func frame(time: Double) throws { video?(try recorderFrame(time: time)) }
    func releaseStart() { gate?.resume(); gate = nil }
    func enableMicrophone() async throws {}
    func stop() async { isStopped = true }
}

private actor RecorderMicrophoneGate {
    private var gate: CheckedContinuation<Void, Never>?
    private var entered: CheckedContinuation<Void, Never>?
    private var isEntered = false
    func wait() async {
        await withCheckedContinuation { continuation in
            gate = continuation
            isEntered = true
            entered?.resume()
            entered = nil
        }
    }
    func waitUntilEntered() async {
        if isEntered { return }
        await withCheckedContinuation { entered = $0 }
    }
    func release() { gate?.resume(); gate = nil }
}

private func recorderPCM(channels: Int, bits: Int, planar: Bool, rate: Double, floating: Bool) throws -> CMSampleBuffer {
    let count = 2048, bytes = bits / 8
    let stride = bytes * (planar ? 1 : channels)
    var asbd = AudioStreamBasicDescription(mSampleRate: rate, mFormatID: kAudioFormatLinearPCM,
        mFormatFlags: (floating ? kAudioFormatFlagIsFloat : kAudioFormatFlagIsSignedInteger) | kAudioFormatFlagIsPacked | (planar ? kAudioFormatFlagIsNonInterleaved : 0),
        mBytesPerPacket: UInt32(stride), mFramesPerPacket: 1, mBytesPerFrame: UInt32(stride), mChannelsPerFrame: UInt32(channels), mBitsPerChannel: UInt32(bits), mReserved: 0)
    var description: CMAudioFormatDescription?
    expectEqual(CMAudioFormatDescriptionCreate(allocator: kCFAllocatorDefault, asbd: &asbd, layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &description), noErr)
    let buffers = AudioBufferList.allocate(maximumBuffers: planar ? channels : 1)
    defer { for buffer in buffers { buffer.mData?.deallocate() }; buffers.unsafeMutablePointer.deallocate() }
    for index in 0..<buffers.count {
        let data = UnsafeMutableRawPointer.allocate(byteCount: count * stride, alignment: 8)
        data.initializeMemory(as: UInt8.self, repeating: 0, count: count * stride)
        buffers[index] = AudioBuffer(mNumberChannels: UInt32(planar ? 1 : channels), mDataByteSize: UInt32(count * stride), mData: data)
        for frame in 0..<count {
            for channel in 0..<(planar ? 1 : channels) where (planar ? index : channel) == channels - 1 {
                let offset = frame * stride + channel * bytes
                let value: UInt32 = floating ? Float(0.5).bitPattern : UInt32(1 << (bits - 2))
                for byte in 0..<bytes { data.storeBytes(of: UInt8(truncatingIfNeeded: value >> (byte * 8)), toByteOffset: offset + byte, as: UInt8.self) }
            }
        }
    }
    var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: Int32(rate)), presentationTimeStamp: .zero, decodeTimeStamp: .invalid)
    var sample: CMSampleBuffer?
    expectEqual(CMSampleBufferCreate(allocator: kCFAllocatorDefault, dataBuffer: nil, dataReady: false, makeDataReadyCallback: nil, refcon: nil, formatDescription: description, sampleCount: count, sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleSizeEntryCount: 0, sampleSizeArray: nil, sampleBufferOut: &sample), noErr)
    let result = try require(sample)
    expectEqual(CMSampleBufferSetDataBufferFromAudioBufferList(result, blockBufferAllocator: kCFAllocatorDefault, blockBufferMemoryAllocator: kCFAllocatorDefault, flags: 0, bufferList: buffers.unsafePointer), noErr)
    expectEqual(CMSampleBufferSetDataReady(result), noErr)
    return result
}
