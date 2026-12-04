import AVFoundation

package enum VideoPCM {
    package static func mono(_ sample: CMSampleBuffer) throws -> AVAudioPCMBuffer {
        guard let description = sample.formatDescription,
              let pointer = CMAudioFormatDescriptionGetStreamBasicDescription(description) else { throw VideoRecorderError.audioDisabled }
        let asbd = pointer.pointee
        let channels = Int(asbd.mChannelsPerFrame), bits = Int(asbd.mBitsPerChannel)
        let planar = asbd.mFormatFlags & kAudioFormatFlagIsNonInterleaved != 0
        let floating = asbd.mFormatFlags & kAudioFormatFlagIsFloat != 0
        let signed = asbd.mFormatFlags & kAudioFormatFlagIsSignedInteger != 0
        let bigEndian = asbd.mFormatFlags & kAudioFormatFlagIsBigEndian != 0
        let alignedHigh = asbd.mFormatFlags & kAudioFormatFlagIsAlignedHigh != 0
        let frameBytes = Int(asbd.mBytesPerFrame), count = sample.numSamples
        guard asbd.mFormatID == kAudioFormatLinearPCM, channels > 0,
              asbd.mSampleRate.isFinite, asbd.mSampleRate > 0,
              count > 0, count <= Int32.max, frameBytes > 0,
              frameBytes % (planar ? 1 : channels) == 0 else { throw VideoRecorderError.audioDisabled }
        let bytes = frameBytes / (planar ? 1 : channels)
        guard (1...8).contains(bytes), bits > 0, bits <= bytes * 8,
              !floating || [32, 64].contains(bits),
              let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: asbd.mSampleRate, channels: 1, interleaved: false),
              let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)),
              let destination = output.floatChannelData else { throw VideoRecorderError.audioDisabled }
        let buffers = AudioBufferList.allocate(maximumBuffers: planar ? channels : 1)
        defer { for buffer in buffers { buffer.mData?.deallocate() }; buffers.unsafeMutablePointer.deallocate() }
        guard count <= Int(UInt32.max) / frameBytes else { throw VideoRecorderError.audioDisabled }
        for index in 0..<buffers.count {
            buffers[index] = AudioBuffer(mNumberChannels: UInt32(planar ? 1 : channels), mDataByteSize: UInt32(count * frameBytes),
                mData: UnsafeMutableRawPointer.allocate(byteCount: count * frameBytes, alignment: 8))
        }
        let status = CMSampleBufferCopyPCMDataIntoAudioBufferList(sample, at: 0, frameCount: Int32(count), into: buffers.unsafeMutablePointer)
        guard status == noErr else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
        let mask: UInt64 = bits == 64 ? .max : (UInt64(1) << bits) - 1
        let scale = pow(2.0, Double(bits - 1))
        for frame in 0..<count {
            var sum = 0.0
            for channel in 0..<channels {
                let buffer = buffers[planar ? channel : 0]
                guard let data = buffer.mData else { throw VideoRecorderError.audioDisabled }
                let offset = frame * frameBytes + (planar ? 0 : channel * bytes)
                let source = data.advanced(by: offset).assumingMemoryBound(to: UInt8.self)
                var raw: UInt64 = 0
                for byte in 0..<bytes { raw |= UInt64(source[byte]) << ((bigEndian ? bytes - byte - 1 : byte) * 8) }
                if alignedHigh { raw >>= bytes * 8 - bits }
                raw &= mask
                let value: Double
                if floating { value = bits == 32 ? Double(Float(bitPattern: UInt32(raw))) : Double(bitPattern: raw) }
                else if signed {
                    let extended = raw & (UInt64(1) << (bits - 1)) == 0 ? raw : raw | ~mask
                    value = Double(Int64(bitPattern: extended)) / scale
                } else { value = (Double(raw) - scale) / scale }
                if value.isFinite { sum += value }
            }
            destination[0][frame] = Float(max(-1, min(1, sum / Double(channels))))
        }
        output.frameLength = AVAudioFrameCount(count)
        return output
    }
}
