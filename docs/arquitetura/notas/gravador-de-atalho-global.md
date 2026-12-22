# Gravador de atalho global

A pessoa clica no botão e pressiona o atalho; ele é aplicado na hora. Regras em `ShortcutRules` (`Sources/VersaillesMac/AppShell/ShortcutRecorder.swift`).

- Tecla comum exige Command, Option ou Control; F1 a F20 valem sozinhas. Só modificadoras, exigem pelo menos duas. O Fn só vale junto de outras modificadoras, sem tecla.
- Combinações do sistema (como ⌘Espaço, ⌘Tab e ⌘Q) são recusadas; só a combinação exata é reservada.
- Esc cancela; Delete sem modificador também. O atalho anterior continua valendo.

## Como funciona

- Usa `NSEvent.addLocalMonitorForEvents`, que só vê eventos do próprio app e não pede permissão. O monitor consome os eventos e ignora repetição de tecla.
- `keyCode` é o código virtual, independente de layout. A tabela é filtrada pelo mesmo parser que registra o atalho, então uma tecla gravável não é recusada depois.
- O atalho atual é suspenso durante a gravação e retomado em qualquer saída (aceitar, cancelar, fechar a janela, perder o foco, `deinit`).
- O novo é registrado antes de soltar o antigo, então um conflito nunca deixa a pessoa sem atalho.
- A validação do valor salvo é estrutural (lista fechada de modificadores e teclas). Uma heurística de segredos ali recusava combinações longas válidas.
- O botão e os avisos são anunciados ao VoiceOver.
