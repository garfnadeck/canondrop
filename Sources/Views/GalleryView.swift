import SwiftUI

private enum GalleryFilter: String, CaseIterable, Identifiable {
    case all = "Todas"
    case favorites = "★ Favoritas"
    case raw = "RAW"
    case jpeg = "JPG / HEIF"
    case rejected = "✕ Rejeitadas"

    var id: String { rawValue }
}

struct GalleryView: View {
    @Environment(TransferManager.self) private var manager
    @State private var selectedItemID: UUID?
    @State private var activeFilter: GalleryFilter = .all
    @State private var showBatchShare = false
    @State private var showFavoriteShare = false

    private let columns = [
        GridItem(.adaptive(minimum: 112), spacing: 6)
    ]

    private var filteredItems: [TransferredMediaItem] {
        switch activeFilter {
        case .all:
            return manager.transferredItems.filter { $0.curationFlag != .rejected }
        case .favorites:
            return manager.transferredItems.filter { $0.curationFlag == .favorite }
        case .raw:
            return manager.transferredItems.filter { $0.format == .raw }
        case .jpeg:
            return manager.transferredItems.filter { $0.format == .jpeg || $0.format == .heif }
        case .rejected:
            return manager.transferredItems.filter { $0.curationFlag == .rejected }
        }
    }

