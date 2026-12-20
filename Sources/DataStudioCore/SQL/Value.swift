import Foundation

/// One cell as the server sent it (text protocol): text, raw bytes for binary columns, or NULL.
public enum Value: Sendable, Hashable {
    case null, text(String), bytes(Data)
}

public enum SSLMode: String, Codable, Sendable {
    case off, required, verifyCA
}
