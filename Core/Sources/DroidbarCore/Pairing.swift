import Foundation

/// What `adb pair` reported.
public enum PairOutcome: Sendable, Equatable {
    /// The Device now trusts this Mac. `guid` is the adb service name it paired as, when printed.
    case paired(guid: String?)
    /// The pairing port answered but the code was wrong or the Device closed its pairing dialog.
    case wrongCode
    /// Anything else, with a sentence for the user.
    case failed(String)

    public var isPaired: Bool {
        if case .paired = self { return true }
        return false
    }

    public var message: String {
        switch self {
        case .paired: "Paired"
        case .wrongCode: "Wrong pairing code, or the pairing dialog on the Device was closed. Try again with a new code."
        case let .failed(text): text
        }
    }
}

/// A validated request for `adb pair <ip>:<port> <code>`.
public struct PairRequest: Sendable, Equatable {
    public var ip: String
    public var port: Int
    public var code: String

    /// Checks the Pair window's fields. Spaces inside the code are ignored ("123 456").
    public static func validate(ip: String, port: String, code: String) -> Result<PairRequest, PairInputError> {
        let ip = ip.trimmingCharacters(in: .whitespacesAndNewlines)
        guard AdbParser.isIPv4(ip) else { return .failure(.badIP) }
        guard let port = Int(port.trimmingCharacters(in: .whitespacesAndNewlines)), (1...65535).contains(port) else {
            return .failure(.badPort)
        }
        let code = code.filter { !$0.isWhitespace }
        guard code.count == 6, code.allSatisfy({ $0.isASCII && $0.isNumber }) else { return .failure(.badCode) }
        return .success(PairRequest(ip: ip, port: port, code: code))
    }

    public var arguments: [String] { ["pair", "\(ip):\(port)", code] }
}

public enum PairInputError: Error, Sendable, Equatable, CustomStringConvertible {
    case badIP, badPort, badCode

    public var description: String {
        switch self {
        case .badIP: "Enter the Device's IPv4 address."
        case .badPort: "Enter the pairing port shown on the Device (not the Wireless debugging port)."
        case .badCode: "Enter the 6-digit pairing code shown on the Device."
        }
    }
}

extension AdbParser {
    /// Classifies `adb pair` output. adb prints success on stdout and most failures on stderr,
    /// and its exit code is not reliable across versions, so the text decides.
    public static func parsePair(_ result: ProcessResult) -> PairOutcome {
        let text = result.output.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = text.lowercased()
        if let range = text.range(of: "Successfully paired to") {
            let rest = text[range.upperBound...]
            var guid: String?
            if let open = rest.range(of: "[guid="), let close = rest[open.upperBound...].firstIndex(of: "]") {
                guid = String(rest[open.upperBound..<close])
            }
            return .paired(guid: guid)
        }
        if lower.contains("wrong password") || lower.contains("incorrect") {
            return .wrongCode
        }
        if result.timedOut {
            return .failed("The pairing port did not answer. Check the IP and port, and keep the pairing dialog open on the Device.")
        }
        if lower.contains("protocol fault") || lower.contains("unable to start pairing client")
            || lower.contains("connection refused") || lower.contains("failed to connect") {
            return .failed("Could not reach the pairing port. Use the port shown under “Pair device with pairing code”, and keep that dialog open.")
        }
        if lower.contains("no route to host") || lower.contains("network is unreachable") || lower.contains("host is down") {
            return .failed("The Device is not reachable at that IP.")
        }
        return .failed(text.isEmpty ? "adb pair failed" : text)
    }
}
