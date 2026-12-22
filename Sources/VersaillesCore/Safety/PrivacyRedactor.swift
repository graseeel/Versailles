import Foundation

/// A category of sensitive content recognized before evidence leaves the machine.
public enum RedactionCategory: String, Sendable, Hashable, Codable, CaseIterable {
    case paymentCard
    case secureFieldValue
    case apiKey
    case privateKey
    case bearerToken
    case basicAuth
    case credentialedURL
    case jwt
    case sessionCookie
    case otp
    case governmentID
    case emailAddress
    case phoneNumber
    case postalAddress
    case personName
    case monetaryAmount
    case userDefined
}

/// Counts and categories of redactions. It never contains the sensitive values themselves.
public struct RedactionReport: Sendable, Hashable, Codable {
    public var replacements: Int
    public var categories: Set<RedactionCategory>

    public init(replacements: Int, categories: Set<RedactionCategory>) {
        self.replacements = replacements
        self.categories = categories
    }

    static let empty = RedactionReport(replacements: 0, categories: [])

    mutating func merge(_ other: RedactionReport) {
        replacements += other.replacements
        categories.formUnion(other.categories)
    }

    func merged(_ other: RedactionReport) -> RedactionReport {
        var copy = self
        copy.merge(other)
        return copy
    }
}

/// Redacted text plus its non-sensitive redaction report.
public struct RedactedText: Sendable, Hashable, Codable {
    public var text: String
    public var report: RedactionReport

    public init(text: String, report: RedactionReport) {
        self.text = text
        self.report = report
    }
}

/// Versioned privacy-redaction configuration. Locked categories are fail-closed.
public struct PrivacyRedactionConfiguration: Sendable, Hashable, Codable {
    public var enabledCategories: Set<RedactionCategory>
    public var lockedCategories: Set<RedactionCategory>
    public var additionalSensitiveTerms: [String]
    public var strictMode: Bool

    public init(
        enabledCategories: Set<RedactionCategory>,
        lockedCategories: Set<RedactionCategory>,
        additionalSensitiveTerms: [String],
        strictMode: Bool
    ) {
        self.enabledCategories = enabledCategories
        self.lockedCategories = lockedCategories
        self.additionalSensitiveTerms = additionalSensitiveTerms
        self.strictMode = strictMode
    }

    /// The conservative default configuration defined by the safety policy.
    public static let `default` = PrivacyRedactionConfiguration(
        enabledCategories: [
            .paymentCard, .secureFieldValue, .apiKey, .privateKey, .bearerToken, .basicAuth,
            .credentialedURL, .jwt, .sessionCookie, .otp, .governmentID, .userDefined,
        ],
        lockedCategories: [
            .paymentCard, .secureFieldValue, .apiKey, .privateKey, .bearerToken, .basicAuth,
            .credentialedURL, .jwt, .sessionCookie, .otp,
        ],
        additionalSensitiveTerms: [],
        strictMode: false
    )
}

/// A transcript after privacy redaction.
public struct RedactedTranscript: Sendable, Hashable, Codable {
    public var transcript: Transcript
    public var report: RedactionReport

    public init(transcript: Transcript, report: RedactionReport) {
        self.transcript = transcript
        self.report = report
    }
}

/// An accessibility snapshot after privacy redaction.
public struct RedactedAccessibilitySnapshot: Sendable, Hashable, Codable {
    public var snapshot: AccessibilitySnapshot
    public var report: RedactionReport

    public init(snapshot: AccessibilitySnapshot, report: RedactionReport) {
        self.snapshot = snapshot
        self.report = report
    }
}

/// OCR text associated with a normalized rectangle in the image that would be sent to a provider.
public struct RecognizedTextRegion: Sendable, Hashable, Codable {
    public var text: String
    public var frame: Rect

    public init(text: String, frame: Rect) {
        self.text = text
        self.frame = frame
    }
}

/// One opaque image mask in normalized image coordinates.
public struct RedactionMask: Sendable, Hashable, Codable {
    public var rect: Rect
    public var category: RedactionCategory

