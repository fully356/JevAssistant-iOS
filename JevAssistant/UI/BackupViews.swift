import SwiftUI
import UniformTypeIdentifiers

/// Thin bridges to the two system pickers needed for backup. No third-party
/// dependency, and the app never reaches outside the file the user chose.
struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

struct JsonImporter: UIViewControllerRepresentable {
    @Binding var isPresented: Bool
    let onImport: (Result<Data, Error>) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [UTType.json], asCopy: true)
        picker.delegate = context.coordinator
        picker.allowsMultipleSelection = false
        return picker
    }

    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let parent: JsonImporter
        init(parent: JsonImporter) { self.parent = parent }

        func documentPicker(_ controller: UIDocumentPickerViewController,
                            didPickDocumentsAt urls: [URL]) {
            defer { parent.isPresented = false }
            guard let url = urls.first else {
                parent.onImport(.failure(ImportError.noFile))
                return
            }
            do {
                parent.onImport(.success(try Data(contentsOf: url)))
            } catch {
                parent.onImport(.failure(error))
            }
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            parent.isPresented = false
        }
    }

    enum ImportError: LocalizedError {
        case noFile
        var errorDescription: String? { "没有选到文件。" }
    }
}
