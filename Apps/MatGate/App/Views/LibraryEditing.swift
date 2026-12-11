import MatKit
import Observation
import SwiftUI

/// What is being edited in the library: the form of a connection, the name of a folder, a question before deleting. Every list asks for it; the root
/// of the window presents it (`libraryEditing()`), so a row, a context menu and a toolbar all open the same sheets.
@MainActor
@Observable
final class LibraryEditor {
    struct FormRequest: Identifiable {
        let id = UUID()
        let connection: RemoteConnection?
        let folderID: UUID?
    }

    enum FolderRequest: Identifiable {
        case create(parent: UUID?)
        case rename(RemoteFolder)

        var id: String {
            switch self {
            case .create(let parent): return "new." + (parent?.uuidString ?? "top")
            case .rename(let folder): return "rename." + folder.id.uuidString
            }
        }
    }

    var form: FormRequest?
    var folder: FolderRequest?
    var folderName = ""
    var deleteConnection: RemoteConnection?
    var deleteFolder: RemoteFolder?
    var signIn = false
    var problem: String?

    func newConnection(in folderID: UUID? = nil) {
        form = FormRequest(connection: nil, folderID: folderID)
    }

    func edit(_ connection: RemoteConnection) {
        form = FormRequest(connection: connection, folderID: connection.folderId)
    }

    func newFolder(in parent: UUID? = nil) {
        folderName = ""
        folder = .create(parent: parent)
    }

    func rename(_ folder: RemoteFolder) {
        folderName = folder.name
        self.folder = .rename(folder)
    }
}

extension View {
    /// Presents what the `LibraryEditor` of the environment asks for.
    func libraryEditing() -> some View {
        modifier(LibraryEditing())
    }
}

struct LibraryEditing: ViewModifier {
    @Environment(AppModel.self) private var model
    @Environment(LibraryEditor.self) private var editor

    func body(content: Content) -> some View {
        @Bindable var editor = editor
        content
            .sheet(item: $editor.form) { request in
                ConnectionForm(original: request.connection, folderID: request.folderID)
                    .environment(model)
            }
            .sheet(isPresented: $editor.signIn) {
                SignInView { editor.signIn = false }
                    .environment(model)
            }
            .alert(folderTitle, isPresented: Binding(get: { editor.folder != nil }, set: { if !$0 { editor.folder = nil } })) {
                TextField("Name", text: $editor.folderName)
                    .accessibilityIdentifier("folderName")
                Button("Cancel", role: .cancel) { editor.folder = nil }
                Button("Save") { saveFolder() }
                    .accessibilityIdentifier("saveFolder")
            }
            .confirmationDialog(Text("Delete “\(editor.deleteConnection?.name ?? "")”?"),
                                isPresented: Binding(get: { editor.deleteConnection != nil }, set: { if !$0 { editor.deleteConnection = nil } }),
                                titleVisibility: .visible) {
                Button("Delete connection", role: .destructive) {
                    if let connection = editor.deleteConnection {
                        Task { await model.delete(connection: connection.id) }
                    }
                    editor.deleteConnection = nil
                }
            } message: {
                Text("Its saved password goes too.")
            }
            .confirmationDialog(Text("Delete the folder “\(editor.deleteFolder?.name ?? "")”?"),
                                isPresented: Binding(get: { editor.deleteFolder != nil }, set: { if !$0 { editor.deleteFolder = nil } }),
                                titleVisibility: .visible) {
                Button("Delete folder", role: .destructive) {
                    if let folder = editor.deleteFolder {
                        Task { await model.delete(folder: folder.id) }
                    }
                    editor.deleteFolder = nil
                }
            } message: {
                Text("Its connections and folders move to the folder above it – nothing is lost.")
            }
            .alert(Text("Not saved"), isPresented: Binding(get: { editor.problem != nil }, set: { if !$0 { editor.problem = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(verbatim: editor.problem ?? "")
            }
    }

    private var folderTitle: Text {
        if case .rename = editor.folder {
            return Text("Rename folder")
        }
        return Text("New folder")
    }

    private func saveFolder() {
        guard let request = editor.folder else { return }
        let name = editor.folderName
        editor.folder = nil
        Task {
            do {
                switch request {
                case .create(let parent):
                    try await model.save(folder: RemoteFolder(name: name, parentId: parent))
                case .rename(var folder):
                    folder.name = name
                    try await model.save(folder: folder)
                }
            } catch {
                editor.problem = error.localizedDescription
            }
        }
    }
}