    public init(rect: Rect, category: RedactionCategory) {
        self.rect = rect
        self.category = category
    }
}

/// The platform-independent plan used by the platform layer to paint image masks.
public struct ImageRedactionPlan: Sendable, Hashable, Codable {
    public var masks: [RedactionMask]

    public init(masks: [RedactionMask]) {
        self.masks = masks
    }
}

/// Portable privacy redactor for text, transcripts, accessibility trees and OCR-derived image masks.
public struct PrivacyRedactor: Sendable {
    public var configuration: PrivacyRedactionConfiguration
    private let knownSecrets: [Secret]
    private let enabledCache = EnabledCategoriesCache()

    private static let mandatoryCategories: Set<RedactionCategory> = [
        .paymentCard, .secureFieldValue, .apiKey, .privateKey, .bearerToken, .basicAuth,
        .credentialedURL, .jwt, .sessionCookie, .otp,
    ]

    private static let strictOptionalCategories: Set<RedactionCategory> = [
        .emailAddress, .phoneNumber, .postalAddress, .personName, .monetaryAmount,
    ]

    private static let orderedCategories: [RedactionCategory] = [
        .privateKey, .credentialedURL, .jwt, .bearerToken, .basicAuth, .sessionCookie,
        .apiKey, .otp, .paymentCard, .governmentID, .emailAddress, .phoneNumber,
        .postalAddress, .personName, .monetaryAmount, .userDefined,
    ]

    public init(configuration: PrivacyRedactionConfiguration = .default, knownSecrets: [Secret] = []) {
        self.configuration = configuration
        self.knownSecrets = knownSecrets
    }

    /// Resolves which ordered categories are enabled for a configuration.
    /// `PrivacyRedactor` instances are typically reused for many strings (the
    /// planner redacts a whole snapshot through one instance), and resolving
    /// this probes several sets per category, so the result is cached by
    /// configuration value in `EnabledCategoriesCache`.
    private static func resolvedEnabledCategories(
        for configuration: PrivacyRedactionConfiguration
    ) -> [RedactionCategory] {
        orderedCategories.filter { category in
            if mandatoryCategories.contains(category) { return true }
            if configuration.lockedCategories.contains(category) { return true }
            if configuration.enabledCategories.contains(category) { return true }
            return configuration.strictMode && strictOptionalCategories.contains(category)
        }
    }

    /// Lock-guarded memo of `resolvedEnabledCategories`, keyed by the whole
    /// configuration value: mutating `configuration` after init simply misses
    /// the cache and resolves again, so results always reflect the live value.
    private final class EnabledCategoriesCache: @unchecked Sendable {
        private let lock = NSLock()
        private var cachedConfiguration: PrivacyRedactionConfiguration?
        private var cachedCategories: [RedactionCategory] = []

        func enabledCategories(for configuration: PrivacyRedactionConfiguration) -> [RedactionCategory] {
            lock.lock()
            defer { lock.unlock() }
            if cachedConfiguration == configuration {
                return cachedCategories
            }
            let resolved = PrivacyRedactor.resolvedEnabledCategories(for: configuration)
            cachedConfiguration = configuration
            cachedCategories = resolved
            return resolved
        }
    }

