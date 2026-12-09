import SwiftUI

struct DashboardView: View {
    @Environment(TransferManager.self) private var manager
    @State private var copiedText: String?
    @State private var showLightroomAlbumPicker = false

    private var theme: AppTheme { manager.settings.appTheme }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    quickStatusPillsBar
                    statusHeroCard

                    if let transfer = manager.activeTransfer {
                        activeTransferCard(transfer)
                    }

                    if manager.driveSync.isUploading || manager.driveSync.pendingCount > 0 {
                        compactDriveActivityBanner
                    }

                    if manager.lightroomSync.isUploading || manager.lightroomSync.pendingCount > 0 {
                        compactLightroomActivityBanner
                    }

                    statsRowCard

                    if !manager.transferredItems.isEmpty {
                        recentTransfersSection
                    }
                }
                .padding()
            }
            .background(theme.background)
            .navigationTitle("CanonDrop")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        manager.networkMonitor.refreshInterfaces()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                }
            }
            .overlay(alignment: .bottom) {
                if let copiedText {
                    Text("Copiado: \(copiedText)")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(.ultraThinMaterial, in: Capsule())
                        .padding(.bottom, 16)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .sheet(isPresented: $showLightroomAlbumPicker) {
                LightroomAlbumPickerSheet()
            }
        }
    }

    // MARK: - Quick Studio Status Pills (GPS ✓ + Clickable Lightroom Album + Curation)

    private var quickStatusPillsBar: some View {
        let s = manager.settings
        let hasGPS = s.geotagPhotos && manager.backgroundKeeper.latestLocation != nil
        let gpsColor: Color = !s.geotagPhotos ? .gray : (hasGPS ? .green : .orange)
        let gpsText: String = !s.geotagPhotos ? "GPS off" : (hasGPS ? "GPS ✓" : "GPS buscando...")

        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                Button {
                    if let loc = manager.backgroundKeeper.latestLocation {
                        let coordText = String(format: "%.5f, %.5f", loc.coordinate.latitude, loc.coordinate.longitude)
                        withAnimation { copiedText = "GPS \(coordText)" }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
                            withAnimation { copiedText = nil }
                        }
                    } else if s.geotagPhotos {
                        manager.backgroundKeeper.requestAlwaysLocationPermission()
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "location.fill")
                            .font(.caption2)
                        Text(gpsText)
                            .font(.caption2.weight(.semibold))
                    }
                    .foregroundStyle(gpsColor)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(gpsColor.opacity(0.15), in: Capsule())
                    .overlay(Capsule().strokeBorder(gpsColor.opacity(0.4), lineWidth: 1))
                }
                .buttonStyle(.plain)

                if manager.lightroomSync.isSignedIn {
                    let albumName = s.lightroomAlbumName.trimmingCharacters(in: .whitespacesAndNewlines)
                    let albumLabel = albumName.isEmpty ? "Todas as Fotos" : albumName
                    Button {
                        showLightroomAlbumPicker = true
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "folder.fill")
                                .font(.caption2)
                            Text("LR: \(albumLabel)")
                                .font(.caption2.weight(.semibold))
                                .lineLimit(1)
                        }
                        .foregroundStyle(.cyan)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Color.cyan.opacity(0.15), in: Capsule())
                        .overlay(Capsule().strokeBorder(Color.cyan.opacity(0.4), lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                } else if manager.driveSync.isSignedIn {
                    let folder = s.googleDriveFolderName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "CanonDrop" : s.googleDriveFolderName
                    HStack(spacing: 5) {
                        Image(systemName: "icloud.and.arrow.up.fill")
                            .font(.caption2)
                        Text("Drive: \(folder)")
                            .font(.caption2.weight(.semibold))
                    }
                    .foregroundStyle(.green)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Color.green.opacity(0.15), in: Capsule())
                    .overlay(Capsule().strokeBorder(Color.green.opacity(0.4), lineWidth: 1))
                }

                if s.curationApprovalBeforeCloud {
                    HStack(spacing: 4) {
                        Image(systemName: "star.fill")
                            .font(.caption2)
                        Text("Curadoria ★")
                            .font(.caption2.weight(.semibold))
                    }
                    .foregroundStyle(.yellow)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Color.yellow.opacity(0.15), in: Capsule())
                    .overlay(Capsule().strokeBorder(Color.yellow.opacity(0.4), lineWidth: 1))
                }
            }
        }
    }

    // MARK: - Hero Status Card

    private var statusHeroCard: some View {
        VStack(spacing: 16) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        Circle()
                            .fill(statusColor)
                            .frame(width: 11, height: 11)
                            .shadow(color: statusColor.opacity(0.8), radius: 6)

                        Text(statusTitle)
                            .font(.headline)
                            .foregroundStyle(theme.primaryText)
                    }

                    Text(statusSubtitle)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Button {
                    manager.toggleServer()
                } label: {
                    Image(systemName: manager.isServerRunning ? "power.circle.fill" : "power.circle")
                        .font(.system(size: 42))
                        .foregroundStyle(manager.isServerRunning ? Color("AccentColor") : .secondary)
                }
                .buttonStyle(.plain)
            }

            // Quick CCAPI Auto-Sync (WITHOUT Live View!) button
            if !manager.ccapi.isConnected {
                if manager.ccapi.isReconnecting {
                    HStack(spacing: 10) {
                        ProgressView()
                            .tint(.orange)
                        Text("Câmera em standby — reconectando automaticamente...")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.orange)
                        Spacer()
                        Button("Parar") {
                            manager.ccapi.disconnect()
                        }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.orange)
                    }
                    .padding(10)
                    .background(Color.orange.opacity(0.14), in: RoundedRectangle(cornerRadius: 12))
                } else {
                    HStack(spacing: 8) {
                        Button {
                            manager.networkMonitor.refreshInterfaces()
                            Task {
                                if manager.settings.ccapiCameraIP.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                    await manager.ccapi.autoDiscoverAndConnect(
                                        knownPeerIPs: manager.connectedClientIPs,
                                        wifiIP: manager.networkMonitor.wifiIP,
                                        autoStartLiveView: false
                                    )
                                } else {
                                    await manager.ccapi.connect(
                                        autoStartLiveView: false,
                                        knownPeerIPs: manager.connectedClientIPs,
                                        wifiIP: manager.networkMonitor.wifiIP
                                    )
                                }
                            }
                        } label: {
                            HStack(spacing: 8) {
                                if manager.ccapi.isConnecting || manager.ccapi.isScanning {
                                    ProgressView()
                                        .tint(.white)
                                    Text(manager.ccapi.isScanning ? "Buscando câmera..." : "Conectando...")
                                } else {
                                    Image(systemName: "arrow.triangle.2.circlepath.camera.fill")
                                    Text("Conectar Auto-Sync")
                                }
                            }
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(manager.ccapi.isConnecting || manager.ccapi.isScanning)

                        Button {
                            manager.networkMonitor.refreshInterfaces()
                            Task {
                                await manager.ccapi.autoDiscoverAndConnect(
                                    knownPeerIPs: manager.connectedClientIPs,
                                    wifiIP: manager.networkMonitor.wifiIP,
                                    autoStartLiveView: false
                                )
                            }
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "magnifyingglass")
                                Text("Buscar IP")
                            }
                            .font(.caption.weight(.semibold))
                            .padding(.vertical, 10)
                            .padding(.horizontal, 4)
                        }
                        .buttonStyle(.bordered)
                        .disabled(manager.ccapi.isConnecting || manager.ccapi.isScanning)
                    }
                }
            } else {
                HStack(spacing: 10) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                    Text(manager.ccapi.isLiveViewActive
                         ? "Live View + Auto-Sync ativos"
                         : "Auto-Sync em 2º plano ativo (Live View desligado)")
                        .font(.caption.weight(.semibold))
                    Spacer()
                    Button("Desconectar") {
                        manager.ccapi.disconnect()
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.orange)
                }
                .padding(10)
                .background(Color.green.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
            }

            if let ccapiErr = manager.ccapi.connectionError, !manager.ccapi.isConnected {
                VStack(alignment: .leading, spacing: 6) {
                    Text(ccapiErr)
                        .font(.caption2)
                        .foregroundStyle(.orange)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if ccapiErr.contains("Rede Local") {
                        Button("Abrir Ajustes do iPhone") {
                            if let url = URL(string: UIApplication.openSettingsURLString) {
                                UIApplication.shared.open(url)
                            }
                        }
                        .font(.caption2.weight(.semibold))
                    }
                }
            }

            // Background Keep-Alive Status Banner
            HStack(spacing: 10) {
                Image(systemName: keepAliveActive ? "moon.stars.fill" : "moon.zzz")
                    .foregroundStyle(keepAliveActive ? .green : .orange)
                VStack(alignment: .leading, spacing: 2) {
                    Text(keepAliveActive ? "Segundo plano ativo" : "Segundo plano desativado")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(theme.primaryText)
                    Text(keepAliveDetailText)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(12)
            .background(theme.surfaceAlt, in: RoundedRectangle(cornerRadius: 12))

            if let error = manager.serverError {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.yellow)
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.yellow)
                    Spacer()
                }
                .padding(10)
                .background(Color.yellow.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
            }

            if manager.photosPermissionStatus == .denied || manager.photosPermissionStatus == .restricted {
                HStack(spacing: 8) {
                    Image(systemName: "photo.badge.exclamationmark")
                        .foregroundStyle(.orange)
                    Text("Sem permissão no app Fotos. Libere em Ajustes > CanonDrop > Fotos.")
                        .font(.caption)
                        .foregroundStyle(.orange)
                    Spacer()
                }
                .padding(10)
                .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
            }
        }
        .padding(18)
        .background(theme.surface, in: RoundedRectangle(cornerRadius: 20))
        .overlay(
            RoundedRectangle(cornerRadius: 20)
                .strokeBorder(statusColor.opacity(manager.isCameraConnected ? 0.6 : 0.22), lineWidth: 1)
        )
    }

    private var statusColor: Color {
        if manager.ccapi.isConnected || manager.connectedClientCount > 0 { return .green }
        if !manager.isServerRunning { return .gray }
        return theme.accent
    }

    private var statusTitle: String {
        if manager.ccapi.isConnected { return "\(manager.ccapi.cameraName) (CCAPI)" }
        if manager.connectedClientCount > 0 { return "Câmera Canon Conectada (FTP)" }
        if !manager.isServerRunning { return "Receptor Desligado" }
        return "Aguardando Câmera Canon"
    }

    private var statusSubtitle: String {
        if manager.ccapi.isConnected {
            let autoText = manager.settings.ccapiAutoDownload
                ? "Auto-Download ativo • Fotos vão para Fotos e Google Drive."
                : "Live View ativo • Ative Auto-baixar na aba Live View."
            return "\(manager.ccapi.cameraName) (\(manager.settings.ccapiCameraIP)) • \(autoText)"
        }
        if manager.connectedClientCount > 0 {
            let ips = manager.connectedClientIPs.joined(separator: ", ")
            return "Sessão FTP ativa (\(ips)). Pode bloquear a tela e fotografar."
        }
        if !manager.isServerRunning {
            return "Toque no botão ao lado para ligar FTP ou conecte pela aba Live View (CCAPI)."
        }
        return "Porta FTP \(manager.settings.ftpPort) aberta. Conecte por FTP ou pela aba Live View (CCAPI)."
    }

    private var keepAliveActive: Bool {
        (manager.isServerRunning || (manager.ccapi.isConnected && manager.settings.ccapiAutoDownload))
            && (manager.backgroundKeeper.isAudioKeepAliveActive || manager.backgroundKeeper.isLocationKeepAliveActive)
    }

    private var keepAliveDetailText: String {
        if !manager.isServerRunning {
            return "Ativa automaticamente quando o receptor ligar."
        }
        var parts: [String] = []
        if manager.backgroundKeeper.isAudioKeepAliveActive { parts.append("Áudio silencioso") }
        if manager.backgroundKeeper.isLocationKeepAliveActive { parts.append("GPS") }
        if parts.isEmpty {
            return "O iOS suspenderá transferências ~30s após sair do app."
        }
        return "\(parts.joined(separator: " + ")) • Pode usar outros apps ou bloquear a tela."
    }

    // MARK: - Active Transfer Card

    private func activeTransferCard(_ transfer: ActiveTransferState) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                ProgressView()
                    .tint(Color("AccentColor"))
                Text("Recebendo \(transfer.filename)")
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                Spacer()
                Text(String(format: "%.1f MB/s", transfer.bytesPerSecond / 1_048_576.0))
                    .font(.caption.monospacedDigit().weight(.semibold))
                    .foregroundStyle(Color("AccentColor"))
            }

            HStack {
                Text(ByteCountFormatter.string(fromByteCount: Int64(transfer.bytesReceived), countStyle: .file))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                Spacer()
                Text("Salvando em \(manager.settings.destination.title)")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .background(Color("AccentColor").opacity(0.14), in: RoundedRectangle(cornerRadius: 16))
        .overlay(
            RoundedRectangle(cornerRadius: 16)
                .strokeBorder(Color("AccentColor").opacity(0.45), lineWidth: 1)
        )
    }

    // MARK: - Google Drive Card

    private var shouldShowDriveCard: Bool {
        manager.settings.rawDestination == .googleDrive
            || manager.settings.googleDriveSyncAllFormats
            || manager.driveSync.pendingCount > 0
            || manager.driveSync.isUploading
    }

    private var googleDriveCard: some View {
        let drive = manager.driveSync
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label(
                    drive.isSignedIn ? "Google Drive Sync" : "Google Drive (Conectar)",
                    systemImage: drive.isSignedIn ? "icloud.and.arrow.up.fill" : "icloud.slash"
                )
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(drive.isSignedIn ? .green : .orange)

                Spacer()

                if drive.isSignedIn {
                    Text(manager.settings.googleDriveNetworkPolicy.shortLabel)
                        .font(.system(size: 10, weight: .semibold))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Color.white.opacity(0.08), in: Capsule())
                        .foregroundStyle(.secondary)
                }
            }

            if drive.isUploading, let filename = drive.activeUploadFilename {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("Subindo \(filename)")
                            .font(.caption)
                            .lineLimit(1)
                        Spacer()
                        Text("\(Int(drive.activeUploadProgress * 100))%")
                            .font(.caption.monospacedDigit().weight(.semibold))
                    }
                    ProgressView(value: drive.activeUploadProgress)
                        .tint(.green)
                }
            } else if !drive.isSignedIn {
                NavigationLink {
                    GoogleDriveSetupView()
                } label: {
                    HStack {
                        Text(drive.pendingCount > 0
                             ? "\(drive.pendingCount) cRAW(s) na fila. Conecte sua conta Google para enviar."
                             : "Configure sua conta Google para enviar cRAWs automaticamente em 2º plano.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.leading)
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .buttonStyle(.plain)
            } else if drive.pendingCount > 0 {
                HStack {
                    if let reason = drive.waitingForNetworkReason {
                        Text("\(reason) • \(drive.pendingCount) na fila")
                            .font(.caption)
                            .foregroundStyle(.orange)
                        Spacer()
                        Button("Forçar") {
                            drive.retryFailedAndProcess(forceNetwork: true)
                        }
                        .font(.caption.weight(.semibold))
                        .buttonStyle(.bordered)
                    } else {
                        Text("\(drive.pendingCount) arquivo(s) aguardando envio")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("Enviar Agora") {
                            drive.retryFailedAndProcess()
                        }
                        .font(.caption.weight(.semibold))
                        .buttonStyle(.bordered)
                    }
                }
            } else {
                NavigationLink {
                    GoogleDriveSetupView()
                } label: {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("Pasta: \(drive.targetFolderDisplayPath)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }

                        if drive.completedRecords.isEmpty {
                            Text("Nenhum arquivo enviado ao Drive ainda nesta sessão (\(drive.uploadedCountThisSession) enviados).")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        } else {
                            ForEach(drive.completedRecords.prefix(3)) { rec in
                                HStack(spacing: 6) {
                                    Image(systemName: "checkmark.icloud.fill")
                                        .font(.caption2)
                                        .foregroundStyle(.green)
                                    Text(rec.filename)
                                        .font(.caption2.weight(.medium))
                                        .lineLimit(1)
                                    Spacer()
                                    Text("\(ByteCountFormatter.string(fromByteCount: Int64(rec.byteCount), countStyle: .file)) • \(rec.uploadedAt.formatted(date: .omitted, time: .shortened))")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
                .buttonStyle(.plain)
            }
        }
        .padding(14)
        .background(theme.surface, in: RoundedRectangle(cornerRadius: 16))
        .overlay(
            RoundedRectangle(cornerRadius: 16)
                .strokeBorder((drive.isSignedIn ? Color.green : Color.orange).opacity(0.28), lineWidth: 1)
        )
    }

    // MARK: - Network Endpoints Card

    private var networkEndpointsCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Endereços para a Câmera Canon", systemImage: "wifi")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text("Porta \(manager.settings.ftpPort)")
                    .font(.caption.monospacedDigit().weight(.semibold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.white.opacity(0.08), in: Capsule())
            }

            // Always show Hotspot IP row (active or standby)
            endpointRow(
                title: "Acesso Pessoal (Hotspot)",
                ip: manager.networkMonitor.hotspotIP ?? "172.20.10.1",
                isActive: manager.networkMonitor.hotspotIP != nil,
                badge: manager.networkMonitor.hotspotIP != nil ? "ATIVO" : "PADRÃO iOS"
            )

            if let wifiIP = manager.networkMonitor.wifiIP {
                endpointRow(
                    title: "Wi-Fi Local",
                    ip: wifiIP,
                    isActive: true,
                    badge: "ATIVO"
                )
            }

            Text(
                manager.settings.allowAnonymous
                    ? "Login na câmera: Anônimo (ou qualquer usuário/senha)"
                    : "Login na câmera: Usuário \"\(manager.settings.ftpUsername)\" • Senha configurada nos Ajustes"
            )
            .font(.caption2)
            .foregroundStyle(.secondary)
        }
        .padding(16)
        .background(theme.surface, in: RoundedRectangle(cornerRadius: 18))
        .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(theme.border, lineWidth: 1))
    }

    private func endpointRow(title: String, ip: String, isActive: Bool, badge: String) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(title)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(badge)
                        .font(.system(size: 9, weight: .bold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(
                            (isActive ? Color.green : Color.gray).opacity(0.22),
                            in: Capsule()
                        )
                        .foregroundStyle(isActive ? .green : .secondary)
                }
                Text(ip)
                    .font(.title3.monospaced().weight(.semibold))
                    .foregroundStyle(theme.primaryText)
            }

            Spacer()

            Button {
                UIPasteboard.general.string = ip
                withAnimation { copiedText = ip }
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) {
                    withAnimation { copiedText = nil }
                }
            } label: {
                Image(systemName: "doc.on.doc")
                    .font(.subheadline)
                    .padding(10)
                    .background(theme.surfaceAlt, in: Circle())
            }
            .buttonStyle(.plain)
        }
        .padding(12)
        .background(theme.surfaceAlt, in: RoundedRectangle(cornerRadius: 12))
    }

    // MARK: - Compact Drive Activity Banner (only shown while uploading / queued)

    private var compactDriveActivityBanner: some View {
        let drive = manager.driveSync
        return VStack(alignment: .leading, spacing: 8) {
            if drive.isUploading, let filename = drive.activeUploadFilename {
                HStack {
                    Image(systemName: "icloud.and.arrow.up.fill")
                        .foregroundStyle(.green)
                    Text("Enviando \(filename) ao Drive")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(theme.primaryText)
                        .lineLimit(1)
                    Spacer()
                    Text("\(Int(drive.activeUploadProgress * 100))%")
                        .font(.caption.monospacedDigit().weight(.bold))
                        .foregroundStyle(.green)
                }
                ProgressView(value: drive.activeUploadProgress)
                    .tint(.green)
            } else if drive.pendingCount > 0 {
                HStack {
                    Image(systemName: "icloud.and.arrow.up")
                        .foregroundStyle(.orange)
                    Text(drive.waitingForNetworkReason != nil
                         ? "\(drive.waitingForNetworkReason!) • \(drive.pendingCount) na fila"
                         : "\(drive.pendingCount) arquivo(s) na fila do Drive")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(theme.primaryText)
                    Spacer()
                    Button("Enviar") {
                        drive.retryFailedAndProcess(forceNetwork: true)
                    }
                    .font(.caption.weight(.semibold))
                    .buttonStyle(.bordered)
                }
            }
        }
        .padding(14)
        .background(theme.surface, in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Color.green.opacity(0.3), lineWidth: 1))
    }

    // MARK: - Compact Lightroom Activity Banner (only shown while uploading / queued)

    private var compactLightroomActivityBanner: some View {
        let lr = manager.lightroomSync
        return VStack(alignment: .leading, spacing: 8) {
            if lr.isUploading, let filename = lr.activeUploadFilename {
                HStack {
                    Image(systemName: "sparkles")
                        .foregroundStyle(.cyan)
                    Text("Enviando \(filename) ao Lightroom")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(theme.primaryText)
                        .lineLimit(1)
                    Spacer()
                    Text("\(Int(lr.activeUploadProgress * 100))%")
                        .font(.caption.monospacedDigit().weight(.bold))
                        .foregroundStyle(.cyan)
                }
                ProgressView(value: lr.activeUploadProgress)
                    .tint(.cyan)
            } else if lr.pendingCount > 0 {
                HStack {
                    Image(systemName: "sparkles")
                        .foregroundStyle(.orange)
                    Text(lr.waitingForNetworkReason != nil
                         ? "\(lr.waitingForNetworkReason!) • \(lr.pendingCount) na fila LR"
                         : "\(lr.pendingCount) arquivo(s) na fila do Lightroom")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(theme.primaryText)
                    Spacer()
                    Button("Enviar") {
                        lr.retryFailedAndProcess(forceNetwork: true)
                    }
                    .font(.caption.weight(.semibold))
                    .buttonStyle(.bordered)
                }
            }
        }
        .padding(14)
        .background(theme.surface, in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Color.cyan.opacity(0.35), lineWidth: 1))
    }

    // MARK: - Stats Row

    private var statsRowCard: some View {
        HStack(spacing: 12) {
            statBox(
                title: "Recebidas",
                value: "\(manager.transferredItems.count)",
                icon: "photo.stack"
            )
            statBox(
                title: "Volume",
                value: ByteCountFormatter.string(fromByteCount: Int64(manager.totalBytesTransferred), countStyle: .file),
                icon: "internaldrive"
            )
            statBox(
                title: "Drive",
                value: manager.driveSync.isSignedIn ? "\(manager.driveSync.uploadedCountThisSession) enviados" : "Off",
                icon: "icloud.and.arrow.up"
            )
        }
    }

    private func statBox(title: String, value: String, icon: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Image(systemName: icon)
                .font(.caption)
                .foregroundStyle(Color("AccentColor"))
            Text(value)
                .font(.subheadline.weight(.bold))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(theme.surface, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(theme.border, lineWidth: 1))
    }

    // MARK: - Recent Transfers

    private var recentTransfersSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Últimas Recebidas")
                .font(.subheadline.weight(.semibold))

            ForEach(manager.transferredItems.prefix(6)) { item in
                HStack(spacing: 12) {
                    ThumbnailView(path: item.thumbnailPath, format: item.format)
                        .frame(width: 52, height: 52)
                        .clipShape(RoundedRectangle(cornerRadius: 10))

                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(item.filename)
                                .font(.subheadline.weight(.medium))
                                .lineLimit(1)
                            FormatBadge(format: item.format)
                        }
                        Text("\(item.formattedSize) • \(item.savedDestinationLabel)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Spacer()

                    if item.errorMessage != nil {
                        Image(systemName: "exclamationmark.circle.fill")
                            .foregroundStyle(.orange)
                    } else if item.queuedForLightroom {
                        Image(systemName: item.uploadedToLightroom ? "checkmark.icloud.fill" : "sparkles")
                            .foregroundStyle(item.uploadedToLightroom ? .cyan : .orange)
                    } else if item.queuedForGoogleDrive {
                        Image(systemName: item.uploadedToGoogleDrive ? "checkmark.icloud.fill" : "icloud.and.arrow.up")
                            .foregroundStyle(item.uploadedToGoogleDrive ? .green : .cyan)
                    } else {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                    }
                }
                .padding(10)
                .background(theme.surface, in: RoundedRectangle(cornerRadius: 14))
                .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(theme.border, lineWidth: 1))
            }
        }
    }
}

struct FormatBadge: View {
    let format: MediaFormat

    var color: Color {
        switch format {
        case .jpeg: return .blue
        case .heif: return .teal
        case .raw: return .orange
        case .video: return .purple
        case .other: return .gray
        }
    }

    var body: some View {
        Text(format.rawValue)
            .font(.system(size: 9, weight: .bold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color.opacity(0.22), in: Capsule())
            .foregroundStyle(color)
    }
}

struct ThumbnailView: View {
    let path: String?
    let format: MediaFormat

    var body: some View {
        Group {
            if let path, let uiImage = UIImage(contentsOfFile: path) {
                Image(uiImage: uiImage)
                    .resizable()
                    .scaledToFill()
            } else {
                ZStack {
                    Color.white.opacity(0.08)
                    Image(systemName: format.isVideo ? "video.fill" : "camera.aperture")
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}
