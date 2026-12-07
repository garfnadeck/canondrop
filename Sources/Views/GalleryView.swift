import SwiftUI

struct GalleryView: View {
    @Environment(TransferManager.self) private var manager
    @State private var selectedItem: TransferredMediaItem?
    @State private var showBatchShare = false

    private let columns = [
        GridItem(.flexible(), spacing: 6),
        GridItem(.flexible(), spacing: 6),
        GridItem(.flexible(), spacing: 6)
    ]

    var body: some View {
        NavigationStack {
            Group {
                if manager.transferredItems.isEmpty {
                    ContentUnavailableView(
                        "Nenhuma foto recebida ainda",
                        systemImage: "photo.on.rectangle.angled",
                        description: Text("Assim que você disparar na sua câmera Canon, as fotos aparecerão aqui e no seu app Fotos automaticamente.")
                    )
                } else {
                    ScrollView {
                        LazyVGrid(columns: columns, spacing: 6) {
                            ForEach(manager.transferredItems) { item in
                                Button {
                                    selectedItem = item
                                } label: {
                                    ZStack(alignment: .bottomLeading) {
                                        ThumbnailView(path: item.thumbnailPath, format: item.format)
                                            .frame(height: 120)
                                            .frame(maxWidth: .infinity)
                                            .clipped()

                                        LinearGradient(
                                            colors: [.clear, .black.opacity(0.75)],
                                            startPoint: .center,
                                            endPoint: .bottom
                                        )

                                        HStack(spacing: 4) {
                                            FormatBadge(format: item.format)
                                            if item.queuedForGoogleDrive {
                                                Image(systemName: item.uploadedToGoogleDrive ? "checkmark.icloud.fill" : "icloud.and.arrow.up")
                                                    .font(.system(size: 10))
                                                    .foregroundStyle(item.uploadedToGoogleDrive ? .green : .cyan)
                                            }
                                            if item.hadGeotag {
                                                Image(systemName: "location.fill")
                                                    .font(.system(size: 9))
                                                    .foregroundStyle(.green)
                                            }
                                        }
                                        .padding(6)
                                    }
                                    .clipShape(RoundedRectangle(cornerRadius: 10))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(10)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(manager.settings.appTheme.background)
            .navigationTitle("Recebidas (\(manager.transferredItems.count))")
            .toolbar {
                let rawURLs = manager.shareableLocalRAWURLs()
                if !rawURLs.isEmpty {
                    ToolbarItem(placement: .topBarLeading) {
                        Button {
                            showBatchShare = true
                        } label: {
                            Label("Enviar \(rawURLs.count) RAW", systemImage: "square.and.arrow.up")
                        }
                    }
                }
                if !manager.transferredItems.isEmpty {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Limpar Lista", role: .destructive) {
                            manager.clearHistory()
                        }
                    }
                }
            }
            .sheet(isPresented: $showBatchShare) {
                ActivityShareSheet(items: manager.shareableLocalRAWURLs())
            }
            .sheet(item: $selectedItem) { item in
                MediaDetailSheet(item: item)
            }
        }
    }
}

private struct MediaDetailSheet: View {
    let item: TransferredMediaItem
    @Environment(TransferManager.self) private var manager
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let theme = manager.settings.appTheme
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    ThumbnailView(path: item.thumbnailPath, format: item.format)
                        .aspectRatio(contentMode: .fit)
                        .frame(maxHeight: 360)
                        .clipShape(RoundedRectangle(cornerRadius: 16))

                    VStack(alignment: .leading, spacing: 10) {
                        detailRow("Arquivo", item.filename)
                        detailRow("Formato", item.format.rawValue)
                        detailRow("Tamanho", item.formattedSize)
                        detailRow("Velocidade", String(format: "%.1f MB/s (%.2fs)", item.speedMBps, item.durationSeconds))
                        detailRow("Recebido às", item.timestamp.formatted(date: .omitted, time: .standard))
                        detailRow("Destino", item.savedDestinationLabel)
                        if item.queuedForGoogleDrive {
                            detailRow("Google Drive", item.uploadedToGoogleDrive ? "Enviado ✓" : "Na fila / Enviando")
                        }
                        detailRow("GPS (Geotag)", item.hadGeotag ? "Adicionado" : "Não")
                        if let error = item.errorMessage {
                            detailRow("Aviso", error)
                        }
                    }
                    .padding(16)
                    .background(theme.surface, in: RoundedRectangle(cornerRadius: 16))
                    .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(theme.border, lineWidth: 1))

                    if let fileURL = item.savedFileURL {
                        ShareLink(item: fileURL) {
                            Label("Compartilhar arquivo original", systemImage: "square.and.arrow.up")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
                .padding()
            }
            .background(theme.background)
            .navigationTitle(item.filename)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Fechar") { dismiss() }
                }
            }
        }
    }

    private func detailRow(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            Text(value)
                .font(.caption.weight(.medium))
                .multilineTextAlignment(.trailing)
        }
    }
}