    /// Redacts sensitive shapes from free text. The result is suitable for provider evidence, not for logs by itself.
    public func redactText(_ text: String) -> RedactedText {
        // Cheap shortcut: patterns are only attempted when the text carries a
        // character or literal every match of that pattern must contain (digit,
        // `@`, `:`/`=` for key-value shapes, a key prefix, ...). Texts with no
        // possible match, no known secrets and no user-defined terms are
        // returned untouched. The prefilter is necessary-condition only: when
        // it says "possible" the original regex still decides, so the output
        // is identical to running every pattern.
        let prefilter = RedactionPrefilter(text)
        let hasKnownSecrets = knownSecrets.contains { !$0.reveal().isEmpty }
        let hasUserTerms = configuration.additionalSensitiveTerms.contains { !$0.isEmpty }
        // Enabled categories are resolved once per configuration value (see
        // EnabledCategoriesCache) instead of probing sets on every call.
        let enabledCategories = enabledCache.enabledCategories(for: configuration)
        guard hasKnownSecrets || hasUserTerms
            || enabledCategories.contains(where: { prefilter.couldMatch($0) })
        else {
            return RedactedText(text: text, report: .empty)
        }

        var working = text
        var report = RedactionReport.empty

        let known = SecretPatternMatcher.redactKnownSecrets(in: working, secrets: knownSecrets)
        working = known.text
        report.merge(known.report)

        for category in enabledCategories where category == .userDefined || prefilter.couldMatch(category) {
            if category == .userDefined {
                for term in configuration.additionalSensitiveTerms where !term.isEmpty {
                    let count = working.components(separatedBy: term).count - 1
                    guard count > 0 else { continue }
                    working = working.replacingOccurrences(of: term, with: placeholder(for: category))
                    report.replacements += count
                    report.categories.insert(.userDefined)
                }
                continue
            }

            let redacted: RedactedText
            if category == .paymentCard {
                redacted = redactPaymentCards(in: working)
            } else if let regex = compiledPattern(for: category) {
                redacted = redactPattern(regex, category: category, in: working)
            } else {
                redacted = RedactedText(text: working, report: .empty)
            }
            working = redacted.text
            report.merge(redacted.report)
        }

        return RedactedText(text: working, report: report)
    }

    /// Redacts the text of a transcript while preserving timing, locale, confidence and provenance.
    public func redactTranscript(_ transcript: Transcript) -> RedactedTranscript {
        let redacted = redactText(transcript.text)
        var copy = transcript
        copy.text = redacted.text
        return RedactedTranscript(transcript: copy, report: redacted.report)
    }

    /// Redacts user-visible text in an accessibility snapshot while preserving structure, geometry and state.
    public func redactAccessibilitySnapshot(_ snapshot: AccessibilitySnapshot) -> RedactedAccessibilitySnapshot {
        var report = RedactionReport.empty
        var windowTitle = snapshot.windowTitle
        if let title = windowTitle {
            let redacted = redactText(title)
            windowTitle = redacted.text
            report.merge(redacted.report)
        }

        let elements = snapshot.elements.map { element -> ScreenElement in
            var copy = element
            // The secure classification only changes the outcome for a present
            // value (drop it instead of redacting it); with no value both
            // branches leave the element untouched, so skip the evidence scan.
            if copy.value != nil && isSecureElement(element) {
                copy.value = nil
                report.replacements += 1
                report.categories.insert(.secureFieldValue)
            } else if let value = copy.value {
                let redacted = redactText(value)
                copy.value = redacted.text
                report.merge(redacted.report)
            }

            if let title = copy.title {
                let redacted = redactText(title)
                copy.title = redacted.text
                report.merge(redacted.report)
            }
            if let label = copy.label {
                let redacted = redactText(label)
                copy.label = redacted.text
                report.merge(redacted.report)
            }
            if let placeholder = copy.placeholder {
                let redacted = redactText(placeholder)
                copy.placeholder = redacted.text
                report.merge(redacted.report)
            }
            if let help = copy.help {
                let redacted = redactText(help)
                copy.help = redacted.text
                report.merge(redacted.report)
            }
            return copy
        }

        let redactedSnapshot = AccessibilitySnapshot(
            app: snapshot.app,
            windowTitle: windowTitle,
            elements: elements,
            capturedAt: snapshot.capturedAt,
            truncated: snapshot.truncated || snapshot.offscreenLeftOut == true,
            focusedElement: snapshot.focusedElement
        )
        return RedactedAccessibilitySnapshot(snapshot: redactedSnapshot, report: report)
    }

