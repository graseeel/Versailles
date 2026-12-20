# Vatel — catálogo local de aplicativos instalados (issue #11)

**Data:** 20/12/2026 · **Escopo:** `VersaillesRuntime/Apps`, `VersaillesMac/Apps`, ligação opcional do FastPath e do executor.

## Entrega

- `InstalledApp` guarda somente nome exibido, bundle ID e caminho; ícone não entra na lista.
- `AppNameMatcher` ignora caixa e acentos, aceita prefixos sem ambiguidade, pequenos erros de edição, bundle IDs e apelidos curtos. Alias explícito é autoritativo: alvo ausente ou empate não cai em outro app.
- `InstalledAppResolver` e `InstalledAppsCatalog` resolvem localmente nomes e comandos `abre/open`, expõem snapshots, atualizações e `speechRecognitionNames()` para a futura ligação de vocabulário.
- `InstalledApplicationScanner` lê `/Applications`, `/System/Applications`, `/System/Applications/Utilities`, `~/Applications` e apps registrados pelo Spotlight. Exclui arquivos que não são `.app`, auxiliares dentro de outro `.app`, `LSBackgroundOnly`, `LSUIElement` e duplicatas por bundle ID. Pastas comuns têm precedência; o caminho decide empates.
- `SpotlightInstalledApplicationSource` usa `NSMetadataQuery` com `kMDItemContentType == com.apple.application-bundle`, fila serial de utilidade e notificações ao vivo. A inscrição antecede o scan; mudanças durante a varredura ficam bufferizadas. Falha transitória de start pode ser tentada novamente; callbacks de gerações antigas são ignorados.
- `InstalledApplicationsMonitor` mantém o catálogo, permite start/stop/reinício e impede publicação de tasks de gerações antigas.
- `InstalledApplicationIconLoader`, isolado em `@MainActor`, carrega o ícone somente sob demanda.
- O FastPath recebe `FastPathApplicationResolving` por injeção e emite `openApplication` com o **nome exibido**, preservando a classificação de risco existente. O `ActionExecutor` aceita o mesmo resolvedor opcional e abre pelo **bundle ID** correspondente; sem injeção, o comportamento legado continua.
- A lista completa fica no Mac. A fronteira expõe somente o app selecionado (`FastPathApplication`, nome + bundle ID); nada é enviado ao planner ou a provedores.

Nenhum arquivo de `VersaillesApp`, `Accessibility`, `AppShell`, `Audio` ou `Runtime/Voice` foi alterado. Menu, painel e vocabulário de fala ficam para os respectivos donos.

## Concorrência

O catálogo usa `NSLock.withLock` para estado e publicação ordenados. Objetos Objective-C do Spotlight são acessados na fila serial própria. As varreduras são encadeadas em tasks que aguardam a anterior, encaminham cancelamento do chamador e checam cancelamento antes do body. A leitura de pastas usa task detached com flag explícita de cancelamento. O monitor publica em método síncrono do ator que valida geração e cancelamento na mesma passagem.

## Medição real neste Mac

Pacote SwiftPM externo em `~/versailles-data/vatel/harness`; resultado em `~/versailles-data/vatel/spotlight-scan.txt`. Num iMac com macOS 27.3 (26C62), compilação debug, três varreduras na mesma instância:

| Varredura | Tempo | Apps |
|---|---:|---:|
| 1, incluindo coleta inicial do Spotlight | 680,894 ms | 163 |
| 2 | 169,353 ms | 163 |
| 3 | 174,905 ms | 163 |

A meta de menos de 1 segundo foi atingida nesta máquina; não é garantia para outros índices ou máquinas.

## Validação

- Build estrito de pacote e testes com `-warnings-as-errors`: aprovado.
- Suíte inteira: 1.217 testes executados, zero falhas. Testes que exigem TCC/Aqua/hardware foram pulados pelo próprio projeto.
- `scripts/check-portable.sh`: aprovado.
- Testes com pastas falsas cobrem auxiliares, apps sem janela, duplicatas e apps externos. Busca cobre acentos, caixa, prefixos, erros, apelidos, bundle ID e empates. Há regressões de atualização, concorrência, stop/restart, retry real do Spotlight, cancelamento ativo/em fila, ícone sob demanda e abertura por bundle ID.
- Os dois corpus FastPath de 262 casos permanecem verdes.
- Revisões independentes sucessivas apontaram problemas de aliases, identidade de lançamento, concorrência e testes; as correções foram acompanhadas de regressões.

## Documentação consultada

- Swift concurrency: https://docs.swift.org/latest/documentation/the-swift-programming-language/concurrency/
- Diagnósticos do compilador estrito: https://docs.swift.org/latest/documentation/diagnostics/unnecessary-effect-marker/
- `NSMetadataQuery`: https://developer.apple.com/documentation/foundation/nsmetadataquery.md e `NSMetadata.h` do SDK macOS 27.
- `NSMetadataQueryDelegate`: https://developer.apple.com/documentation/foundation/nsmetadataquerydelegate.md
- `NSLocking.withLock`: https://developer.apple.com/documentation/foundation/nslocking/withlock(_:)

## Pendências e limites

- **Identidade e segurança cross-owner:** o FastPath emite o nome exibido para preservar o `RiskClassifier`, e o executor resolve novamente de forma **estrita** (nome exato ou bundle ID, sem alias/fuzzy) e falha em ausência ou duplicata. Isso evita a colisão de alias reproduzida em teste, mas não preserva a identidade se o catálogo mudar entre routing e execução nem distingue duas ações com o mesmo nome exibido. A solução completa deve carregar o `FastPathApplication` resolvido do routing ao gate e ao executor, exigindo Bontemps (`ActionStep`/`StepGateContext`/coordenador) e Vauban (`SafetyStepGateInput`/`TargetContext`), fora do escopo de escrita do Vatel. Nomes localizados como `Senhas`/`com.apple.passwords` também precisam ser classificados pelo destino resolvido. A composição em `AppShell` deve ligar o mesmo catálogo ao FastPath e ao executor.
- A ligação efetiva na composição do app depende do dono de `AppShell`, que este brief proíbe editar.
- O vocabulário de reconhecimento de fala não foi ligado; só existe a função de nomes.
- Apps fora das pastas padrão dependem de registro no índice do Spotlight como `com.apple.application-bundle`.
- Não foram alterados TCC, perfis, SIP ou permissões do macOS.
