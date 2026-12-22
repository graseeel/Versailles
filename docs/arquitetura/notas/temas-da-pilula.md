# Temas da pílula

A pílula e o painel do atalho têm três temas: Liquid Glass (padrão), Escuro e Claro. A escolha fica em `UserDefaults` (`Versailles.pillTheme`, ver `PillThemeSettings`); as vistas observam a chave, então a troca é imediata.

- No macOS 26+ o Liquid Glass usa `glassEffect`; antes disso, material regular.
- Evitamos `.glassEffectID` na animação de largura: no macOS 27.3, o cache de forma do contêiner deixava um rastro retangular no recolhimento.
- Reduzir Transparência troca Liquid Glass e Claro por superfícies sólidas; Aumentar Contraste reforça as bordas.
- `DobraThemeTests` exige contraste de pelo menos 4,5:1 para textos e botões e 3:1 para ícones, nos três temas, em claro e escuro. Medido em pixels no estado de erro (macOS 27.3): de 8,7:1 a 17,3:1.
