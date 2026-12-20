# Desportes · 3 temas da pílula Dobra e tempo mínimo de ação

## Resumo das entregas

1. **Configuração portátil do tema (`Sources/VersaillesRuntime/Configuration/PillThemeSettings.swift`).**
   - `PillTheme` (`liquidGlass`, `dark`, `light`) com `RawRepresentable`, `CaseIterable`, `Codable`, `Hashable` e `Sendable`, além de rótulos e descrições em português (`titlePtBR`, `summaryPtBR`).
   - `PillThemeSettings` persiste a escolha em `UserDefaults` na chave `"Versailles.pillTheme"`, seguindo o mesmo padrão de `VoiceInputSettings`.
   - **Padrão:** `.liquidGlass`, conforme decisão do dono do produto. Valores ausentes, desconhecidos ou de tipo inválido caem de volta para `.liquidGlass`.
   - Testes portáteis em `Tests/VersaillesRuntimeTests/Configuration/PillThemeSettingsTests.swift` (6 testes, 100% verdes).

2. **Paleta, superfícies e contraste WCAG AA (`Sources/VersaillesMac/Overlay/DobraTheme.swift`, `DobraPill.swift`, `DobraArtwork.swift`).**
   - **Liquid Glass (padrão):** reutiliza `Color.clear.glassEffect(.regular, in: shape)` no macOS 26+ (mesma API do onboarding em `MareGlass.swift`), com fallback `.regularMaterial` no macOS 14–15 e brilho sutil de borda. Mantivemos `.clipShape(Capsule())` na largura animada da pílula e evitamos `.glassEffectID` durante o morph em `TimelineView` porque, nas capturas reais no macOS 27.3, o cache de forma do contêiner deixava rastro retangular durante o recolhimento.
   - **Escuro:** preserva o visual azul-escuro de referência (`~/versailles-briefs/ref-pilula-escura.png`), mantendo o gradiente `#142449 → #060b1c → #141335`, o reflexo radial `#639eff` e a borda sutil.
   - **Claro:** cor clara suave em porcelana fria (`#f4f7fb → #ebeff6 → #e3e9f3`) com transparência discreta (`0,84–0,88` sobre `.thinMaterial`/`.regularMaterial`), sem cores gritantes, com tintas escuras de alto contraste (`#101b30`, `#15468c`, `#b51532`).
   - Todos os estados da pílula (**Pronto**, **Ouvindo** com medidor de 7 barras, **Pensando**, **Agindo**, **Confirmação**, **Interrompido** e **Erro** com **Tentar de novo** e **Fechar**) e a gota animada (`GlassDrop`) seguem a paleta ativa.
   - **Acessibilidade:**
     - Com **Reduzir Transparência** ligado (`accessibilityReduceTransparency`), Liquid Glass e Claro passam para versões completamente sólidas (adaptando-se ao esquema claro/escuro do sistema no Liquid Glass).
     - Com **Aumentar Contraste** ligado (`colorSchemeContrast == .increased`), a borda da pílula sobe para `2 pt` com maior opacidade e os botões/campos recebem contornos reforçados (`1,5 pt`).
   - **Contraste verificado:**
     - Testes automatizados (`Tests/VersaillesMacTests/Overlay/DobraThemeTests.swift`) comprovam contraste ≥ 4,5:1 para todos os textos e botões e ≥ 3,0:1 para ícones nos 3 temas, nos dois esquemas (`light`/`dark`) e com Reduzir Transparência ligado/desligado.
     - Medição direta nos pixels capturados no macOS 27.3 (estado de erro):
       - Liquid Glass: `14,57:1` (fundo claro) e `8,73:1` (fundo escuro).
       - Escuro: `14,91:1` (fundo claro) e `17,25:1` (fundo escuro).
       - Claro: `12,55:1` (fundo claro) e `10,65:1` (fundo escuro).

3. **Escolha nos Ajustes e troca imediata (`Sources/VersaillesMac/Overlay/PillThemePicker.swift`, `Sources/VersaillesMac/AppShell/ShellView.swift`).**
   - Nova aba **Aparência** na tela de Ajustes (`!onboarding`), exibindo cartões selecionáveis com pré-visualização ao vivo de cada um dos 3 temas (respeitando `Color.setupAccent` do Azougue).
   - Tanto os Ajustes quanto `DobraPill`, `DobraButtons` e `InvocationPanel` observam `@AppStorage(PillThemeSettings.themeKey)`, portanto a troca de tema é imediata, sem reiniciar o app e sem tocar em `ShellModel.swift`.

4. **Painel de atalho (`Sources/VersaillesMac/Overlay/InvocationPanel.swift`).**
   - Como `InvocationPanel` já reutiliza `DobraSurface` (no editor) e `DobraPill` (no `SubmittedPill`), o tema ativo, Reduzir Transparência e Aumentar Contraste agora se aplicam integralmente ao painel de atalho — incluindo texto, placeholder, campo de entrada, medidor de voz e botões de fechar/parar.

