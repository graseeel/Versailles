# Puget — interrupção por mouse e teclado

Issue #59: movimentar ou clicar o mouse não interrompe mais enquanto o Versailles está ouvindo, pensando ou aguardando confirmação. Mouse e teclado reais interrompem somente no estado `acting`; o duplo Escape e a fala continuam interrompendo como antes.

A alteração fica em `SessionCoordinator.handleUserInputEvent`: entradas que não são Escape só chegam ao `ExecutionInterruptDetector` durante a execução. O detector e suas opções não mudaram. Eventos sintéticos continuam filtrados antes desse ponto por `CGUserInputClassifier`, inclusive pela marca `agentTag` em `eventSourceUserData`.

Cobertura adicionada em `SessionCoordinatorTests` para mouse/teclado durante a escuta, mouse durante o pensamento e clique durante a ação. Os testes existentes de duplo Escape, voz e eventos marcados foram mantidos e executados.

Validação na cópia isolada, já com a versão mais recente do coordenador entregue pelo Mollier:
- `swift test --scratch-path ~/.versailles-build/puget --filter VersaillesRuntimeTests`: 635 testes aprovados.
- Teste `classifierFiltersAgentTaggedEventsAndAutoRepeatEscape`: aprovado.
- `scripts/check-portable.sh`: aprovado.

Não houve necessidade de alterar `ExecutionInterruptDetector.swift`, de usar APIs novas de concorrência, de fazer chamadas pagas ou de solicitar permissões do macOS.
