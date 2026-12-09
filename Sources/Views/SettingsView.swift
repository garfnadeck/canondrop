import SwiftUI

private enum SettingsTab: String, CaseIterable, Identifiable {
    case network = "Rede"
    case camera = "Câmera"
    case drive = "Drive"
    case lightroom = "Lightroom"
    case theme = "Tema"
    case ota = "OTA"
    case about = "Sobre"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .network: return "wifi"
        case .camera: return "camera.fill"
        case .drive: return "icloud.and.arrow.up.fill"
        case .lightroom: return "sparkles"
        case .theme: return "paintpalette.fill"
        case .ota: return "arrow.down.circle.fill"
        case .about: return "person.crop.circle.fill"
        }
    }
}

struct SettingsView: View {
    @Environment(TransferManager.self) private var manager
    @Environment(\.openURL) private var openURL
    @State private var selectedTab: SettingsTab = .network
    @State private var portText = ""
    @State private var showFolderPicker = false
    @State private var showLightroomAlbumPicker = false
    @State private var albumSearchText = ""
    @State private var copiedBanner: String?

    var body: some View {
        let theme = manager.settings.appTheme

        NavigationStack {
            VStack(spacing: 0) {
                // Clean 5-Tab Horizontal Bar (Rede | Câmera | Drive | Tema | OTA)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(SettingsTab.allCases) { tab in
                            let active = (selectedTab == tab)
                            Button {
                                withAnimation(.easeInOut(duration: 0.16)) {
                                    selectedTab = tab
                                }
                            } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: tab.icon)
                                        .font(.caption2.weight(.bold))
                                    Text(tab.rawValue)
                                        .font(.caption.weight(.semibold))
                                    if tab == .ota && manager.otaUpdater.hasUpdate {
                                        Circle()
                                            .fill(Color.green)
                                            .frame(width: 6, height: 6)
                                    }
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 9)
                                .background(
                                    active ? theme.accent : Color.clear,
                                    in: RoundedRectangle(cornerRadius: 11)
                                )
                                .foregroundStyle(active ? (theme == .graphiteEditorial || theme == .liquidGlassPro ? Color.black : Color.white) : theme.secondaryText)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(5)
                }
                .background(theme.surface, in: RoundedRectangle(cornerRadius: 14))
                .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(theme.border, lineWidth: 1))
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 10)
                .background(theme.background)

                Group {
                    switch selectedTab {
                    case .network:
                        networkSettingsTab
                    case .camera:
                        cameraSettingsTab
                    case .drive:
                        driveSettingsTab
                    case .lightroom:
                        lightroomSettingsTab
                    case .theme:
                        themeSettingsTab
                    case .ota:
                        otaSettingsTab
                    case .about:
                        aboutSettingsTab
                    }
                }
            }
            .background(theme.background)
            .navigationTitle("Ajustes")
            .navigationBarTitleDisplayMode(.inline)
            .overlay(alignment: .bottom) {
                if let copiedBanner {
                    Text("Copiado: \(copiedBanner)")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(.ultraThinMaterial, in: Capsule())
                        .padding(.bottom, 16)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .onAppear {
                portText = String(manager.settings.ftpPort)
                manager.networkMonitor.refreshInterfaces()
            }
            .sheet(isPresented: $showFolderPicker) {
                FolderPicker { url in
                    manager.saveExternalFolder(url: url)
                }
            }
            .sheet(isPresented: $showLightroomAlbumPicker) {
                LightroomAlbumPickerSheet()
            }
        }
    }

    // MARK: - Tab 1: Rede & Endereços FTP para a Câmera Canon

    private var networkSettingsTab: some View {
        @Bindable var settings = manager.settings
        let theme = settings.appTheme

        return Form {
            Section {
                networkEndpointRow(
                    title: "Acesso Pessoal (Hotspot)",
                    ip: manager.networkMonitor.hotspotIP ?? "172.20.10.1",
                    isActive: manager.networkMonitor.hotspotIP != nil,
                    badge: manager.networkMonitor.hotspotIP != nil ? "ATIVO" : "PADRÃO iOS"
                )

                if let wifiIP = manager.networkMonitor.wifiIP {
                    networkEndpointRow(
                        title: "Wi-Fi Local",
                        ip: wifiIP,
                        isActive: true,
                        badge: "ATIVO"
                    )
                }

                Button {
                    manager.networkMonitor.refreshInterfaces()
                } label: {
                    Label("Atualizar Endereços de Rede", systemImage: "arrow.clockwise")
                }
            } header: {
                Text("Endereços para a Câmera Canon")
            } footer: {
                Text("Digite um dos IPs acima na câmera se usar transferência FTP (Porta \(settings.ftpPort) • Modo Passivo).")
            }

            Section {
                Toggle("Iniciar servidor FTP ao abrir app", isOn: $settings.autoStartServer)

                HStack {
                    Text("Porta FTP")
                    Spacer()
                    TextField("2121", text: $portText)
                        .keyboardType(.numberPad)
                        .multilineTextAlignment(.trailing)
                        .frame(width: 90)
                        .onSubmit { applyPort() }
                }

                Toggle("Permitir login Anônimo", isOn: $settings.allowAnonymous)

                if !settings.allowAnonymous {
                    HStack {
                        Text("Usuário")
                        Spacer()
                        TextField("canon", text: $settings.ftpUsername)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .multilineTextAlignment(.trailing)
                    }
                    HStack {
                        Text("Senha")
                        Spacer()
                        SecureField("1234", text: $settings.ftpPassword)
                            .multilineTextAlignment(.trailing)
                    }
                }

                Button("Aplicar e Reiniciar Servidor FTP") {
                    applyPort()
                    manager.restartServer()
                }
            } header: {
                Text("Servidor FTP")
            }

            Section {
                NavigationLink {
                    LogConsoleView()
                } label: {
                    HStack {
                        Label("Console ao Vivo (CCAPI / FTP / Live)", systemImage: "terminal")
                        Spacer()
                        Text("\(manager.logs.count)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            } header: {
                Text("Diagnóstico")
            }
        }
        .scrollContentBackground(.hidden)
        .background(theme.background)
    }

    private func networkEndpointRow(title: String, ip: String, isActive: Bool, badge: String) -> some View {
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
                        .background((isActive ? Color.green : Color.gray).opacity(0.2), in: Capsule())
                        .foregroundStyle(isActive ? .green : .secondary)
                }
                Text(ip)
                    .font(.body.monospaced().weight(.semibold))
            }
            Spacer()
            Button {
                UIPasteboard.general.string = ip
                showCopied(ip)
            } label: {
                Image(systemName: "doc.on.doc")
                    .font(.subheadline)
            }
            .buttonStyle(.borderless)
        }
    }

    // MARK: - Tab 2: Câmera (Pastas expansíveis enxutas)

    private var cameraSettingsTab: some View {
        @Bindable var settings = manager.settings
        let theme = settings.appTheme

        let activeFormats: String = {
            var parts: [String] = []
            if settings.acceptJPEGAndHEIF { parts.append("JPG/HEIF") }
            if settings.acceptRAW { parts.append("RAW") }
            if settings.acceptVideo { parts.append("Vídeo") }
            return parts.isEmpty ? "Nenhum" : parts.joined(separator: " • ")
        }()

        return Form {
            Section {
                DisclosureGroup {
                    Picker("JPEG / HEIF / Vídeos", selection: $settings.destination) {
                        ForEach(SaveDestination.allCases) { dest in
                            Text(dest.title).tag(dest)
                        }
                    }

                    if settings.destination != .filesOnly {
                        HStack {
                            Text("Álbum no Fotos")
                            Spacer()
                            TextField("CanonDrop", text: $settings.albumName)
                                .multilineTextAlignment(.trailing)
                                .foregroundStyle(.secondary)
                        }
                    }

                    Picker("cRAW / RAW (.CR3)", selection: $settings.rawDestination) {
                        ForEach(RAWDestination.allCases) { dest in
                            Text(dest.title).tag(dest)
                        }
                    }

                    if settings.rawDestination == .externalFolder {
                        Button {
                            showFolderPicker = true
                        } label: {
                            HStack {
                                Label("Pasta Externa (Arquivos)", systemImage: "folder.badge.plus")
                                Spacer()
                                Text(settings.externalFolderName ?? "Escolher...")
                                    .font(.caption)
                                    .foregroundStyle(settings.externalFolderName != nil ? .green : .orange)
                            }
                        }
                    }
                } label: {
                    folderHeader(
                        icon: "folder.fill",
                        title: "Onde Salvar",
                        subtitle: "\(settings.destination.title) • RAW → \(settings.rawDestination.title)"
                    )
                }

                DisclosureGroup {
                    Toggle("JPEG / HEIF (.JPG, .HIF)", isOn: $settings.acceptJPEGAndHEIF)
                    Toggle("RAW Canon (.CR3, .CR2, .DNG)", isOn: $settings.acceptRAW)
                    Toggle("Vídeos (.MP4, .MOV)", isOn: $settings.acceptVideo)
                } label: {
                    folderHeader(
                        icon: "doc.on.doc.fill",
                        title: "Formatos Aceitos",
                        subtitle: activeFormats
                    )
                }

                DisclosureGroup {
                    Picker("Modo 2º Plano", selection: $settings.backgroundMode) {
                        ForEach(BackgroundKeepAliveMode.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    .onChange(of: settings.backgroundMode) { _, _ in
                        manager.syncBackgroundKeeper()
                    }

                    Toggle("Gravar GPS automático (Geotagging)", isOn: $settings.geotagPhotos)
                        .onChange(of: settings.geotagPhotos) { _, enabled in
                            if enabled {
                                manager.backgroundKeeper.requestAlwaysLocationPermission()
                            }
                            manager.syncBackgroundKeeper()
                        }

                    Toggle("Reconectar CCAPI automaticamente (standby / troca de bateria)", isOn: $settings.ccapiAutoReconnect)

                    Toggle("Curadoria: aprovar (★) antes de subir pro Lightroom/Drive", isOn: $settings.curationApprovalBeforeCloud)
                    if settings.curationApprovalBeforeCloud {
                        Text("Fotos novas aguardam revisão local. Toque em ★ (Favoritar) na Galeria para subir para a nuvem.")
                            .font(.caption2)
                            .foregroundStyle(.cyan)
                    }

                    Picker("Notificações na Tela", selection: $settings.notificationStyle) {
                        ForEach(NotificationStyle.allCases) { style in
                            Text(style.title).tag(style)
                        }
                    }
                    .onChange(of: settings.notificationStyle) { _, newStyle in
                        if newStyle != .off {
                            manager.requestPermissionsIfNeeded()
                        }
                    }

                    Toggle("Manter tela acesa quando aberto", isOn: $settings.keepScreenAwakeWhenOpen)
                        .onChange(of: settings.keepScreenAwakeWhenOpen) { _, _ in
                            manager.syncIdleTimer()
                        }
                } label: {
                    folderHeader(
                        icon: "moon.stars.fill",
                        title: "Segundo Plano e Notificações",
                        subtitle: "\(settings.backgroundMode.title) • GPS \(settings.geotagPhotos ? "On" : "Off")"
                    )
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(theme.background)
    }

    private func folderHeader(icon: String, title: String, subtitle: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.subheadline)
                .foregroundStyle(Color("AccentColor"))
                .frame(width: 22)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                Text(subtitle)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(.vertical, 2)
    }

    // MARK: - Tab 3: Google Drive Sync (Pastas expansíveis enxutas)

    private var driveSettingsTab: some View {
        @Bindable var settings = manager.settings
        let drive = manager.driveSync
        let theme = settings.appTheme

        return Form {
            Section {
                HStack(spacing: 12) {
                    Image(systemName: drive.isSignedIn ? "checkmark.icloud.fill" : "icloud.slash")
                        .font(.title2)
                        .foregroundStyle(drive.isSignedIn ? .green : .orange)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(drive.isSignedIn ? "Google Drive Conectado" : "Google Drive Desconectado")
                            .font(.subheadline.weight(.semibold))
                        Text(drive.isSignedIn ? drive.targetFolderDisplayPath : "Toque abaixo para conectar em 1 toque.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if drive.isSignedIn {
                        Text(settings.googleDriveNetworkPolicy.shortLabel)
                            .font(.system(size: 10, weight: .bold))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(theme.surfaceAlt, in: Capsule())
                    }
                }

                if drive.isUploading, let filename = drive.activeUploadFilename {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("Subindo \(filename)")
                                .font(.caption)
                                .lineLimit(1)
                            Spacer()
                            Text("\(Int(drive.activeUploadProgress * 100))%")
                                .font(.caption.monospacedDigit().weight(.bold))
                        }
                        ProgressView(value: drive.activeUploadProgress)
                            .tint(.green)
                    }
                }

                if drive.pendingCount > 0 {
                    Button {
                        drive.retryFailedAndProcess(forceNetwork: true)
                    } label: {
                        Label("Enviar \(drive.pendingCount) arquivo(s) na fila agora", systemImage: "arrow.up.circle.fill")
                    }
                }

                if !drive.isSignedIn {
                    Button {
                        drive.signIn()
                    } label: {
                        HStack {
                            if drive.isAuthenticating {
                                ProgressView().tint(.white)
                                Text("Conectando ao Google...")
                            } else {
                                Image(systemName: "person.badge.key.fill")
                                Text("Conectar Conta Google")
                            }
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(drive.isAuthenticating || settings.effectiveGoogleClientID.isEmpty)

                    if let authError = drive.authError {
                        Text(authError)
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                }
            }

            Section {
                if !drive.completedRecords.isEmpty {
                    DisclosureGroup {
                        ForEach(drive.completedRecords.prefix(5)) { rec in
                            HStack {
                                Image(systemName: "checkmark.icloud.fill")
                                    .foregroundStyle(.green)
                                    .font(.caption)
                                Text(rec.filename)
                                    .font(.caption.weight(.medium))
                                    .lineLimit(1)
                                Spacer()
                                Text("\(ByteCountFormatter.string(fromByteCount: Int64(rec.byteCount), countStyle: .file)) • \(rec.uploadedAt.formatted(date: .omitted, time: .shortened))")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    } label: {
                        folderHeader(
                            icon: "clock.arrow.circlepath",
                            title: "Últimos Enviados",
                            subtitle: "\(drive.uploadedCountThisSession) arquivo(s) nesta sessão"
                        )
                    }
                }

                DisclosureGroup {
                    Picker("Rede para Upload", selection: $settings.googleDriveNetworkPolicy) {
                        ForEach(DriveUploadNetworkPolicy.allCases) { policy in
                            Text(policy.title).tag(policy)
                        }
                    }
                    .onChange(of: settings.googleDriveNetworkPolicy) { _, _ in
                        drive.handleNetworkOrPolicyChange()
                    }

                    HStack {
                        Text("Pasta no Google Drive")
                        Spacer()
                        TextField("CanonDrop", text: $settings.googleDriveFolderName)
                            .multilineTextAlignment(.trailing)
                            .foregroundStyle(.secondary)
                    }

                    Toggle("Criar subpasta por data (AAAA-MM-DD)", isOn: $settings.googleDriveOrganizeByDate)
                    Toggle("Subir também JPEG/HEIF além do RAW", isOn: $settings.googleDriveSyncAllFormats)
                    Toggle("Apagar cópia local após upload", isOn: $settings.deleteLocalAfterDriveUpload)

                    if settings.rawDestination != .googleDrive {
                        Button {
                            settings.rawDestination = .googleDrive
                        } label: {
                            Label("Definir Google Drive como destino dos cRAW", systemImage: "arrow.right.circle.fill")
                        }
                    }
                } label: {
                    folderHeader(
                        icon: "slider.horizontal.3",
                        title: "Rede e Preferências de Upload",
                        subtitle: "\(settings.googleDriveNetworkPolicy.shortLabel) • Pasta \(settings.googleDriveFolderName.isEmpty ? "CanonDrop" : settings.googleDriveFolderName)"
                    )
                }

                NavigationLink {
                    GoogleDriveSetupView()
                } label: {
                    folderHeader(
                        icon: "person.crop.circle.badge.checkmark",
                        title: "Conta Google e Histórico",
                        subtitle: drive.isSignedIn ? (drive.connectedEmail ?? "Gerenciar conta e fila") : "Opções avançadas"
                    )
                }

                DisclosureGroup {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("""
                        • Como conectar: toque em "Conectar Conta Google" acima e autorize o acesso. O CanonDrop só enxerga a pasta criada por ele mesmo (escopo drive.file).
                        • Destino dos RAWs: em Ajustes → Câmera → Onde Salvar, escolha "Google Drive" para enviar seus cRAW (.CR3) automaticamente.
                        • Rede (Wi-Fi / 5G): se escolher "Apenas Wi-Fi", as fotos ficam salvas na fila offline e sobem assim que voltar para o Wi-Fi.
                        • Lightroom Classic no PC: sincronize a pasta do Google Drive e deixe "Criar subpasta por data" desativado para usar Auto Import.
                        """)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineSpacing(3)
                    }
                    .padding(.vertical, 4)
                } label: {
                    folderHeader(
                        icon: "questionmark.circle.fill",
                        title: "FAQ — Como usar o Google Drive",
                        subtitle: "Conexão, fila offline e dicas"
                    )
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(theme.background)
    }

    // MARK: - Tab 4: Adobe Lightroom Cloud (Pastas expansíveis enxutas)

    private var lightroomSettingsTab: some View {
        @Bindable var settings = manager.settings
        let lr = manager.lightroomSync
        let theme = settings.appTheme

        let albumDisplay = settings.lightroomAlbumName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "Todas as Fotos"
            : settings.lightroomAlbumName

        return Form {
            Section {
                HStack(spacing: 12) {
                    Image(systemName: lr.isSignedIn ? "checkmark.seal.fill" : "sparkles")
                        .font(.title2)
                        .foregroundStyle(lr.isSignedIn ? .cyan : .orange)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(lr.isSignedIn ? "Adobe Lightroom Conectado" : "Adobe Lightroom Desconectado")
                            .font(.subheadline.weight(.semibold))
                        Text(lr.isSignedIn
                             ? (lr.connectedAccountName ?? "Catálogo sincronizado na nuvem Adobe")
                             : "Envie cRAW (.CR3) direto para seu Lightroom Cloud.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }

                if lr.isUploading, let filename = lr.activeUploadFilename {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("Subindo \(filename)")
                                .font(.caption)
                                .lineLimit(1)
                            Spacer()
                            Text("\(Int(lr.activeUploadProgress * 100))%")
                                .font(.caption.monospacedDigit().weight(.bold))
                        }
                        ProgressView(value: lr.activeUploadProgress)
                            .tint(.cyan)
                    }
                }

                if let err = lr.authError {
                    Text(err)
                        .font(.caption)
                        .foregroundStyle(.orange)
                }

                if lr.isSignedIn {
                    if let failedErr = lr.entries.first(where: { $0.lastError != nil })?.lastError {
                        Text(failedErr)
                            .font(.caption2)
                            .foregroundStyle(.orange)
                    }

                    Button {
                        albumSearchText = ""
                        showLightroomAlbumPicker = true
                    } label: {
                        HStack {
                            Label("Escolher Álbum do Lightroom", systemImage: "folder.badge.gearshape")
                            Spacer()
                            if lr.isLoadingAlbums {
                                ProgressView()
                            } else {
                                Text(albumDisplay)
                                    .font(.caption)
                                    .foregroundStyle(.cyan)
                                    .lineLimit(1)
                                Image(systemName: "chevron.right")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }

                    if lr.pendingCount > 0 {
                        Button {
                            lr.retryFailedAndProcess(forceNetwork: true)
                        } label: {
                            Label("Enviar \(lr.pendingCount) arquivo(s) na fila agora", systemImage: "arrow.up.circle.fill")
                        }
                    }
                } else {
                    Button {
                        Task { await lr.signIn() }
                    } label: {
                        HStack {
                            if lr.isAuthenticating {
                                ProgressView().tint(.white)
                                Text("Conectando à Adobe...")
                            } else {
                                Image(systemName: "person.badge.key.fill")
                                Text("Conectar Conta Adobe Lightroom")
                            }
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(lr.isAuthenticating || settings.effectiveAdobeClientID.isEmpty)
                }
            }

            Section {
                if !lr.completedRecords.isEmpty {
                    DisclosureGroup {
                        ForEach(lr.completedRecords.prefix(5)) { rec in
                            HStack {
                                Image(systemName: "checkmark.icloud.fill")
                                    .foregroundStyle(.cyan)
                                    .font(.caption)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(rec.filename)
                                        .font(.caption.weight(.medium))
                                        .lineLimit(1)
                                    if !rec.albumName.isEmpty {
                                        Text("Álbum: \(rec.albumName)")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                Spacer()
                                Text("\(ByteCountFormatter.string(fromByteCount: Int64(rec.byteCount), countStyle: .file)) • \(rec.uploadedAt.formatted(date: .omitted, time: .shortened))")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    } label: {
                        folderHeader(
                            icon: "clock.arrow.circlepath",
                            title: "Últimos Enviados",
                            subtitle: "\(lr.uploadedCountThisSession) arquivo(s) nesta sessão"
                        )
                    }
                }

                DisclosureGroup {
                    Toggle("Enviar também JPEG/HEIF além do RAW", isOn: $settings.lightroomSyncAllFormats)

                    if settings.rawDestination != .adobeLightroom {
                        Button {
                            settings.rawDestination = .adobeLightroom
                        } label: {
                            Label("Definir Lightroom como destino dos cRAW (.CR3)", systemImage: "arrow.right.circle.fill")
                        }
                    } else {
                        Label("cRAW (.CR3) configurado para ir direto ao Lightroom", systemImage: "checkmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(.cyan)
                    }

                    if lr.isSignedIn {
                        Button(role: .destructive) {
                            lr.signOut()
                        } label: {
                            Label("Desconectar Conta Adobe", systemImage: "rectangle.portrait.and.arrow.right")
                        }
                    }
                } label: {
                    folderHeader(
                        icon: "slider.horizontal.3",
                        title: "Preferências do Catálogo",
                        subtitle: settings.rawDestination == .adobeLightroom ? "Destino principal dos cRAW • \(albumDisplay)" : "Destino secundário • \(albumDisplay)"
                    )
                }

                DisclosureGroup {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("""
                        1. Conecte sua conta Adobe Creative Cloud (com assinatura ativa do Lightroom).
                        2. Escolha o destino dos RAWs: abra "Preferências do Catálogo" acima e toque em "Definir Lightroom como destino dos cRAW" (ou altere em Ajustes → Câmera → Onde Salvar).
                        3. Álbuns por evento/ensaio: crie o álbum no app Adobe Lightroom (ex.: "casamento - oliver") e depois selecione ele em "Escolher Álbum do Lightroom" acima. A API da Adobe só permite selecionar álbuns já criados.
                        4. Onde ver as fotos:
                           • Lightroom Mobile / Web: em "Todas as fotos" ou no álbum escolhido.
                           • Lightroom Classic (PC/Mac): em "Todas as fotografias sincronizadas" e em "Coleções → Do Lightroom".
                        5. Rede (Wi-Fi / 5G): segue a política configurada na aba Drive (se estiver sem rede permitida, as fotos ficam na fila e sobem automaticamente depois).
                        """)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineSpacing(3)
                    }
                    .padding(.vertical, 4)
                } label: {
                    folderHeader(
                        icon: "questionmark.circle.fill",
                        title: "FAQ — Como usar o Adobe Lightroom",
                        subtitle: "Álbuns, Lightroom Classic e dicas"
                    )
                }

                DisclosureGroup {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(OAuthConfig.hasBuiltInAdobeClientID
                             ? "Usando credencial oficial do CanonDrop (oculta por segurança). Deixe em branco para manter o padrão oficial."
                             : "Informe um Adobe Client ID criado no Adobe Developer Console.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)

                        SecureField("Opcional: substituir Adobe Client ID", text: $settings.adobeClientId)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .font(.caption.monospaced())

                        SecureField("Client Secret (opcional p/ PKCE)", text: $settings.adobeClientSecret)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .font(.caption.monospaced())

                        if !settings.adobeClientId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                           !settings.adobeClientSecret.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            Button("Voltar para credencial oficial") {
                                settings.adobeClientId = ""
                                settings.adobeClientSecret = ""
                            }
                            .font(.caption.weight(.semibold))
                        }
                    }
                    .padding(.vertical, 4)
                } label: {
                    folderHeader(
                        icon: "key.fill",
                        title: "Avançado (Opcional)",
                        subtitle: "Credencial Adobe personalizada"
                    )
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(theme.background)
    }

    // MARK: - Tab 4: Temas (4 opções ao vivo)

    private var themeSettingsTab: some View {
        let currentTheme = manager.settings.appTheme

        return ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("Escolha o visual do CanonDrop")
                    .font(.headline)
                    .foregroundStyle(currentTheme.primaryText)

                Text("A mudança é aplicada imediatamente em todas as telas. Use L-Series OLED em estúdio ou Daylight Field sob sol forte.")
                    .font(.caption)
                    .foregroundStyle(currentTheme.secondaryText)

                ForEach(AppTheme.allCases) { option in
                    let isSelected = (option == currentTheme)
                    Button {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            manager.settings.appTheme = option
                        }
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    } label: {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                VStack(alignment: .leading, spacing: 3) {
                                    HStack(spacing: 8) {
                                        Text(option.title)
                                            .font(.subheadline.weight(.bold))
                                            .foregroundStyle(currentTheme.primaryText)
                                        Text(option.badge)
                                            .font(.system(size: 10, weight: .bold))
                                            .padding(.horizontal, 7)
                                            .padding(.vertical, 2)
                                            .background(option.accent.opacity(0.2), in: Capsule())
                                            .foregroundStyle(option.accent)
                                    }
                                    Text(option.subtitle)
                                        .font(.caption)
                                        .foregroundStyle(currentTheme.secondaryText)
                                        .multilineTextAlignment(.leading)
                                }
                                Spacer()
                                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                    .font(.title3)
                                    .foregroundStyle(isSelected ? option.accent : currentTheme.secondaryText)
                            }

                            HStack(spacing: 8) {
                                ForEach(Array(option.swatches.enumerated()), id: \.offset) { _, swatch in
                                    Circle()
                                        .fill(swatch)
                                        .frame(width: 22, height: 22)
                                        .overlay(Circle().strokeBorder(Color.gray.opacity(0.35), lineWidth: 1))
                                }
                                Spacer()
                                RoundedRectangle(cornerRadius: 6)
                                    .fill(option.background)
                                    .frame(width: 68, height: 24)
                                    .overlay(
                                        HStack(spacing: 4) {
                                            RoundedRectangle(cornerRadius: 3)
                                                .fill(option.surface)
                                                .frame(width: 28, height: 14)
                                            RoundedRectangle(cornerRadius: 3)
                                                .fill(option.accent)
                                                .frame(width: 22, height: 14)
                                        }
                                    )
                                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(option.border, lineWidth: 1))
                            }
                        }
                        .padding(16)
                        .background(currentTheme.surface, in: RoundedRectangle(cornerRadius: 16))
                        .overlay(
                            RoundedRectangle(cornerRadius: 16)
                                .strokeBorder(isSelected ? option.accent : currentTheme.border, lineWidth: isSelected ? 2 : 1)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(16)
        }
        .background(currentTheme.background)
    }

    // MARK: - Tab 5: Atualizações OTA (GitHub Releases + SideStore)

    private var otaSettingsTab: some View {
        let ota = manager.otaUpdater
        let theme = manager.settings.appTheme

        return ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("CanonDrop v\(ota.currentVersion)")
                                .font(.headline)
                                .foregroundStyle(theme.primaryText)
                            Text("Build \(ota.currentBuild) • github.com/\(OTAUpdateManager.githubRepo)")
                                .font(.caption.monospaced())
                                .foregroundStyle(theme.secondaryText)
                        }
                        Spacer()
                        Image(systemName: ota.hasUpdate ? "arrow.down.circle.fill" : "checkmark.seal.fill")
                            .font(.title2)
                            .foregroundStyle(ota.hasUpdate ? theme.accent : .green)
                    }

                    Text(ota.statusMessage)
                        .font(.caption)
                        .foregroundStyle(ota.hasUpdate ? theme.accent : theme.secondaryText)

                    if let err = ota.errorMessage {
                        Text(err)
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }

                    Button {
                        Task { await ota.checkForUpdates() }
                    } label: {
                        HStack {
                            if ota.isChecking {
                                ProgressView().tint(.white)
                                Text("Verificando GitHub Releases...")
                            } else {
                                Image(systemName: "arrow.triangle.2.circlepath")
                                Text("Verificar Atualizações Agora")
                            }
                        }
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(ota.isChecking)
                }
                .padding(16)
                .background(theme.surface, in: RoundedRectangle(cornerRadius: 16))
                .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(theme.border, lineWidth: 1))

                if let rel = ota.latestRelease {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text(rel.title)
                                .font(.subheadline.weight(.bold))
                                .foregroundStyle(theme.primaryText)
                            Spacer()
                            Text(rel.tagName)
                                .font(.caption.monospaced().weight(.bold))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(theme.accent.opacity(0.2), in: Capsule())
                                .foregroundStyle(theme.accent)
                        }

                        if !rel.notes.isEmpty {
                            Text(rel.notes)
                                .font(.caption)
                                .foregroundStyle(theme.secondaryText)
                                .lineLimit(8)
                        }

                        HStack(spacing: 10) {
                            if let htmlURL = rel.htmlURL {
                                Button("Abrir Release no GitHub") {
                                    openURL(htmlURL)
                                }
                                .buttonStyle(.bordered)
                                .font(.caption.weight(.semibold))
                            }
                            if let ipaURL = rel.ipaDownloadURL {
                                Button("Baixar .IPA") {
                                    openURL(ipaURL)
                                }
                                .buttonStyle(.borderedProminent)
                                .font(.caption.weight(.semibold))
                            }
                        }
                    }
                    .padding(16)
                    .background(theme.surface, in: RoundedRectangle(cornerRadius: 16))
                    .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(ota.hasUpdate ? theme.accent : theme.border, lineWidth: 1))
                }

                VStack(alignment: .leading, spacing: 10) {
                    Label("Atualização Sem Cabo no iPhone (SideStore)", systemImage: "wifi.circle.fill")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(theme.primaryText)

                    Text("Adicione o feed oficial abaixo no SideStore ou AltStore para atualizar o CanonDrop pelo Wi-Fi sem cabo USB:")
                        .font(.caption)
                        .foregroundStyle(theme.secondaryText)

                    Text(OTAUpdateManager.sideStoreSourceURLString)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(theme.primaryText)
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(theme.surfaceAlt, in: RoundedRectangle(cornerRadius: 10))
                        .textSelection(.enabled)

                    HStack(spacing: 10) {
                        Button {
                            UIPasteboard.general.string = OTAUpdateManager.sideStoreSourceURLString
                            showCopied("URL do Feed")
                        } label: {
                            Label("Copiar URL do Feed", systemImage: "doc.on.doc")
                                .font(.caption.weight(.semibold))
                        }
                        .buttonStyle(.bordered)

                        if let sideStoreURL = ota.sideStoreAddSourceURL {
                            Button("Abrir no SideStore") {
                                openURL(sideStoreURL)
                            }
                            .buttonStyle(.borderedProminent)
                            .font(.caption.weight(.semibold))
                        }
                    }
                }
                .padding(16)
                .background(theme.surface, in: RoundedRectangle(cornerRadius: 16))
                .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(theme.border, lineWidth: 1))
            }
            .padding(16)
        }
        .background(theme.background)
        .task {
            if ota.latestRelease == nil {
                await ota.checkForUpdates()
            }
        }
    }

    // MARK: - Tab 6: Sobre o Criador (@TSBP)

    private var aboutSettingsTab: some View {
        let theme = manager.settings.appTheme
        let ota = manager.otaUpdater

        return ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                // Creator Hero Card
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 14) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .fill(theme.accent.opacity(0.16))
                                .frame(width: 56, height: 56)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                                        .strokeBorder(theme.accent.opacity(0.45), lineWidth: 1.5)
                                )
                            Text("TSBP")
                                .font(.system(size: 13, weight: .bold, design: .monospaced))
                                .tracking(1.2)
                                .foregroundStyle(theme.accent)
                        }

                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 8) {
                                Text("Thiago (@TSBP)")
                                    .font(.headline)
                                    .foregroundStyle(theme.primaryText)
                                Text("v\(ota.currentVersion)")
                                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(theme.accent.opacity(0.18), in: Capsule())
                                    .foregroundStyle(theme.accent)
                            }
                            Text("Fotógrafo & Desenvolvedor • Criador do CanonDrop")
                                .font(.caption)
                                .foregroundStyle(theme.secondaryText)
                        }
                        Spacer()
                    }

                    Text("CanonDrop nasceu na prática de campo para conectar câmeras Canon EOS sem fio ao iPhone, iPad e Android — com Live View, cRAW com GPS no Adobe Lightroom Cloud e Google Drive.")
                        .font(.caption)
                        .foregroundStyle(theme.secondaryText)
                        .lineSpacing(3)
                }
                .padding(16)
                .background(theme.surface, in: RoundedRectangle(cornerRadius: 16))
                .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(theme.border, lineWidth: 1))

                // Sites & Portfólio
                VStack(alignment: .leading, spacing: 8) {
                    Text("SITES & PORTFÓLIO")
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .tracking(1.8)
                        .foregroundStyle(theme.secondaryText)
                        .padding(.horizontal, 4)

                    VStack(spacing: 8) {
                        aboutLinkRow(
                            icon: "book.pages.fill",
                            tint: theme.accent,
                            title: "Photo Blog",
                            subtitle: "photo-blog.tsbp.cloud",
                            urlString: "https://photo-blog.tsbp.cloud",
                            theme: theme
                        )
                        aboutLinkRow(
                            icon: "camera.aperture",
                            tint: .cyan,
                            title: "Lens",
                            subtitle: "lens.tsbp.cloud",
                            urlString: "https://lens.tsbp.cloud",
                            theme: theme
                        )
                        aboutLinkRow(
                            icon: "chevron.left.forwardslash.chevron.right",
                            tint: .green,
                            title: "Dev",
                            subtitle: "dev.tsbp.cloud",
                            urlString: "https://dev.tsbp.cloud",
                            theme: theme
                        )
                    }
                }

                // Redes & Código
                VStack(alignment: .leading, spacing: 8) {
                    Text("REDES & CÓDIGO")
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .tracking(1.8)
                        .foregroundStyle(theme.secondaryText)
                        .padding(.horizontal, 4)

                    VStack(spacing: 8) {
                        aboutLinkRow(
                            icon: "terminal.fill",
                            tint: theme.primaryText,
                            title: "GitHub",
                            subtitle: "github.com/garfnadeck",
                            urlString: "https://github.com/garfnadeck",
                            theme: theme
                        )
                        aboutLinkRow(
                            icon: "camera.filters",
                            tint: .pink,
                            title: "Instagram — Fotografia",
                            subtitle: "@tsbp.raw",
                            urlString: "https://www.instagram.com/tsbp.raw",
                            theme: theme
                        )
                        aboutLinkRow(
                            icon: "at",
                            tint: .orange,
                            title: "Instagram — Pessoal",
                            subtitle: "@garfnadeck",
                            urlString: "https://www.instagram.com/garfnadeck",
                            theme: theme
                        )
                        aboutLinkRow(
                            icon: "briefcase.fill",
                            tint: .blue,
                            title: "LinkedIn",
                            subtitle: "linkedin.com/in/tsbp",
                            urlString: "https://www.linkedin.com/in/tsbp",
                            theme: theme
                        )
                    }
                }

                // Projeto Open Source
                VStack(alignment: .leading, spacing: 8) {
                    Text("PROJETO")
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .tracking(1.8)
                        .foregroundStyle(theme.secondaryText)
                        .padding(.horizontal, 4)

                    aboutLinkRow(
                        icon: "sparkles",
                        tint: theme.accent,
                        title: "CanonDrop no GitHub",
                        subtitle: "github.com/garfnadeck/canondrop",
                        urlString: "https://github.com/garfnadeck/canondrop",
                        theme: theme
                    )
                }
            }
            .padding(16)
        }
        .background(theme.background)
    }

    private func aboutLinkRow(
        icon: String,
        tint: Color,
        title: String,
        subtitle: String,
        urlString: String,
        theme: AppTheme
    ) -> some View {
        Button {
            if let url = URL(string: urlString) {
                openURL(url)
            }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(tint)
                    .frame(width: 34, height: 34)
                    .background(tint.opacity(0.14), in: RoundedRectangle(cornerRadius: 10))

                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(theme.primaryText)
                    Text(subtitle)
                        .font(.caption.monospaced())
                        .foregroundStyle(theme.secondaryText)
                        .lineLimit(1)
                }

                Spacer()

                Image(systemName: "arrow.up.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(theme.secondaryText)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .background(theme.surface, in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(theme.border, lineWidth: 1))
        }
        .buttonStyle(.plain)
    }

    private func showCopied(_ value: String) {
        withAnimation { copiedBanner = value }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) {
            withAnimation { copiedBanner = nil }
        }
    }

    private func applyPort() {
        if let parsed = UInt16(portText), parsed >= 1024 {
            manager.settings.ftpPort = parsed
        } else {
            portText = String(manager.settings.ftpPort)
        }
    }
}