5. **Adendo · Tempo mínimo legível da ação na pílula (`Sources/VersaillesMac/Overlay/NotchOverlay.swift`, `DobraLayout.swift`).**
   - `DobraMotion.readableDelay` marca o instante exato em que o texto da pílula alcança opacidade total (`0,62 s` abrindo com gota, `0,16 s` já aberta ou com Reduzir Movimento).
   - Quando uma ação exibe texto (`state == .acting` com `detail` não vazio), `NotchOverlay` define um prazo mínimo de permanência legível de `2,5 s` a partir de `readableDelay` (`actionMinimumReadableDuration = .milliseconds(2500)`).
   - Se a ação terminar rápido e a sessão enviar `.idle` seguido de `hide()`, a pílula mantém o texto da ação visível até cumprir os `2,5 s` e só então recolhe com a mesma animação de gota de hoje (ou fade-out por opacidade, sem gota, quando **Reduzir Movimento** está ativo).
   - Se chegar outra ação antes do recolhimento, o texto é trocado no lugar sem recolher e a janela de `2,5 s` reinicia.
   - Estados urgentes (`.error`, `.interrupted`, `.listening`, `.thinking`, `requestConfirmation`) ou clique em **Parar** encerram a espera imediatamente.

## Documentação oficial do Swift consultada

- [Concurrency — The Swift Programming Language](https://docs.swift.org/swift-book/documentation/the-swift-programming-language/concurrency/): guiou o isolamento de estado no `@MainActor` em `NotchOverlay` (cancelamento cooperativo de `actionHoldTask` com `ContinuousClock`) e conformidade `Sendable` de `PillTheme`, `PillThemeSettings` e `DobraPalette`.
- [Enumerations — The Swift Programming Language](https://docs.swift.org/swift-book/documentation/the-swift-programming-language/enumerations/): guiou o uso de valores brutos `String` + `CaseIterable` em `PillTheme` com fallback explícito em `PillThemeSettings.resolve(storedRawValue:)`.

## Provas visuais (fora do repositório)

Todas as capturas foram feitas em janela real no macOS 27.3 (Aqua via `VersaillesTestHost` com `SCScreenshotManager`) e salvas em `~/versailles-data/desportes/`:

- `prancha-temas.png` — prancha única comparando os 3 temas × fundo claro e fundo escuro × estados Pronto, Ouvindo e Erro (com "Tentar de novo" e fechar).
- `sequencia-tempo-acao.png` — sequência de quadros provando a permanência legível ≥ 2,5 s após uma ação concluída em 50 ms, tanto com animação normal de gota quanto com Reduzir Movimento.
- `prancha-acessibilidade-estados.png` — estados Pensando, Agindo, Confirmação, Reduzir Transparência, Aumentar Contraste e `InvocationPanel` nos 3 temas.
- `ajustes-aparencia.png` — aba **Aparência** nos Ajustes com pré-visualizações ao vivo.
- Mais as capturas individuais `pill-*.png`, `extra-*.png`, `a11y-*.png`, `invocacao-*.png`, `cross-*.png` e `seq-*.png`.

## Validação no iMac (Xcode 27.1, Swift 6.4, macOS 27.3)

Mesclado sobre a cópia atualizada de `~/Developer/Versailles/` (preservando as mudanças recentes do Azougue em `ShellView.swift`, `DobraArtwork.swift` e `DobraLayout.swift`, além de `Mollier` em `DobraPill.swift` e `NotchOverlay.swift`).

- `sh scripts/check-portable.sh`: **passou** (`portable targets have no forbidden imports or unallowlisted traps`).
- `swift build --build-tests --scratch-path ~/.versailles-build/desportes --jobs 2 -Xswiftc -warnings-as-errors`: **passou sem avisos**.
- `swift test --filter PillThemeSettings`: **6/6 testes verdes**.
- Aqua via `versailles-testhost` (`--filter 'Dobra|InvocationPanel'`): **45/45 testes verdes** em 7 suítes (incluindo os novos testes de contraste WCAG AA, bordas de Aumentar Contraste, troca ao vivo via `UserDefaults`, retenção de 2,5 s com e sem Reduzir Movimento, troca de ação sem recolher e interrupção imediata por estado urgente).
- Nota sobre `AppShell`: ao rodar `--filter AppShell` após trazer a atualização do Azougue de 12h05, 128 de 129 testes passaram; apenas `foldingArrowKeepsEveryEdgeTransparentForEntireFlight` falhou devido à mudança externa do Azougue em `OnboardingMotion.swift` (fora do escopo do Desportes e não tocado nesta entrega).
