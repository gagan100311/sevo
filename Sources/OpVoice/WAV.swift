import Foundation

/// Reads RIFF WAV files (16-bit PCM or 32-bit float, any rate and channel count) into the
/// 16 kHz mono clips speech-to-text takes. Used by the voice eval and the smoke tools; the apps
/// capture audio directly and never write it to disk.
public enum WAV {
    public enum Error: Swift.Error, Equatable {
        case notWAV
        case unsupportedFormat(formatTag: Int, bits: Int)
        case noData
    }

    public static func read(_ url: URL) throws -> AudioClip {
        try decode(Data(contentsOf: url))
    }

    public static func decode(_ data: Data) throws -> AudioClip {
        let b = [UInt8](data)
        guard b.count >= 12, Array(b[0..<4]) == [0x52, 0x49, 0x46, 0x46], Array(b[8..<12]) == [0x57, 0x41, 0x56, 0x45] else {
            throw Error.notWAV
        }
        func u16(_ i: Int) -> Int { Int(b[i]) | Int(b[i + 1]) << 8 }
        func u32(_ i: Int) -> Int { u16(i) | u16(i + 2) << 16 }
        var p = 12
        var formatTag = 0, channels = 0, rate = 0, bits = 0
        while p + 8 <= b.count {
            let id = String(decoding: b[p..<p + 4], as: UTF8.self)
            let len = u32(p + 4)
            let body = p + 8
            if id == "fmt " && len >= 16 && body + 16 <= b.count {
                formatTag = u16(body); channels = u16(body + 2); rate = u32(body + 4); bits = u16(body + 14)
                if formatTag == 0xFFFE && len >= 26 { formatTag = u16(body + 24) } // WAVE_FORMAT_EXTENSIBLE
            } else if id == "data" {
                guard channels > 0, rate > 0 else { throw Error.notWAV }
                let end = min(body + len, b.count)
                var samples: [Float] = []
                switch (formatTag, bits) {
                case (1, 16):
                    samples.reserveCapacity((end - body) / 2)
                    var i = body
                    while i + 1 < end {
                        samples.append(Float(Int16(bitPattern: UInt16(u16(i)))) / 32768)
                        i += 2
                    }
                case (3, 32):
                    samples.reserveCapacity((end - body) / 4)
                    var i = body
                    while i + 3 < end {
                        samples.append(Float(bitPattern: UInt32(u32(i))))
                        i += 4
                    }
                default:
                    throw Error.unsupportedFormat(formatTag: formatTag, bits: bits)
                }
                return AudioConvert.toSpeechClip(samples, rate: rate, channels: channels)
            }
            p = body + len + (len & 1)
        }
        throw Error.noData
    }

    /// 16-bit PCM WAV bytes, for tests and fixtures.
    public static func encode16(_ samples: [Float], rate: Int = AudioClip.sampleRate, channels: Int = 1) -> Data {
        var d = Data()
        func put32(_ v: Int) { withUnsafeBytes(of: UInt32(v).littleEndian) { d.append(contentsOf: $0) } }
        func put16(_ v: Int) { withUnsafeBytes(of: UInt16(v).littleEndian) { d.append(contentsOf: $0) } }
        let dataBytes = samples.count * 2
        d.append(contentsOf: Array("RIFF".utf8)); put32(36 + dataBytes); d.append(contentsOf: Array("WAVE".utf8))
        d.append(contentsOf: Array("fmt ".utf8)); put32(16); put16(1); put16(channels); put32(rate)
        put32(rate * channels * 2); put16(channels * 2); put16(16)
        d.append(contentsOf: Array("data".utf8)); put32(dataBytes)
        for s in samples {
            let v = Int16(max(-1, min(1, s)) * 32767)
            withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) }
        }
        return d
    }
}
