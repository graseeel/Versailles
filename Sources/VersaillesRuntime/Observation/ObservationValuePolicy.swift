import Foundation
import VersaillesCore

/// Result of applying the fail-safe value exposure policy across an entire accessibility snapshot.
struct ObservationValueClassification: Sendable {
    /// Elements whose `value` must be hidden as `<hidden len=N>` in planner-facing snapshots
    /// and flagged as secret/hidden in `ObservationMetadata` for the safety gate.
    var hiddenElementIDs: Set<ElementID>
    /// Elements the safety gate must treat as secure (password-like) fields. Always a subset of
    /// `hiddenElementIDs`: hiding a value is privacy, treating a field as secure blocks typing and keys
    /// (rule N1). An allowlisted editable field whose ONLY reason to be hidden is the lack of a textual
    /// label (the body of a new note, a TextEdit document) is hidden but NOT secure: missing a label is
    /// not evidence of a password. Secure role/subrole, secret signals on the element, its ancestors or
    /// siblings, mask-only hints or values, and unknown/custom editable roles stay secure.
    var secureElementIDs: Set<ElementID>
    /// Elements treated as non-editable known roles whose `value` remains exposed after
    /// passing through `PrivacyRedactor`.
    var nonEditableElementIDs: Set<ElementID>
}

/// Single, testable source of truth for the fail-safe editable-value allowlist and multilingual
/// secret-field signal list (OBS2b / OBS2c / OBS2d / OBS2f / OBS6b).
///
/// Policy:
/// - Editable elements expose `value` to the router/planner ONLY when ALL hold:
///   1. `rawRole` is in `allowlistedEditableRawRoles` (`AXTextField`, `AXTextArea`,
///      `AXSearchField`, `AXComboBox`);
///   2. neither `rawRole` nor `subrole` carries secure-field evidence;
///   3. the element has a textual label (containing at least one alphabetic scalar — empty,
///      whitespace, symbol-only, or emoji-only labels fail closed);
///   4. no secret signal appears on the element itself (`title`, `label`, `placeholder`, `help`),
///      any ancestor all the way to the root, or its siblings (same `parent` group; for flat
///      `parent == nil` snapshots, both preceding and following neighbors up to and including
///      the adjacent editable elements so e.g. `[Password, Confirm]` hides `Confirm`).
/// - Unknown/custom roles fail closed (value hidden as `<hidden len=N>`).
/// - Hidden is not the same as secure: `secureElementIDs` drops the editable
///   fields hidden only because they have no textual label. Everything else that is hidden stays secure.
/// - Known non-editable roles (such as `AXStaticText`) keep `value`, passed through `PrivacyRedactor`.
/// - Label matching is defense in depth: the strong guarantee comes from role, subrole, and the
///   editable-role allowlist. Before both Latin and non-Latin matching, text goes through one
///   unified normalization pipeline (NFKC, `Cf` format-control stripping including soft hyphen,
///   case/diacritic folding, conservative Cyrillic/Greek homoglyph folding for Latin labels, and
///   a secondary form collapsing isolated letters separated by space/dot/hyphen/underscore).
enum ObservationValuePolicy {
    // MARK: - Role allowlist & classification

    /// Raw AX roles whose `value` may be exposed when every allowlist condition passes.
    static let allowlistedEditableRawRoles: Set<String> = [
        "axtextfield",
        "axtextarea",
        "axsearchfield",
        "axcombobox",
    ]

    /// Known non-editable roles whose `value` stays visible after `PrivacyRedactor` redaction
    /// (unless their raw role/subrole carries secure evidence or value-editing actions exist).
    static let knownNonEditableRoles: Set<ElementRole> = [
        .button, .link, .checkbox, .radio, .menuItem, .menu, .menuBar, .tab,
        .list, .row, .cell, .image, .staticText, .window, .group, .toolbar,
        .scrollArea, .popUpButton, .slider,
    ]

    /// Expected standard raw AX roles paired with known non-editable `ElementRole` cases.
    /// Any custom `rawRole` outside this set is treated as unknown and fails closed.
    static let knownNonEditableRawRoles: Set<String> = [
        "axbutton", "axlink", "axcheckbox", "axradiobutton", "axmenuitem",
        "axmenu", "axmenubar", "axtab", "axlist", "axoutline", "axtable",
        "axrow", "axcell", "aximage", "axstatictext", "axwindow", "axgroup",
        "axtoolbar", "axscrollarea", "axpopupbutton", "axslider", "axincrementor",
        "axheading", "axdisclosuretriangle", "axprogressbar", "axbusyindicator",
        "axvalueindicator", "axsplitter", "axsplitgroup", "axtabgroup",
        "axradiogroup", "axsheet", "axdrawer", "axpopover", "axwebarea",
    ]

    /// Actions indicating a control accepts direct text/value mutation even if its role is unusual.
    static let editableActions: Set<String> = [
        "axsetvalue", "axinserttext", "axdelete",
    ]

    /// Secure-role substrings checked on separator-stripped `rawRole`/`subrole` strings.
    static let secureRoleSubstrings: [String] = [
        "securetext", "securefield", "secureedit", "secureinput", "secureentry",
        "securebox", "passwordfield", "passwordtext", "passwordinput", "passcodefield",
        "pinfield", "otpfield", "secretfield",
    ]

    /// Secure-role tokens checked on normalized `rawRole`/`subrole` tokens.
    static let secureRoleTokens: Set<String> = [
        "secure", "password", "passwd", "passcode", "secret",
    ]

