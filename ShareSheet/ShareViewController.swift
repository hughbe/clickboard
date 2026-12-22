import SwiftUI
import UIKit

/// What iOS opens when the user chooses Clickboard in another app's share sheet.
final class ShareViewController: UIViewController {
    private let sender = ItemSender()

    override func viewDidLoad() {
        super.viewDidLoad()
        // The sheet has buttons for closing it. Swiping it away would leave a file half sent.
        isModalInPresentation = true

        let items = (extensionContext?.inputItems as? [NSExtensionItem] ?? []).flatMap(\.sharedItems)
        let screen = UIHostingController(rootView: ShareView(items: items, sender: sender) { [weak self] in self?.finish() })
        addChild(screen)
        screen.view.frame = view.bounds
        screen.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(screen.view)
        screen.didMove(toParent: self)
    }

    private func finish() {
        Task {
            // iOS suspends the extension as soon as it is done, so say goodbye to the Mac first.
            await sender.close()
            extensionContext?.completeRequest(returningItems: nil)
        }
    }
}
