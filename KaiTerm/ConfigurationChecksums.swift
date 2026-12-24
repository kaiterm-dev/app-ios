import CryptoKit
import Foundation

func unsupportedOptionsChecksum(_ warnings: [String]) -> String {
    configurationChecksum(warnings.sorted())
}

private func configurationChecksum(_ value: Any) -> String {
    let data = canonicalJSON(value).data(using: .utf8) ?? Data()
    return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}

private func canonicalJSON(_ value: Any) -> String {
    switch value {
    case let dictionary as [String: Any]:
        return dictionary.keys.sorted().map { key in
            "\(jsonString(key)):\(canonicalJSON(dictionary[key] ?? NSNull()))"
        }.joined(separator: ",").wrapped(prefix: "{", suffix: "}")
    case let array as [Any]:
        return array.map(canonicalJSON).joined(separator: ",").wrapped(prefix: "[", suffix: "]")
    case let string as String:
        return jsonString(string)
    case let number as NSNumber:
        return number.objCType.pointee == 99 ? (number.boolValue ? "true" : "false") : number.stringValue
    case _ as NSNull:
        return "null"
    default:
        return jsonString(String(describing: value))
    }
}

private func jsonString(_ value: String) -> String {
    guard let data = try? JSONSerialization.data(withJSONObject: [value]),
          let encoded = String(data: data, encoding: .utf8) else { return "\"\"" }
    return String(encoded.dropFirst().dropLast())
}

private extension String {
    func wrapped(prefix: String, suffix: String) -> String {
        prefix + self + suffix
    }
}