    // MARK: - Multilingual secret signal list (pt, en, es, fr, de, it, nl, ja, zh, ko, ru, ar, hi)

    /// Emoji and symbol markers that denote secret/credential fields.
    static let secretEmojiMarkers: [String] = [
        "🔒", "🔐", "🔏", "🔑", "🗝", "🛡", "🪪",
    ]

    /// Multi-word Latin secret phrases (case- and diacritic-folded, lowercased).
    /// Matched both as contiguous token sequences and in compacted form (e.g. `motdepasse`).
    static let latinSecretPhrases: [String] = [
        // pt (BR & PT)
        "palavra passe", "codigo de verificacao", "codigo de seguranca", "codigo unico",
        "codigo de recuperacao", "chave privada", "chave secreta", "chave api",
        "chave de api", "chave de acesso", "frase secreta", "frase de recuperacao",
        "numero do cartao", "conta bancaria", "senha atual", "nova senha",
        // en
        "verification code", "security code", "one time code", "one time password",
        "auth code", "authentication code", "login code", "recovery code", "backup code",
        "api key", "access key", "private key", "secret key", "encryption key",
        "ssh key", "signing key", "auth key", "master key", "client secret",
        "seed phrase", "recovery phrase", "card number", "security answer", "two factor",
        // es
        "codigo de verificacion", "codigo de seguridad", "codigo de acceso",
        "llave privada", "llave secreta", "clave secreta", "clave privada",
        "clave de acceso", "frase semilla", "numero de tarjeta",
        // fr
        "mot de passe", "code secret", "code de verification", "code de securite",
        "cle privee", "cle secrete", "cle api", "phrase de recuperation",
        "carte bancaire", "code unique",
        // de
        "privater schlussel", "api schlussel", "geheimer schlussel",
        // it
        "codice di verifica", "codice di sicurezza", "chiave privata",
        "chiave segreta", "parola chiave", "parola d ordine", "frase segreta",
        "carta di credito",
        // nl
        "geheime sleutel", "eenmalig wachtwoord", "api sleutel",
    ]

    /// Single Latin secret tokens (exact token match after camelCase & letter/digit splitting,
    /// so `Password123`, `Senha:`, `PIN_code`, `CVV2`, `OTP`, `2FA` match while `Pineapple`,
    /// `Shipping`, `Typing`, `Opinion`, `Tango` do not).
    static let latinSecretTokens: Set<String> = [
        // pt
        "senha", "codigo", "chave", "segredo", "secreto", "secreta",
        "credencial", "credenciais", "cartao", "iban",
        // en
        "password", "passwd", "pwd", "passcode", "passphrase", "pin", "pincode",
        "secret", "secrets", "token", "tokens", "otp", "totp", "2fa", "mfa",
        "cvv", "cvc", "cvn", "cid", "csc", "apikey", "bearer",
        "credential", "credentials", "mnemonic", "auth", "authentication",
        "authenticator", "twofactor",
        // es
        "contrasena", "contrasenia", "clave", "llave", "tarjeta",
        // fr
        "motdepasse", "cle", "jeton", "identifiant",
        // de
        "passwort", "kennwort", "zugangscode", "sicherheitscode", "bestatigungscode",
        "geheim", "geheimnis", "geheimzahl", "schlussel", "kreditkarte",
        "wiederherstellungscode", "einmalpasswort", "tan",
        // it
        "codice", "chiave", "segreto", "credenziale", "credenziali",
        // nl
        "wachtwoord", "paswoord", "toegangscode", "verificatiecode", "beveiligingscode",
        "sleutel", "privesleutel", "creditcard",
        // shared
        "palavrapasse", "onetimecode", "verificationcode", "securitycode",
        "privatekey", "secretkey", "accesskey", "passkey", "paroladordine",
    ]

    /// Strong unambiguous Latin substrings matched anywhere inside normalized lowercased text
    /// (catches concatenated/ALLCAPS/PascalCase labels such as `USERPASSWORD`, `XMLPassword`,
    /// `Passwortfeld`, `Wachtwoordveld`, `senhanova`). Short ambiguous terms (`pin`, `tan`, `cle`,
    /// `cid`, `csc`, `cvn`) stay exact-token-only to keep benign labels (`Pineapple`, `Shipping`,
    /// `Typing`, `Tango`) exposed.
    static let latinStrongSubstrings: [String] = [
        "password", "passwd", "pwd", "passcode", "passphrase", "passwort", "kennwort",
        "contrasena", "contrasenia", "motdepasse", "palavrapasse",
        "wachtwoord", "paswoord", "senha", "secret", "segredo",
        "credencial", "credential", "authentication", "authenticator",
        "twofactor", "apikey", "pincode", "token", "totp", "passkey",
        "verificatiecode", "beveiligingscode", "sicherheitscode", "bestatigungscode",
        "zugangscode", "wiederherstellungscode", "einmalpasswort",
        "geheimzahl", "geheimnis", "paroladordine",
        "clave", "llave", "chave", "codigo", "codice", "schlussel", "sleutel",
    ]

