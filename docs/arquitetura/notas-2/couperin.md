# Notas 2 — Couperin (áudio do Mac: residuais A1, A3, A4, A5 da re-revisão 1b)

**Data:** 19/12/2026 · **Máquina:** imac · **Cópia:** `~/work/versailles-couperin/`,
scratch `~/.versailles-build/couperin` (`--jobs 2`)

Escopo executado: os residuais A1, A3, A4, A5 da re-revisão do Dangeau
(`~/versailles-briefs/revisao-1b-lully.md`, seção "Re-revisão (Dangeau)") e a
falha por fixture ausente em `RequiresTCCTests.swift`. Nada fora dos caminhos
do briefing foi tocado (sem `Runtime/Voice/`, sem `Mac/Speech/` além do teste
indicado, sem `OpenAISpeechProviders.swift`).

O orquestrador avisou que o Lully tinha um diff não entregue de 155 linhas
(`~/versailles-data/lully-audio-patch.diff`) para A1/A3/A4. Conferi esse diff
contra o relatório do Dangeau antes de fechar esta entrega: a semântica dele
está correta nos três pontos (token de start com liberação por dono no
`defer`; aritmética verificada de `blockAlign`/`byteRate`/tamanho do RIFF;
guarda de NaN). As divergências desta entrega estão registradas em A1 e A3
abaixo; a responsabilidade pela entrega é minha.

## A1 [ALTO] — `EngineAudioInput`: `stop()` durante `start()` não trava mais o slot

**Causa (confirmada no código):** o `defer` do starter só limpava
`starting` quando a geração não tinha mudado; um `stop()` durante a espera
de permissão incrementava a geração, o starter abortava — e ninguém limpava
o slot, para sempre.

**Correção** (`Sources/VersaillesMac/Audio/EngineAudioInput.swift`):

- `starting: Bool` virou `startingGeneration: UInt64?` — a geração dona do
  slot de start em voo.
- O `defer` libera o slot **se ainda for o dono** (`startingGeneration ==
  claimedGeneration`), independentemente da geração vigente.
- `stop()` também libera o slot (`startingGeneration = nil`) ao invalidar a
  geração. Divergência consciente do rascunho do Lully (que só libera no
  `defer`): com a liberação no `stop()`, um novo `start()` pode reivindicar
  o slot de imediato, sem esperar o starter abortado sair da espera de
  permissão (que pode durar até 30 s). A identidade do token torna isso
  seguro: o `defer` do starter antigo nunca limpa a reivindicação do
  sucessor, e os checkpoints de geração continuam abortando publicação,
  tap e `engine.start()` do starter cancelado.
- Os caminhos de sucesso e de falha de `engine.start()` liberam o slot
  somente como donos (o `defer` também cobre).
- A leitura de permissão virou uma sonda injetável
  (`EngineAudioInput.PermissionProbe`, com padrão `live` usando
  `AVCaptureDevice`): testes de ciclo de vida simulam prompt lento e
  negação sem hardware nem TCC. A API pública não mudou.

**Testes** (`Tests/VersaillesMacTests/Audio/EngineAudioInputLifecycleTests.swift`,
novo, 5 testes): stop antes de start + start depois de stop; stop duplo;
start/stop alternados (3 ciclos); **stop durante start** (prompt simulado
segurado, dois `stop()`, prompt resolvido como concedido → starter lança
`.cancelled` e o próximo start chega à checagem de permissão); start duplo
com um em voo (segundo lança `invalidInput("Audio input is already started")`,
depois stop → starter cancelado → novo start funciona).

**Mutação real:** revertendo só a semântica do `defer`/`stop()` ao código
anterior (guarda por geração + `stop()` sem liberar), os testes
`stopDuringStartReleasesSlot` e `doubleStartWhileStarting` falharam com
`.invalidInput("Audio input is already started")` no start seguinte —
exatamente o defeito A1. Mutação removida; arquivo restaurado e
reverificado (build limpo de novo).

