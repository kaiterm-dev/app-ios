import Foundation

struct HiddenOutputState {
    var start = ""
    var end = ""
    var buffer = ""
    var hiding = false
    var deferredUserInput: [UInt8] = []

    mutating func visibleOutput(_ output: [UInt8]) -> (output: [UInt8], finished: Bool) {
        guard !start.isEmpty else { return (output, false) }
        buffer += String(decoding: output, as: UTF8.self)
        var visible = ""
        var finished = false
        while !buffer.isEmpty {
            if !hiding {
                if let range = buffer.range(of: start) {
                    visible += String(buffer[..<range.lowerBound])
                    buffer = String(buffer[range.upperBound...])
                    hiding = true
                } else {
                    let retained = min(start.count, buffer.count)
                    visible += String(buffer.dropLast(retained))
                    buffer = String(buffer.suffix(retained))
                    break
                }
            } else if let range = buffer.range(of: end) {
                guard let terminator = buffer[range.upperBound...].firstIndex(of: "\u{0007}") else { break }
                buffer = String(buffer[buffer.index(after: terminator)...])
                visible += buffer
                buffer = ""
                finished = true
                break
            } else {
                buffer = String(buffer.suffix(end.count))
                break
            }
        }
        return (Array(visible.utf8), finished)
    }
}
