# Guia Completo de Uso — CanonDrop (iOS & Android)

O **CanonDrop** transforma seu **iPhone** ou **tablet/celular Android** em um estúdio sem fio completo para câmeras **Canon EOS**: transferência automática em 2º plano, upload direto de RAW para o **Adobe Lightroom Cloud** e **Google Drive**, monitor **Live View com Touch AF** e **Live para o YouTube**.

---

## 1. Câmeras Canon Suportadas

| Modo | Recursos Disponíveis | Modelos Compatíveis |
| :--- | :--- | :--- |
| **CCAPI Nativo** *(pronto de fábrica)* | Live View, Touch AF, controle Tv/Av/ISO/EV, Auto-Sync em 2º plano, Live no YouTube + FTP | EOS R1, R5 Mark II, R6 Mark II, R3, R7, R8, R10, R50, R50 V, PowerShot V1 |
| **CCAPI via Activation Tool** *(ativação única por USB)* | Todos os recursos CCAPI acima após habilitar 1× no PC/Mac | EOS R5, R6, RP, 1D X Mark III, 90D, M6 Mark II, PowerShot G7 X Mark III, G5 X Mark II, SX70 HS |
| **FTP Universal** | Transferência automática ultrarrápida em 2º plano para Galeria + Lightroom + Google Drive | Todas as Canon EOS com Wi-Fi FTP ou transmissor WFT (e qualquer câmera com cliente FTP padrão) |

> **Importante:** câmeras Canon executam **1 função de rede por vez** (CCAPI **ou** FTP) e aceitam **1 aparelho conectado por vez** na CCAPI. Se for trocar do iPhone para o tablet, toque em **Desconectar** no primeiro aparelho antes.

---

## 2. Como Conectar sua Câmera Canon (Modo CCAPI — Recomendado)

O modo **CCAPI** faz tudo: Live View, controle remoto, Live no YouTube **e** download automático das fotos (mesmo com Live View desligado).

### Na Câmera Canon
1. Abra o **Menu de Rede (aba roxa)** → **Configurações de conexão** → **Camera Control API** (ou *API de controle da câmera*).
2. Conecte a câmera na mesma rede Wi-Fi do celular/tablet:
   - **Em casa / estúdio:** conecte ambos no mesmo Wi-Fi.
   - **Na rua (sem Wi-Fi):** ligue o **Acesso Pessoal (Hotspot)** do iPhone e conecte a câmera nele — seu 5G continua funcionando para subir fotos para a nuvem e fazer live no YouTube!
3. Anote o **IP**, a **porta** (geralmente **HTTPS porta 443** nas EOS mais novas, ou **HTTP porta 8080** nas anteriores) e o **usuário/senha** (se tiver autenticação ativada).
4. **Saia da tela de menu da câmera** (aperte o disparador pela metade) para liberar o Live View.

### No CanonDrop
- **Quer só baixar fotos automaticamente (sem gastar bateria com Live View)?**
  - Na aba **Receptor**, toque em **Conectar Auto-Sync (Sem Live View)**.
  - Pode bloquear a tela ou usar outros apps: cada foto tirada cai automaticamente na Galeria / Lightroom / Google Drive!
- **Quer monitor ao vivo + Touch AF + controle de exposição?**
  - Abra a aba **Live View**, preencha usuário/senha (se configurados na câmera) e toque em **Auto-Detectar e Abrir Live View** (ou informe o IP manualmente).

---

## 3. Como Conectar via FTP (Opcional — Rajadas Rápidas)

Se você não precisa de Live View e quer a câmera empurrando arquivos em segundo plano durante rajadas rápidas:

1. No CanonDrop, abra **Ajustes → aba Rede** e veja o **IP** e a **Porta FTP** (padrão `2121`).
2. Na câmera Canon (aba Rede / roxa): **Configurações de conexão → Transferência FTP → Adicionar dispositivo**.
3. Preencha:
   - **Protocolo:** `FTP`
   - **Endereço IP:** o IP exibido em **Ajustes → Rede** (ex.: `172.20.10.1` no Acesso Pessoal do iPhone, ou o IP do Wi-Fi local).
   - **Porta:** `02121` (porta `2121`).
   - **Modo Passivo (Passive mode):** **ATIVAR**.
   - **Proxy:** Desativar.
   - **Login:** `Anônimo` (ou usuário/senha se você ativou nos Ajustes).
   - **Pasta de destino:** `Pasta raiz`.
4. Vá em **Configurações de transf. FTP → Transferência automática → ATIVAR**.

