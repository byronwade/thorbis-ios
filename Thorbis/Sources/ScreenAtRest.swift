import UIKit

/// Whether the app shows a place's first page with nothing started on it, so that drawing the main
/// screen again takes nothing away. It is read from the front window, because what a person has open
/// or typed is known only to the screen it is on. No front window counts as busy.
@MainActor
enum ScreenAtRest {
    static var now: Bool {
        guard let window = frontWindow, let root = window.rootViewController else { return false }
        return root.presentedViewController == nil && !ThorbisKeyboard.visible && !hasPushedPage(root) && !hasTypedText(window)
    }

    /// A sheet, a cover or a popover is up.
    static var somethingIsPresented: Bool {
        guard let root = frontWindow?.rootViewController else { return true }
        return root.presentedViewController != nil
    }

    /// A page lies over the first one, in any of the window's stacks (an iPad shows two).
    static func hasPushedPage(_ controller: UIViewController) -> Bool {
        if let stack = controller as? UINavigationController, stack.viewControllers.count > 1 { return true }
        return controller.children.contains(where: hasPushedPage)
    }

    /// A field holds words, also after the keyboard was put away.
    static func hasTypedText(_ view: UIView) -> Bool {
        if let field = view as? UITextField, field.text?.isEmpty == false { return true }
        if let editor = view as? UITextView, editor.isEditable, !editor.text.isEmpty { return true }
        return view.subviews.contains(where: hasTypedText)
    }

    private static var frontWindow: UIWindow? {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }?.keyWindow
    }
}