    /// Produces normalized masks for OCR regions whose text matches enabled sensitive categories.
    public func planImageRedactions(_ regions: [RecognizedTextRegion]) -> ImageRedactionPlan {
        var masks: [RedactionMask] = []
        for region in regions {
            let redacted = redactText(region.text)
            guard redacted.report.replacements > 0 else { continue }
            for category in redacted.report.categories.sorted(by: { $0.rawValue < $1.rawValue }) {
                masks.append(RedactionMask(rect: region.frame, category: category))
            }
        }
        return ImageRedactionPlan(masks: masks)
    }

    private func isEnabled(_ category: RedactionCategory) -> Bool {
        if Self.mandatoryCategories.contains(category) { return true }
        if configuration.lockedCategories.contains(category) { return true }
        if configuration.enabledCategories.contains(category) { return true }
        return configuration.strictMode && Self.strictOptionalCategories.contains(category)
    }

    private func placeholder(for category: RedactionCategory) -> String {
        switch category {
        case .paymentCard: return "<redacted:credit-card>"
        case .secureFieldValue: return "<redacted:secure-field>"
        case .apiKey: return "<redacted:api-key>"
        case .privateKey: return "<redacted:private-key>"
        case .bearerToken: return "<redacted:bearer-token>"
        case .basicAuth: return "<redacted:basic-auth>"
        case .credentialedURL: return "<redacted:credentialed-url>"
        case .jwt: return "<redacted:jwt>"
        case .sessionCookie: return "<redacted:session-cookie>"
        case .otp: return "<redacted:otp>"
        case .governmentID: return "<redacted:government-id>"
        case .emailAddress: return "<redacted:email>"
        case .phoneNumber: return "<redacted:phone>"
        case .postalAddress: return "<redacted:address>"
        case .personName: return "<redacted:person>"
        case .monetaryAmount: return "<redacted:monetary-amount>"
        case .userDefined: return "<redacted:user-defined>"
        }
    }

    /// The precompiled pattern for a category, compiled once in
    /// `SecretPatternMatcher` and shared by every redactor instance.
    private func compiledPattern(for category: RedactionCategory) -> NSRegularExpression? {
        switch category {
        case .privateKey: return SecretPatternMatcher.privateKeyRegex
        case .credentialedURL: return SecretPatternMatcher.credentialedURLRegex
        case .jwt: return SecretPatternMatcher.jwtRegex
        case .bearerToken: return SecretPatternMatcher.bearerTokenRegex
        case .basicAuth: return SecretPatternMatcher.basicAuthRegex
        case .sessionCookie: return SecretPatternMatcher.sessionCookieRegex
        case .apiKey: return SecretPatternMatcher.apiKeyRegex
        case .otp: return SecretPatternMatcher.otpRegex
        case .governmentID: return SecretPatternMatcher.governmentIDRegex
        case .emailAddress: return SecretPatternMatcher.emailRegex
        case .phoneNumber: return SecretPatternMatcher.phoneNumberRegex
        case .postalAddress: return SecretPatternMatcher.postalAddressRegex
        case .personName: return SecretPatternMatcher.personNameRegex
        case .monetaryAmount: return SecretPatternMatcher.monetaryAmountRegex
        case .paymentCard, .secureFieldValue, .userDefined: return nil
        }
    }

    private func redactPattern(_ regex: NSRegularExpression?, category: RedactionCategory, in text: String) -> RedactedText {
        let result = SecretPatternMatcher.replacingMatches(
            regex: regex,
            in: text,
            template: placeholder(for: category)
        )
        guard result.count > 0 else { return RedactedText(text: text, report: .empty) }
        return RedactedText(
            text: result.text,
            report: RedactionReport(replacements: result.count, categories: [category])
        )
    }

    private func redactPaymentCards(in text: String) -> RedactedText {
        let matches = SecretPatternMatcher.paymentCardMatches(in: text)
        guard !matches.isEmpty else { return RedactedText(text: text, report: .empty) }
        var redacted = text
        for match in matches.reversed() {
            guard let range = Range(match.range, in: redacted) else { continue }
            redacted.replaceSubrange(range, with: placeholder(for: .paymentCard))
        }
        return RedactedText(
            text: redacted,
            report: RedactionReport(replacements: matches.count, categories: [.paymentCard])
        )
    }

