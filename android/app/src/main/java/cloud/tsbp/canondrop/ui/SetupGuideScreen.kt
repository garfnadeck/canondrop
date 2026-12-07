package cloud.tsbp.canondrop.ui

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import cloud.tsbp.canondrop.core.TransferRepository
import cloud.tsbp.canondrop.ui.theme.CanonRed
import cloud.tsbp.canondrop.ui.theme.StatusGreen
import cloud.tsbp.canondrop.ui.theme.StatusOrange
import cloud.tsbp.canondrop.ui.theme.StudioBorder
import cloud.tsbp.canondrop.ui.theme.StudioCard

@Composable
fun SetupGuideScreen(repository: TransferRepository) {
    val uiState by repository.uiState.collectAsStateWithLifecycle()
    val ip = uiState.network.preferredIp
    val portPadded = uiState.settings.ftpPort.toString().padStart(5, '0')

    Column(
        modifier = Modifier
            .fillMaxSize()
            .verticalScroll(rememberScrollState())
            .padding(20.dp),
        verticalArrangement = Arrangement.spacedBy(14.dp)
    ) {
        Text("Guia Canon EOS", fontSize = 26.sp, fontWeight = FontWeight.Bold)

        SupportedCamerasCard()

        GuideCard(
            title = "1. Live View, Auto-Sync e Live pro YouTube (CCAPI)",
            body = """
                • Na câmera Canon (aba Rede / ícone roxo): Configurações de conexão → Camera Control API.
                • Conecte a câmera e o tablet na mesma rede Wi-Fi (ou no Hotspot do celular).
                • Confira o IP e a porta na tela da câmera (HTTPS 443 nas EOS mais novas, ou HTTP 8080 nas anteriores).
                • Toque em "Conectar Auto-Sync (Sem Live View)" no Receptor para baixar fotos em 2º plano, ou abra a aba Live View para monitoramento ao vivo, Touch AF (dedo / S Pen) e Live no YouTube!
                • Nota: câmeras Canon executam 1 função de rede por vez (CCAPI ou FTP) e aceitam 1 aparelho conectado por vez na CCAPI.
            """.trimIndent()
        )

        GuideCard(
            title = "2. Transferência Automática via FTP (2º Plano + Tether)",
            body = """
                • Na câmera Canon (aba Rede / ícone roxo): Configurações de conexão → Transferência FTP → Adicionar dispositivo.
                • Protocolo: FTP
                • Endereço IP do servidor: $ip (confira sempre na aba Receptor)
                • Porta: $portPadded (${uiState.settings.ftpPort})
                • Modo passivo: ATIVAR
                • Login: ${if (uiState.settings.allowAnonymous) "Anônimo (Anonymous)" else "Usuário ${uiState.settings.ftpUsername}"}
                • Pasta de destino: Pasta raiz
                • Em Configurações de transf. FTP → Transferência automática → ATIVAR.
            """.trimIndent()
        )

        GuideCard(
            title = "3. Dica Android / Samsung One UI (2º Plano Sem Quedas)",
            body = """
                • O Android permite rodar o CanonDrop indefinidamente em segundo plano (inclusive com a tela apagada ou em Tela Dividida com o Lightroom Android).
                • Nos Ajustes do CanonDrop, toque em "Desativar otimização de bateria" para que o sistema nunca suspenda o serviço em sessões longas.
            """.trimIndent()
        )
    }
}

@Composable
private fun SupportedCamerasCard() {
    Card(
        modifier = Modifier.fillMaxWidth(),
        colors = CardDefaults.cardColors(containerColor = StudioCard),
        shape = RoundedCornerShape(18.dp),
        border = BorderStroke(1.dp, StatusGreen.copy(alpha = 0.35f))
    ) {
        Column(modifier = Modifier.padding(18.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
            Text(
                "Câmeras Canon Suportadas nesta Versão (v1.0)",
                fontWeight = FontWeight.Bold,
                fontSize = 16.sp,
                color = StatusGreen
            )

            CompatibilityRow(
                badge = "CCAPI Nativo",
                badgeColor = StatusGreen,
                title = "Prontas de fábrica (Live View + Auto-Sync + YouTube Live + FTP)",
                models = "EOS R1 • EOS R5 Mark II • EOS R6 Mark II • EOS R3 • EOS R7 • EOS R8 • EOS R10 • EOS R50 • EOS R50 V • PowerShot V1"
            )

            HorizontalDivider(color = StudioBorder)

            CompatibilityRow(
                badge = "CCAPI via USB",
                badgeColor = StatusOrange,
                title = "Compatíveis após ativação única (Canon CCAPI Activation Tool)",
                models = "EOS R5 • EOS R6 • EOS RP • EOS 1D X Mark III • EOS 90D • EOS M6 Mark II • PowerShot G7 X Mark III • G5 X Mark II • SX70 HS"
            )

            HorizontalDivider(color = StudioBorder)

            CompatibilityRow(
                badge = "FTP Universal",
                badgeColor = Color(0xFF4DA3FF),
                title = "Transferência automática em 2º plano (Galeria + Google Drive)",
                models = "Todas as Canon EOS com Wi-Fi FTP ou transmissor WFT (R1, R3, R5, R5 II, R6, R6 II, R7, R8, 1D X II/III, 5D Mark IV + WFT) e câmeras com cliente FTP padrão."
            )
        }
    }
}

@Composable
private fun CompatibilityRow(
    badge: String,
    badgeColor: Color,
    title: String,
    models: String
) {
    Column(verticalArrangement = Arrangement.spacedBy(5.dp)) {
        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp)
        ) {
            Surface(
                shape = RoundedCornerShape(50),
                color = badgeColor.copy(alpha = 0.2f)
            ) {
                Text(
                    badge,
                    fontSize = 11.sp,
                    fontWeight = FontWeight.Bold,
                    color = badgeColor,
                    modifier = Modifier.padding(horizontal = 9.dp, vertical = 3.dp)
                )
            }
            Text(title, fontSize = 13.sp, fontWeight = FontWeight.SemiBold, color = Color.White)
        }
        Text(models, fontSize = 12.sp, color = Color(0xFFA0A0AB), lineHeight = 18.sp)
    }
}

@Composable
private fun GuideCard(title: String, body: String) {
    Card(
        modifier = Modifier.fillMaxWidth(),
        colors = CardDefaults.cardColors(containerColor = StudioCard),
        shape = RoundedCornerShape(18.dp),
        border = BorderStroke(1.dp, StudioBorder)
    ) {
        Column(modifier = Modifier.padding(18.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Text(title, fontWeight = FontWeight.Bold, fontSize = 16.sp, color = CanonRed)
            Text(body, fontSize = 13.sp, color = Color(0xFFB8B8C4), lineHeight = 20.sp)
        }
    }
}
