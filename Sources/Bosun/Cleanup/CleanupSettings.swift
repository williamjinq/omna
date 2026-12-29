import SwiftUI

struct CleanupSettings: View {
    @ObservedObject var model: CleanupModel
    @State private var confirming = false

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            SettingsCard {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(model.items.isEmpty && model.scanning ? "Scanning…" : Format.disk(model.selectedSize))
                            .font(.system(size: 20, weight: .semibold)).monospacedDigit()
                        Text(model.selectedItems.count == 1 ? "1 item selected" : "\(model.selectedItems.count) items selected")
                            .font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                    if model.scanning || model.moving { ProgressView().controlSize(.small) }
                    Spacer()
                    Button("Scan Again") { model.scan() }.disabled(model.scanning || model.moving)
                    Button("Move to Trash…") { confirming = true }
                        .buttonStyle(.borderedProminent)
                        .disabled(model.selectedItems.isEmpty || model.scanning || model.moving)
                }
                .controlSize(.regular)
                .padding(.vertical, 6)
                if let message = model.message {
                    Text(message).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                }
            }
            ForEach(CleanupItem.Group.allCases, id: \.self) { group in
                let items = model.items.filter { $0.group == group }
                if !items.isEmpty {
                    SettingsCard(group.rawValue) {
                        if group == .ai {
                            Picker("Claude Code: not used for", selection: $model.claudeDays) {
                                ForEach(CleanupModel.ages, id: \.self) { Text($0 == 1 ? "1 day" : "\($0) days").tag($0) }
                            }
                            .font(.system(size: 11)).foregroundStyle(.secondary)
                            .fixedSize().disabled(model.scanning || model.moving)
                        }
                    } content: {
                        ForEach(items) { item in
                            CleanupRow(item: item, isOn: Binding(
                                get: { model.selected.contains(item.id) && item.blocked == nil },
                                set: { if $0 { model.selected.insert(item.id) } else { model.selected.remove(item.id) } }))
                        }
                    }
                }
            }
        }
        .onAppear { if model.items.isEmpty, !model.scanning { model.scan() } }
        .confirmationDialog("Move \(Format.disk(model.selectedSize)) to the Trash?", isPresented: $confirming) {
            Button("Move to Trash") { model.moveSelectedToTrash() }
        } message: {
            Text(model.selectedItems.map(\.title).joined(separator: ", "))
        }
    }
}

private struct CleanupRow: View {
    let item: CleanupItem
    @Binding var isOn: Bool

    var body: some View {
        HStack(spacing: 10) {
            Toggle(item.title, isOn: $isOn).toggleStyle(.checkbox).labelsHidden().disabled(item.blocked != nil)
            VStack(alignment: .leading, spacing: 1) {
                Text(item.title).lineLimit(1).truncationMode(.middle)
                if let line = item.blocked ?? item.note {
                    Text(line).font(.system(size: 11)).foregroundStyle(item.blocked == nil ? Color.secondary : Color.orange)
                }
            }
            Spacer(minLength: 8)
            Text(Format.disk(item.size)).monospacedDigit().foregroundStyle(.secondary)
            if item.paths.count == 1 {
                Button { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: item.paths[0])]) } label: {
                    Image(systemName: "folder")
                }
                .buttonStyle(.borderless).foregroundStyle(.secondary)
                .help("Show in Finder").accessibilityLabel("Show \(item.title) in Finder")
                .frame(width: 18)
            } else {
                Color.clear.frame(width: 18, height: 1)
            }
        }
    }
}
