#if canImport(Accelerate)
import Accelerate
import CryptoKit
#else
import PortableAccelerate
#endif
import Foundation
import VersaillesRuntime

/// The small network that knows the sound of "Versailles", and no words: 1.5 s of a sentence's start go in, 0...1 comes out.
/// Trained beforehand (`docs/pesquisa/som-do-nome.md`); here it is only arithmetic, on this computer.
///
/// Nothing runs without a voice, and the weights are in memory only between ``load()`` and ``unload()``.
public final class SoundOfTheName: NameSoundScoring, @unchecked Sendable {
    static let resource = (name: "versailles", type: "f16")

    /// SHA-256 of the weights the limits of `NameInTheSound` were measured with. Others of the same size would also give a number,
    /// and might hear the name in everything.
    static let digest = "ecb1ef7e286337cc3f0cd47cfd2880815f6235f5c6d58f0e3f5fdae417ee73da"

    private let file: URL
    private let lock = NSLock()
    private var network: Network?

    init(file: URL) { self.file = file }

    /// With the weights of the packaged app; nil where they are not, as in one built from the source: only the words count then.
    public static func inTheApp(_ bundle: Bundle = .main) -> SoundOfTheName? {
        bundle.url(forResource: resource.name, withExtension: resource.type).map(SoundOfTheName.init)
    }

    public func load() -> Bool {
        lock.withLock {
            if network == nil, let data = try? Data(contentsOf: file), digest(of: data) == Self.digest { network = Network(data) }
            return network != nil
        }
    }

    private func digest(of data: Data) -> String? {
        #if canImport(CryptoKit)
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        #else
        WindowsVoiceModels.sha256(file)
        #endif
    }

    public func unload() { lock.withLock { network = nil } }

    public func score(_ window: [Float]) -> Float? {
        guard window.count == Network.samples else { return nil }
        let score = lock.withLock { network?.score(window) }
        return score.flatMap { $0.isFinite ? $0 : nil }
    }
}

/// Sound to 40 bands of 148 moments, without its volume, and those through seven layers. The order of the weights in the file is
/// the order they are used in, with each layer's normalization folded into it.
private final class Network {
    static let samples = 24_000
    private static let width = 112, bands = 40, moments = 148, hop = 160, frame = 400, bins = 257
    /// Of each layer after the first: how many moments it looks at, and how many of them it keeps one of.
    private static let layers = [(9, 1), (9, 2), (11, 1), (11, 2), (13, 1), (13, 1)]
    private static let count: Int = {
        var all = width * bands * 5 + width
        for (kernel, stride) in layers { all += width * kernel + width + (width * width + width) * stride }
        // How much each moment counts, and then the average and the peak of each channel.
        return all + width + 1 + 2 * width + 1
    }()

    private let weights: [Float], filters: [Float], hann: [Float]
    private let fft: FFTSetup

    /// `data`: 16-bit floats, little-endian. Nil when they are not of this network.
    init?(_ data: Data) {
        guard data.count == Self.count * 2, let fft = vDSP_create_fftsetup(9, FFTRadix(kFFTRadix2)) else { return nil }
        // By Accelerate, since Swift has no 16-bit float on Intel.
        var half = [UInt8](data), whole = [Float](repeating: 0, count: Self.count)
        let failed = half.withUnsafeMutableBytes { half in
            whole.withUnsafeMutableBytes { whole in
                var from = vImage_Buffer(data: half.baseAddress, height: 1, width: vImagePixelCount(Self.count), rowBytes: Self.count * 2)
                var to = vImage_Buffer(data: whole.baseAddress, height: 1, width: vImagePixelCount(Self.count), rowBytes: Self.count * 4)
                return vImageConvert_Planar16FtoPlanarF(&from, &to, vImage_Flags(kvImageNoFlags)) != kvImageNoError
            }
        }
        guard !failed else {
            vDSP_destroy_fftsetup(fft)
            return nil
        }
        self.fft = fft
        weights = whole
        hann = (0..<Self.frame).map { 0.5 - 0.5 * cos(2 * .pi * Float($0) / Float(Self.frame)) }
        filters = Self.melFilters()
    }

    deinit { vDSP_destroy_fftsetup(fft) }

