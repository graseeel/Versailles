# Le Brun — painel do atalho único (#9)

O Lully pode montar `InvocationPanel(model:)` na janela que aceita teclado. Na prova usei um host de 510 × 290 pt, com `sizingOptions = []` e topo na âncora da Dobra. O vidro ocupa até 420 pt de largura. O campo cresce até cinco linhas e depois rola. A janela precisa continuar com espaço ao reabrir após `hidden`.

A mesma instância do campo atende espera, fala e digitação. O modelo recebe o texto, Enter e Esc. A sessão decide quando descartar áudio e encerrar por inatividade. Ao enviar, a Dobra encolhe para “Pensando” com Parar. Com movimento reduzido, a entrada usa dissolução e o medidor fica fixo. O VoiceOver recebe o estado sem anunciar amostras de áudio.

Mantive a view e o modelo no ator principal conforme [Concorrência em Swift](https://docs.swift.org/swift-book/documentation/the-swift-programming-language/concurrency/).

Prova em `~/versailles-data/lebrun/painel/` com oito PNGs da view em janela de teste, modelo real e fases controladas. Enter e Esc foram testados por eventos locais, inclusive Esc durante o envio. A integração do atalho, a execução de ações e a escuta com VoiceOver ficam para validação no app.
