import Foundation

/// Messages are padded to standard sizes before they are encrypted, so the size of what goes over the network doesn't say
/// how long a message is. The padding is spaces after the end of the JSON, which every reader ignores.
enum MessagePadding {
    static let smallStep = 256
    static let bigStep = 1_024
    static let limit = 4_096

    static func size(for length: Int) -> Int {
        let step = length <= limit ? smallStep : bigStep
        return max(step, ((length + step - 1) / step) * step)
    }

    static func padded(_ plain: Data) -> Data {
        plain + Data(repeating: 0x20, count: size(for: plain.count) - plain.count)
    }
}
