# Versailles: plano do orquestrador (versão 2, 19/12/2026)

## Objetivo
Um agente de computer use em tempo real, de código aberto, inspirado no Skydive. Você fala ou digita, ele vê a tela, age e pode ser interrompido a qualquer momento.
Começa no macOS. Windows e Linux vêm depois.

## Decisões tomadas (Gabriel, 18 e 19/12/2026)
- **Linguagem:** 100% Swift (Swift 6), com um núcleo portátil e adaptadores por plataforma.
- **Licença:** Apache 2.0.
- **Repositório:** github.com/graseeel/Versailles, público.
- **BYOK:** o usuário põe as próprias chaves e escolhe os modelos. Nada fica preso a uma configuração nossa.
- **Modelos de decisão:** aceleradores opcionais, no caminho do Benson.
  - Filtram a conversa que não é com o agente.
  - Detectam injeção de prompt.
  - Miram e escolhem o elemento certo na tela.
  - Confirmam o passo e acionam o portão de segurança.
- **Roteamento por capacidade:** cada provedor declara o que sabe fazer (`noul`, `choice`, `score`, `box`, entrada de áudio, imagem ou vídeo, geração de texto, voz em tempo real). O app usa o que estiver configurado e degrada com elegância quando falta algo.
- **Onboarding de voz no estilo do Soto:** detecta o hardware e indica o modelo local de transcrição adequado (por exemplo, Parakeet Ultra no Apple Neural Engine), ou deixa usar uma chave de API. Os modelos de decisão não entram nesse esquema.
- **Transcrição padrão sem chave:**
  - No macOS 26 ou mais novo, o Apple Speech (SpeechAnalyzer): sem chave de API, sem servidor e sem download.
  - O Parakeet Ultra entra como opção local de maior qualidade.
  - (Nota Backlog do Gabriel.)
- **Animação de acionamento:** inspirada na da Siri no iPadOS 27. Ver `docs/design/animacao-acionamento.md`.
- **Voz de saída:** o Versailles também fala, como o modo voz do ChatGPT e do Gemini. O formato vai ser definido na Fase 0 (ver Perrault).

## Arquitetura (alvos do SwiftPM)
| Alvo | Portátil? | Conteúdo |
|---|---|---|
| `VersaillesCore` | sim | ciclo do agente (ouvir, ver, decidir, agir, verificar), estado da sessão, diário de ações e undo, política de segurança |
| `VersaillesProviders` | sim | protocolos `DecisionProvider`, `GeneratorProvider`, `SpeechToTextProvider` e `TextToSpeechProvider`, mais o registro de capacidades. Implementações: Gemini Decision, Jev (TypeSafe), OpenRouter Decisions, geradores compatíveis com OpenAI, Anthropic e Gemini |
| `VersaillesPlatform` | sim (só protocolos) | `ScreenSource`, `AccessibilityReader`, `InputDriver`, `AudioInput`, `AudioOutput`, `Overlay`, `SecretStore`, `HardwareProfile` |
| `VersaillesMac` | não | ScreenCaptureKit, AX, CGEvent, AVAudioEngine, CoreML, Keychain, AppKit |
| `VersaillesApp` | não | app de barra de menus em SwiftUI e AppKit, onboarding e HUD |
| `versailles-mcp` | sim | servidor MCP para o Codex e o Claude Code (Fase 3) |

Regra: os alvos portáteis nunca importam frameworks da Apple. O CI compila os alvos portáteis no Linux desde o primeiro dia.
Depois virão `VersaillesWindows` (WGC, UI Automation, SendInput, WASAPI, Credential Manager) e `VersaillesLinux` (portal do PipeWire, AT-SPI, libei, Secret Service).

## Time (nomes da corte de Versalhes)
Stack permitida (exclusiva deste projeto; Gabriel, 19/12/2026): qg muse-ember-1.1 e kimi-k3.1-pro; Codex GPT Astra 6.3; Pi muse-ember-1.1; Agy Gemini Neon e Gemini Helium; Claude Code Haiku 5.5, Sonnet 5.5 e Opus 5.5. GPT Astra 6.3 e Gemini Neon ficam focados no visual; os outros são livres para código e revisão. Fora: Devin SWE 2.1 (lento demais) e gpt-6-luna-free.

