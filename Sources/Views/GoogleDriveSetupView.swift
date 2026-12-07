import SwiftUI

struct GoogleDriveSetupView: View {
    @Environment(TransferManager.self) private var manager
    @State private var showGuide = false
    @State private var showAdvancedClientID = false
    @State private var copiedBundleID = false

    var body: some View {
        @Bindable var settings = manager.settings
        let drive = manager.driveSync

        Form {
            Section {
                HStack {
                    Image(systemName: drive.isSignedIn ? "checkmark.circle.fill" : "icloud.slash")
                        .font(.title2)
                        .foregroundStyle(drive.isSignedIn ? .green : .orange)

                    VStack(alignment: .leading, spacing: 3) {
                        Text(drive.isSignedIn ? "Google Drive Conectado" : "Desconectado")
                            .font(.headline)
                        Text(drive.connectedEmail ?? "Conecte sua conta Google para upload automático em 2º plano.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                if drive.isUploading, let filename = drive.activeUploadFilename {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("Enviando \(filename)")
                                .font(.caption.weight(.semibold))
                                .lineLimit(1)
                            Spacer()
                            Text("\(Int(drive.activeUploadProgress * 100))%")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        ProgressView(value: drive.activeUploadProgress)
                            .tint(Color("AccentColor"))
                    }
                }

                HStack {
                    Text("Destino no Drive")
                    Spacer()
                    Text(drive.targetFolderDisplayPath)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.trailing)
                }

                HStack {
                    Text("Na fila de upload")
                    Spacer()
                    Text("\(drive.pendingCount) arquivo(s)")
                        .foregroundStyle(.secondary)
                }

                HStack {
                    Text("Confirmados no Drive ✓")
                    Spacer()
                    Text("\(drive.completedRecords.count) arquivo(s)")
                        .foregroundStyle(drive.completedRecords.isEmpty ? Color.secondary : Color.green)
                }

                if drive.isSignedIn && drive.pendingCount > 0 && !drive.isUploading {
                    if let reason = drive.waitingForNetworkReason {
                        HStack(spacing: 8) {
                            Image(systemName: "wifi.exclamationmark")
                                .foregroundStyle(.orange)
                            Text("\(reason) para enviar \(drive.pendingCount) arquivo(s).")
                                .font(.caption)
                                .foregroundStyle(.orange)
                        }
                        Button {
                            drive.retryFailedAndProcess(forceNetwork: true)
                        } label: {
                            Label("Forçar Envio Agora (rede atual)", systemImage: "arrow.up.circle")
                        }
                    } else {
                        Button {
                            drive.retryFailedAndProcess()
                        } label: {
                            Label("Sincronizar Fila Agora", systemImage: "arrow.triangle.2.circlepath")
                        }
                    }
                }

                if drive.isSignedIn {
                    Button("Desconectar Conta Google", role: .destructive) {
                        drive.signOut()
                    }
                }
            } header: {
                Text("Status da Sincronia")
            }

            Section {
                if let authError = drive.authError {
                    Text(authError)
                        .font(.caption)
                        .foregroundStyle(.red)
                }

                Button {
                    if settings.googleClientID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        settings.googleClientID = AppSettings.defaultGoogleClientID
                    }
                    drive.signIn()
                } label: {
                    HStack {
                        if drive.isAuthenticating {
                            ProgressView()
                        } else {
                            Image(systemName: "person.badge.key.fill")
                        }
                        Text(drive.isSignedIn ? "Reconectar Conta Google" : "Conectar Conta Google")
                            .fontWeight(.semibold)
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(drive.isAuthenticating)

                DisclosureGroup("Avançado: Client ID personalizado", isExpanded: $showAdvancedClientID) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("O CanonDrop já vem pronto com o Client ID oficial embutido. Só altere se quiser usar seu próprio projeto Google Cloud.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        TextField("123456789-abc....apps.googleusercontent.com", text: $settings.googleClientID)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .font(.caption.monospaced())
                        if settings.googleClientID.trimmingCharacters(in: .whitespacesAndNewlines) != AppSettings.defaultGoogleClientID {
                            Button("Restaurar Client ID oficial") {
                                settings.googleClientID = AppSettings.defaultGoogleClientID
                            }
                            .font(.caption.weight(.semibold))
                        }
                    }
                    .padding(.vertical, 4)
                }

                DisclosureGroup("Como usar projeto próprio no Google Cloud (opcional)", isExpanded: $showGuide) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("1. Acesse console.cloud.google.com e crie um projeto (ex.: CanonDrop).")
                        Text("2. Em APIs e Serviços → Biblioteca, ative a \"Google Drive API\".")
                        Text("3. Em Tela de permissão OAuth → Público-alvo, escolha Externo e adicione seu e-mail em Usuários de teste.")
                        Text("4. Em Credenciais → Criar credenciais → ID do cliente OAuth → Tipo: iOS.")
                        let currentBundleID = Bundle.main.bundleIdentifier ?? "cloud.tsbp.canondrop"
                        HStack {
                            Text("Bundle ID: \(currentBundleID)")
                                .font(.caption2.monospaced())
                            Spacer()
                            Button(copiedBundleID ? "Copiado!" : "Copiar") {
                                UIPasteboard.general.string = currentBundleID
                                copiedBundleID = true
                                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                                    copiedBundleID = false
                                }
                            }
                            .font(.caption2.weight(.semibold))
                        }
                        .padding(8)
                        .background(manager.settings.appTheme.surfaceAlt, in: RoundedRectangle(cornerRadius: 8))
                        Text("5. Copie o Client ID gerado (.apps.googleusercontent.com), cole acima e toque em Conectar Conta Google.")
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 6)
                }
            } header: {
                Text("Autenticação Google Drive API")
            } footer: {
                Text("O app solicita apenas o escopo drive.file (acesso exclusivo à pasta criada pelo próprio CanonDrop).")
            }

            Section {
                Picker("Rede para Upload", selection: $settings.googleDriveNetworkPolicy) {
                    ForEach(DriveUploadNetworkPolicy.allCases) { policy in
                        Text(policy.title).tag(policy)
                    }
                }
                .onChange(of: settings.googleDriveNetworkPolicy) { _, _ in
                    drive.handleNetworkOrPolicyChange()
                }

                Text(settings.googleDriveNetworkPolicy.subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)

                HStack {
                    Text("Pasta no Drive")
                    Spacer()
                    TextField("CanonDrop", text: $settings.googleDriveFolderName)
                        .multilineTextAlignment(.trailing)
                        .foregroundStyle(.secondary)
                }

                Toggle("Criar subpasta por data (AAAA-MM-DD)", isOn: $settings.googleDriveOrganizeByDate)
                Toggle("Apagar cópia local após confirmar no Drive", isOn: $settings.deleteLocalAfterDriveUpload)
                Toggle("Também subir JPEG/HEIF/Vídeo pro Drive", isOn: $settings.googleDriveSyncAllFormats)
            } header: {
                Text("Organização e Armazenamento")
            } footer: {
                Text("Com \"Apagar cópia local\" ativado, cada cRAW é removido do iPhone assim que o Google Drive confirmar o upload 100%.")
            }

            if !drive.queuedEntries.isEmpty {
                Section {
                    ForEach(drive.queuedEntries) { entry in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(entry.originalFilename)
                                    .font(.caption.weight(.medium))
                                Text(ByteCountFormatter.string(fromByteCount: Int64(entry.byteCount), countStyle: .file))
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                if let err = entry.lastError {
                                    Text(err)
                                        .font(.caption2)
                                        .foregroundStyle(.orange)
                                        .lineLimit(2)
                                }
                            }
                            Spacer()
                            statusIcon(for: entry.status)
                        }
                    }

                    Button("Limpar toda a fila local", role: .destructive) {
                        drive.clearAllQueue()
                    }
                } header: {
                    Text("Fila Atual (\(drive.queuedEntries.count))")
                }
            }

            if !drive.completedRecords.isEmpty {
                Section {
                    ForEach(drive.completedRecords) { rec in
                        HStack {
                            Image(systemName: "checkmark.icloud.fill")
                                .foregroundStyle(.green)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(rec.filename)
                                    .font(.caption.weight(.semibold))
                                Text("\(rec.driveFolderPath) • \(ByteCountFormatter.string(fromByteCount: Int64(rec.byteCount), countStyle: .file))")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(rec.uploadedAt.formatted(date: .omitted, time: .shortened))
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                } header: {
                    Text("Enviados ao Google Drive (\(drive.completedRecords.count))")
                }
            }
        }
        .navigationTitle("Google Drive")
        .navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder
    private func statusIcon(for status: DriveUploadStatus) -> some View {
        switch status {
        case .pending:
            Image(systemName: "clock")
                .foregroundStyle(.secondary)
        case .uploading:
            ProgressView()
        case .failed:
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
        case .completed:
            Image(systemName: "checkmark.icloud.fill")
                .foregroundStyle(.green)
        }
    }
}
