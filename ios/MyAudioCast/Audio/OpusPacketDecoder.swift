import AVFoundation
import Foundation

/// Decodes raw Opus frames (5ms, 10ms, or 20ms, 48kHz stereo) using Apple's built-in AudioToolbox Opus decoder.
/// Reuses pre-allocated buffers to avoid per-frame CoreAudio heap allocations.
final class OpusPacketDecoder {
    private var converter: AVAudioConverter?
    private var inputFormat: AVAudioFormat?
    private var outputFormat: AVAudioFormat?
    private var reusableOutBuffer: AVAudioPCMBuffer?
    private var reusableInBuffer: AVAudioCompressedBuffer?
    private var inBufferMaxBytes: Int = 0
    private var currentSampleRate: Double = 0
    private var currentChannels: AVAudioChannelCount = 0
    private var currentFrameMs: Int = 0
    private var framesPerPacket: AVAudioFrameCount = 480

    func configure(
        sampleRate: Double = 48000.0,
        channels: AVAudioChannelCount = 2,
        frameMs: Int = 10,
        framesPerPacketOverride: AVAudioFrameCount? = nil
    ) {
        let fpp = framesPerPacketOverride ?? AVAudioFrameCount((Int(sampleRate) * frameMs) / 1000)
        if sampleRate == currentSampleRate && channels == currentChannels && fpp == framesPerPacket && converter != nil {
            self.currentFrameMs = frameMs
            return
        }

        var inputDesc = AudioStreamBasicDescription(
            mSampleRate: sampleRate,
            mFormatID: kAudioFormatOpus,
            mFormatFlags: 0,
            mBytesPerPacket: 0,
            mFramesPerPacket: fpp,
            mBytesPerFrame: 0,
            mChannelsPerFrame: channels,
            mBitsPerChannel: 0,
            mReserved: 0
        )

        guard let inFmt = AVAudioFormat(streamDescription: &inputDesc),
              let outFmt = AVAudioFormat(
                commonFormat: .pcmFormatFloat32,
                sampleRate: sampleRate,
                channels: channels,
                interleaved: false
              ),
              let conv = AVAudioConverter(from: inFmt, to: outFmt)
        else {
            converter = nil
            reusableOutBuffer = nil
            reusableInBuffer = nil
            return
        }

        self.inputFormat = inFmt
        self.outputFormat = outFmt
        self.converter = conv
        self.framesPerPacket = fpp
        self.currentSampleRate = sampleRate
        self.currentChannels = channels
        self.currentFrameMs = frameMs

        let outCap = max(fpp, 960) * 2
        self.reusableOutBuffer = AVAudioPCMBuffer(pcmFormat: outFmt, frameCapacity: outCap)
        self.inBufferMaxBytes = 1500
        self.reusableInBuffer = AVAudioCompressedBuffer(
            format: inFmt,
            packetCapacity: 1,
            maximumPacketSize: self.inBufferMaxBytes
        )
    }

    func reset() {
        converter?.reset()
    }

    private func detectFramesPerPacket(from opusData: Data) -> AVAudioFrameCount? {
        guard let toc = opusData.first else { return nil }
        let config = Int(toc >> 3)
        let baseFrames: Int
        if config >= 16 {
            baseFrames = [120, 240, 480, 960][config & 3]
        } else if config >= 12 {
            baseFrames = [480, 960][config & 1]
        } else {
            baseFrames = [480, 960, 1920, 2880][config & 3]
        }
        let code = toc & 0x03
        let count: Int
        if code == 0 {
            count = 1
        } else if code == 1 || code == 2 {
            count = 2
        } else if opusData.count >= 2 {
            let secondIdx = opusData.index(after: opusData.startIndex)
            count = max(1, Int(opusData[secondIdx] & 0x3F))
        } else {
            count = 1
        }
        return AVAudioFrameCount(baseFrames * count)
    }

    func decode(_ opusData: Data) -> AVAudioPCMBuffer? {
        guard !opusData.isEmpty else { return nil }

        if let detected = detectFramesPerPacket(from: opusData), detected != framesPerPacket {
            let sr = currentSampleRate > 0 ? currentSampleRate : 48000.0
            let ch = currentChannels > 0 ? currentChannels : 2
            configure(sampleRate: sr, channels: ch, frameMs: max(5, Int(detected) / 48), framesPerPacketOverride: detected)
        }

        guard let converter = converter,
              let inputFormat = inputFormat,
              let outBuffer = reusableOutBuffer
        else {
            return nil
        }

        if opusData.count > inBufferMaxBytes || reusableInBuffer == nil {
            inBufferMaxBytes = max(opusData.count, 1500)
            reusableInBuffer = AVAudioCompressedBuffer(
                format: inputFormat,
                packetCapacity: 1,
                maximumPacketSize: inBufferMaxBytes
            )
        }
        guard let compressedBuffer = reusableInBuffer else { return nil }

        outBuffer.frameLength = 0
        compressedBuffer.packetCount = 1
        compressedBuffer.byteLength = UInt32(opusData.count)

        opusData.withUnsafeBytes { rawBytes in
            guard let src = rawBytes.baseAddress else { return }
            memcpy(compressedBuffer.data, src, opusData.count)
        }

        if let descs = compressedBuffer.packetDescriptions {
            descs[0].mStartOffset = 0
            descs[0].mVariableFramesInPacket = framesPerPacket
            descs[0].mDataByteSize = UInt32(opusData.count)
        }

        var consumed = false
        var error: NSError?
        _ = converter.convert(to: outBuffer, error: &error) { _, outStatus in
            if consumed {
                outStatus.pointee = .noDataNow
                return nil
            }
            consumed = true
            outStatus.pointee = .haveData
            return compressedBuffer
        }

        if error != nil || outBuffer.frameLength == 0 {
            return nil
        }
        return outBuffer
    }
}
