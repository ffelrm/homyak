import AppKit

/// Identity only. Never read the value, title or selection of another application's field.
package enum PasteFocus: Equatable {
    case permissionRequired
    case unavailable
    case element(AXUIElement, textInput: Bool)

    var canPasteOnClick: Bool {
        if case .element(_, textInput: true) = self { return true }
        return false
    }

    static func capture(pid: pid_t?) -> Self {
        guard AXIsProcessTrusted() else { return .permissionRequired }
        guard let pid, pid > 0, pid != getpid() else { return .unavailable }
        let app = AXUIElementCreateApplication(pid)
        // Limit this one call, without changing the process-wide timeout.
        guard AXUIElementSetMessagingTimeout(app, 0.05) == .success else { return .unavailable }
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return .unavailable }
        let element = value as! AXUIElement
        var role: CFTypeRef?
        let textRoles = [kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole]
        let isTextInput = AXUIElementSetMessagingTimeout(element, 0.05) == .success &&
            AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &role) == .success &&
            textRoles.contains(role as? String ?? "")
        return .element(element, textInput: isTextInput)
    }

    package func allowsPaste(current: @autoclosure () -> Self) -> Bool {
        switch self {
        case .permissionRequired: return false
        case .unavailable: return true // Explicit commands retain the PID guard when AX is unavailable.
        case .element: return self == current()
        }
    }
}