    /// Non-Latin secret substrings (ja, zh, ko, ru, ar, hi) matched after NFKC normalization,
    /// Arabic diacritic/tatweel stripping, and lowercasing.
    static let nonLatinSecretSubstrings: [String] = [
        // ja
        "パスワード", "暗証番号", "秘密鍵", "秘密", "シークレット", "トークン",
        "認証コード", "確認コード", "セキュリティコード", "ワンタイム", "パスコード",
        "合言葉", "鍵", "カード番号",
        // zh (simplified & traditional)
        "密码", "密碼", "口令", "验证码", "驗證碼", "安全码", "安全碼",
        "密钥", "密鑰", "私钥", "私鑰", "秘密", "令牌", "一次性密码",
        "动态密码", "動態密碼", "通行码", "卡号", "卡號", "恢复短语",
        // ko
        "비밀번호", "암호", "패스워드", "인증번호", "인증코드", "보안코드",
        "개인키", "비밀키", "비밀", "토큰", "일회용", "핀번호", "보안", "카드번호",
        // ru
        "пароль", "код подтверждения", "код безопасности", "секрет",
        "секретный", "ключ", "приватный ключ", "токен", "одноразовый",
        "пинкод", "пин", "пассфраза",
        // ar (pre-normalized: no diacritics/tatweel, alef folded to ا)
        "كلمة المرور", "كلمة السر", "رمز التحقق", "رمز الامان",
        "رمز سري", "رقم سري", "سري", "مفتاح خاص", "مفتاح سري", "مفتاح", "توكن",
        "رمز",
        // hi
        "पासवर्ड", "सत्यापन कोड", "सुरक्षा कोड", "निजी कुंजी", "गुप्त",
        "ओटीपी", "पिन", "कोड", "टोकन", "कुंजी", "सीक्रेट", "क्रेडेंशियल",
    ]

    /// The signs of a list by their first byte, to tell in one pass over a text that it holds none of them.
    ///
    /// `String.contains` compares letter by letter and walks the text again for every sign, and a single accent made a
    /// text pay for every sign of every alphabet. Texts equal letter by letter have the same canonical decomposition, so
    /// a text without the bytes of a decomposed sign does not hold it. This only ever answers "none here": a text that
    /// may hold a sign is compared as before.
    struct SignIndex: Sendable {
        private let signsByFirstByte: [[[UInt8]]]

        init(_ signs: [String]) {
            var table = [[[UInt8]]](repeating: [], count: 256)
            for sign in signs {
                let bytes = Array(sign.decomposedStringWithCanonicalMapping.utf8)
                guard let first = bytes.first else { continue }
                table[Int(first)].append(bytes)
            }
            signsByFirstByte = table
        }

        func mayBeIn(_ text: String) -> Bool {
            var decomposed = text.utf8.allSatisfy { $0 < 0x80 } ? text : text.decomposedStringWithCanonicalMapping
            return decomposed.withUTF8 { bytes in
                for start in bytes.indices {
                    for sign in signsByFirstByte[Int(bytes[start])]
                        where sign.count <= bytes.count - start && sign.indices.allSatisfy({ bytes[start + $0] == sign[$0] }) {
                        return true
                    }
                }
                return false
            }
        }
    }

    static let emojiAndNonLatinIndex = SignIndex(secretEmojiMarkers + nonLatinSecretSubstrings)
    static let latinStrongIndex = SignIndex(latinStrongSubstrings)

    // Precompiled phrase lookup tables built once to avoid per-element splitting (OBS6b).
    private static let phrasesByFirstToken: [String: [[String]]] = {
        var table: [String: [[String]]] = [:]
        for phrase in latinSecretPhrases {
            let tokens = phrase.split(separator: " ").map(String.init)
            guard let first = tokens.first else { continue }
            table[first, default: []].append(tokens)
        }
        return table
    }()

    private static let compactedPhraseTokens: Set<String> = {
        var set: Set<String> = []
        for phrase in latinSecretPhrases {
            let joined = phrase.split(separator: " ").joined()
            if !joined.isEmpty {
                set.insert(joined)
            }
        }
        return set
    }()

    // MARK: - Formatting

    /// Serializes a hidden value while keeping its character length for planner verification.
    static func hiddenValueMarker(for value: String) -> String {
        "<hidden len=\(value.count)>"
    }

    // MARK: - Snapshot & element classification