    var body: some View {
        let favCount = manager.transferredItems.filter { $0.curationFlag == .favorite }.count

        NavigationStack {
            VStack(spacing: 0) {
                if !manager.transferredItems.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(GalleryFilter.allCases) { f in
                                let active = (activeFilter == f)
                                let title = (f == .favorites && favCount > 0) ? "★ Favoritas (\(favCount))" : f.rawValue
                                Button {
                                    activeFilter = f
                                } label: {
                                    Text(title)
                                        .font(.caption.weight(.semibold))
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 6)
                                        .background(active ? manager.settings.appTheme.accent : manager.settings.appTheme.surface, in: Capsule())
                                        .foregroundStyle(active ? .white : .secondary)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                    }
                }

                Group {
                    if filteredItems.isEmpty {
                        ContentUnavailableView(
                            manager.transferredItems.isEmpty ? "Nenhuma foto recebida ainda" : "Nenhuma foto neste filtro",
                            systemImage: "photo.on.rectangle.angled",
                            description: Text(manager.transferredItems.isEmpty
                                ? "Assim que você disparar na sua câmera Canon, as fotos aparecerão aqui com curadoria ★."
                                : "Toque em outro filtro acima para ver as demais fotos.")
                        )
                    } else {
                        ScrollView {
                            LazyVGrid(columns: columns, spacing: 6) {
                                ForEach(filteredItems) { item in
                                    let isFav = item.curationFlag == .favorite
                                    let isRej = item.curationFlag == .rejected
                                    ZStack(alignment: .topTrailing) {
                                        Button {
                                            selectedItemID = item.id
                                        } label: {
                                            ZStack(alignment: .bottomLeading) {
                                                ThumbnailView(path: item.thumbnailPath, format: item.format)
                                                    .frame(height: 120)
                                                    .frame(maxWidth: .infinity)
                                                    .clipped()
                                                    .opacity(isRej ? 0.4 : 1.0)

                                                LinearGradient(
                                                    colors: [.clear, .black.opacity(0.75)],
                                                    startPoint: .center,
                                                    endPoint: .bottom
                                                )

                                                HStack(spacing: 4) {
                                                    FormatBadge(format: item.format)
                                                    if item.queuedForLightroom {
                                                        Image(systemName: item.uploadedToLightroom ? "checkmark.icloud.fill" : "sparkles")
                                                            .font(.system(size: 10))
                                                            .foregroundStyle(item.uploadedToLightroom ? .cyan : .orange)
                                                    } else if item.queuedForGoogleDrive {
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

                                        Button {
                                            manager.setCurationFlag(itemID: item.id, flag: .favorite)
                                        } label: {
                                            Image(systemName: isFav ? "star.fill" : "star")
                                                .font(.system(size: 11, weight: .bold))
                                                .foregroundStyle(isFav ? .black : .white)
                                                .padding(5)
                                                .background(isFav ? Color.yellow : Color.black.opacity(0.5), in: Circle())
                                        }
                                        .buttonStyle(.plain)
                                        .padding(5)
                                    }
                                }
                            }
                            .padding(10)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(manager.settings.appTheme.background)
            .navigationTitle("Recebidas (\(manager.transferredItems.count))")
            .toolbar {
                let favURLs = manager.shareableFavoriteURLs()
                let rawURLs = manager.shareableLocalRAWURLs()
                if !favURLs.isEmpty || !rawURLs.isEmpty {
                    ToolbarItemGroup(placement: .topBarLeading) {
                        if !favURLs.isEmpty {
                            Button {
                                showFavoriteShare = true
                            } label: {
                                Label("★ \(favURLs.count)", systemImage: "star.fill")
                                    .foregroundStyle(.yellow)
                            }
                        }
                        if !rawURLs.isEmpty {
                            Button {
                                showBatchShare = true
                            } label: {
                                Label("\(rawURLs.count) RAW", systemImage: "square.and.arrow.up")
                            }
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
            .sheet(isPresented: $showFavoriteShare) {
                ActivityShareSheet(items: manager.shareableFavoriteURLs())
            }
            .sheet(isPresented: Binding(
                get: { selectedItemID != nil },
                set: { if !$0 { selectedItemID = nil } }
            )) {
                if let id = selectedItemID,
                   let liveItem = manager.transferredItems.first(where: { $0.id == id }) {
                    MediaDetailSheet(item: liveItem)
                }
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
        let isFav = item.curationFlag == .favorite
        let isRej = item.curationFlag == .rejected

        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    ThumbnailView(path: item.thumbnailPath, format: item.format)
                        .aspectRatio(contentMode: .fit)
                        .frame(maxHeight: 360)
                        .clipShape(RoundedRectangle(cornerRadius: 16))

                    HStack(spacing: 12) {
                        Button {
                            manager.setCurationFlag(itemID: item.id, flag: .favorite)
                        } label: {
                            Label(
                                isFav ? "Favoritada ★" : (item.pendingApprovalForCloud ? "Aprovar e Subir ★" : "Favoritar"),
                                systemImage: isFav ? "star.fill" : "star"
                            )
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(isFav ? .yellow : .gray.opacity(0.35))
                        .foregroundStyle(isFav ? .black : .primary)

                        Button {
                            manager.setCurationFlag(itemID: item.id, flag: .rejected)
                        } label: {
                            Label(isRej ? "Rejeitada" : "Rejeitar", systemImage: "xmark")
                                .font(.subheadline.weight(.semibold))
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(isRej ? .red : .gray.opacity(0.35))
                    }

                    VStack(alignment: .leading, spacing: 10) {
                        detailRow("Arquivo", item.filename)
                        detailRow("Formato", item.format.rawValue)
                        detailRow("Tamanho", item.formattedSize)
                        detailRow("Velocidade", String(format: "%.1f MB/s (%.2fs)", item.speedMBps, item.durationSeconds))
                        detailRow("Recebido às", item.timestamp.formatted(date: .omitted, time: .standard))
                        detailRow("Destino", item.savedDestinationLabel)
                        if item.queuedForLightroom {
                            detailRow("Adobe Lightroom", item.uploadedToLightroom ? "Enviado ✓" : "Na fila / Enviando")
                        }
                        if item.queuedForGoogleDrive {
                            detailRow("Google Drive", item.uploadedToGoogleDrive ? "Enviado ✓" : "Na fila / Enviando")
                        }
                        detailRow("GPS (Geotag)", item.hadGeotag ? "Adicionado ✓" : "Não")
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
