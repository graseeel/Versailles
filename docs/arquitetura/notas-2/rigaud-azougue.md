# Azougue no macOS

O SVG aprovado foi rasterizado com sips e empacotado com iconutil. A extração confirmou dez imagens de 16 a 1024 px. Em 16 px as gotas continuam distinguíveis. O script package-app.sh já copia AppIcon.icns e declara CFBundleIconFile. No menu a gota menor dá lugar ao indicador de atividade.

AzougueCursor usa pontos globais do AX. Mantenha uma instância e chame show(at:), move(to:milliseconds:) e, após a chegada, click() ou typing(). Termine com hide(). Os métodos retornam imediatamente. Uma nova animação interrompe a anterior. Repita show após reconfigurar monitores. Reduzir Movimento elimina o trajeto de 200 ms e mantém o anel estático por 160 ms.

Usei @MainActor para serializar alterações do AppKit conforme [Concorrência no Swift](https://docs.swift.org/swift-book/documentation/the-swift-programming-language/concurrency/). O SVG embutido dispensa recursos adicionais no pacote. Resources/Cursor contém as exportações.

A prova em ~/versailles-data/rigaud/cursor/main.swift gera 72 quadros a 60 fps em fundo sintético claro e escuro com o desenho do componente. Depois executa o painel em três pontos com pulsos e exibe a digitação. Não injeta eventos. Para repetir na raiz do projeto execute

    D="$HOME/versailles-data/rigaud/cursor"
    swiftc -swift-version 6 Sources/VersaillesMac/Overlay/AzougueCursor.swift "$D/main.swift" -o "$HOME/.versailles-build/rigaud/demo"
    "$HOME/.versailles-build/rigaud/demo" "$D"

A prova passou. Faltam testes físicos entre monitores e com Reduzir Movimento ativo. O build completo requer Xcode com SwiftUIMacros, ausente nas CLT em ChatGPTSignIn.swift. A pesquisa uso-do-computador.md ainda estava indisponível. O executor permanece separado conforme o briefing.