    /// Triangles over the frequencies, from 60 to 7,600 Hz, evenly apart as the ear hears them.
    private static func melFilters() -> [Float] {
        func mel(_ hertz: Double) -> Double { 2_595 * log10(1 + hertz / 700) }
        let low = mel(60), high = mel(7_600)
        let edges = (0..<bands + 2).map { 700 * (pow(10, (low + (high - low) * Double($0) / Double(bands + 1)) / 2_595) - 1) }
        var filters = [Float](repeating: 0, count: bands * bins)
        for band in 0..<bands {
            for bin in 0..<bins {
                let hertz = Double(bin) * 31.25
                let up = (hertz - edges[band]) / (edges[band + 1] - edges[band])
                let down = (edges[band + 2] - hertz) / (edges[band + 2] - edges[band + 1])
                filters[band * bins + bin] = Float(max(0, min(up, down)))
            }
        }
        return filters
    }

    /// How loud each band is at each moment, in logarithm and with the average taken out: a low voice reads as a loud one.
    private func logMel(_ sound: [Float]) -> [Float] {
        let bins = Self.bins, moments = Self.moments, half = 256
        var power = [Float](repeating: 0, count: bins * moments), piece = [Float](repeating: 0, count: 2 * half)
        var real = [Float](repeating: 0, count: half), imaginary = real
        for moment in 0..<moments {
            sound.withUnsafeBufferPointer { vDSP_vmul($0.baseAddress! + moment * Self.hop, 1, hann, 1, &piece, 1, vDSP_Length(Self.frame)) }
            real.withUnsafeMutableBufferPointer { real in
                imaginary.withUnsafeMutableBufferPointer { imaginary in
                    var split = DSPSplitComplex(realp: real.baseAddress!, imagp: imaginary.baseAddress!)
                    piece.withUnsafeBytes { vDSP_ctoz($0.bindMemory(to: DSPComplex.self).baseAddress!, 2, &split, 1, vDSP_Length(half)) }
                    vDSP_fft_zrip(fft, &split, 1, 9, FFTDirection(FFT_FORWARD))
                    // It gives twice the transform, and packs the last frequency in with the first.
                    power[moment] = real[0] * real[0] / 4
                    power[half * moments + moment] = imaginary[0] * imaginary[0] / 4
                    for bin in 1..<half {
                        power[bin * moments + moment] = (real[bin] * real[bin] + imaginary[bin] * imaginary[bin]) / 4
                    }
                }
            }
        }
        var mel = [Float](repeating: 0, count: Self.bands * moments), least: Float = 1e-6, mean: Float = 0
        var count = Int32(mel.count)
        let all = vDSP_Length(mel.count)
        vDSP_mmul(filters, 1, power, 1, &mel, 1, vDSP_Length(Self.bands), vDSP_Length(moments), vDSP_Length(bins))
        vDSP_vsadd(mel, 1, &least, &mel, 1, all)
        let sums = mel
        vvlogf(&mel, sums, &count)
        vDSP_meanv(mel, 1, &mean, all)
        mean = -mean
        vDSP_vsadd(mel, 1, &mean, &mel, 1, all)
        return mel
    }

    func score(_ sound: [Float]) -> Float {
        weights.withUnsafeBufferPointer { weights in
            var reader = Reader(next: weights.baseAddress!)
            var moments = Self.moments
            var channels = firstLayer(logMel(sound), &reader)
            for (kernel, stride) in Self.layers { channels = layer(channels, &moments, kernel: kernel, stride: stride, &reader) }
            return verdict(channels, moments, &reader)
        }
    }

    /// Hands out the weights in order.
    private struct Reader {
        var next: UnsafePointer<Float>
        mutating func take(_ count: Int) -> UnsafePointer<Float> {
            defer { next += count }
            return next
        }
    }

    /// Five moments of all the bands side by side, so that it is one product.
    private func firstLayer(_ mel: [Float], _ reader: inout Reader) -> [Float] {
        let moments = Self.moments, inputs = Self.bands * 5
        var wide = [Float](repeating: 0, count: inputs * moments)
        for band in 0..<Self.bands {
            for step in 0..<5 {
                for moment in max(0, 2 - step)..<min(moments, moments + 2 - step) {
                    wide[(band * 5 + step) * moments + moment] = mel[band * moments + moment + step - 2]
                }
            }
        }
        var output = mix(wide, inputs: inputs, moments, &reader)
        keepPositive(&output)
        return output
    }