| Agente | Função | CLI e modelo | Máquina | Fase |
|---|---|---|---|---|
| Mansart | Integrador, o único que mexe no git: estrutura do projeto, build, assinatura, CI | qg muse-ember-1.1 | imac | 0+ |
| Perrault | Batedor: estudos do Benson, do Freefall, das plataformas e da voz (entregue; card fechado) | qg muse-ember-1.1 | imac2 | 0 |
| Colbert | Motor de decisão: benchmark e latência (entregues), depois os provedores de decisão e a camada local sem modelo (FastPath); na Fase 2, o roteador | Agy Gemini Helium | macmini | 0, 1b, 2 |
| Le Vau | Arquiteto-executor dos contratos (`docs/arquitetura/contratos.md`); na Fase 2, o planejador | Pi muse-ember-1.1 | imac2 | 1a, 2 |
| Racine | Geradores de texto: compatível com OpenAI, Anthropic e Gemini, em streaming | Agy Gemini Helium | imac | 1b |
| Lully | Voz: spike do Apple Speech, depois entrada (VAD, STT, fim de turno) e saída (TTS) | qg muse-ember-1.1 | imac | 1 |
| Le Nôtre | Olhos: ScreenCaptureKit, diff de tela, árvore AX (leitura e ações AX); na Fase 2, o observador | Pi muse-ember-1.1 | macmini | 1, 2 |
| Bontemps | Mãos: CGEvent, kill switch, apps, ActionExecutor, diário e undo; na Fase 2, o coordenador do ciclo | qg muse-ember-1.1 | imac2 | 1, 2 |
| Vauban | Segurança: modelo de ameaças, SafetyGate, privacidade, Keychain e permissões | Agy Gemini Helium | imac | 1, 2 |
| Saint-Simon | Revisor independente (não edita) | Pi muse-ember-1.1 | imac2 | 1+ |
| Dangeau | Segundo revisor independente (não edita), em paralelo ao Saint-Simon | Pi muse-ember-1.1 | imac | 1b+ |
| La Bruyère | Terceiro revisor independente (não edita), com outro modelo para variar o olhar | qg kimi-k3.1-pro | imac2 | 2+ |
| Sévigné | Quarta revisora independente (não edita) | Agy Gemini Helium | imac | 2+ |
| Le Brun, Mignard, Rigaud | Propostas de identidade visual (Astra, Kimi e Neon); quem vencer segue com o HUD e o app | Codex / qg / Agy | imac / imac2 / macmini | 1 |

## Fases
- **Fase 0, fundação (concluída em 19/12/2026):**
  - Mansart: repositório, licença, esqueleto do SwiftPM e CI.
  - Perrault: estudos que embasam as decisões.
  - Colbert: benchmark Jev × Gemini Decision 2 e latência do Jev (`docs/pesquisa/latencia-jev.md`).
- **Fase 1a, contratos:** o Le Vau implementa `docs/arquitetura/contratos.md` (tipos, protocolos, fakes, testes). Em paralelo, sem tocar no pacote principal:
  - Lully: spike de latência do Apple Speech;
  - Le Nôtre e Bontemps: spikes de permissões, AX, captura e input nas máquinas remotas;
  - Vauban: modelo de ameaças e política do SafetyGate;
  - Colbert: desenho e corpus do FastPath.
- **Fase 1b, módulos:** cada um no seu diretório (mapa de donos em `contratos.md` §2), sem arquivos em comum.
- **Fase 2:** o ciclo em tempo real integrado (desenho em `docs/arquitetura/ciclo.md`). Meta: ~300 ms do fim da fala à ação no caminho com Jev, ~110 ms no caminho local, e interrupção por voz, mouse ou Esc.
  - **Integrada na `main` em 19/12/2026** (lote 4, fast-forward até `5682252`), com CI verde no macOS (Xcode 27.3, Swift 6.4.4) e no Linux (`swift:6.4`).
  - Falta o teste de ponta a ponta no Mac do Gabriel: voz, ⌥Espaço, clique físico de confirmação, chave no Keychain e monitor secundário. Para isso, o app ganha um pacote `.app` assinado com a identidade local do TestHost (`scripts/package-app.sh`).
- **Fase 3:** MCP, modos Padrão e Rápido, e avaliação com tarefas no estilo OSWorld.
- **Pendências baixas para depois do lote 4 (19/12/2026):**
  - Lully: falha terminal da sessão Apple pode publicar o mesmo erro duas vezes em `VoicePipeline.errors` (R7 do Dangeau).
  - Vauban: `ClipboardClassifier` marca como cartão sufixos de IDs arbitrários que passam no Luhn (`ClipboardClassifier.swift:101-110`, La Bruyère). É falso positivo: pede confirmação a mais, não abre brecha.
  - Le Vau: `PlannerPromptBuilder` ainda gasta cerca de 25 ms com 500 elementos em debug; a meta era 25 ms no total.
  - Donos de Execution, Routing e Observation: trocar limites absolutos de tempo dos testes por razões ou latches, se o CI acusar instabilidade.
  - Pedidos de contrato v2 do Racine; provedores de decisão OpenAI e OpenRouter.
  - Microfone do TestHost no imac (opcional; o teste real já passou no Mac do Gabriel).