struct LightroomAlbumPickerSheet: View {
    @Environment(TransferManager.self) private var manager
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var albumSearchText = ""

    var body: some View {
        let lr = manager.lightroomSync
        let settings = manager.settings
        let query = albumSearchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let filtered = query.isEmpty
            ? lr.availableAlbums
            : lr.availableAlbums.filter { $0.name.localizedCaseInsensitiveContains(query) }

        NavigationStack {
            List {
                Section {
                    Button {
                        settings.lightroomAlbumName = ""
                        settings.lightroomAlbumId = ""
                        dismiss()
                    } label: {
                        HStack {
                            Label("Todas as Fotos (sem álbum)", systemImage: "photo.on.rectangle.angled")
                            Spacer()
                            if settings.lightroomAlbumName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                Image(systemName: "checkmark")
                                    .foregroundStyle(.cyan)
                                    .fontWeight(.bold)
                            }
                        }
                    }
                }

                Section {
                    if lr.isLoadingAlbums {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text("Sincronizando álbuns da nuvem Adobe...")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    if let err = lr.albumsError {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(err)
                                .font(.caption)
                                .foregroundStyle(.orange)
                            Button("Tentar novamente") {
                                Task { await lr.fetchAlbums() }
                            }
                            .font(.caption.weight(.semibold))
                        }
                    }

                    if !lr.isLoadingAlbums && lr.albumsError == nil && filtered.isEmpty {
                        Text(query.isEmpty
                             ? "Nenhum álbum encontrado. Crie um álbum no app Adobe Lightroom e toque em Atualizar."
                             : "Nenhum álbum encontrado para \"\(query)\".")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(filtered) { album in
                            let selected = (settings.lightroomAlbumId == album.id) ||
                                (settings.lightroomAlbumId.isEmpty && settings.lightroomAlbumName.caseInsensitiveCompare(album.name) == .orderedSame)
                            Button {
                                settings.lightroomAlbumName = album.name
                                settings.lightroomAlbumId = album.id
                                dismiss()
                            } label: {
                                HStack {
                                    Label(album.name, systemImage: "folder.fill")
                                    Spacer()
                                    if selected {
                                        Image(systemName: "checkmark")
                                            .foregroundStyle(.cyan)
                                            .fontWeight(.bold)
                                    }
                                }
                            }
                        }
                    }
                } header: {
                    HStack {
                        Text("Seus Álbuns no Lightroom Cloud (\(filtered.count))")
                        Spacer()
                        if let syncDate = lr.lastAlbumsSyncDate, !lr.isLoadingAlbums {
                            Text(syncDate.formatted(date: .omitted, time: .shortened))
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .refreshable {
                await lr.fetchAlbums()
            }
            .searchable(text: $albumSearchText, prompt: "Filtrar álbuns (ex.: casamento)")
            .navigationTitle("Escolher Álbum")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Fechar") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        Task { await lr.fetchAlbums() }
                    } label: {
                        if lr.isLoadingAlbums {
                            ProgressView()
                        } else {
                            Image(systemName: "arrow.clockwise")
                        }
                    }
                    .disabled(lr.isLoadingAlbums)
                }
            }
            .task {
                await lr.fetchAlbums()
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active {
                    Task { await lr.fetchAlbums() }
                }
            }
        }
    }
}
