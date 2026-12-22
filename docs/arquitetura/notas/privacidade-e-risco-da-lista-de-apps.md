# Lista de apps instalados: privacidade e risco

- **A lista completa não sai do Mac.** `OnDeviceSpeechVocabulary` não é `Codable`, redige a própria descrição e só entrega os nomes ao reconhecimento no aparelho. O prompt do planejador leva apenas o app escolhido.
- **Risco por bundle ID.** O `RiskClassifier` trata gerenciadores de senha e o instalador como risco alto pelo identificador, que vale mais que o nome exibido (localizado ou enganoso). Identificador desconhecido cai nas heurísticas de nome, sem rebaixar o risco.
- **Ambiguidade não resolve sozinha.** Empate exato de nome (inclusive só por acento ou caixa) não escolhe nenhum app.
- **`NSMetadataQuery`** é criado, configurado e iniciado dentro de uma fila serial própria, fora de locks.