- **Achados do mapeamento do app para o teste de ponta a ponta (19/12/2026; a confirmar no teste do Gabriel):**
  - Lully: o app nunca chama a rotina que baixa o modelo de fala pt-BR (`AppleSpeechProvider.swift:70-90` não tem chamador). Sem o modelo instalado, a voz falha.
  - Racine e Le Brun: "Testar conexão" só confere localmente e não consulta a API. Uma chave errada só aparece como falha genérica no primeiro comando.
  - Le Brun: as respostas de erro são só faladas, não aparecem na cápsula. No modo silencioso, o usuário não vê nada.
  - Mansart e Racine: o log vai só para a saída de erro padrão. Aberto pelo Finder, ele se perde. Falta um log em arquivo ou no `os_log`, sem segredos.
  - Bontemps (decisão de produto): qualquer movimento real do mouse interrompe, até durante "Ouvindo". Avaliar se, na escuta, só clique e tecla devem interromper.
  - Colbert: o orçamento de decisão de 600 ms fica no limite do Jev com captura de tela (400 a 600 ms). Pode haver falhas intermitentes de "reformule o pedido".
- **Futuro (ideia do Gabriel, 19/12/2026; nada a fazer agora):**
  - **Versailles Cloud:** serviço hospedado e pago por mês, entrando como mais um provedor na configuração. Leva modelos de decisão melhores (candidatos: Gemini Decision 2 e GLiDE v1.3, ambos com 79 no ranking do Artificial Analysis) e transcrição de ponta (candidatos em 19/12/2026: MAI-Transcribe-2.5, Scribe v3, Fun-Realtime-ASR; de pesos abertos, SOV-Transcribe-1), sem o usuário precisar de chave própria. O app continua aberto (Apache 2.0); o servidor do serviço pode ser próprio e fechado. Com contribuidores de fora, usar acordo de contribuição (CLA).
  - **Modo conversa (voz para voz):** o usuário conversa e o Versailles responde falando, como o modo voz do ChatGPT e do Gemini (candidatos: Gemini Live, Phonic 1.1, Gemini 4 Live). O controle do Mac continua no modelo de decisão; o voz para voz cuida da conversa e das respostas faladas.
  - Antes de escolher qualquer modelo de voz, testar em pt-BR: o ranking não tem dados em português.

## Regras de trabalho
- Só o Mansart usa git. Os demais nunca fazem commit, push, branch, stash ou reset.
- Cada agente só escreve nos diretórios de que é dono. Spikes e benchmarks ficam em pacotes separados (`spikes/<nome>/`, `bench/<nome>/`).
- Na Fase 1b, cada agente trabalha numa cópia fora da pasta sincronizada:
  - criar: `rsync -a --exclude .git --exclude .build ~/Developer/Versailles/ ~/work/versailles-<agente>/`;
  - compilar e testar ali;
  - entregar: só quando a unidade compila e passa nos testes, copiando de volta apenas os seus diretórios.
  - Isso evita que um arquivo pela metade, vindo pelo Sync, quebre o build dos outros.
- **Builds sempre fora da pasta sincronizada.** O Elyra Sync não ignora a pasta `.build/` do SwiftPM, e copiar builds entre as máquinas gera conflitos. Use `swift build --scratch-path ~/.versailles-build/<pacote>` (e o mesmo no `swift test` e no `swift run`). Nunca deixe uma `.build/` dentro de `~/Developer/Versailles`.
- **Agentes ociosos são encerrados** (pedido do Gabriel: as máquinas têm 8 GB). Quando um agente entrega e não há próxima tarefa imediata, o card é fechado. Para retomar, ele é recriado com um briefing; o contexto fica nos documentos e no `~/versailles-briefs/`.
- Chaves só em `~/.config/versailles/keys.env`, fora do repositório. As chaves de TypeSafe, Gemini, OpenRouter e QuebraGalho usam os nomes prefixados por `VERSAILLES_`; carregá-las somente por comando com `scripts/with-keys.sh <comando...>`, nunca exportá-las globalmente. Dados e capturas em `~/versailles-data/`, também fora.
- Toda entrega passa por um revisor (Saint-Simon, Dangeau, La Bruyère ou Sévigné) e depois pela validação do orquestrador contra o critério de aceite. O commit é do Mansart.
