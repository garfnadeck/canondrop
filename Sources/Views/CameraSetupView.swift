import SwiftUI

struct CameraSetupView: View {
    @Environment(TransferManager.self) private var manager

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    introCard
                    supportedModelsCard

                    stepCard(
                        number: "1",
                        title: "Escolha o modo: CCAPI ou FTP",
                        body: """
                        • Modo CCAPI (tudo-em-um): Live View em tempo real, Touch AF, controle de Tv/Av/ISO/EV, Live pro YouTube e Auto-Sync em 2º plano (fotos vão para Fotos + Google Drive).
                        • Modo FTP (foco em velocidade máxima): a câmera envia JPEG/HEIF/RAW em 2º plano dentro do próprio firmware, sem travar rajadas rápidas.
                        • Nota: câmeras Canon executam 1 função de rede por vez (CCAPI ou FTP).
                        """
                    )

                    stepCard(
                        number: "2",
                        title: "Rede Wi-Fi ou Acesso Pessoal do iPhone",
                        body: """
                        • Em casa/estúdio: conecte a câmera Canon e o iPhone no mesmo Wi-Fi.
                        • Na rua: ative Ajustes → Acesso Pessoal no iPhone ("Permitir Acesso a Outros") e conecte a câmera nele — seu 5G continua funcionando para subir RAWs ao Google Drive e fazer Live no YouTube!
                        • Dica: ative "Maximizar Compatibilidade" só se sua câmera não enxergar Wi-Fi 5 GHz (modelos recentes como R5 II, R6 II, R3 e R1 usam 5 GHz com muito mais velocidade).
                        """
                    )

                    stepCard(
                        number: "3",
                        title: "Configurar Camera Control API (CCAPI)",
                        body: """
                        No menu de Rede da câmera Canon (ícone roxo):
                        • Configurações de conexão → Camera Control API (API de controle da câmera).
                        • Conecte na rede Wi-Fi (ou Acesso Pessoal) e confira o IP exibido na tela da câmera (geralmente HTTPS porta 443 nas EOS mais novas, ou HTTP porta 8080 nas anteriores).
                        • Abra o CanonDrop → toque em "Conectar Auto-Sync (Sem Live View)" na aba Receptor ou "Auto-Detectar" na aba Live View.
                        • Modelos anteriores (R5, R6, RP, 90D, M6 II, 1DX III) precisam ativar o CCAPI uma única vez via cabo USB usando o Canon CCAPI Activation Tool no PC/Mac.
                        """
                    )

                    stepCard(
                        number: "4",
                        title: "Configurar Transferência FTP (opcional)",
                        body: """
                        No menu de Rede da câmera Canon → Configurações de conexão → Transferência FTP:
                        • Protocolo: FTP
                        • Endereço IP: \(manager.networkMonitor.hotspotIP ?? "172.20.10.1") (Acesso Pessoal) ou \(manager.networkMonitor.wifiIP ?? "IP do Wi-Fi na aba Receptor")
                        • Porta: \(String(format: "%05d", manager.settings.ftpPort)) (porta \(manager.settings.ftpPort))
                        • Modo passivo (Passive mode): ATIVAR
                        • Proxy: Desativar
                        • Login: \(manager.settings.allowAnonymous ? "Anônimo (Anonymous)" : "Usuário: \(manager.settings.ftpUsername) / Senha: \(manager.settings.ftpPassword)")
                        • Pasta de destino: Pasta raiz (Root folder)
                        • Em Configurações de transf. FTP → Transferência automática → ATIVAR.
                        """
                    )

                    stepCard(
                        number: "5",
                        title: "Uso no dia a dia em 2º plano",
                        body: """
                        • JPEG/HEIF caem direto no álbum "\(manager.settings.albumName)" no app Fotos.
                        • RAW/cRAW (.CR3/.CR2) sobem automaticamente para o Google Drive (sem poluir o app Fotos/iCloud) prontos para o Lightroom Classic no PC.
                        • Mantenha o modo de segundo plano em "Áudio Silencioso" nos Ajustes para continuar recebendo com a tela bloqueada.
                        """
                    )
                }
                .padding()
            }
            .background(manager.settings.appTheme.background)
            .navigationTitle("Guia Canon")
        }
    }

    private var theme: AppTheme { manager.settings.appTheme }

    private var introCard: some View {
        HStack(spacing: 12) {
            Image(systemName: "camera.aperture")
                .font(.largeTitle)
                .foregroundStyle(theme.accent)
            VStack(alignment: .leading, spacing: 4) {
                Text("Compatível com a linha Canon EOS")
                    .font(.headline)
                    .foregroundStyle(theme.primaryText)
                Text("Receba fotos em 2º plano (Fotos + Google Drive), use Live View com Touch AF e faça Live no YouTube com sua câmera Canon.")
                    .font(.caption)
                    .foregroundStyle(theme.secondaryText)
            }
        }
        .padding(14)
        .background(theme.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 16))
    }

    private var supportedModelsCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Câmeras Suportadas nesta Versão (v1.0)", systemImage: "checkmark.seal.fill")
                .font(.subheadline.weight(.bold))
                .foregroundStyle(.green)

            compatibilityRow(
                badge: "CCAPI Nativo",
                badgeColor: .green,
                title: "Prontas de fábrica (Live View + Auto-Sync + YouTube Live + FTP)",
                models: "EOS R1 • EOS R5 Mark II • EOS R6 Mark II • EOS R3 • EOS R7 • EOS R8 • EOS R10 • EOS R50 • EOS R50 V • PowerShot V1"
            )

            Divider().overlay(Color.white.opacity(0.08))

            compatibilityRow(
                badge: "CCAPI via USB",
                badgeColor: .orange,
                title: "Compatíveis após ativação única (Canon CCAPI Activation Tool)",
                models: "EOS R5 • EOS R6 • EOS RP • EOS 1D X Mark III • EOS 90D • EOS M6 Mark II • PowerShot G7 X Mark III • G5 X Mark II • SX70 HS"
            )

            Divider().overlay(Color.white.opacity(0.08))

            compatibilityRow(
                badge: "FTP Universal",
                badgeColor: .blue,
                title: "Transferência automática em 2º plano (Fotos + Google Drive)",
                models: "Todas as Canon EOS com Wi-Fi FTP ou transmissor WFT (R1, R3, R5, R5 II, R6, R6 II, R7, R8, 1D X II/III, 5D Mark IV + WFT) e câmeras com cliente FTP padrão."
            )
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(theme.surface, in: RoundedRectangle(cornerRadius: 16))
        .overlay(
            RoundedRectangle(cornerRadius: 16)
                .strokeBorder(Color.green.opacity(0.28), lineWidth: 1)
        )
    }

    private func compatibilityRow(badge: String, badgeColor: Color, title: String, models: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text(badge)
                    .font(.system(size: 10, weight: .bold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(badgeColor.opacity(0.22), in: Capsule())
                    .foregroundStyle(badgeColor)
                Text(title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(theme.primaryText)
            }
            Text(models)
                .font(.caption2)
                .foregroundStyle(theme.secondaryText)
                .lineSpacing(3)
        }
    }

    private func stepCard(number: String, title: String, body: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Text(number)
                    .font(.caption.weight(.bold))
                    .frame(width: 24, height: 24)
                    .background(theme.accent, in: Circle())
                    .foregroundStyle(.white)
                Text(title)
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(theme.primaryText)
            }
            Text(body)
                .font(.caption)
                .foregroundStyle(theme.secondaryText)
                .lineSpacing(4)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(theme.surface, in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(theme.border, lineWidth: 1))
    }
}
