# Versailles: objetivo, decisões, arquitetura e fases

## Objetivo

Um agente de computer use em tempo real, de código aberto. A pessoa fala ou digita; ele vê a tela, age e pode ser interrompido a qualquer momento. Começa no macOS. Windows e Linux vêm depois.

## Decisões

- **Linguagem:** Swift 6, com um núcleo portátil e adaptadores por plataforma.
- **Licença:** Apache 2.0.
- **BYOK:** a pessoa usa as próprias chaves e escolhe os modelos. Nada fica preso a uma configuração do projeto.
- **Modelos de decisão:** entendem o pedido, filtram a conversa que não é com o agente, detectam injeção de prompt, escolhem o elemento na tela e confirmam o passo. Sem um provedor de decisão, só os comandos locais funcionam.
- **Roteamento por capacidade:** cada provedor declara o que sabe fazer (`noul`, `choice`, `score`, `box`, entrada de áudio ou imagem, geração de texto, voz). O app usa o que estiver configurado.
- **Segurança fora do modelo:** todo passo passa pelo SafetyGate, que é código local. Ver [`seguranca/politica-safetygate.md`](seguranca/politica-safetygate.md).
- **Transcrição sem chave:** Apple Speech (`SpeechAnalyzer`) no macOS 26 ou mais novo, ou Parakeet Ultra local no Apple Silicon. Também dá para usar uma API com chave própria.
- **Planejador sem tool calling:** o modelo de texto escreve linhas canônicas, uma ação por linha, e cada uma pode ser executada assim que fecha.

## Arquitetura (alvos do SwiftPM)

| Alvo | Portátil? | Conteúdo |
|---|---|---|
| `VersaillesCore` | sim | modelo, eventos, camada local sem modelo (FastPath), diário de ações e undo, política de segurança |
| `VersaillesProviders` | sim | contratos e conectores de decisão, geração de texto, fala para texto e texto para fala |
| `VersaillesPlatform` | sim (só protocolos) | tela, acessibilidade, entrada, áudio, overlay, segredos e perfil de hardware |
| `PortableAccelerate` | sim | as funções do Accelerate que a escuta usa, em Swift puro, para os sistemas sem ele; no Mac, só os testes a usam |
| `VersaillesRuntime` | sim | roteador, planejador, ciclo do agente, observação, execução, voz, configuração e onboarding |
| `VersaillesTestSupport` | sim | fakes dos protocolos, usados pelos testes |
| `VersaillesTestServer` | não | servidor HTTP local dos testes, com os sockets de cada sistema |
| `VersaillesMac` | não | ScreenCaptureKit, AX, CGEvent, áudio, Parakeet, Keychain e AppKit |
| `VersaillesApp` | não | app de barra de menus |
| `versailles-mcp` | sim | servidor MCP (Fase 3; por enquanto, só um marcador de lugar) |

Os alvos portáteis nunca importam frameworks da Apple. O `scripts/check-portable.sh` confere isso, e o CI compila e testa esses alvos também no Linux.

## Fases

| Fase | Entrega | Situação em 19/12/2026 |
|---|---|---|
| 0, fundação | repositório, CI, estudos e primeiros benchmarks | concluída |
| 1, contratos e módulos | tipos, protocolos, fakes e implementações de cada área | concluída |
| 2, ciclo em tempo real | ouvir, decidir, agir, verificar e interromper | integrada na `main`, com CI verde no macOS e no Linux |
| 3 | MCP, modos Padrão e Rápido e avaliação com tarefas no estilo OSWorld | planejada |

Windows e Linux entram depois, como novos adaptadores de `VersaillesPlatform`. O levantamento está em [`pesquisa/plataformas.md`](pesquisa/plataformas.md).

## Futuro

Ideias registradas em 19/12/2026; nada a fazer agora.

- **Versailles Cloud:** serviço hospedado e pago por mês, entrando como mais um provedor na configuração. Leva modelos de decisão melhores (candidatos: Gemini Decision 2 e GLiDE v1.3, ambos com 79 no ranking do Artificial Analysis) e transcrição de ponta (candidatos em 19/12/2026: MAI-Transcribe-2.5, Scribe v3, Fun-Realtime-ASR; de pesos abertos, SOV-Transcribe-1), sem a pessoa precisar de chave própria. O app continua aberto (Apache 2.0); o servidor do serviço pode ser próprio e fechado. Com contribuidores de fora, usar acordo de contribuição (CLA).
- **Modo conversa (voz para voz):** a pessoa conversa e o Versailles responde falando, como o modo voz do ChatGPT e do Gemini (candidatos: Gemini Live, Phonic 1.1, Gemini 4 Live). O controle do Mac continua no modelo de decisão; o voz para voz cuida da conversa e das respostas faladas.
- Antes de escolher qualquer modelo de voz, testar em pt-BR: o ranking não tem dados em português.

## Onde ler mais

- Desenho: [`contratos.md`](arquitetura/contratos.md), [`ciclo.md`](arquitetura/ciclo.md), [`fastpath.md`](arquitetura/fastpath.md), [`planner.md`](arquitetura/planner.md).
- Segurança: [`modelo-de-ameacas.md`](seguranca/modelo-de-ameacas.md).
- Medições: [`pesquisa/`](pesquisa/).

## Trabalhando no código

- Compile fora da pasta do repositório: `swift build --scratch-path ~/.versailles-build/<pacote>` (o mesmo vale para `swift test` e `swift run`). Spikes e benchmarks são pacotes separados, em `spikes/<nome>/` e `bench/<nome>/`.
- Chaves ficam só em `~/.config/versailles/keys.env`, fora do repositório (modelo em [`keys.env.exemplo`](keys.env.exemplo)). Carregue-as por comando, com `scripts/with-keys.sh <comando...>`.
- Capturas, áudios e outros dados pessoais não entram no repositório.
