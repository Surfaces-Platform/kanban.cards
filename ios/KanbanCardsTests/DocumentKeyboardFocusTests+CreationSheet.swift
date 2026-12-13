import SwiftUI
import UIKit
import XCTest
@testable import KanbanCards

extension DocumentKeyboardFocusTests {
    func testNewCardUsesTheWritingAreaOfItsPresentedSheet() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        let root = UIViewController()
        window.rootViewController = root
        window.makeKeyAndVisible()
        defer {
            root.dismiss(animated: false)
            window.isHidden = true
            previous?.makeKey()
        }

        let model = AppModel(demo: true)
        let workspace = try XCTUnwrap(model.workspaces.first)
        let sheet = UIHostingController(rootView:
            NewCardEditor(workspace: workspace, projectID: "demo-project").environment(model))
        sheet.modalPresentationStyle = .pageSheet
        root.present(sheet, animated: false)

        func editor(in view: UIView) -> UITextView? {
            if let text = view as? UITextView, text.accessibilityIdentifier == "card.document" { return text }
            return view.subviews.lazy.compactMap { editor(in: $0) }.first
        }
        var measured = CGRect.zero
        var available: CGFloat = 0
        for _ in 0..<100 {
            window.layoutIfNeeded()
            if let document = editor(in: sheet.view), document.window === window {
                measured = document.convert(document.bounds, to: window)
                let sheetBounds = sheet.view.convert(sheet.view.safeAreaLayoutGuide.layoutFrame, to: window)
                available = sheetBounds.maxY - max(measured.minY, sheetBounds.minY)
                if available > 0 && measured.height > available / 2 { return }
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTFail("The presented document measures \\(measured.height) in \\(available) points of writing space.")
    }
}
