import SwiftUI

private enum ExposureControlPicker: String, Identifiable {
    case tv = "Tv"
    case av = "Av"
    case iso = "ISO"
    case exposure = "EV"

    var id: String { rawValue }
}

struct LiveViewScreen: View {
    @Environment(TransferManager.self) private var manager

    @State private var portText = "443"
    @State private var showAuthFields = true
    @State private var showGrid = true
    @State private var selectedControl: ExposureControlPicker?
    @State private var focusReticlePoint: CGPoint?
    @State private var showShutterFlash = false
    @State private var showYouTubeLiveSheet = false
    @State private var revealStreamKey = false
    @FocusState private var focusedField: Bool

    private var theme: AppTheme { manager.settings.appTheme }

    var body: some View {
        let ccapi = manager.ccapi

        NavigationStack {
            Group {
                if ccapi.isConnected {
                    connectedLiveViewBody(ccapi: ccapi)
                } else {
                    disconnectedSetupBody(ccapi: ccapi)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(theme.background)
            .navigationTitle(ccapi.isConnected ? "Live View" : "Live View (CCAPI)")
            .navigationBarTitleDisplayMode(ccapi.isConnected ? .inline : .large)
            .toolbar {
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Concluir") {
                        focusedField = false
                        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                    }
                    .fontWeight(.semibold)
                }
            }
            .onAppear {
                portText = String(manager.settings.ccapiPort)
            }
            .sheet(isPresented: $showYouTubeLiveSheet) {
                youtubeLiveSheet
            }
        }
    }

    // MARK: - Disconnected / Connection Setup