Limite conhecido, fora do escopo: um `start()` bem-sucedido de verdade
continua dependendo de hardware/TCC — coberto pelo teste live (A5) quando
há grant; os testes novos provam o ciclo de vida sem depender disso.

## A3 [MÉDIO] — `WAVEncoder`: overflow não vira mais SIGTRAP

**Correção** (`Sources/VersaillesProviders/Speech/WAVEncoder.swift`): três
auxiliares verificados, todos em `UInt64` antes da conversão —
`checkedBlockAlign` (≤ `UInt16.max`; o produto antigo era `UInt16` e também
estourava, ex.: 65535 canais × 2), `checkedByteRate` (≤ `UInt32.max`) e
`checkedRIFFChunkSize` (`36 + pcmByteCount` ≤ `UInt32.max`). Entrada que não
cabe: `wav(sampleRate:…)` devolve `Data` vazio; `wav(from:)` devolve `nil`
(um WAV válido nunca é vazio, então vazio → `nil` nesse ponto de entrada).

**Testes** (suíte "WAVEncoder overflow (A3)" em
`Tests/VersaillesProvidersTests/Speech/WAVAndMultipartTests.swift`):
a sonda M2 do Dangeau (`sampleRate = Int(UInt32.max)`, 2 canais, PCM16 →
vazio, sem trap), `byteRate` pela via de chunks (→ `nil`), overflow de
`blockAlign` (65535 canais; 16384 × float32), e as fronteiras exatas dos
auxiliares (`UInt32.max − 36` cabe, `− 35` não; `byteRate` em
`1_073_741_823 × 4`). O ramo de tamanho de dados usa o auxiliar porque
alocar um `Data` de ~4 GiB num imac de 8 GB só para testar não se justifica.

**Mutação real:** trocando os três auxiliares por multiplicações/`UInt32`
não verificados, o processo dos `OverflowTests` morreu com **sinal 5
(SIGTRAP)**, como na sonda M2. Mutação removida; arquivo restaurado e
conferido por `diff` contra a cópia limpa.

## A4 [BAIXO] — NaN vira silêncio, ±infinito satura

`PCMBufferAccess.pcm16(fromFloat:)` ganha a guarda `value.isNaN → 0` antes
do clamp (o `min`/`max` com NaN devolvia o extremo +32767). Infinito não é
NaN e segue saturando pelo clamp. Testes em
`Tests/VersaillesMacTests/Audio/PCMBufferAccessTests.swift` (novo): NaN →
0 direto e num buffer float real codificado por `PCMDataEncoder`
(`[0, 32767, -32767]` para `[NaN, +∞, −∞]`), mais os valores finitos
inalterados.

## A5 + fixture ausente — nada mais passa vazio nem falha por dado local

`Tests/VersaillesMacTests/Speech/RequiresTCCTests.swift`, reescrito nos gates:

- **Microfone real:** removidos o `#expect(microphoneGranted || true)` e o
  `guard … else { return }`. O teste tem `.enabled(if:)` com a condição
  "microfone concedido a este processo" e o motivo do skip visível no
  relatório. Sem grant, o swift-testing reporta **skipped**, nunca passed.
- **Fixture `pt01_v1.wav`:** removidos os dois `Issue.record` de fixture
  ausente. Os dois testes de arquivo têm `.enabled(if:)` com a condição de
  existência do arquivo e motivo claro; dentro do corpo, `#require` só
  dispara se o arquivo sumir no meio da execução.

Nesta máquina a fixture **existe** (`~/versailles-data/lully/audio/pt01_v1.wav`),
então os dois testes de arquivo rodaram de verdade em Background e em Aqua
(1 e 2 enunciados, P5). O mecanismo de skip está demonstrado pelo teste de
microfone, que pulou com o motivo nas duas sessões — inclusive em Aqua pelo
TestHost (ver "Bloqueio para o Gabriel").

## Validação

