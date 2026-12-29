import SwiftUI

/// The compact menu bar panel section: warnings, every rule with its switch,
/// and the way into the editor.
struct KeyboardSection: View {
    @ObservedObject var module: KeyboardModule

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            KeyboardStatus(module: module, compact: true)
            ForEach(module.rules) { rule in
                VStack(alignment: .leading, spacing: 2) {
                    row(rule.title, help: rule.detail, isOn: Binding(get: { rule.enabled }, set: { module.setEnabled(rule.id, $0) }))
                    if rule.enabled, let issue = module.issues(rule.id).first(where: \.isError) {
                        Text(issue.text).font(.system(size: 11)).foregroundStyle(.orange).lineLimit(2)
                    }
                }
            }
            if !module.rules.isEmpty { Rectangle().fill(Surface.line).frame(height: 0.5) }
            row("Disable built-in keyboard", help: builtInDetail, isOn: $module.disableBuiltInWhenExternalConnected)
            row("Cut files in Finder with ⌘X", help: "⌘V then moves them", isOn: $module.cutInFinder)
        }
        .font(.system(size: 12))
    }

    private func row(_ title: String, help: String, isOn: Binding<Bool>) -> some View {
        HStack {
            Text(title).lineLimit(1)
            Spacer(minLength: 4)
            MiniSwitch(title, isOn: isOn)
        }
        .help(help)
    }

    private var builtInDetail: String {
        if module.builtInDisabled {
            let names = module.externalKeyboards.map(\.name).joined(separator: ", ")
            return "Active · \(names)"
        }
        return "When an external keyboard is connected"
    }
}
