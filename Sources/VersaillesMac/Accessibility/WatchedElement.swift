import ApplicationServices
import Foundation
import VersaillesCore
import VersaillesPlatform

/// One element asked again and again whether an action changed it (`AccessibilityReader.signs`). `AXUIElement` is an
/// immutable reference to something in another process, safe to use from any thread.
struct WatchedElement: @unchecked Sendable {
    let handle: AXUIElement

    private static let attributes = [
        "AXURL", "AXLoaded", "AXSelected", "AXValue", "AXTitle", "AXDescription",
    ]

    /// Everything in one round trip. Nil when the application does not answer in time, which says nothing.
    func signs(requests: AccessibilityRequests, messagingTimeout: Float) -> ElementSigns? {
        guard OwnProcessAccessibility.permitsRequest(to: handle, operation: "read whether it changed") else { return nil }
        _ = AXUIElementSetMessagingTimeout(handle, messagingTimeout)
        let (values, error) = requests.attributes(handle, Self.attributes)
        if error == .invalidUIElement { return ElementSigns(isGone: true) }
        guard error == .success, let values, values.count == Self.attributes.count else { return nil }
        // An attribute the element does not have comes as an error in its place, which is none of these types.
        let address = values[0] as? URL ?? (values[0] as? String).flatMap(URL.init(string:))
        let name = [values[4] as? String, values[5] as? String].compactMap { $0 }
        return ElementSigns(
            address: address.map(PageAddress.fingerprint(of:)),
            isLoaded: (values[1] as? NSNumber)?.boolValue,
            isSelected: (values[2] as? NSNumber)?.boolValue,
            // Only a switch or a bar has a number here: a text, which may be what someone typed, is not looked at.
            state: (values[3] as? NSNumber)?.doubleValue,
            name: name.isEmpty ? nil : name.hashValue
        )
    }
}
