// cmux-rbf #cm-73.16, #cm-152
import AppKit
import SwiftUI

/// A native icon button for the pair header's hover row.
struct PairHeaderIconButton: NSViewRepresentable {
    let symbolName: String
    let identifier: String
    let tooltip: String
    let appearance: BonsplitConfiguration.Appearance
    let iconScale: CGFloat
    let onPress: () -> Void
    /// cmux-rbf #cm-73.30: when set, called with the button instead of `onPress`, so a menu can open beside it.
    var onPressFrom: (@MainActor (NSView) -> Void)?

    func makeCoordinator() -> Coordinator { Coordinator(onPress: onPress, onPressFrom: onPressFrom) }

    func makeNSView(context: Context) -> NSButton {
        let button = NSButton()
        button.isBordered = false
        button.imagePosition = .imageOnly
        button.setButtonType(.momentaryChange)
        button.target = context.coordinator
        button.action = #selector(Coordinator.press)
        apply(to: button)
        return button
    }

    func updateNSView(_ button: NSButton, context: Context) {
        context.coordinator.onPress = onPress
        context.coordinator.onPressFrom = onPressFrom
        apply(to: button)
    }

    private func apply(to button: NSButton) {
        button.identifier = NSUserInterfaceItemIdentifier(identifier)
        button.setAccessibilityIdentifier(identifier)
        button.image = NSImage(systemSymbolName: symbolName, accessibilityDescription: tooltip)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 12 * iconScale, weight: .regular))
        button.contentTintColor = TabBarColors.nsColorSplitActionIcon(for: appearance, isPressed: false)
        button.toolTip = tooltip
        button.setAccessibilityLabel(tooltip)
    }

    @MainActor final class Coordinator: NSObject {
        var onPress: () -> Void
        var onPressFrom: (@MainActor (NSView) -> Void)?
        init(onPress: @escaping () -> Void, onPressFrom: ((NSView) -> Void)?) {
            self.onPress = onPress
            self.onPressFrom = onPressFrom
        }
        @objc func press(_ sender: NSButton) {
            if let onPressFrom { onPressFrom(sender) } else { onPress() }
        }
    }
}
