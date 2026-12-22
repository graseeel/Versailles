# Composição do app no macOS

O executável fica na barra de menus. `Sources/VersaillesApp/AppComposition.swift` instancia adaptadores, provedores, janelas, atalho e HUD; `Sources/VersaillesMac/AppShell/SessionAssembly.swift` monta cada sessão a partir de portas reais ou de teste.

## Decisões

- **Uma sessão, um gate.** Cada `makeSession` cria um `SafetyStepGate` com o próprio rastreador de texto de terceiros. O diário pertence à composição e atravessa sessões.
- **Sem monitor de entrada, sem turno.** Se o monitor real não iniciar, o turno é recusado: sem ele não há como interromper.
- **Fatos para o gate só endurecem.** `SessionGateEnrichment` lê a área de transferência apenas num gesto de colar (⌘V, `AXPaste`, menu Colar/Paste), classifica em memória (`ClipboardClassifier` e marcadores de shell) e não guarda o conteúdo. O que a composição não sabe fica `nil`.
- **Filtragem na saída.** O snapshot enviado a provedores descarta a UI própria e, em campos seguros ou ocultos, `value`, `placeholder` e `help`, mesmo com observador injetado. Isso não mascara pixels de outros apps.
- **Sem troca automática para a nuvem.** A transcrição em nuvem é uma escolha separada e exige provedor de voz com chave.
- **Demonstração do onboarding** (abrir a Calculadora) só conta como feita com uma ação bem-sucedida no diário; um planejador que só devolve `done` conta como nada feito. Ela pode ser pulada.
- **Atalho** (padrão ⌥Espaço) via `RegisterEventHotKey`, sem Monitoramento de Entrada; o novo é registrado antes de soltar o anterior. Para atalhos só com modificadoras, ver [`atalho-so-com-modificadoras.md`](atalho-so-com-modificadoras.md).
- **Chaves** vão para o Keychain; o campo seguro é descartado ao fechar a janela. "Testar conexão" só faz chamada paga no botão que avisa o custo.
- **Listar modelos** usa `.popover(item:)`: com um estado para os dados e outro para abrir, o popover media só as margens (32 pt). Só reutiliza a chave salva se o endereço não mudou.

## Permissões

O ciclo interrompível precisa de Acessibilidade, Gravação de Tela e Monitoramento de Entrada; a voz, de Microfone e, com Apple Speech, Reconhecimento de Fala. Os nomes dos painéis por versão do macOS estão em [`onboarding.md`](../onboarding.md). O app nunca aprova um pedido sozinho.

## Animação de abertura e empacotamento

`scripts/package-app.sh` compila `AppShell/Shaders/Mare.metal` e inclui a `Mare.metallib` antes de assinar. Sem as ferramentas (`xcodebuild -downloadComponent MetalToolchain`), avisa e segue: o app usa o material nativo, sem a refração extra. Reduzir Movimento troca a animação por uma transição de opacidade. `VERSAILLES_REPLAY_ONBOARDING=1` revê a abertura sem perder o progresso.
