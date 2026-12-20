# Lully — ligação do atalho único (issue #9)

**Data:** 20/12/2026

## Entrega

- `InvocationPanelModel` mantém o contrato público pedido para o Le Brun (`phase`, `mode`, `announcement`, `audioLevel`, `draft`, `submit`, `cancel`).
- `InvocationPanelController` possui uma `InvocationSession`, traduz `userSpeechStarted`/`endpointReached`, executa os efeitos e agenda `checkTimeout()` somente enquanto aberto. Digitar descarta transcrição e fecha o microfone; texto e voz seguem pelo mesmo `SessionCoordinator` e suas travas.
- O coordenador não assina voz no modo invocação (`start(monitorVoice: false)`): a ponte é o único consumidor, repassa parciais/eventos auxiliares e entrega a transcrição final uma única vez no endpoint.
- `InvocationPanelWindow` monta a view oficial `InvocationPanel(model:)`, de 510 × 290 pt na âncora da Dobra. A subclasse permite `canBecomeKey`; Esc e qualquer tecla chegam ao controlador, clique fora fecha e o foco volta ao app anterior.
- Atalho e “Digitar comando…” abrem o mesmo painel. Voz pulada abre texto sem microfone. O alerta antigo saiu.
- Um único `InstalledAppsCatalog` alimenta FastPath e executor. O bundle ID resolvido chega pelo coordenador a `StepGateContext`, `SafetyStepGateInput` e `RiskClassifier.classify`; o executor abre por identidade estrita.
- O harness de verificação digita no novo painel e mede sucesso pelo `TurnCompletion` antes do cleanup.

## Arquivos entregues

1. `Sources/VersaillesApp/AgentTestRunner.swift`
2. `Sources/VersaillesApp/AppComposition.swift`
3. `Sources/VersaillesApp/MenuController.swift`
4. `Sources/VersaillesCore/Safety/SafetyGate.swift`
5. `Sources/VersaillesMac/AppShell/InvocationPanelController.swift` (novo)
6. `Sources/VersaillesMac/AppShell/InvocationPanelModel.swift` (novo, entregue primeiro para o Le Brun)
7. `Sources/VersaillesMac/AppShell/InvocationPanelWindow.swift` (novo)
8. `Sources/VersaillesMac/AppShell/SessionAssembly.swift`
9. `Sources/VersaillesMac/AppShell/ShellModel.swift`
10. `Sources/VersaillesRuntime/Loop/LoopPorts.swift`
11. `Sources/VersaillesRuntime/Loop/SessionCoordinator.swift`
12. `Sources/VersaillesRuntime/Safety/SafetyStepGate.swift`
13. `Sources/VersaillesRuntime/Voice/VoicePipeline.swift`
14. `Tests/VersaillesMacTests/AppShell/InvocationPanelControllerTests.swift` (novo)
15. `Tests/VersaillesMacTests/AppShell/InvocationPanelWindowTests.swift` (novo)
16. `docs/arquitetura/notas-2/lully-invocacao.md` (novo)

Não alterei `RiskClassifier.swift`, `Runtime/Apps`, `lully.md` nem os arquivos visuais do Le Brun. Atualizações paralelas foram preservadas; os hunks compartilhados foram aplicados na versão atual da pasta.

## Testes e revisão

- TDD com fakes antes da implementação: “digitar vence”, voz depois de texto, Enter trimado, Esc durante envio, timeout, zero timer/microfone parado, reabertura limpa, erro de microfone e identidade até gate/executor.
- Integração real com `VoicePipeline` comprova uma única abertura por voz; a transcrição final não é duplicada no repasse ao coordenador.
- Teste Aqua comprova `isKeyWindow` e remoção dos monitores ao fechar.
- Build estrito final na pasta do projeto: `swift build --build-tests -Xswiftc -warnings-as-errors`, verde.
- Suíte inteira final na pasta do projeto: **625 Runtime, 346 Mac, 166 Providers, 23 Platform e 116 Core**, todos verdes. Nenhum aborto do leitor de acessibilidade.
- `scripts/check-portable.sh`: verde.
- Revisões independentes sucessivas corrigiram propagação do bundle ID, cleanup, rascunho antigo, erro silencioso, janela não-key, consumidores concorrentes, sucesso falso do harness e dupla entrega de voz. Revisão final: nenhum bloqueante.

## Prova real

`zsh scripts/package-app.sh && sh scripts/verify-app.sh imac2 "abre a Calculadora"`.

Relatório: `~/versailles-data/verify/20261220-054732-abre-a-calculadora/`.

Resultado: **succeeded**, `open "Calculator" → success`, estados `thinking → acting → idle`, **0 chamadas pagas**. A captura posterior mostra a Dobra “Em espera” após a ação; o painel fecha rápido demais para a captura final comprovar sozinha a entrada de texto. O relatório confirma a execução pelo caminho digitado.

## Referência oficial

- Swift, **Concurrency**: https://docs.swift.org/swift-book/documentation/the-swift-programming-language/concurrency/ — isolamento no `MainActor` da view/ponte e captura explícita dos streams isolados do actor.
- Swift, **Attributes**: https://docs.swift.org/swift-book/documentation/the-swift-programming-language/attributes/ — diagnósticos de concorrência estrita do Swift 6.

## Pendências e limites

- Não houve prova humana com microfone/VoiceOver real; a voz foi verificada por integração com eventos do pipeline.
- A captura `after.png` não congela o campo aberto antes do envio; uma captura intermediária manual pode complementar a prova visual quando necessário.
- O atalho de interrupção e timeout são cobertos por testes; restauração de foco ao app anterior está implementada, mas não foi validada manualmente entre vários apps/monitores.
