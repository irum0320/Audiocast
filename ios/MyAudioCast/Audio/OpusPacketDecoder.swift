import AVFoundation
import Foundation

/// Decodes raw Opus frames (10ms or 20ms, 48kHz stereo) using Apple's built-in AudioToolbox Opus decoder.
final class OpusPacketDecoder {
    private var converter: AVAudioConverter?
    private var inputFormat: AVAudioFormat?
    private var outputFormat: AVAudioFormat?
    private var currentSampleRate: Double = 0
    private var currentChannels: AVAudioChannelCount = 0
    private var currentFrameMs: Int = 0
    private var framesPerPacket: AVAudioFrameCount = 960

    func configure(sampleRate: Double = 48000.0, channels: AVAudioChannelCount = 2, frameMs: Int = 20) {
        if sampleRate == currentSampleRate && channels == currentChannels && frameMs == currentFrameMs && converter != nil {
            return
        }

        let fpp = AVAudioFrameCount((Int(sampleRate) * frameMs) / 1000)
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
            return
        }

        self.inputFormat = inFmt
        self.outputFormat = outFmt
        self.converter = conv
        self.framesPerPacket = fpp
        self.currentSampleRate = sampleRate
        self.currentChannels = channels
        self.currentFrameMs = frameMs
    }

    func reset() {
        converter?.reset()
    }

    func decode(_ opusData: Data) -> AVAudioPCMBuffer? {
        guard !opusData.isEmpty,
              let converter = converter,
              let inputFormat = inputFormat,
              let outputFormat = outputFormat
        else {
            return nil
        }

        let capacity = max(framesPerPacket, 960) * 2
        guard let outBuffer = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: capacity) else {
            return nil
        }

        let compressedBuffer = AVAudioCompressedBuffer(
            format: inputFormat,
            packetCapacity: 1,
            maximumPacketSize: max(opusData.count, 1)
        )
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