    static func classify(_ snapshot: AccessibilitySnapshot) -> ObservationValueClassification {
        let elements = snapshot.elements
        let count = elements.count
        guard count > 0 else {
            return ObservationValueClassification(hiddenElementIDs: [], secureElementIDs: [], nonEditableElementIDs: [])
        }

        // Per-snapshot string cache so repeated labels/roles/values are analyzed once (OBS6b).
        var textSignalCache: [String: Bool] = [:]
        var secureRoleCache: [String: Bool] = [:]
        textSignalCache.reserveCapacity(min(count, 512))

        func cachedContainsSecret(_ text: String?) -> Bool {
            guard let text, !text.isEmpty else { return false }
            if let hit = textSignalCache[text] { return hit }
            let result = containsSecretSignal(text)
            textSignalCache[text] = result
            return result
        }

        func cachedIsSecureRole(_ rawRole: String, _ subrole: String?) -> Bool {
            let key: String
            if let subrole, !subrole.isEmpty {
                key = "\(rawRole)\u{0}\(subrole)"
            } else {
                key = rawRole
            }
            if let hit = secureRoleCache[key] { return hit }
            let result = isSecureRoleOrSubrole(rawRole: rawRole, subrole: subrole)
            secureRoleCache[key] = result
            return result
        }

        // Index elements, parents, and per-element flags in a single linear pass.
        var indexByID: [ElementID: Int] = [:]
        indexByID.reserveCapacity(count)

        var isEditable = [Bool](repeating: false, count: count)
        var isNonEditable = [Bool](repeating: false, count: count)
        var isSecureRole = [Bool](repeating: false, count: count)
        var hasOwnSecret = [Bool](repeating: false, count: count)
        var hasLabelSecret = [Bool](repeating: false, count: count)
        var hasLabelText = [Bool](repeating: false, count: count)
        var parentIndices = [Int](repeating: -1, count: count)
        var groupSecretCounts: [ElementID: Int] = [:]

        for index in 0..<count {
            let element = elements[index]
            indexByID[element.id] = index

            let rawNormalized = normalizedRawRole(element.rawRole)
            let editable = allowlistedEditableRawRoles.contains(rawNormalized)
            isEditable[index] = editable
            if !editable {
                isNonEditable[index] = isKnownNonEditable(element, normalizedRaw: rawNormalized)
            }

            let secureRole = cachedIsSecureRole(element.rawRole, element.subrole)
            isSecureRole[index] = secureRole

            let ownSecret = secureRole
                || cachedContainsSecret(element.title)
                || cachedContainsSecret(element.label)
                || cachedContainsSecret(element.placeholder)
                || cachedContainsSecret(element.help)
                || hasMaskOnlyHint(element)
                || (editable && isMaskOnly(element.value))
            hasOwnSecret[index] = ownSecret

            // For parent/sibling context, include `value` because AXStaticText often stores its
            // visible label in `value` instead of `title`/`label`.
            let labelSecret = ownSecret || cachedContainsSecret(element.value) || isMaskOnly(element.value)
            hasLabelSecret[index] = labelSecret

            if editable {
                hasLabelText[index] = hasTextualLabel(element)
            }

            if let parentID = element.parent, labelSecret {
                groupSecretCounts[parentID, default: 0] += 1
            }
        }

        for index in 0..<count {
            if let parentID = elements[index].parent, let parentIdx = indexByID[parentID] {
                parentIndices[index] = parentIdx
            }
        }

        // Memoized ancestor traversal climbing all the way to the root (OBS2c + OBS6b).
        // States: 0 = unvisited, 1 = visiting (cycle guard), 2 = false, 3 = true.
        var ancestorMemo = [UInt8](repeating: 0, count: count)

        func hasSecretAncestor(at index: Int) -> Bool {
            var path: [Int] = []
            var cursor = parentIndices[index]
            var result = false

            while cursor >= 0 {
                let state = ancestorMemo[cursor]
                if state == 3 {
                    result = true
                    break
                }
                if state == 2 || state == 1 {
                    result = false
                    break
                }
                if hasLabelSecret[cursor] {
                    ancestorMemo[cursor] = 3
                    result = true
                    break
                }
                ancestorMemo[cursor] = 1
                path.append(cursor)
                cursor = parentIndices[cursor]
            }

            let finalState: UInt8 = result ? 3 : 2
            for node in path {
                ancestorMemo[node] = finalState
            }
            return result
        }

        // Flat (`parent == nil`) neighborhood in two O(N) passes (OBS2c + OBS6b).
        // For each flat editable element, checks BOTH preceding and following non-editable
        // siblings UP TO AND INCLUDING the adjacent editable element's label/secret signal
        // (so `[field("Password"), field("Confirm")]` hides `Confirm`, and
        // `[field("Value"), staticText("Password")]` hides `Value`).
        var flatSecretNeighbor = [Bool](repeating: false, count: count)

        var seenSecretSincePrevEditable = false
        for index in 0..<count where elements[index].parent == nil {
            if isEditable[index] {
                if seenSecretSincePrevEditable {
                    flatSecretNeighbor[index] = true
                }
                seenSecretSincePrevEditable = hasLabelSecret[index]
            } else if hasLabelSecret[index] {
                seenSecretSincePrevEditable = true
            }
        }

        var seenSecretSinceNextEditable = false
        var backward = count - 1
        while backward >= 0 {
            if elements[backward].parent == nil {
                if isEditable[backward] {
                    if seenSecretSinceNextEditable {
                        flatSecretNeighbor[backward] = true
                    }
                    seenSecretSinceNextEditable = hasLabelSecret[backward]
                } else if hasLabelSecret[backward] {
                    seenSecretSinceNextEditable = true
                }
            }
            backward -= 1
        }

        // Forward-only neighborhood, per parent (nil for flat lists): secret text between the previous editable
        // sibling and this one, or a previous editable sibling that is itself secret. A label comes before its
        // field, so "Senha" written after "Nome" belongs to the next field, while "Confirm" right after a
        // password field, or a field right after a "Password" text, keeps the context.
        var precedingSecret = [Bool](repeating: false, count: count)
        var seenSecretByParent: [ElementID?: Bool] = [:]
        for index in 0..<count {
            let parentID = elements[index].parent
            if isEditable[index] {
                precedingSecret[index] = seenSecretByParent[parentID] ?? false
                seenSecretByParent[parentID] = hasLabelSecret[index]
            } else if hasLabelSecret[index] {
                seenSecretByParent[parentID] = true
            }
        }

        var hiddenIDs: Set<ElementID> = []
        var secureIDs: Set<ElementID> = []
        var nonEditableIDs: Set<ElementID> = []
        hiddenIDs.reserveCapacity(count / 4 + 4)
        secureIDs.reserveCapacity(count / 4 + 4)
        nonEditableIDs.reserveCapacity(count / 2 + 4)

        for index in 0..<count {
            let element = elements[index]
            if isSecureRole[index] {
                hiddenIDs.insert(element.id)
                secureIDs.insert(element.id)
                continue
            }

            if isEditable[index] {
                let siblingSecret: Bool
                if let parentID = element.parent {
                    let groupCount = groupSecretCounts[parentID] ?? 0
                    let selfCount = hasLabelSecret[index] ? 1 : 0
                    siblingSecret = (groupCount - selfCount) > 0
                } else {
                    siblingSecret = flatSecretNeighbor[index]
                }

                let secretAncestor = hasSecretAncestor(at: index)
                if hasOwnSecret[index] {
                    hiddenIDs.insert(element.id)
                    secureIDs.insert(element.id)
                } else if siblingSecret || secretAncestor {
                    // Privacy: a field next to (or inside) password text keeps its value hidden. Gate: an unlabeled
                    // field takes any secret context; a field with its own label takes a secret ancestor or the
                    // context right before it, never secret text further on. "Nome" in a form that also has
                    // "Senha" made every click and set-value into it a password refusal (test 7.1, 21/12/2026).
                    hiddenIDs.insert(element.id)
                    if !hasLabelText[index] || secretAncestor || precedingSecret[index] {
                        secureIDs.insert(element.id)
                    }
                } else if !hasLabelText[index] {
                    // Privacy only: an unlabeled editable keeps its value hidden, but a missing label is
                    // not password evidence, so the gate may type into it (note body, document body).
                    hiddenIDs.insert(element.id)
                }
                continue
            }

            if isNonEditable[index] {
                nonEditableIDs.insert(element.id)
                continue
            }

            // Unknown or custom roles: the value is always hidden (privacy). For the gate they are secure
            // only with evidence of text entry or of a secret: a role that reads as an input, value-editing
            // actions, or a secret signal of their own or of their context. A plain `AXUnknown` (the display
            // of Calculator, an unreadable role) is not a password field, and treating it as one made rule N1
            // refuse every click while it held focus (21/12/2026).
            hiddenIDs.insert(element.id)
            if isSecureUnknownRole(element, ownSecret: hasOwnSecret[index])
                || hasSecretAncestor(at: index) {
                secureIDs.insert(element.id)
            }
        }

        return ObservationValueClassification(
            hiddenElementIDs: hiddenIDs,
            secureElementIDs: secureIDs,
            nonEditableElementIDs: nonEditableIDs
        )
    }