| Comando | Resultado |
|---|---|
| `swift build --build-tests --jobs 2 -Xswiftc -warnings-as-errors` | ✅ `Build complete!` |
| `sh scripts/check-portable.sh` | ✅ verde |
| Background: `swift test --filter 'Audio\|PCM\|WAV\|RMS\|RequiresTCC\|Overflow'` | ✅ Mac 25/25 (1 skipped: microfone), Providers 15/15 na mesma filtragem ampla |
| Aqua (TestHost): bundle `VersaillesMacTests`, filtro `Audio\|PCM\|RMS\|RequiresTCC\|EngineAudioInput` | ✅ 25/25 (1 skipped: microfone, com motivo) |
| Aqua (TestHost): bundle `VersaillesProvidersTests`, filtro `WAV\|Overflow` | ✅ 12/12 |
| Mutação A1 (semântica anterior do slot) | ❌ 2 testes de ciclo de vida falham com "already started" |
| Mutação A3 (aritmética não verificada) | ❌ processo morre com SIGTRAP (sinal 5) |

A suíte inteira do Runtime **não** foi rodada, conforme o briefing (teste de
voz travando, em correção pelo Lully). Nas filtragens acima entraram apenas
testes de áudio/WAV/RMS/PCM/TCC e vizinhos diretos (Dobra/AppShell por
casarem com o filtro — todos verdes nos dois ambientes).

## Bloqueio para o Gabriel (só o teste de microfone real)

O teste live **não executou** nem em Background nem pelo TestHost em Aqua:
o relatório mostra `skipped: "Needs Microphone permission (TCC): run via
VersaillesTestHost in Aqua with the grant."` — ou seja, o microfone **não
está concedido** ao processo do TestHost (`dev.versailles.testhost`) nesta
máquina. Para habilitá-lo (decisão e clique dele; não mexi em TCC):

1. Ajustes do Sistema → Privacidade e Segurança → Microfone →
   ligar **VersaillesTestHost** (se a entrada não existir, ainda não houve
   pedido de permissão a esse processo — o orquestrador decide como
   disparar um pedido).
2. Reexecutar, em Aqua:

   ```sh
   build="$HOME/.versailles-build/couperin"
   versailles-testhost run -- "$build/swiftpm-testing-helper" \
     --test-bundle-path "$build/out/Products/Debug/VersaillesMacTests.xctest/Contents/MacOS/VersaillesMacTests" \
     --filter RequiresTCC --testing-library swift-testing
   ```

   Com o grant, o teste deixa de pular e exercita `EngineAudioInput` real
   (3 chunks PCM16 16 kHz mono ou falha explícita — nunca passa vazio).

## Arquivos desta entrega

- `Sources/VersaillesMac/Audio/EngineAudioInput.swift` (A1 + sonda injetável)
- `Sources/VersaillesMac/Audio/PCMBufferAccess.swift` (A4)
- `Sources/VersaillesProviders/Speech/WAVEncoder.swift` (A3)
- `Tests/VersaillesMacTests/Audio/EngineAudioInputLifecycleTests.swift` (novo, A1)
- `Tests/VersaillesMacTests/Audio/PCMBufferAccessTests.swift` (novo, A4)
- `Tests/VersaillesMacTests/Speech/RequiresTCCTests.swift` (A5 + fixture)
- `Tests/VersaillesProvidersTests/Speech/WAVAndMultipartTests.swift` (A3)
- `docs/arquitetura/notas-2/couperin.md` (este arquivo)

## Rodada 2: Microfone no TestHost e teste no Mac do Gabriel

**Data:** 19/12/2026 · **Máquina:** Mac local do Gabriel (Apple M5, 10 núcleos,
16 GB, macOS 27.2.1, sessão `Aqua`) · **Cópia:**
`~/work/versailles-couperin/`, scratch `~/.versailles-build/couperin-local`
(`--jobs 4` no máximo, sem suíte inteira)

Escopo: `tools/VersaillesTestHost/` (meu nesta tarefa), o teste C1 do Dangeau
no `EngineAudioInput` e a documentação correspondente. Nenhum arquivo de
outro dono foi entregue.

### TestHost: permissão de Microfone

