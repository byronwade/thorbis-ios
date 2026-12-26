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

    #if DEBUG
    /// Only a sample preview launched by capture-screens.sh asks for this. A fresh ticket
    /// per launch keeps the previous screen's file from acknowledging a slow second sheet.
    static func signalPreviewSheet() async {
        guard let ticket = ProcessInfo.processInfo.environment["THORBIS_PREVIEW_SHEET"],
              let depth = ticket.first?.wholeNumberValue, (1...2).contains(depth) else { return }
        var previous: ObjectIdentifier?
        for _ in 0..<100 {
            do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
            var top = frontWindow?.rootViewController
            for _ in 0..<depth { top = top?.presentedViewController }
            guard let sheet = top, !(sheet is UIAlertController), sheet.viewIfLoaded?.window != nil,
                  sheet.presentedViewController == nil, sheet.transitionCoordinator == nil,
                  !sheet.isBeingPresented, !sheet.isBeingDismissed else {
                previous = nil
                continue
            }
            if previous == ObjectIdentifier(sheet) {
                let marker = FileManager.default.temporaryDirectory.appendingPathComponent("thorbis-sheet-ready")
                try? ticket.write(to: marker, atomically: true, encoding: .utf8)
                return
            }
            previous = ObjectIdentifier(sheet)
        }
    }
    #endif
}
