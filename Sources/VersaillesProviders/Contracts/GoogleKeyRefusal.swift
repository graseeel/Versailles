import Foundation

/// Google answers a wrong or expired API key with HTTP 400 (`INVALID_ARGUMENT`, reason `API_KEY_INVALID`), not
/// 401. Read as a plain 400 it is a refused request: the person was never told to check the key, and the text
/// model was asked a second time without its thinking level. Measured against the live API on 22/12/2026.
public enum GoogleKeyRefusal: Sendable {
    /// 401 for Google's bad-key answer; any other status as it is.
    public static func status(_ status: Int, body: String) -> Int {
        guard status == 400 else { return status }
        let marks = ["API_KEY_INVALID", "API key not valid", "API key expired"]
        return marks.contains(where: body.contains) ? 401 : status
    }
}
