import SwiftUI

struct FileBrowserView: View {
    @Bindable var state: AppState
    @State private var isImporting = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Header
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Broderies")
                        .font(.headline)
                    if let folder = state.selectedFolder {
                        Text(folder.lastPathComponent)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                Spacer()
                Button {
                    state.reloadFiles()
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.plain)
                .help("Actualiser")
                .disabled(state.selectedFolder == nil)
            }
            .padding(.horizontal, 12)
            .padding(.top, 12)
            .padding(.bottom, 8)

            Button("Choisir un dossier…") { isImporting = true }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .padding(.horizontal, 12)
                .padding(.bottom, 8)

            Divider()

            if state.embroideryFiles.isEmpty {
                Spacer()
                VStack(spacing: 8) {
                    Image(systemName: state.selectedFolder == nil
                          ? "folder.badge.questionmark" : "doc.badge.questionmark")
                        .font(.largeTitle)
                        .foregroundStyle(.tertiary)
                    Text(state.selectedFolder == nil
                         ? "Aucun dossier sélectionné"
                         : "Aucun fichier PES/PEC/SVG")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                Spacer()
            } else {
                List(state.embroideryFiles, selection: $state.selectedFile) { file in
                    FileRowView(file: file).tag(file)
                }
                .listStyle(.sidebar)
            }
        }
        .fileImporter(
            isPresented: $isImporting,
            allowedContentTypes: [.folder],
            allowsMultipleSelection: false
        ) { result in
            if case .success(let urls) = result, let url = urls.first {
                _ = url.startAccessingSecurityScopedResource()
                state.loadFolder(url)
            }
        }
    }
}

private struct FileRowView: View {
    let file: EmbroideryFile

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: iconName).foregroundStyle(iconColor).frame(width: 16)
            Text(file.name).lineLimit(1).truncationMode(.middle)
            Spacer()
            if case .invalid(let reason) = file.validationState {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .help(reason)
            }
        }
    }

    private var iconName: String {
        switch file.validationState {
        case .valid:   return "checkmark.circle.fill"
        case .invalid: return "xmark.circle.fill"
        case .unread:  return "circle"
        }
    }
    private var iconColor: Color {
        switch file.validationState {
        case .valid:   return .green
        case .invalid: return .red
        case .unread:  return .secondary
        }
    }
}