    /// Single-element (no context) secure decision, with the same split as `classify`: an allowlisted
    /// editable without a textual label is hidden for privacy but is not, by that alone, secure.
    static func isSecureSingleElement(_ element: ScreenElement) -> Bool {
        if isSecureRoleOrSubrole(rawRole: element.rawRole, subrole: element.subrole) {
            return true
        }
        if isAllowlistedEditable(element) {
            return hasOwnSecretSignal(element, includeValue: false)
                || hasMaskOnlyHint(element)
                || isMaskOnly(element.value)
        }
        if isKnownNonEditable(element) {
            return false
        }
        return isSecureUnknownRole(element, ownSecret: hasOwnSecretSignal(element, includeValue: false)
            || hasMaskOnlyHint(element))
    }

    /// Role-name tokens that make an unknown or custom role read as a text-entry control.
    static let textEntryRoleTokens: Set<String> = [
        "text", "field", "input", "edit", "editor", "entry", "textbox", "password", "secure",
    ]

    /// Secure decision for a role that is neither allowlisted editable nor known non-editable. Fails closed
    /// whenever the element may take text (role name or editing actions) or carries a secret signal.
    static func isSecureUnknownRole(_ element: ScreenElement, ownSecret: Bool) -> Bool {
        if ownSecret || isMaskOnly(element.value) { return true }
        if element.actions.contains(where: {
            editableActions.contains($0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
        }) {
            return true
        }
        let roleText = [element.rawRole, element.subrole ?? ""].joined(separator: " ")
        let tokens = roleText
            .replacingOccurrences(of: "([a-z])([A-Z])", with: "$1 $2", options: .regularExpression)
            .lowercased()
            .split { !$0.isLetter }
            .map(String.init)
        return tokens.contains { textEntryRoleTokens.contains($0) }
            || roleText.lowercased().contains("textfield")
            || roleText.lowercased().contains("textarea")
    }

    static func isSecureRoleOrSubrole(_ element: ScreenElement) -> Bool {
        isSecureRoleOrSubrole(rawRole: element.rawRole, subrole: element.subrole)
    }

    static func isSecureRoleOrSubrole(rawRole: String, subrole: String?) -> Bool {
        let combined: String
        if let subrole, !subrole.isEmpty {
            combined = "\(rawRole) \(subrole)"
        } else {
            combined = rawRole
        }
        guard !combined.isEmpty else { return false }
        let normalized = normalizeForComparison(combined)
        let compacted = normalized.latinFolded.filter { $0.isLetter || $0.isNumber }
        if secureRoleSubstrings.contains(where: { compacted.contains($0) }) {
            return true
        }
        let tokens = extractLatinTokens(from: normalized.latinSource)
        if tokens.contains(where: { secureRoleTokens.contains($0) }) {
            return true
        }
        return containsSecretSignal(normalized)
    }

    static func isAllowlistedEditable(_ element: ScreenElement) -> Bool {
        allowlistedEditableRawRoles.contains(normalizedRawRole(element.rawRole))
    }

    static func isKnownNonEditable(_ element: ScreenElement) -> Bool {
        isKnownNonEditable(element, normalizedRaw: normalizedRawRole(element.rawRole))
    }

    private static func isKnownNonEditable(_ element: ScreenElement, normalizedRaw: String) -> Bool {
        guard knownNonEditableRawRoles.contains(normalizedRaw) else { return false }
        guard knownNonEditableRoles.contains(element.role) || element.role == .other else { return false }
        if element.actions.isEmpty { return true }
        for action in element.actions {
            if editableActions.contains(action.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()) {
                return false
            }
        }
        return true
    }

    static func hasTextualLabel(_ element: ScreenElement) -> Bool {
        if let title = element.title, containsAlphabeticScalar(title) { return true }
        if let label = element.label, containsAlphabeticScalar(label) { return true }
        if let placeholder = element.placeholder, containsAlphabeticScalar(placeholder) { return true }
        return false
    }

    static func containsSecretSignal(_ text: String) -> Bool {
        guard !text.isEmpty else { return false }
        return containsSecretSignal(normalizeForComparison(text))
    }

    private static func containsSecretSignal(_ normalized: NormalizedLabel) -> Bool {
        if let nonLatin = normalized.nonLatinLowercased, emojiAndNonLatinIndex.mayBeIn(nonLatin) {
            if secretEmojiMarkers.contains(where: { nonLatin.contains($0) }) {
                return true
            }
            if nonLatinSecretSubstrings.contains(where: { nonLatin.contains($0) }) {
                return true
            }
        }

        if holdsLatinStrongSign(normalized.latinFolded) {
            return true
        }

        let compacted = compactIsolatedLetters(normalized.latinFolded)
        if let compacted, holdsLatinStrongSign(compacted) {
            return true
        }

        if matchesLatinTokens(in: normalized.latinSource) {
            return true
        }
        if let compacted, matchesLatinTokens(in: compacted) {
            return true
        }

        return false
    }

    private static func holdsLatinStrongSign(_ text: String) -> Bool {
        latinStrongIndex.mayBeIn(text) && latinStrongSubstrings.contains { text.contains($0) }
    }

    private static func matchesLatinTokens(in text: String) -> Bool {
        let tokens = extractLatinTokens(from: text)
        guard !tokens.isEmpty else { return false }

        for token in tokens {
            if latinSecretTokens.contains(token) || compactedPhraseTokens.contains(token) {
                return true
            }
        }

        for start in 0..<tokens.count {
            guard let candidates = phrasesByFirstToken[tokens[start]] else { continue }
            for phraseTokens in candidates where start + phraseTokens.count <= tokens.count {
                var matched = true
                for offset in 1..<phraseTokens.count where tokens[start + offset] != phraseTokens[offset] {
                    matched = false
                    break
                }
                if matched {
                    return true
                }
            }
        }

        return false
    }

    // MARK: - Helpers

    private struct NormalizedLabel {
        /// NFKC + format controls (`Cf` / soft hyphen / Arabic diacritics & tatweel) stripped +
        /// Arabic alef folded + lowercased, preserving original non-Latin scripts for emoji and
        /// `nonLatinSecretSubstrings` matching. `nil` on the pure-ASCII fast path.
        let nonLatinLowercased: String?
        /// NFKC + format controls stripped with conservative Cyrillic/Greek homoglyph folding,
        /// preserving letter case for camelCase Latin tokenization.
        let latinSource: String
        /// `latinSource` folded for case and diacritics and lowercased.
        let latinFolded: String
    }

    /// Characters password fields use to mask their content or hint at it (`••••••`, `******`).
    static let maskScalars: Set<Unicode.Scalar> = [
        "*", "\u{2022}", "\u{25CF}", "\u{2219}", "\u{00B7}", "\u{2981}", "\u{26AB}",
        "\u{204E}", "\u{2055}", "\u{2731}", "\u{FF0A}", "\u{2B24}", "\u{25E6}", "\u{2027}",
    ]

    /// True for text made only of mask characters (at least two) and whitespace: the look of a masked
    /// password value or of a password placeholder, with no word to match.
    static func isMaskOnly(_ text: String?) -> Bool {
        guard let text else { return false }
        var masks = 0
        for scalar in text.unicodeScalars {
            if maskScalars.contains(scalar) {
                masks += 1
            } else if !scalar.properties.isWhitespace {
                return false
            }
        }
        return masks >= 2
    }

    /// A title, label, placeholder or help made only of mask characters.
    static func hasMaskOnlyHint(_ element: ScreenElement) -> Bool {
        isMaskOnly(element.title) || isMaskOnly(element.label)
            || isMaskOnly(element.placeholder) || isMaskOnly(element.help)
    }

    private static func containsAlphabeticScalar(_ text: String) -> Bool {
        for scalar in text.unicodeScalars where scalar.properties.isAlphabetic {
            return true
        }
        return false
    }

    private static func normalizedRawRole(_ rawRole: String) -> String {
        rawRole.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private static func hasOwnSecretSignal(_ element: ScreenElement, includeValue: Bool) -> Bool {
        if let title = element.title, containsSecretSignal(title) { return true }
        if let label = element.label, containsSecretSignal(label) { return true }
        if let placeholder = element.placeholder, containsSecretSignal(placeholder) { return true }
        if let help = element.help, containsSecretSignal(help) { return true }
        if includeValue, let value = element.value, containsSecretSignal(value) { return true }
        return false
    }

    private static func foldForLatin(_ text: String) -> String {
        if text.utf8.allSatisfy({ $0 < 0x80 }) {
            return text.lowercased()
        }
        return text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .lowercased()
    }

    private static let arabicAlef: Unicode.Scalar = "\u{0627}"

    /// Unified normalization executed before both Latin and non-Latin matching (OBS2f):
    /// 1. NFKC compatibility mapping (e.g., halfwidth katakana, fullwidth/math Latin);
    /// 2. strip all Unicode format controls (`Cf`, including U+00AD, U+200B–U+200F,
    ///    U+202A–U+202E, U+2060–U+2064, U+2066–U+2069, U+FEFF) plus Arabic tatweel/diacritics;
    /// 3. fold Arabic alef forms (`أ إ آ ٱ` -> `ا`);
    /// 4. keep the script-faithful lowercased text for non-Latin/emoji matching;
    /// 5. conservatively fold common Cyrillic/Greek lookalike homoglyphs into Latin, then fold
    ///    case and diacritics for Latin matching.
    private static func normalizeForComparison(_ text: String) -> NormalizedLabel {
        if text.utf8.allSatisfy({ $0 < 0x80 }) {
            return NormalizedLabel(
                nonLatinLowercased: nil,
                latinSource: text,
                latinFolded: text.lowercased()
            )
        }

        let compatibility = text.precomposedStringWithCompatibilityMapping
        var nonLatinScalars: [Unicode.Scalar] = []
        var latinScalars: [Unicode.Scalar] = []
        nonLatinScalars.reserveCapacity(compatibility.unicodeScalars.count)
        latinScalars.reserveCapacity(compatibility.unicodeScalars.count)

        for scalar in compatibility.unicodeScalars {
            let v = scalar.value
            if isStrippedFormatOrDiacritic(scalar, value: v) {
                continue
            }
            if v == 0x0622 || v == 0x0623 || v == 0x0625 || v == 0x0671 {
                nonLatinScalars.append(arabicAlef)
                latinScalars.append(arabicAlef)
                continue
            }
            nonLatinScalars.append(scalar)
            latinScalars.append(foldHomoglyphToLatin(scalar))
        }

        let nonLatinLowercased = String(String.UnicodeScalarView(nonLatinScalars)).lowercased()
        let latinSource = String(String.UnicodeScalarView(latinScalars))
        let latinFolded = foldForLatin(latinSource)

        return NormalizedLabel(
            nonLatinLowercased: nonLatinLowercased,
            latinSource: latinSource,
            latinFolded: latinFolded
        )
    }

    private static func isStrippedFormatOrDiacritic(_ scalar: Unicode.Scalar, value v: UInt32) -> Bool {
        // Explicit cover for all requested Cf controls (soft hyphen, ZW*, bidi, joiners, isolates,
        // BOM), plus general category `.format` to catch the full Unicode Cf category.
        if v == 0x00AD
            || (v >= 0x200B && v <= 0x200F)
            || (v >= 0x202A && v <= 0x202E)
            || (v >= 0x2060 && v <= 0x2064)
            || (v >= 0x2066 && v <= 0x2069)
            || v == 0xFEFF
            || scalar.properties.generalCategory == .format
        {
            return true
        }
        // Arabic tatweel, harakat/diacritics, superscript alef, and Quranic combining marks.
        return v == 0x0640
            || (v >= 0x064B && v <= 0x065F)
            || v == 0x0670
            || (v >= 0x06D6 && v <= 0x06ED)
    }

    /// Conservatively folds Cyrillic and Greek homoglyphs commonly substituted inside Latin labels:
    /// а→a, е→e, о→o, р→p, с→c, у→y, х→x, ѕ→s, і→i, ј→j, ο→o, ρ→p, α→a (plus uppercase forms).
    private static func foldHomoglyphToLatin(_ scalar: Unicode.Scalar) -> Unicode.Scalar {
        switch scalar.value {
        // Cyrillic lowercase
        case 0x0430: return "a" // а
        case 0x0435: return "e" // е
        case 0x043E: return "o" // о
        case 0x0440: return "p" // р
        case 0x0441: return "c" // с
        case 0x0443: return "y" // у
        case 0x0445: return "x" // х
        case 0x0455: return "s" // ѕ
        case 0x0456: return "i" // і
        case 0x0458: return "j" // ј
        // Cyrillic uppercase
        case 0x0410: return "A" // А
        case 0x0415: return "E" // Е
        case 0x041E: return "O" // О
        case 0x0420: return "P" // Р
        case 0x0421: return "C" // С
        case 0x0423: return "Y" // У
        case 0x0425: return "X" // Х
        case 0x0405: return "S" // Ѕ
        case 0x0406: return "I" // І
        case 0x0408: return "J" // Ј
        // Greek lowercase
        case 0x03B1: return "a" // α
        case 0x03BF: return "o" // ο
        case 0x03C1: return "p" // ρ
        // Greek uppercase
        case 0x0391: return "A" // Α
        case 0x039F: return "O" // Ο
        case 0x03A1: return "P" // Ρ
        default: return scalar
        }
    }

    /// Produces a secondary form where runs of two or more isolated single letters (or digits)
    /// separated only by whitespace, dot, hyphen, or underscore are collapsed into one word
    /// (e.g., `p a s s w o r d` -> `password`, `c.v.v` -> `cvv`, `m o t  d e  p a s s e` ->
    /// `motdepasse`). Multi-letter words (e.g. `e-mail`, `passageiros`, `passport`) are left
    /// intact. Returns `nil` when nothing collapsed.
    private static func compactIsolatedLetters(_ text: String) -> String? {
        let scalars = Array(text.unicodeScalars)
        let count = scalars.count
        guard count >= 3 else { return nil }

        // Fast reject: there must be at least one candidate separator before scanning segments.
        var hasSeparator = false
        for scalar in scalars where isCompactSeparator(scalar) {
            hasSeparator = true
            break
        }
        guard hasSeparator else { return nil }

        struct Segment {
            let start: Int
            let end: Int
            let isWord: Bool
            let isSingleChar: Bool
        }

        var segments: [Segment] = []
        var i = 0
        var singleCharCount = 0
        while i < count {
            let s = scalars[i]
            if isCompactChar(s) {
                let start = i
                i += 1
                while i < count && isCompactChar(scalars[i]) {
                    i += 1
                }
                let single = (i - start) == 1
                if single { singleCharCount += 1 }
                segments.append(Segment(start: start, end: i, isWord: true, isSingleChar: single))
            } else {
                let start = i
                i += 1
                while i < count && !isCompactChar(scalars[i]) {
                    i += 1
                }
                segments.append(Segment(start: start, end: i, isWord: false, isSingleChar: false))
            }
        }
        guard singleCharCount >= 2 else { return nil }

        func isAllCompactSeparators(_ seg: Segment) -> Bool {
            for idx in seg.start..<seg.end where !isCompactSeparator(scalars[idx]) {
                return false
            }
            return true
        }

        var didCollapse = false
        var output: [Unicode.Scalar] = []
        output.reserveCapacity(count)

        var segIndex = 0
        while segIndex < segments.count {
            let seg = segments[segIndex]
            if seg.isWord && seg.isSingleChar {
                var endSeg = segIndex
                while endSeg + 2 < segments.count,
                      !segments[endSeg + 1].isWord,
                      isAllCompactSeparators(segments[endSeg + 1]),
                      segments[endSeg + 2].isWord,
                      segments[endSeg + 2].isSingleChar
                {
                    endSeg += 2
                }
                if endSeg > segIndex {
                    didCollapse = true
                    var cursor = segIndex
                    while cursor <= endSeg {
                        output.append(scalars[segments[cursor].start])
                        cursor += 2
                    }
                    segIndex = endSeg + 1
                    continue
                }
            }
            output.append(contentsOf: scalars[seg.start..<seg.end])
            segIndex += 1
        }

        guard didCollapse else { return nil }
        return String(String.UnicodeScalarView(output))
    }

    private static func isCompactChar(_ scalar: Unicode.Scalar) -> Bool {
        let v = scalar.value
        return (v >= 0x30 && v <= 0x39) || scalar.properties.isAlphabetic
    }

    private static func isCompactSeparator(_ scalar: Unicode.Scalar) -> Bool {
        let v = scalar.value
        return v == 0x20 || v == 0x2E || v == 0x2D || v == 0x5F || v == 0x09 || scalar.properties.isWhitespace
    }

    /// Splits text into lowercased, diacritic-folded alphanumeric tokens, also splitting camelCase
    /// (`userPassword` -> `user`, `password`) and letter/digit boundaries (`Password123` -> `password`, `123`)
    /// while preserving common digit-prefixed tokens such as `2fa`.
    private static func extractLatinTokens(from text: String) -> [String] {
        var rawTokens: [String] = []
        var current = ""

        func flush() {
            guard !current.isEmpty else { return }
            rawTokens.append(current)
            current = ""
        }

        var prevWasLower = false
        var prevWasLetter = false
        var prevWasDigit = false

        for scalar in text.unicodeScalars {
            let v = scalar.value
            let isDigit = v >= 0x30 && v <= 0x39
            let isASCIIOrLatinLetter = !isDigit && ((v >= 0x41 && v <= 0x5A) || (v >= 0x61 && v <= 0x7A) || (v >= 0xC0 && v < 0x0250 && scalar.properties.isAlphabetic))
            if isASCIIOrLatinLetter {
                let isUpper = (v >= 0x41 && v <= 0x5A) || (v >= 0xC0 && scalar.properties.isUppercase)
                if (prevWasLower && isUpper) || prevWasDigit {
                    flush()
                }
                current.unicodeScalars.append(scalar)
                prevWasLower = !isUpper
                prevWasLetter = true
                prevWasDigit = false
            } else if isDigit {
                if prevWasLetter {
                    flush()
                }
                current.unicodeScalars.append(scalar)
                prevWasLower = false
                prevWasLetter = false
                prevWasDigit = true
            } else {
                flush()
                prevWasLower = false
                prevWasLetter = false
                prevWasDigit = false
            }
        }
        flush()

        var result: [String] = []
        result.reserveCapacity(rawTokens.count)
        var idx = 0
        while idx < rawTokens.count {
            let foldedToken = foldForLatin(rawTokens[idx])
            if foldedToken == "2", idx + 1 < rawTokens.count, foldForLatin(rawTokens[idx + 1]) == "fa" {
                result.append("2fa")
                idx += 2
                continue
            }
            if !foldedToken.isEmpty {
                result.append(foldedToken)
            }
            idx += 1
        }
        return result
    }
}