---

## 4. Organizando os Destinos (JPEG na Galeria, cRAW na Nuvem)

Abra **Ajustes → aba Câmera**:
- **JPEG / HEIF / Vídeos:** escolha **Fototeca / Galeria** (salva no álbum `CanonDrop` ou o nome que você preferir).
- **cRAW / RAW (`.CR3`):** você pode mandar separadamente para:
  - **Adobe Lightroom Cloud:** envia `.CR3` direto para o seu catálogo na nuvem do Lightroom (aparece no Lightroom Mobile, Desktop e Classic!).
  - **Google Drive:** sobe automaticamente em 2º plano sem poluir o iCloud ou a Galeria.
  - **Pasta Externa / Cartão microSD:** salva direto em uma pasta escolhida no app Arquivos / microSD do tablet.

---

## 5. Configurando o Adobe Lightroom Cloud (API Oficial)

Abra **Ajustes → aba Lightroom**:
1. Insira o **Adobe Client ID (API Key)** criado no [Adobe Developer Console](https://developer.adobe.com/console) (com o serviço **Lightroom API** / escopo `lr_partner_apis` e Redirect URI `cloud.tsbp.canondrop:/lightroomredirect`).
2. Toque em **Conectar Conta Adobe** e faça login com sua conta Adobe Creative Cloud (requer assinatura ativa do Lightroom com nuvem).
3. Escolha o nome do **Álbum no Lightroom** (ex.: `CanonDrop`) e se deseja enviar apenas RAW ou todos os formatos.
4. Pronto! Cada foto tirada entra na fila persistente e sobe direto para o seu Lightroom na nuvem.

---

## 6. Configurando o Google Drive + Lightroom Classic (PC)

Abra **Ajustes → aba Drive**:
1. Siga o passo a passo dentro da própria **FAQ** na aba Drive (ou use o Client ID oficial embutido na versão de distribuição).
2. Escolha a política de rede: **Apenas Wi-Fi** (acumula na fila na rua e sobe ao chegar no Wi-Fi) ou **Wi-Fi + 5G/4G**.
3. **Dica para Lightroom Classic no PC:**
   - Instale o **Google Drive para Desktop** no PC e deixe a pasta `CanonDrop` sincronizando localmente.
   - No **CanonDrop → Ajustes → Drive**, **desative** `"Criar subpasta por data"` (o Auto Import do Lightroom Classic monitora apenas a pasta raiz).
   - No **Lightroom Classic**, vá em **Arquivo → Importação Automática → Configurações de Importação Automática**, aponte para a pasta `CanonDrop` do Google Drive e ative!

---

## 7. Live para o YouTube (RTMP / RTMPS)

1. No **YouTube Studio**, abra **Criar → Transmitir ao vivo** e copie a **Chave de transmissão**.
2. No CanonDrop, conecte a câmera na aba **Live View**.
3. Toque no botão **YouTube / Live para o YouTube**, cole sua chave, escolha o bitrate (`1.5M`, `2.5M` ou `4.0M`) e toque em **Iniciar Live**.
4. **Áudio:** o protocolo CCAPI da Canon transmite apenas vídeo pelo Wi-Fi, então o CanonDrop captura o som do **microfone do celular/tablet** ou de qualquer **microfone USB-C / Bluetooth** conectado nele (há botão de **Mudo** na barra flutuante).
5. **Saída limpa:** grade 3×3, retículo de foco e ícones ficam só na sua tela — o público no YouTube vê apenas a imagem limpa da câmera em **720p @ 30fps**.

---

## 8. Temas e Atualizações Sem Cabo (OTA)

- **4 Temas ao vivo (`Ajustes → Tema`):**
  - **Canon L-Series OLED** (estúdio escuro)
  - **Graphite Editorial** (estilo Lightroom/Capture One)
  - **Liquid Glass Pro** (translúcido safira)
  - **Daylight Field (Sol)** (modo claro de alto contraste para fotografar sob sol forte)
- **Atualizações OTA (`Ajustes → OTA`):**
  - **Android:** toque em **Verificar Atualizações → Baixar e Atualizar via Wi-Fi** — o app baixa o `.apk` do GitHub Releases e abre o instalador sem cabo USB.
  - **iOS (iPhone):** adicione o feed oficial `https://raw.githubusercontent.com/garfnadeck/canondrop/main/altstore-source.json` no **SideStore / AltStore** para atualizar pelo Wi-Fi sem precisar conectar no Mac.