    private func disconnectedSetupBody(ccapi: CCAPIClient) -> some View {
        @Bindable var settings = manager.settings

        return ScrollView {
            VStack(spacing: 16) {
                // Auto-Discover Hero Card
                VStack(spacing: 14) {
                    HStack(spacing: 12) {
                        Image(systemName: "camera.viewfinder")
                            .font(.system(size: 36))
                            .foregroundStyle(Color("AccentColor"))
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Ver câmera em tempo real")
                                .font(.headline)
                            Text("Conecta na API oficial (CCAPI) de câmeras Canon EOS para Live View, Touch AF, disparo remoto e Live no YouTube.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    Button {
                        applyPort()
                        manager.networkMonitor.refreshInterfaces()
                        Task {
                            await ccapi.autoDiscoverAndConnect(
                                knownPeerIPs: manager.connectedClientIPs,
                                wifiIP: manager.networkMonitor.wifiIP
                            )
                        }
                    } label: {
                        HStack(spacing: 8) {
                            if ccapi.isScanning {
                                ProgressView()
                                    .tint(.white)
                                Text("Procurando câmera Canon...")
                            } else {
                                Image(systemName: "dot.radiowaves.left.and.right")
                                Text("Auto-Detectar e Abrir Live View")
                            }
                        }
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(ccapi.isScanning || ccapi.isConnecting)
                }
                .padding(16)
                .background(theme.surface, in: RoundedRectangle(cornerRadius: 18))
                .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(theme.border, lineWidth: 1))

                // Manual Connection Card
                VStack(alignment: .leading, spacing: 12) {
                    Text("Conexão Manual (IP exibido na câmera)")
                        .font(.subheadline.weight(.semibold))

                    HStack(spacing: 10) {
                        TextField("Ex.: 192.168.15.2", text: $settings.ccapiCameraIP)
                            .keyboardType(.URL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .submitLabel(.done)
                            .focused($focusedField)
                            .onChange(of: settings.ccapiCameraIP) { _, newValue in
                                if newValue.contains(",") {
                                    settings.ccapiCameraIP = newValue.replacingOccurrences(of: ",", with: ".")
                                } else if newValue.lowercased().hasPrefix("http://") || newValue.lowercased().hasPrefix("https://"),
                                          let url = URL(string: newValue),
                                          let host = url.host {
                                    let isHttps = url.scheme?.lowercased() == "https"
                                    let parsedPort = url.port ?? (isHttps ? 443 : 8080)
                                    settings.ccapiUseHTTPS = isHttps
                                    settings.ccapiPort = parsedPort
                                    portText = String(parsedPort)
                                    settings.ccapiCameraIP = host
                                }
                            }
                            .padding(10)
                            .background(theme.surfaceAlt, in: RoundedRectangle(cornerRadius: 10))
                            .font(.subheadline.monospaced())

                        TextField("443", text: $portText)
                            .keyboardType(.numberPad)
                            .focused($focusedField)
                            .frame(width: 72)
                            .multilineTextAlignment(.center)
                            .padding(10)
                            .background(theme.surfaceAlt, in: RoundedRectangle(cornerRadius: 10))
                            .font(.subheadline.monospaced())
                    }

                    Toggle("Usar HTTPS (padrão EOS recentes = porta 443)", isOn: $settings.ccapiUseHTTPS)
                        .font(.caption)
                        .onChange(of: settings.ccapiUseHTTPS) { _, useHTTPS in
                            if useHTTPS && portText == "8080" {
                                portText = "443"
                                settings.ccapiPort = 443
                            } else if !useHTTPS && portText == "443" {
                                portText = "8080"
                                settings.ccapiPort = 8080
                            }
                        }

                    Toggle("Auto-baixar fotos tiradas (Fotos + Google Drive)", isOn: $settings.ccapiAutoDownload)
                        .font(.caption)

                    DisclosureGroup("Usuário / Senha CCAPI", isExpanded: $showAuthFields) {
                        VStack(spacing: 8) {
                            TextField("Usuário (exato como na câmera)", text: $settings.ccapiUsername)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .submitLabel(.next)
                                .focused($focusedField)
                                .padding(8)
                                .background(theme.surfaceAlt, in: RoundedRectangle(cornerRadius: 8))
                            SecureField("Senha", text: $settings.ccapiPassword)
                                .submitLabel(.done)
                                .focused($focusedField)
                                .padding(8)
                                .background(theme.surfaceAlt, in: RoundedRectangle(cornerRadius: 8))
                        }
                        .padding(.top, 6)
                    }
                    .font(.caption)

                    if let err = ccapi.connectionError {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(alignment: .top, spacing: 8) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .foregroundStyle(.orange)
                                Text(err)
                                    .font(.caption)
                                    .foregroundStyle(.orange)
                            }
                            if err.contains("Rede Local") {
                                Button("Abrir Ajustes do iPhone") {
                                    if let url = URL(string: UIApplication.openSettingsURLString) {
                                        UIApplication.shared.open(url)
                                    }
                                }
                                .font(.caption.weight(.semibold))
                            }
                        }
                        .padding(10)
                        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
                    }

                    Button {
                        focusedField = false
                        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                        applyPort()
                        manager.networkMonitor.refreshInterfaces()
                        Task {
                            await ccapi.connect(
                                autoStartLiveView: true,
                                knownPeerIPs: manager.connectedClientIPs,
                                wifiIP: manager.networkMonitor.wifiIP
                            )
                        }
                    } label: {
                        HStack {
                            if ccapi.isConnecting {
                                ProgressView()
                            } else {
                                Image(systemName: "video.fill")
                            }
                            Text("Conectar com Live View")
                                .fontWeight(.semibold)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                    }
                    .buttonStyle(.bordered)
                    .disabled(settings.ccapiCameraIP.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || ccapi.isConnecting)

                    Button {
                        focusedField = false
                        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                        applyPort()
                        manager.networkMonitor.refreshInterfaces()
                        Task {
                            await ccapi.connect(
                                autoStartLiveView: false,
                                knownPeerIPs: manager.connectedClientIPs,
                                wifiIP: manager.networkMonitor.wifiIP
                            )
                        }
                    } label: {
                        HStack {
                            Image(systemName: "arrow.triangle.2.circlepath")
                            Text("Conectar só Auto-Sync (Sem Live View)")
                                .fontWeight(.semibold)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                    }
                    .buttonStyle(.bordered)
                    .disabled(settings.ccapiCameraIP.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || ccapi.isConnecting)
                }
                .padding(16)
                .background(theme.surface, in: RoundedRectangle(cornerRadius: 18))
                .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(theme.border, lineWidth: 1))

                // Quick Setup Guide for Canon CCAPI
                VStack(alignment: .leading, spacing: 10) {
                    Label("Como ativar na Câmera Canon (30 seg)", systemImage: "camera")
                        .font(.subheadline.weight(.semibold))

                    Text("""
                    1. Na câmera Canon (aba Rede / ícone roxo), entre em Configurações de conexão → Camera Control API (ou API de controle da câmera).
                    2. Conecte no Acesso Pessoal do iPhone ou no mesmo Wi-Fi da sua casa.
                    3. Confira a porta exibida na câmera (HTTPS porta 443 nas EOS mais novas, ou HTTP porta 8080 nas anteriores).
                    4. Toque em "Auto-Detectar" acima ou digite o IP exibido na tela da câmera!
                    """)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineSpacing(4)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
                .background(theme.surface, in: RoundedRectangle(cornerRadius: 18))
                .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(theme.border, lineWidth: 1))
            }
            .padding()
        }
        .scrollDismissesKeyboard(.interactively)
    }

    // MARK: - Connected Live View Monitor

    private func connectedLiveViewBody(ccapi: CCAPIClient) -> some View {
        VStack(spacing: 0) {
            // Top Telemetry HUD
            HStack(spacing: 10) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(ccapi.isLiveViewActive ? Color.green : Color.orange)
                        .frame(width: 8, height: 8)
                    Text(ccapi.cameraName)
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                }

                if !ccapi.shootingMode.isEmpty {
                    Text(ccapi.shootingMode)
                        .font(.caption2.weight(.bold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color("AccentColor").opacity(0.25), in: Capsule())
                }

                Spacer()

                if ccapi.isLiveViewActive {
                    Text(String(format: "%.0f fps", ccapi.fps))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }

                if manager.settings.ccapiAutoDownload {
                    Image(systemName: "arrow.down.circle.fill")
                        .font(.caption)
                        .foregroundStyle(.green)
                }

                Label(ccapi.batteryLevel, systemImage: "battery.75")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)

                Button {
                    ccapi.disconnect()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(theme.surface)

            // Main Live View Canvas with Touch AF
            GeometryReader { geo in
                ZStack {
                    Color.black

                    if let frame = ccapi.currentFrame {
                        let imageRect = aspectFitRect(imageSize: frame.size, containerSize: geo.size)

                        Image(uiImage: frame)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .frame(width: geo.size.width, height: geo.size.height)
                            .overlay {
                                if showGrid {
                                    RuleOfThirdsGrid()
                                        .frame(width: imageRect.width, height: imageRect.height)
                                        .position(x: imageRect.midX, y: imageRect.midY)
                                }
                            }
                            .contentShape(Rectangle())
                            .gesture(
                                DragGesture(minimumDistance: 0)
                                    .onEnded { value in
                                        let loc = value.location
                                        guard imageRect.contains(loc) else { return }
                                        let nx = (loc.x - imageRect.minX) / max(1, imageRect.width)
                                        let ny = (loc.y - imageRect.minY) / max(1, imageRect.height)
                                        focusReticlePoint = loc
                                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                        Task {
                                            await ccapi.touchAF(normalizedX: nx, normalizedY: ny)
                                        }
                                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) {
                                            if focusReticlePoint == loc {
                                                focusReticlePoint = nil
                                            }
                                        }
                                    }
                            )

                        if let pt = focusReticlePoint {
                            RoundedRectangle(cornerRadius: 6)
                                .stroke(Color.green, lineWidth: 2)
                                .frame(width: 58, height: 58)
                                .position(pt)
                                .transition(.scale.combined(with: .opacity))
                        }
                    } else {
                        VStack(spacing: 12) {
                            ProgressView()
                                .tint(.white)
                            Text(ccapi.isLiveViewActive ? "Iniciando imagem ao vivo..." : "Live View pausado")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    if showShutterFlash {
                        Color.white.opacity(0.65)
                            .ignoresSafeArea()
                    }

                    // On-Air YouTube Live Pill Overlay (local HUD only — never sent to YouTube!)
                    if manager.youtubeLive.isLive || manager.youtubeLive.isConnecting {
                        VStack {
                            HStack(spacing: 8) {
                                Circle()
                                    .fill(Color.red)
                                    .frame(width: 8, height: 8)
                                Text(manager.youtubeLive.isConnecting
                                     ? "CONECTANDO..."
                                     : "AO VIVO • \(manager.youtubeLive.formattedElapsed)")
                                    .font(.caption2.monospacedDigit().weight(.bold))
                                    .foregroundStyle(.white)
                                if manager.youtubeLive.isLive && manager.youtubeLive.currentBitrateKbps > 0 {
                                    Text("\(manager.youtubeLive.currentBitrateKbps) kbps")
                                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                        .foregroundStyle(.white.opacity(0.85))
                                }

                                Button {
                                    manager.youtubeLive.toggleMute()
                                } label: {
                                    Image(systemName: manager.youtubeLive.isMuted ? "mic.slash.fill" : "mic.fill")
                                        .font(.caption2)
                                        .foregroundStyle(manager.youtubeLive.isMuted ? .orange : .white)
                                        .padding(5)
                                        .background(Color.white.opacity(0.15), in: Circle())
                                }
                                .buttonStyle(.plain)

                                Button {
                                    manager.youtubeLive.stop()
                                } label: {
                                    Image(systemName: "stop.fill")
                                        .font(.caption2)
                                        .foregroundStyle(.white)
                                        .padding(5)
                                        .background(Color.red, in: Circle())
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(Color.black.opacity(0.72), in: Capsule())
                            .overlay(Capsule().strokeBorder(Color.red.opacity(0.7), lineWidth: 1))
                            .padding(.top, 10)
                            Spacer()
                        }
                    }
                }
            }

            // Quick Options Bar (Resolution, YouTube Live, Grid, Camera LCD)
            HStack(spacing: 10) {
                Picker("Qualidade", selection: Binding(
                    get: { ccapi.liveViewSize },
                    set: { newSize in
                        ccapi.liveViewSize = newSize
                        Task { await ccapi.updateLiveViewOptions() }
                    }
                )) {
                    ForEach(CCAPILiveViewSize.allCases) { size in
                        Text(size.label).tag(size)
                    }
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 175)

                Spacer()

                Button {
                    showYouTubeLiveSheet = true
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: manager.youtubeLive.isLive ? "dot.radiowaves.left.and.right" : "play.tv.fill")
                            .font(.caption.weight(.bold))
                        Text(manager.youtubeLive.isLive ? "AO VIVO" : "YouTube")
                            .font(.caption2.weight(.bold))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(
                        manager.youtubeLive.isLive ? Color.red : Color.red.opacity(0.28),
                        in: Capsule()
                    )
                    .overlay(
                        Capsule().strokeBorder(Color.red.opacity(0.7), lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)

                Button {
                    showGrid.toggle()
                } label: {
                    Image(systemName: showGrid ? "grid" : "grid.circle")
                        .foregroundStyle(showGrid ? theme.accent : theme.secondaryText)
                        .padding(8)
                        .background(theme.surfaceAlt, in: Circle())
                }
                .buttonStyle(.plain)

                Button {
                    ccapi.cameraDisplayOn.toggle()
                    Task { await ccapi.updateLiveViewOptions() }
                } label: {
                    Image(systemName: ccapi.cameraDisplayOn ? "display" : "display.trianglebadge.exclamationmark")
                        .foregroundStyle(ccapi.cameraDisplayOn ? theme.primaryText : .orange)
                        .padding(8)
                        .background(theme.surfaceAlt, in: Circle())
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(theme.surface)

            // Expandable Exposure Strip (Tv / Av / ISO / EV)
            if let selected = selectedControl {
                exposureAbilityStrip(for: selected, ccapi: ccapi)
            }

            // Exposure Readouts Row
            HStack(spacing: 8) {
                exposurePill(title: "Tv", value: ccapi.tv.value, type: .tv, hasOptions: !ccapi.tv.ability.isEmpty)
                exposurePill(title: "Av", value: ccapi.av.value, type: .av, hasOptions: !ccapi.av.ability.isEmpty)
                exposurePill(title: "ISO", value: ccapi.iso.value, type: .iso, hasOptions: !ccapi.iso.ability.isEmpty)
                exposurePill(title: "EV", value: ccapi.exposure.value, type: .exposure, hasOptions: !ccapi.exposure.ability.isEmpty)
            }
            .padding(.horizontal, 12)
            .padding(.top, 10)
            .background(theme.surface)

            // Bottom Shutter Deck
            HStack {
                // AF Toggle
                Button {
                    ccapi.shutterAFEnabled.toggle()
                } label: {
                    VStack(spacing: 3) {
                        Image(systemName: ccapi.shutterAFEnabled ? "viewfinder.circle.fill" : "viewfinder.circle")
                            .font(.title3)
                        Text(ccapi.shutterAFEnabled ? "AF Ligado" : "Sem AF")
                            .font(.caption2)
                    }
                    .foregroundStyle(ccapi.shutterAFEnabled ? .green : .secondary)
                    .frame(width: 76)
                }
                .buttonStyle(.plain)

                Spacer()

                // Pro Shutter Button
                Button {
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    withAnimation(.easeOut(duration: 0.12)) { showShutterFlash = true }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.14) {
                        withAnimation(.easeIn(duration: 0.15)) { showShutterFlash = false }
                    }
                    Task { await ccapi.capturePhoto() }
                } label: {
                    ZStack {
                        Circle()
                            .stroke(theme.primaryText, lineWidth: 4)
                            .frame(width: 68, height: 68)
                        Circle()
                            .fill(ccapi.isCapturing ? Color.gray : theme.accent)
                            .frame(width: 54, height: 54)
                        if ccapi.isCapturing {
                            ProgressView()
                                .tint(.white)
                        }
                    }
                }
                .buttonStyle(.plain)
                .disabled(ccapi.isCapturing)

                Spacer()

                // Play/Pause Live View
                Button {
                    if ccapi.isLiveViewActive {
                        ccapi.stopLiveView(sendOffCommand: true)
                    } else {
                        Task { await ccapi.startLiveView() }
                    }
                } label: {
                    VStack(spacing: 3) {
                        Image(systemName: ccapi.isLiveViewActive ? "pause.circle.fill" : "play.circle.fill")
                            .font(.title3)
                        Text(ccapi.isLiveViewActive ? "Pausar" : "Retomar")
                            .font(.caption2)
                    }
                    .foregroundStyle(theme.primaryText)
                    .frame(width: 76)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
            .background(theme.surface)
        }
    }

    private func exposurePill(title: String, value: String, type: ExposureControlPicker, hasOptions: Bool) -> some View {
        let isSelected = (selectedControl == type)
        return Button {
            guard hasOptions else { return }
            withAnimation(.easeInOut(duration: 0.18)) {
                selectedControl = isSelected ? nil : type
            }
        } label: {
            VStack(spacing: 2) {
                Text(title)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(isSelected ? theme.accent : theme.secondaryText)
                Text(value)
                    .font(.caption.monospacedDigit().weight(.bold))
                    .foregroundStyle(theme.primaryText)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .background(
                isSelected ? theme.accent.opacity(0.22) : theme.surfaceAlt,
                in: RoundedRectangle(cornerRadius: 10)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(isSelected ? theme.accent : theme.border, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }

    private func exposureAbilityStrip(for control: ExposureControlPicker, ccapi: CCAPIClient) -> some View {
        let prop: CCAPISettingProperty
        let suffix: String
        switch control {
        case .tv: prop = ccapi.tv; suffix = "tv"
        case .av: prop = ccapi.av; suffix = "av"
        case .iso: prop = ccapi.iso; suffix = "iso"
        case .exposure: prop = ccapi.exposure; suffix = "exposure"
        }

        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(prop.ability, id: \.self) { option in
                    let active = (option == prop.value)
                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        Task { await ccapi.updateShootingSetting(suffix: suffix, value: option) }
                    } label: {
                        Text(option)
                            .font(.caption.monospacedDigit().weight(active ? .bold : .regular))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(
                                active ? theme.accent : theme.surfaceAlt,
                                in: Capsule()
                            )
                            .foregroundStyle(active ? Color.white : theme.primaryText)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
        .background(theme.background)
    }

    private func applyPort() {
        if let parsed = Int(portText), parsed > 0 && parsed <= 65535 {
            manager.settings.ccapiPort = parsed
        } else {
            portText = String(manager.settings.ccapiPort)
        }
    }

    private func aspectFitRect(imageSize: CGSize, containerSize: CGSize) -> CGRect {
        guard imageSize.width > 0 && imageSize.height > 0 && containerSize.width > 0 && containerSize.height > 0 else {
            return CGRect(origin: .zero, size: containerSize)
        }
        let scale = min(containerSize.width / imageSize.width, containerSize.height / imageSize.height)
        let w = imageSize.width * scale
        let h = imageSize.height * scale
        let x = (containerSize.width - w) / 2
        let y = (containerSize.height - h) / 2
        return CGRect(x: x, y: y, width: w, height: h)
    }

    // MARK: - YouTube Live RTMP/RTMPS Sheet

    private var youtubeLiveSheet: some View {
        @Bindable var settings = manager.settings
        let live = manager.youtubeLive

        return NavigationStack {
            Form {
                Section {
                    HStack(spacing: 10) {
                        Circle()
                            .fill(live.isLive ? Color.red : (live.isConnecting ? Color.orange : Color.gray))
                            .frame(width: 10, height: 10)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(live.isLive ? "AO VIVO • \(live.formattedElapsed)" : live.statusMessage)
                                .font(.subheadline.weight(.semibold))
                            if live.isLive {
                                Text("720p @ 30fps H.264 + AAC • \(live.currentBitrateKbps) kbps")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                    }

                    if let err = live.errorMessage {
                        Text(err)
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                } header: {
                    Text("Status da Transmissão")
                }

                Section {
                    HStack(spacing: 8) {
                        Button("YouTube (RTMPS)") {
                            settings.rtmpServerURL = "rtmps://a.rtmps.youtube.com/live2"
                        }
                        .buttonStyle(.bordered)
                        .font(.caption2)

                        Button("YouTube (RTMP)") {
                            settings.rtmpServerURL = "rtmp://a.rtmp.youtube.com/live2"
                        }
                        .buttonStyle(.bordered)
                        .font(.caption2)
                    }

                    TextField("URL do servidor RTMP", text: $settings.rtmpServerURL)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(.subheadline.monospaced())
                        .disabled(live.isLive || live.isConnecting)

                    HStack {
                        if revealStreamKey {
                            TextField("Chave de transmissão (xxxx-xxxx-xxxx-xxxx)", text: $settings.rtmpStreamKey)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .font(.subheadline.monospaced())
                        } else {
                            SecureField("Chave de transmissão (xxxx-xxxx-xxxx-xxxx)", text: $settings.rtmpStreamKey)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .font(.subheadline.monospaced())
                        }
                        Button {
                            revealStreamKey.toggle()
                        } label: {
                            Image(systemName: revealStreamKey ? "eye.slash" : "eye")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                    .disabled(live.isLive || live.isConnecting)
                } header: {
                    Text("YouTube Studio (RTMP / RTMPS)")
                } footer: {
                    Text("No YouTube Studio, abra 'Transmitir ao vivo' e copie a Chave de transmissão. Também funciona com Twitch ou qualquer servidor RTMP.")
                }

                Section {
                    Picker("Bitrate de vídeo", selection: $settings.rtmpBitrateKbps) {
                        Text("1.5 Mbps (4G/5G econômico)").tag(1500)
                        Text("2.5 Mbps (720p Recomendado)").tag(2500)
                        Text("4.0 Mbps (Wi-Fi Alta Qualidade)").tag(4000)
                    }
                    .disabled(live.isLive || live.isConnecting)

                    Toggle(isOn: Binding(
                        get: { !live.isMuted },
                        set: { enabled in
                            if live.isMuted == enabled {
                                live.toggleMute()
                            }
                        }
                    )) {
                        Label(live.isMuted ? "Microfone no Mudo" : "Microfone do iPhone / Externo", systemImage: live.isMuted ? "mic.slash.fill" : "mic.fill")
                    }
                } header: {
                    Text("Vídeo e Áudio")
                } footer: {
                    Text("A imagem sai limpa (sem grade ou ícones da tela). Pelo Wi-Fi CCAPI a câmera não envia áudio, então o som vem do microfone do iPhone ou de um microfone USB-C/Bluetooth conectado nele.")
                }

                Section {
                    if live.isLive || live.isConnecting {
                        Button(role: .destructive) {
                            live.stop()
                        } label: {
                            HStack {
                                Spacer()
                                Label("Encerrar Live", systemImage: "stop.circle.fill")
                                    .font(.headline)
                                Spacer()
                            }
                            .padding(.vertical, 6)
                        }
                    } else {
                        Button {
                            Task {
                                if !manager.ccapi.isLiveViewActive {
                                    await manager.ccapi.startLiveView()
                                }
                                await live.start(
                                    serverURL: settings.rtmpServerURL,
                                    streamKey: settings.rtmpStreamKey,
                                    bitrateKbps: settings.rtmpBitrateKbps,
                                    initialFrame: manager.ccapi.currentFrame
                                )
                                if live.isLive {
                                    showYouTubeLiveSheet = false
                                }
                            }
                        } label: {
                            HStack {
                                Spacer()
                                Label("Iniciar Live no YouTube", systemImage: "dot.radiowaves.left.and.right")
                                    .font(.headline)
                                Spacer()
                            }
                            .padding(.vertical, 6)
                        }
                        .tint(.red)
                        .disabled(settings.rtmpStreamKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            }
            .navigationTitle("Live para o YouTube")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Fechar") {
                        showYouTubeLiveSheet = false
                    }
                }
            }
        }
    }
}

private struct RuleOfThirdsGrid: View {
    var body: some View {
        GeometryReader { geo in
            Path { path in
                let w = geo.size.width
                let h = geo.size.height
                path.move(to: CGPoint(x: w / 3, y: 0))
                path.addLine(to: CGPoint(x: w / 3, y: h))
                path.move(to: CGPoint(x: 2 * w / 3, y: 0))
                path.addLine(to: CGPoint(x: 2 * w / 3, y: h))
                path.move(to: CGPoint(x: 0, y: h / 3))
                path.addLine(to: CGPoint(x: w, y: h / 3))
                path.move(to: CGPoint(x: 0, y: 2 * h / 3))
                path.addLine(to: CGPoint(x: w, y: 2 * h / 3))
            }
            .stroke(Color.white.opacity(0.22), lineWidth: 0.8)
        }
        .allowsHitTesting(false)
    }
}