O `liveCapture` real só roda com Microfone concedido ao processo do
`VersaillesTestHost`, e ninguém pedia essa permissão:

- **`Resources/Info.plist`**: nova chave `NSMicrophoneUsageDescription` em
  inglês, no mesmo estilo das outras. Sem ela, o macOS mata o processo que
  tenta usar o microfone.
- **`PermissionChecker`**: status via
  `AVCaptureDevice.authorizationStatus(for: .audio)`, mapeado para
  `authorized`/`denied`/`restricted`/`notDetermined`/`unknown` em
  `microphoneStatusName(for:)`; `requestAllPermissions()` passou a chamar
  também `AVCaptureDevice.requestAccess(for: .audio)`; novo
  `requestMicrophonePermission()` pede **só** o Microfone. O pedido apenas
  dispara o aviso padrão do macOS — nunca aprova nada.
- **Protocolo/CLI/servidor**: novo tipo `request_microphone_permission` em
  `TestHostRequest.Kind`; nova linha `Microphone (AVCaptureDevice):` no
  status do CLI e campo `microphoneAuthorizationStatus` no JSON
  (`TestHostStatus`); opção `versailles-testhost request-permissions
  --microphone-only [--json]`, para não abrir os outros avisos.
- **`Package.swift`**: `AVFoundation` ligado ao alvo `TestHostProtocol`.
- **`TestHostPaths.repoRootURL`**: detecta a raiz sincronizada —
  `~/Developer/Versailles/` (remotas) ou `~/Developer/Projetos/Versailles/`
  (esta máquina) — preferindo o layout remoto quando ambos existem. Era
  necessário para a allowlist funcionar no Mac do Gabriel.
- **Requisito designado inalterado**: a assinatura continua
  `identifier "dev.versailles.testhost" and certificate leaf =
  H"<sha1 do certificado persistente>"`, para as permissões não se
  perderem ao recompilar nas remotas.

**Testes** (`Tests/TestHostProtocolTests/MicrophonePermissionTests.swift`,
novo, 5 testes): nomes dos quatro status de microfone, presença do
`NSMicrophoneUsageDescription` no plist (com as outras chaves intactas),
ida e volta JSON do novo tipo de requisição, campo
`microphoneAuthorizationStatus` no JSON do status e detecção da raiz nos
dois layouts (nenhum, só local, ambos). Pacote inteiro verde:
**8/8 testes** (3 de allowlist anteriores + 5 novos), com
`-warnings-as-errors`. Log: `~/versailles-data/couperin/testhost-tests.log`.

### Instalação no Mac do Gabriel

`tools/VersaillesTestHost/install.sh` rodado **a partir da cópia**
(`~/work/versailles-couperin/`), sem nenhum aviso de Chaves ou senha na tela:

