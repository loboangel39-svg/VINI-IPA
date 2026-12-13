import SwiftUI
import UIKit

struct AppDataBrowserView: View {
    @Binding private var tabSession: FilesTabSession

    init(tabSession: Binding<FilesTabSession>) {
        _tabSession = tabSession
    }

    var body: some View {
        WQFilesEmbeddedView()
            .ignoresSafeArea()
    }
}

private struct WQFilesEmbeddedView: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> UIViewController {
        return WQIntegratedMakeViewController()
    }
    func updateUIViewController(_ uiViewController: UIViewController, context: Context) {}
}