    private func isSecureElement(_ element: ScreenElement) -> Bool {
        SafetyTextAnalysis.isSecureElementEvidence(element)
    }
}

/// Necessary-condition prefilter for the redaction patterns.
///
/// Computed in one pass over the UTF-8 bytes (ASCII-lowercased copy for literal
/// searches; non-ASCII bytes are kept verbatim so accented literals such as
/// "código" still match), plus a single dispatch pass over that copy that sets
/// a flag for every literal some pattern must contain. `couldMatch` answers
/// whether a pattern *might* match: it is false only when a substring or
/// character every match must contain is absent, in which case the regex
/// provably cannot match and skipping it does not change the result. When it
/// answers true, the original regex decides.
///
/// Unicode digits (`\d` in ICU also matches non-ASCII decimal digits) are
/// counted with a scalar pass, but only when the text has non-ASCII bytes.
/// Case-insensitive ASCII literals could in theory be spelled with a character
/// that simple-case-folds to ASCII (long s U+017F -> s, Kelvin sign U+212A -> k);
/// those two scalars set `hasFoldExotic` and keep every word-literal category
/// eligible, preserving the original matches on such spellings.
private struct RedactionPrefilter {
    private var hasAt = false
    private var hasColonOrEquals = false
    private var hasDollar = false
    private var hasUppercase = false
    private var hasNonASCII = false
    private var digitCount = 0
    private var hasFoldExotic = false

    // Literal-presence flags, filled by the dispatch pass in `init`.
    private var hasBegin = false
    private var hasSchemeSeparator = false
    private var hasJWTMarker = false
    private var hasBearerWord = false
    private var hasTokenWord = false
    private var hasBasicWord = false
    private var hasSessionWord = false
    private var hasSIDWord = false
    private var hasCookieWord = false
    private var hasKeyShapePrefix = false
    private var hasKeyValueWord = false
    private var hasOTPWord = false
    private var hasMonetaryWord = false

    init(_ text: String) {
        var lower: [UInt8] = []
        lower.reserveCapacity(text.utf8.count)
        for byte in text.utf8 {
            switch byte {
            case 48...57: digitCount += 1 // 0-9
            case 64: hasAt = true // @
            case 58, 61: hasColonOrEquals = true // : =
            case 36: hasDollar = true // $
            case 65...90: hasUppercase = true
            default: break
            }
            if byte >= 128 {
                hasNonASCII = true
                lower.append(byte)
            } else if (65...90).contains(byte) {
                lower.append(byte + 32)
            } else {
                lower.append(byte)
            }
        }
        if hasNonASCII {
            for scalar in text.unicodeScalars where scalar.value > 127 {
                if CharacterSet.decimalDigits.contains(scalar) { digitCount += 1 }
                if scalar.value == 0x017F || scalar.value == 0x212A { hasFoldExotic = true }
            }
        }
        detectLiterals(in: lower)
    }

    func couldMatch(_ category: RedactionCategory) -> Bool {
        switch category {
        case .secureFieldValue, .userDefined:
            // No regex: secure values are dropped structurally, and user-defined
            // terms are literal replacements gated separately by the caller
            // (they can contain any character, so no prefilter applies).
            return false
        case .privateKey:
            return hasBegin || hasFoldExotic
        case .credentialedURL:
            // Needs "://" (in the scheme part) and "@"; both are ASCII
            // punctuation that case folding cannot produce.
            return hasAt && hasSchemeSeparator
        case .jwt:
            return hasJWTMarker || hasFoldExotic
        case .bearerToken:
            return hasBearerWord || hasTokenWord || hasFoldExotic
        case .basicAuth:
            return hasBasicWord || hasFoldExotic
        case .sessionCookie:
            return hasColonOrEquals && (hasSessionWord || hasSIDWord || hasCookieWord || hasFoldExotic)
        case .apiKey:
            return hasFoldExotic || hasKeyShapePrefix || (hasKeyValueWord && hasColonOrEquals)
        case .otp:
            return digitCount > 0 && (hasOTPWord || hasFoldExotic)
        case .paymentCard:
            // The pattern needs at least 12 digits: 11 digit groups plus the final digit.
            return digitCount >= 12
        case .governmentID, .phoneNumber, .postalAddress:
            return digitCount > 0
        case .emailAddress:
            return hasAt
        case .personName:
            return hasUppercase || hasNonASCII
        case .monetaryAmount:
            return digitCount > 0 && (hasDollar || hasNonASCII || hasMonetaryWord || hasFoldExotic)
        }
    }

