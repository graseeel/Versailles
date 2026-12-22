# Mãos e input no macOS — permissões, `CGEvent` e kill switch

**Data:** 19/12/2026 · **Máquina:** Mac Apple Silicon, macOS 27.3 (`26C62`), Swift 6.4 · **Código:** `spikes/HandsSpike/` (pacote SwiftPM separado)

## Resumo

Numa sessão remota, a sondagem ficou bloqueada: o spike compila e está pronto, mas **não há medições de clique, digitação ou kill switch** neste estudo. O que ele ensina é por que elas não rodam ali.

1. **Sessão fora do Aqua** (`launchctl managername` = `Background`), mesmo com um usuário logado no console (`kCGSSessionOnConsoleKey` e `kCGSessionLoginDoneKey` = `true`).
2. **Nenhuma permissão TCC** no processo responsável: `AXIsProcessTrusted()`, `CGPreflightPostEventAccess()` e `CGPreflightListenEventAccess()` devolvem `false`, e `CGEvent.tapCreate` em modo `.listenOnly` devolve `nil`, tanto em `.cgSessionEventTap` quanto em `.cghidEventTap`.

A sondagem usou só APIs de leitura, sem `CGRequest*`, `tccutil` ou `TCC.db`.

## Quem recebe a permissão

- **Sessão remota:** a raiz não-sistema da árvore de processos (no teste, um `node` do Homebrew com assinatura ad-hoc e caminho versionado). Liberar esse binário não é recomendado: qualquer atualização muda a identidade, qualquer script Node herdaria o controle de teclado e mouse, e a sessão continuaria `Background`.
- **Terminal gráfico:** o app de terminal que lança o `swift run`.
- **Produto:** o próprio `Versailles.app`, assinado com identidade estável. É o menor privilégio possível.

**Acessibilidade** cobre `AXIsProcessTrusted()` e a postagem de `CGEvent`. **Monitoramento de Entrada** é necessário para o `CGEvent.tapCreate` de escuta, que separa eventos marcados dos da pessoa e detecta o kill switch.

## O que o spike mede quando há permissão

Travas de segurança: abre só uma janela própria (`Versailles HandsSpike`); confere antes de cada evento que ela está na frente e é a *key window*; para depois de 60 s; não envia atalhos globais (só `Cmd+A` no próprio campo); converte coordenadas AppKit para as do `CGEvent` (`cgY = primaryScreen.frame.maxY - appKitY`) e confere que o ponto está dentro da janela.

| Experimento | Parâmetros | Métricas |
|---|---|---|
| Mover e clicar | 5 repetições | `move→action`, `down→action`, `up→action` |
| Digitação Unicode | 3 repetições de `"Olá, Versailles — ação 123"` | duração, caracteres/s, igualdade byte a byte |
| `Cmd+A` | 3 repetições | taxa de sucesso e latência até a seleção |
| Marca de origem | tap de escuta | eventos do agente marcados × `Esc` sem marca vistos como da pessoa |
| Kill switch (`Esc × 2` em 1 s) | 2 negativos e 1 positivo | rejeições, disparo e latência |
| Abrir a Calculadora (opcional) | até virar o app da frente | `launch→frontmost` |

## Para rodar

Num terminal gráfico, com **Acessibilidade** e **Monitoramento de Entrada** liberados para ele (ou pelo [`VersaillesTestHost`](../arquitetura/testhost.md)). Não mexa no mouse nem no teclado durante a execução, para não disparar a guarda de foco.

```bash
swift build --package-path spikes/HandsSpike
swift run --package-path spikes/HandsSpike hands-spike probe        # só sondagem, funciona em sessão remota
swift run --package-path spikes/HandsSpike hands-spike all          # medições completas
swift run --package-path spikes/HandsSpike hands-spike all --skip-calculator
```

Também há os subcomandos `window` e `calculator`, e a flag `--json <arquivo>`.

## Lições para o `InputDriver`

1. **Executar e escutar são permissões diferentes.** `execute(_:)` exige Acessibilidade; `userActivity` (kill switch e detecção de mouse/teclado da pessoa) exige Monitoramento de Entrada. Se faltar só a segunda, o driver deve dizer qual falta (`VersaillesError.permissionDenied(.inputMonitoring)`).
2. **Sessão `Background` engana:** o sistema pode informar `onConsole = true`. Vale tentar criar o event tap, em vez de confiar só nos preflights.
3. **Identidade estável para o TCC:** o produto não pode depender de um terminal ou interpretador com permissão.
4. **Marcar os próprios eventos:** `eventSourceUserData` com uma constante de 64 bits (`0x5645_5253_0000_0001` no spike) em `CGEventSource(stateID: .privateState)`, e ignorar autorepetição no detector de `Esc × 2`.
5. **Reativar o tap:** o macOS pode desativá-lo (`.tapDisabledByTimeout` ou `.tapDisabledByUserInput`); o callback reabilita na hora e nunca bloqueia.