- **Incidente corrigido no caminho**: o OpenSSL 4.1.1 desta máquina exporta
  PKCS12 que o `security import` rejeita ("MAC verification failed during
  PKCS12 import"), confirmado em keychain temporário de teste. O
  `setup-signing.sh` agora refez a exportação com `-legacy` quando a
  importação padrão falha (confirmado: importa). Nas remotas, que reusam a
  identidade existente, esse trecho não executa — o requisito designado e
  as concessões delas não mudam.
- O `.app` subiu no LaunchAgent em `Aqua`; o `status` inicial mostrou
  `Microphone (AVCaptureDevice): notDetermined` e a raiz
  `~/Developer/Projetos/Versailles` detectada. `codesign -d -r-` confirma o
  requisito designado estável. Log:
  `~/versailles-data/couperin/testhost-install.log`.

### Pedido de Microfone e concessão (AB-02)

Rodei `versailles-testhost request-permissions --microphone-only` (status
imediato ainda `notDetermined`, com o aviso a caminho) e avisei o
orquestrador com `elyra orchestration send` (`msg_b447690853bf`),
aguardando sem tocar em nada. **Quem clicou em "Permitir" foi o Gabriel.**
Em seguida, `versailles-testhost status` passou a mostrar
`Microphone (AVCaptureDevice): authorized` (JSON:
`testhost-status-after-mic-request.json` e status final no log em
`~/versailles-data/couperin/`).

### Teste de microfone real em Aqua

```sh
build="$HOME/.versailles-build/couperin-local"
versailles-testhost run --timeout 300 -- "$build/swiftpm-testing-helper" \
  --test-bundle-path "$build/out/Products/Debug/VersaillesMacTests.xctest/Contents/MacOS/VersaillesMacTests" \
  --filter RequiresTCC --testing-library swift-testing
```

Com os symlinks de `PackageFrameworks` (XCTest/Testing/libXCTestSwiftSupport
do Xcode) em `debug/` e em `out/Products/Debug/`, como na receita do Le Brun.

**O `liveCapture` executou e passou** (0,482 s; chunks PCM16 16 kHz mono
reais, nunca passa vazio). O filtro também arrastou os vizinhos do arquivo:
os 2 de TTS passaram e os 2 de transcrição de arquivo pularam com o motivo
declarado (fixture `pt01_v1.wav` ausente nesta máquina) — 5 testes, 0
falhas. Log completo (sem áudio):
`~/versailles-data/couperin/live-capture.log`. Build:
`swift build --build-tests --scratch-path ~/.versailles-build/couperin-local
--jobs 4 -Xswiftc -warnings-as-errors` limpo.

### C1 (Dangeau, baixo) — retomada imediata no `EngineAudioInput`

**Teste novo** `immediateResumeAfterStop` na suíte
`EngineAudioInputLifecycleTests` (agora 6 testes) com a sonda de permissão
segurando o prompt: `start` estaciona no prompt → `stop()` → um **novo
`start` imediato, sem esperar o starter cancelado desenrolar**, tem de
reivindicar o slot e chegar ao próprio prompt (segundo prompt registrado na
sonda). Só então solto os dois prompts como concedidos; os dois starters
abortam com `.cancelled` e o start seguinte alcança a checagem de permissão
(agora negada). A sonda (`FakePermissionProbe`) passou a enfileirar os
handlers em vez de guardar um só; os testes anteriores não mudaram de
comportamento.

**Mutação confirmada:** removendo só a liberação do slot
(`state.startingGeneration = nil`) do `stop()`, o teste **falhou como
esperado**: o start retomado nunca chegou ao prompt e lançou
`.invalidInput("Audio input is already started")` (2 issues, 5,0 s pelo
timeout do prompt simulado). Mutação removida restaurando o arquivo da
cópia sincronizada (`diff` vazio) e a suíte voltou a passar 6/6 em
Background. Logs: `~/versailles-data/couperin/c1-lifecycle-before-mutation.log`,
`c1-mutation.log`, `c1-lifecycle-after-restore.log`.

### Arquivos desta rodada (entrega por rsync arquivo a arquivo)

- `tools/VersaillesTestHost/Resources/Info.plist` (Microfone)
- `tools/VersaillesTestHost/Package.swift` (AVFoundation)
- `tools/VersaillesTestHost/Sources/TestHostProtocol/PermissionChecker.swift`
- `tools/VersaillesTestHost/Sources/TestHostProtocol/Protocol.swift`
- `tools/VersaillesTestHost/Sources/TestHostProtocol/Paths.swift`
- `tools/VersaillesTestHost/Sources/TestHostProtocol/Allowlist.swift` (comentário da raiz)
- `tools/VersaillesTestHost/Sources/VersaillesTestHost/TestHostServer.swift`
- `tools/VersaillesTestHost/Sources/CLI/main.swift`
- `tools/VersaillesTestHost/setup-signing.sh` (fallback `-legacy`)
- `tools/VersaillesTestHost/Tests/TestHostProtocolTests/MicrophonePermissionTests.swift` (novo)
- `Tests/VersaillesMacTests/Audio/EngineAudioInputLifecycleTests.swift` (C1)
- `docs/arquitetura/testhost.md`
- `docs/arquitetura/notas-2/couperin.md` (esta seção)