    /// Single dispatch pass over the lowercased bytes: at each position only
    /// the literals starting with that byte are tested, so ordinary text pays
    /// one switch step per byte instead of one scan per literal.
    private mutating func detectLiterals(in lower: [UInt8]) {
        var index = 0
        while index < lower.count {
            switch lower[index] {
            case 58: // :
                if matches(at: index, in: lower, needle: Self.schemeSeparatorNeedle) { hasSchemeSeparator = true }
            case 98: // b
                if matches(at: index, in: lower, needle: Self.beginNeedle) { hasBegin = true }
                if matches(at: index, in: lower, needle: Self.bearerNeedle) { hasBearerWord = true }
                if matches(at: index, in: lower, needle: Self.basicNeedle) { hasBasicWord = true }
            case 101: // e
                if matches(at: index, in: lower, needle: Self.jwtNeedle) { hasJWTMarker = true }
                if matches(at: index, in: lower, needle: Self.eurosNeedle) { hasMonetaryWord = true }
            case 116: // t
                if matches(at: index, in: lower, needle: Self.tokenNeedle) { hasTokenWord = true }
            case 115: // s
                if matches(at: index, in: lower, needle: Self.sessionNeedle) { hasSessionWord = true }
                if matches(at: index, in: lower, needle: Self.sidNeedle) { hasSIDWord = true }
                if matches(at: index, in: lower, needle: Self.secretNeedle) { hasKeyValueWord = true }
                if matches(at: index, in: lower, needle: Self.securityNeedle) { hasOTPWord = true }
                if matches(at: index, in: lower, needle: Self.skDashNeedle) || matches(at: index, in: lower, needle: Self.skUnderscoreNeedle) { hasKeyShapePrefix = true }
            case 99: // c
                if matches(at: index, in: lower, needle: Self.cookieNeedle) { hasCookieWord = true }
                if matches(at: index, in: lower, needle: Self.codigoNeedle) || matches(at: index, in: lower, needle: Self.codigoAccentedNeedle) { hasOTPWord = true }
            case 97: // a
                if matches(at: index, in: lower, needle: Self.apiNeedle) { hasKeyValueWord = true }
                if matches(at: index, in: lower, needle: Self.accessNeedle) { hasKeyValueWord = true }
                if matches(at: index, in: lower, needle: Self.authNeedle) { hasKeyValueWord = true }
                if matches(at: index, in: lower, needle: Self.aizaNeedle) || matches(at: index, in: lower, needle: Self.akiaNeedle) || matches(at: index, in: lower, needle: Self.asiaNeedle) { hasKeyShapePrefix = true }
            case 112: // p
                if matches(at: index, in: lower, needle: Self.passwordNeedle) || matches(at: index, in: lower, needle: Self.passwdNeedle) { hasKeyValueWord = true }
                if matches(at: index, in: lower, needle: Self.pypiNeedle) { hasKeyShapePrefix = true }
            case 103: // g
                if matches(at: index, in: lower, needle: Self.ghNeedle) || matches(at: index, in: lower, needle: Self.glpatNeedle) || matches(at: index, in: lower, needle: Self.gskNeedle) || matches(at: index, in: lower, needle: Self.githubPatNeedle) { hasKeyShapePrefix = true }
            case 104: // h
                if matches(at: index, in: lower, needle: Self.hfNeedle) { hasKeyShapePrefix = true }
            case 110: // n
                if matches(at: index, in: lower, needle: Self.npmNeedle) { hasKeyShapePrefix = true }
            case 114: // r
                if matches(at: index, in: lower, needle: Self.rkNeedle) { hasKeyShapePrefix = true }
                if matches(at: index, in: lower, needle: Self.reaisNeedle) { hasMonetaryWord = true }
            case 120: // x
                if matches(at: index, in: lower, needle: Self.xoxNeedle) || matches(at: index, in: lower, needle: Self.xaiNeedle) { hasKeyShapePrefix = true }
            case 50: // 2
                if matches(at: index, in: lower, needle: Self.twoFactorNeedle) { hasOTPWord = true }
            case 111: // o
                if matches(at: index, in: lower, needle: Self.otpNeedle) { hasOTPWord = true }
            case 118: // v
                if matches(at: index, in: lower, needle: Self.verificationNeedle) { hasOTPWord = true }
            case 117: // u
                if matches(at: index, in: lower, needle: Self.usdNeedle) { hasMonetaryWord = true }
            case 100: // d
                if matches(at: index, in: lower, needle: Self.dollarsNeedle) { hasMonetaryWord = true }
            default:
                break
            }
            index += 1
        }
    }