    /// Each channel over time, then the channels among themselves, and what came in is added to it.
    private func layer(_ input: [Float], _ moments: inout Int, kernel: Int, stride: Int, _ reader: inout Reader) -> [Float] {
        let width = Self.width, before = moments, after = (moments + stride - 1) / stride
        var overTime = [Float](repeating: 0, count: width * after)
        var padded = [Float](repeating: 0, count: before + kernel - 1), line = [Float](repeating: 0, count: before)
        let filter = reader.take(width * kernel)
        for channel in 0..<width {
            for moment in 0..<before { padded[kernel / 2 + moment] = input[channel * before + moment] }
            vDSP_conv(padded, 1, filter + channel * kernel, 1, &line, 1, vDSP_Length(before), vDSP_Length(kernel))
            for moment in 0..<after { overTime[channel * after + moment] = line[moment * stride] }
        }
        addBias(&overTime, after, &reader)
        keepPositive(&overTime)
        var output = mix(overTime, inputs: width, after, &reader)
        if stride == 1 {
            vDSP_vadd(output, 1, input, 1, &output, 1, vDSP_Length(output.count))
        } else {
            var thinner = [Float](repeating: 0, count: width * after)
            for channel in 0..<width {
                for moment in 0..<after { thinner[channel * after + moment] = input[channel * before + moment * stride] }
            }
            let shortcut = mix(thinner, inputs: width, after, &reader)
            vDSP_vadd(output, 1, shortcut, 1, &output, 1, vDSP_Length(output.count))
        }
        keepPositive(&output)
        moments = after
        return output
    }

    /// Of each channel, its average over the moments that matter and its peak; and of those, one number.
    private func verdict(_ channels: [Float], _ moments: Int, _ reader: inout Reader) -> Float {
        let width = Self.width
        let attention = reader.take(width)
        // Its bias changes nothing: what comes next only compares the moments.
        _ = reader.take(1)
        let output = reader.take(2 * width)
        var sum = reader.take(1)[0]
        var looks = [Float](repeating: 0, count: moments)
        vDSP_mmul(attention, 1, channels, 1, &looks, 1, 1, vDSP_Length(moments), vDSP_Length(width))
        let most = looks.max() ?? 0
        let shares = looks.map { exp($0 - most) }, total = shares.reduce(0, +)
        channels.withUnsafeBufferPointer { channels in
            for channel in 0..<width {
                let line = channels.baseAddress! + channel * moments
                var mean: Float = 0, peak: Float = 0
                vDSP_dotpr(line, 1, shares, 1, &mean, vDSP_Length(moments))
                vDSP_maxv(line, 1, &peak, vDSP_Length(moments))
                sum += mean / total * output[channel] + peak * output[width + channel]
            }
        }
        return 1 / (1 + exp(-sum))
    }

    // MARK: Pieces

    /// Every output channel from all the input ones, at each moment.
    private func mix(_ input: [Float], inputs: Int, _ moments: Int, _ reader: inout Reader) -> [Float] {
        var output = [Float](repeating: 0, count: Self.width * moments)
        vDSP_mmul(reader.take(Self.width * inputs), 1, input, 1, &output, 1, vDSP_Length(Self.width), vDSP_Length(moments), vDSP_Length(inputs))
        addBias(&output, moments, &reader)
        return output
    }

    private func addBias(_ values: inout [Float], _ moments: Int, _ reader: inout Reader) {
        let bias = reader.take(Self.width)
        values.withUnsafeMutableBufferPointer { values in
            for channel in 0..<Self.width {
                let line = values.baseAddress! + channel * moments
                vDSP_vsadd(line, 1, bias + channel, line, 1, vDSP_Length(moments))
            }
        }
    }

    private func keepPositive(_ values: inout [Float]) {
        var zero: Float = 0
        values.withUnsafeMutableBufferPointer { vDSP_vthres($0.baseAddress!, 1, &zero, $0.baseAddress!, 1, vDSP_Length($0.count)) }
    }
}
