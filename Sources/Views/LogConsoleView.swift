import SwiftUI

struct LogConsoleView: View {
    @Environment(TransferManager.self) private var manager

    var body: some View {
        Group {
            if manager.logs.isEmpty {
                ContentUnavailableView(
                    "Sem eventos ainda",
                    systemImage: "terminal",
                    description: Text("Os eventos FTP, CCAPI e YouTube Live da sua câmera Canon aparecerão aqui em tempo real.")
                )
            } else {
                List(manager.logs) { entry in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(entry.timestamp.formatted(date: .omitted, time: .standard))
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(.secondary)
                        Text(entry.message)
                            .font(.system(size: 12, design: .monospaced))
                            .textSelection(.enabled)
                    }
                    .listRowBackground(manager.settings.appTheme.surface)
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
            }
        }
        .background(manager.settings.appTheme.background)
        .navigationTitle("Console FTP")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button("Copiar") {
                    let text = manager.logs.prefix(60).map { entry in
                        "[\(entry.timestamp.formatted(date: .omitted, time: .standard))] \(entry.message)"
                    }.joined(separator: "\n")
                    UIPasteboard.general.string = text
                }
                .disabled(manager.logs.isEmpty)

                Button("Limpar") {
                    manager.clearLogs()
                }
            }
        }
    }
}
