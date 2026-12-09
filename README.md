# CanonDrop

**CanonDrop** é um aplicativo nativo open-source para **iOS (Swift / SwiftUI)** e **Android (Kotlin / Jetpack Compose)** projetado para fotógrafos que utilizam câmeras **Canon EOS** com Wi-Fi (CCAPI e FTP).

---

## Principais Recursos

- **Transferência Automática em 2º Plano (CCAPI & FTP):**
  - Recebe fotos com a tela bloqueada ou usando outros apps (iOS via Áudio Silencioso/GPS Keep-Alive; Android via Foreground Service + WifiLock/WakeLock).
  - **Roteamento inteligente por formato:** JPEG/HEIF vão direto para a **Fototeca / Galeria**; arquivos **cRAW / RAW (`.CR3` / `.CR2`)** sobem automaticamente para o **Adobe Lightroom Cloud** ou **Google Drive** (OAuth2 PKCE + fila persistente offline e controle Wi-Fi/5G).
  - **GPS real embutido em Canon cRAW (`.CR3`) e JPEG/HEIF:** gravação XMP *in-place* (sem alterar offsets do RAW) + EXIF sem perda para que o Lightroom Cloud e Classic exibam a localização no mapa automaticamente.
  - **CCAPI blindado:** reconexão automática após standby/troca de bateria, fallback `HTTPS:443 ↔ HTTP:8080`, busca automática de novo IP DHCP na rede e suporte simultâneo a iPhone + Tablet em modo anônimo.
- **Tether, Curadoria (★ / ✕) & Histórico Persistente:**
  - Galeria e histórico persistidos em disco (até 500 itens com miniaturas e status de nuvem intactos após reiniciar o app), filtros rápidos, compartilhamento em lote das **★ Favoritas** e opção de aprovar (`★`) antes de subir para a nuvem.
- **Live View em Tempo Real (Canon CCAPI):**
  - Stream fluido (~14–20 fps via Keep-Alive + HTTP Digest Auth MD5/SHA-256), **Touch AF** (dedo ou S Pen), disparo remoto, controles ao vivo de **Tv / Av / ISO / EV**, grade 3×3 e leitor de bateria.
- **Live para o YouTube (RTMP / RTMPS):**
  - Transmissão nativa por hardware (**H.264 720p @ 30fps + áudio AAC 128kbps**) direto do Live View da câmera com saída limpa.
- **Suporte Universal, 4 Temas & Identidade Visual (`@TSBP`):**
  - Layout adaptativo nativo para **iPhone, iPad, celulares Android (ex.: Galaxy S25 / S25 Ultra) e Tablets (Tab S9 Ultra)**.
  - **Canon L-Series OLED**, **Graphite Editorial**, **Liquid Glass Pro** e **Daylight Field (Sol)** + **Splash Screen Editorial Minimal (`BY @TSBP`)** + aba **Ajustes → Sobre**.
- **Atualizações OTA via GitHub Releases:**
  - **Android:** baixa e instala o `.apk` mais recente direto dentro do app por Wi-Fi.
  - **iOS:** checa novas versões no app e oferece feed oficial compatível com **SideStore / AltStore** (`altstore-source.json`).

---

## Câmeras Canon Suportadas

| Modo | Câmeras Compatíveis |
| :--- | :--- |
| **CCAPI Nativo** *(prontas de fábrica)* | EOS R1, EOS R5 Mark II, EOS R6 Mark II, EOS R3, EOS R7, EOS R8, EOS R10, EOS R50, EOS R50 V, PowerShot V1 |
| **CCAPI via Activation Tool** *(ativação única por USB)* | EOS R5, EOS R6, EOS RP, EOS 1D X Mark III, EOS 90D, EOS M6 Mark II, PowerShot G7 X Mark III, G5 X Mark II, SX70 HS |
| **FTP Universal** *(2º plano → Galeria + Lightroom / Drive)* | Todas as Canon EOS com Wi-Fi FTP ou transmissor WFT (R1, R3, R5, R5 II, R6, R6 II, R7, R8, 1D X II/III, 5D Mark IV + WFT) e câmeras com cliente FTP padrão |

---

## Documentação e Links

- 📖 **[Guia Completo de Uso (GUIA_DE_USO.md)](GUIA_DE_USO.md)**
- 🌐 **Site Oficial:** https://garfnadeck.github.io/canondrop/
- 🔒 **Política de Privacidade:** https://garfnadeck.github.io/canondrop/privacy.html
- 👤 **Criador (@TSBP):** [Photo Blog](https://photo-blog.tsbp.cloud) • [Lens](https://lens.tsbp.cloud) • [Dev](https://dev.tsbp.cloud) • [Instagram @tsbp.raw](https://www.instagram.com/tsbp.raw) • [LinkedIn](https://www.linkedin.com/in/tsbp)

## Downloads (Releases)

Baixe os instaladores prontos na aba **[Releases](https://github.com/garfnadeck/canondrop/releases/latest)**:

- **Android (Tablets e Celulares):** `CanonDrop-v1.4.4-Android.apk` (também atualizável via **Ajustes → OTA** dentro do app).
- **iOS (iPhone e iPad):** `CanonDrop-v1.4.4-iOS.ipa` (instale via Xcode, Sideloadly, AltStore ou **SideStore** usando o feed OTA abaixo):
  ```text
  https://raw.githubusercontent.com/garfnadeck/canondrop/main/altstore-source.json
  ```

---

## Compilar a partir do Código-Fonte

### iOS (Xcode 16+ / iOS 17+)
```bash
xcodegen generate
open CanonDrop.xcodeproj
```

### Android (JDK 17 / Android SDK 35)
```bash
cd android
./gradlew assembleDebug
```
