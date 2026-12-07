import SwiftUI

private enum SettingsTab: String, CaseIterable, Identifiable {
    case camera = "Câmera"
    case drive = "Drive"
    case theme = "Tema"
    case ota = "OTA"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .camera: return "camera.fill"
        case .drive: return "icloud.and.arrow.up.fill"
        case .theme: return "paintpalette.fill"
        case .ota: return "arrow.down.circle.fill"
        }
    }
}

struct SettingsView: View {
    @Environment(TransferManager.self) private var manager
    @Environment(\.openURL) private var openURL
    @State private var selectedTab: SettingsTab = .camera
    @State private var portText = ""
    @State private var showFolderPicker = false
    @State private var copiedSourceBanner = false

    var body: some View {
        let theme = manager.settings.appTheme

        NavigationStack {
            VStack(spacing: 0) {
                // Clean 4-Tab Bar (Câmera | Drive | Tema | OTA)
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
                            .frame(maxWidth: .infinity)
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
                .background(theme.surface, in: RoundedRectangle(cornerRadius: 14))
                .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(theme.border, lineWidth: 1))
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 10)
                .background(theme.background)

                Group {
                    switch selectedTab {
                    case .camera:
                        cameraSettingsTab
                    case .drive:
                        driveSettingsTab
                    case .theme:
                        themeSettingsTab
                    case .ota:
                        otaSettingsTab
                    }
                }
            }
            .background(theme.background)
            .navigationTitle("Ajustes")
            .navigationBarTitleDisplayMode(.inline)
            .onAppear {
                portText = String(manager.settings.ftpPort)
            }
            .sheet(isPresented: $showFolderPicker) {
                FolderPicker { url in
                    manager.saveExternalFolder(url: url)
                }
            }
        }
    }

    // MARK: - Tab 1: Câmera & Transferência

    private var cameraSettingsTab: some View {
        @Bindable var settings = manager.settings
        let theme = settings.appTheme

        return Form {
            Section {
                Picker("Modo 2º Plano", selection: $settings.backgroundMode) {
                    ForEach(BackgroundKeepAliveMode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .onChange(of: settings.backgroundMode) { _, _ in
                    manager.syncBackgroundKeeper()
                }

                Text(settings.backgroundMode.subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Toggle("Gravar GPS automático (Geotagging)", isOn: $settings.geotagPhotos)
                    .onChange(of: settings.geotagPhotos) { _, enabled in
                        if enabled {
                            manager.backgroundKeeper.requestAlwaysLocationPermission()
                        }
                        manager.syncBackgroundKeeper()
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
            } header: {
                Text("Segundo Plano e Bateria")
            }

            Section {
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

                Toggle("JPEG / HEIF (.JPG, .HIF)", isOn: $settings.acceptJPEGAndHEIF)
                Toggle("RAW Canon (.CR3, .CR2, .DNG)", isOn: $settings.acceptRAW)
                Toggle("Vídeos (.MP4, .MOV)", isOn: $settings.acceptVideo)
            } header: {
                Text("Destino e Formatos")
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

    // MARK: - Tab 2: Google Drive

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
                        Text(drive.isSignedIn ? "Pasta: \(drive.targetFolderDisplayPath)" : "Conecte sua conta para subir cRAW (.CR3) automaticamente.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                NavigationLink {
                    GoogleDriveSetupView()
                } label: {
                    Label(drive.isSignedIn ? "Gerenciar Conta e Histórico do Drive" : "Conectar Conta Google Drive", systemImage: "person.crop.circle.badge.checkmark")
                }

                if drive.pendingCount > 0 {
                    Button("Enviar \(drive.pendingCount) arquivo(s) na fila agora") {
                        drive.retryFailedAndProcess(forceNetwork: true)
                    }
                }
            } header: {
                Text("Status do Google Drive")
            }

            Section {
                HStack {
                    Text("Pasta no Google Drive")
                    Spacer()
                    TextField("CanonDrop", text: $settings.googleDriveFolderName)
                        .multilineTextAlignment(.trailing)
                        .foregroundStyle(.secondary)
                }

                Picker("Rede para Upload", selection: $settings.googleDriveNetworkPolicy) {
                    ForEach(DriveUploadNetworkPolicy.allCases) { policy in
                        Text(policy.title).tag(policy)
                    }
                }
                .onChange(of: settings.googleDriveNetworkPolicy) { _, _ in
                    drive.handleNetworkOrPolicyChange()
                }

                Toggle("Criar subpasta por data (AAAA-MM-DD)", isOn: $settings.googleDriveOrganizeByDate)
                Toggle("Subir também JPEG/HEIF além do RAW", isOn: $settings.googleDriveSyncAllFormats)
                Toggle("Apagar cópia local após upload", isOn: $settings.deleteLocalAfterDriveUpload)
            } header: {
                Text("Preferências de Sincronização")
            } footer: {
                Text("Para o Auto Import do Lightroom Classic no PC, mantenha 'Criar subpasta por data' desativado.")
            }
        }
        .scrollContentBackground(.hidden)
        .background(theme.background)
    }

    // MARK: - Tab 3: Temas (4 opções ao vivo)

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

                            // Live miniature palette preview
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

    // MARK: - Tab 4: Atualizações OTA (GitHub Releases + SideStore)

    private var otaSettingsTab: some View {
        let ota = manager.otaUpdater
        let theme = manager.settings.appTheme

        return ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                // Version Card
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

                // Latest Release Card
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

                // Wireless iOS OTA via SideStore/AltStore Source
                VStack(alignment: .leading, spacing: 10) {
                    Label("Atualização Sem Cabo no iPhone (SideStore)", systemImage: "wifi.circle.fill")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(theme.primaryText)

                    Text("No iPhone, você pode atualizar o CanonDrop 100% pelo Wi-Fi (e renovar automaticamente os 7 dias da Apple) adicionando o feed oficial no SideStore ou AltStore:")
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
                            copiedSourceBanner = true
                            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { copiedSourceBanner = false }
                        } label: {
                            Label(copiedSourceBanner ? "Copiado!" : "Copiar URL do Feed", systemImage: "doc.on.doc")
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

    private func applyPort() {
        if let parsed = UInt16(portText), parsed >= 1024 {
            manager.settings.ftpPort = parsed
        } else {
            portText = String(manager.settings.ftpPort)
        }
    }
}