    @inline(__always) private func matches(at index: Int, in lower: [UInt8], needle: [UInt8]) -> Bool {
        guard index + needle.count <= lower.count else { return false }
        var offset = 0
        while offset < needle.count {
            if lower[index + offset] != needle[offset] { return false }
            offset += 1
        }
        return true
    }

    private static let beginNeedle = Array("begin".utf8)
    private static let schemeSeparatorNeedle = Array("://".utf8)
    private static let jwtNeedle = Array("eyj".utf8)
    private static let bearerNeedle = Array("bearer".utf8)
    private static let tokenNeedle = Array("token".utf8)
    private static let basicNeedle = Array("basic".utf8)
    private static let sessionNeedle = Array("session".utf8)
    private static let sidNeedle = Array("sid".utf8)
    private static let cookieNeedle = Array("cookie".utf8)
    private static let apiNeedle = Array("api".utf8)
    private static let accessNeedle = Array("access".utf8)
    private static let authNeedle = Array("auth".utf8)
    private static let secretNeedle = Array("secret".utf8)
    private static let passwordNeedle = Array("password".utf8)
    private static let passwdNeedle = Array("passwd".utf8)
    private static let skDashNeedle = Array("sk-".utf8)
    private static let skUnderscoreNeedle = Array("sk_".utf8)
    private static let rkNeedle = Array("rk_".utf8)
    private static let githubPatNeedle = Array("github_pat_".utf8)
    private static let ghNeedle = Array("gh".utf8)
    private static let glpatNeedle = Array("glpat-".utf8)
    private static let hfNeedle = Array("hf_".utf8)
    private static let npmNeedle = Array("npm_".utf8)
    private static let pypiNeedle = Array("pypi-".utf8)
    private static let aizaNeedle = Array("aiza".utf8)
    private static let akiaNeedle = Array("akia".utf8)
    private static let asiaNeedle = Array("asia".utf8)
    private static let xoxNeedle = Array("xox".utf8)
    private static let gskNeedle = Array("gsk_".utf8)
    private static let xaiNeedle = Array("xai-".utf8)
    private static let otpNeedle = Array("otp".utf8)
    private static let twoFactorNeedle = Array("2fa".utf8)
    private static let verificationNeedle = Array("verification".utf8)
    private static let securityNeedle = Array("security".utf8)
    private static let codigoNeedle = Array("codigo".utf8)
    private static let codigoAccentedNeedle = Array("código".utf8)
    private static let reaisNeedle = Array("reais".utf8)
    private static let usdNeedle = Array("usd".utf8)
    private static let dollarsNeedle = Array("dollars".utf8)
    private static let eurosNeedle = Array("euros".utf8)
}
