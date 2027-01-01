import CoreAudio
import Foundation
import Testing

@testable import HandoffKit

@Suite struct EqualizerFilterTests {
    private let sampleRate = 48_000.0

    /// The filter's gain in decibels at one frequency, from its coefficients.
    private func response(_ c: ArraySlice<Float>, at frequency: Double) -> Double {
        let c = c.map(Double.init)
        let w = 2 * Double.pi * frequency / sampleRate
        func magnitude(_ x0: Double, _ x1: Double, _ x2: Double) -> Double {
            let re = x0 + x1 * cos(w) + x2 * cos(2 * w)
            let im = -(x1 * sin(w) + x2 * sin(2 * w))
            return (re * re + im * im).squareRoot()
        }
        return 20 * log10(magnitude(c[0], c[1], c[2]) / magnitude(1, c[3], c[4]))
    }

    private func gain(of gains: [Float], at frequency: Double) -> Double {
        let c = EqualizerFilter.coefficients(gains: gains, sampleRate: sampleRate)
        return EqualizerFilter.frequencies.indices.reduce(0) { total, band in
            total + response(c[(band * 5)..<(band * 5 + 5)], at: frequency)
        }
    }

    @Test func flatChangesNothing() {
        for frequency in [20.0, 100, 1_000, 10_000, 20_000] {
            #expect(abs(gain(of: Array(repeating: 0, count: 10), at: frequency)) < 0.01)
        }
    }

    @Test func eachMiddleBandReachesItsGainAtItsCenter() {
        for band in 1..<9 {
            var gains = [Float](repeating: 0, count: 10)
            gains[band] = 12
            #expect(abs(gain(of: gains, at: EqualizerFilter.frequencies[band]) - 12) < 0.1)
        }
    }

    @Test func outerBandsReachMostOfTheirGain() {
        var gains = [Float](repeating: 0, count: 10)
        gains[0] = 12
        #expect(gain(of: gains, at: 32) > 9)
        gains = [Float](repeating: 0, count: 10)
        gains[9] = 12
        #expect(gain(of: gains, at: 16_000) > 10)
    }

    @Test func boostsDoNotLowerTheLevel() {
        var gains = [Float](repeating: 0, count: 10)
        gains[1] = 12
        #expect(abs(gain(of: gains, at: 1_000)) < 0.5)
    }

    @Test func theLimiterOnlyActsOnPeaks() throws {
        guard #available(macOS 14.2, *) else { return }
        let flat = EqualizerFilter.coefficients(gains: Array(repeating: 0, count: 10), sampleRate: sampleRate)
        let coefficients = UnsafeMutablePointer<Float>.allocate(capacity: flat.count)
        coefficients.initialize(from: flat, count: flat.count)
        let history = UnsafeMutablePointer<Float>.allocate(capacity: 10 * 8 * 2 + 1)
        history.initialize(repeating: 0, count: 10 * 8 * 2 + 1)
        history[10 * 8 * 2] = 1
        defer {
            coefficients.deallocate()
            history.deallocate()
        }

        func run(_ samples: [Float]) -> [Float] {
            var input = samples
            var output = [Float](repeating: 0, count: samples.count)
            input.withUnsafeMutableBytes { inBytes in
                output.withUnsafeMutableBytes { outBytes in
                    let inList = AudioBufferList.allocate(maximumBuffers: 1)
                    let outList = AudioBufferList.allocate(maximumBuffers: 1)
                    inList[0] = AudioBuffer(
                        mNumberChannels: 1, mDataByteSize: UInt32(inBytes.count), mData: inBytes.baseAddress)
                    outList[0] = AudioBuffer(
                        mNumberChannels: 1, mDataByteSize: UInt32(outBytes.count), mData: outBytes.baseAddress)
                    MacEqualizer.render(inList, into: outList, coefficients: coefficients, history: history)
                    free(inList.unsafeMutablePointer)
                    free(outList.unsafeMutablePointer)
                }
            }
            return output
        }

        #expect(run([0.5, -0.5, 0.5]) == [0.5, -0.5, 0.5])
        let loud = run([2, 0.5])
        #expect(abs(loud[0]) <= 0.98)
        #expect(loud[1] < 0.5)
    }
}
