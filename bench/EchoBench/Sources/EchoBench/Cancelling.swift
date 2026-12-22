import Foundation

struct Cancelled {
    var output: [Float]
    var reports: [EchoCanceller.Report]
    var secondsPerBlock: Double
}

/// Runs whole recordings through a canceller, block by block.
func cancel(_ canceller: EchoCanceller, microphone: [Float], left: [Float], right: [Float]) -> Cancelled {
    let block = EchoCanceller.blockSize
    let blocks = min(microphone.count, left.count, right.count) / block
    var output = [Float](repeating: 0, count: microphone.count)
    var reports: [EchoCanceller.Report] = []
    reports.reserveCapacity(blocks)
    let began = DispatchTime.now().uptimeNanoseconds
    microphone.withUnsafeBufferPointer { mic in
        left.withUnsafeBufferPointer { left in
            right.withUnsafeBufferPointer { right in
                output.withUnsafeMutableBufferPointer { out in
                    for index in 0..<blocks {
                        let at = index * block
                        reports.append(canceller.process(microphone: mic.baseAddress! + at, left: left.baseAddress! + at,
                                                         right: right.baseAddress! + at, output: out.baseAddress! + at))
                    }
                }
            }
        }
    }
    let took = Double(DispatchTime.now().uptimeNanoseconds - began) / 1e9
    return Cancelled(output: output, reports: reports, secondsPerBlock: took / Double(max(1, blocks)))
}
