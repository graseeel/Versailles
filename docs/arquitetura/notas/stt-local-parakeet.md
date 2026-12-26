# Transcrição local com Parakeet

Código em `Sources/VersaillesMac/Speech/Parakeet/`. Nada é baixado na inicialização, na consulta de estado ou na criação de sessão: só `download()` usa a rede, após ação explícita da pessoa.

## Uso

```swift
let manager = ParakeetModelManager()
let estado = await manager.state      // .notDownloaded | .downloading | .ready | .error
try await manager.download()          // começa ou retoma; emite progresso
await manager.cancelDownload()        // conserva os bytes para retomar
try await manager.remove()
let provider = ParakeetSpeechToTextProvider(modelManager: manager)  // id "parakeet-local"
try await provider.warmUp()           // carrega os modelos; cancelável
```

- O modelo fica em `~/Library/Application Support/Versailles/Models/parakeet-ultra-coreml/`.
- O download usa `Range` e `.partial`; arquivo com SHA-256 errado é recusado. Caminhos do manifesto com `..`, absolutos ou com link simbólico são rejeitados antes de qualquer escrita.
- `state` calcula o SHA uma vez por processo e depois só compara tamanho, mtime e inode. Uma alteração que preserve os três não é vista até a verificação completa seguinte.
- O TDT é em lote: os parciais, até 30 s de fala, são novas leituras do que já foi dito, e `finishInput()` emite um final que cobre o enunciado inteiro. Sem áudio, não emite nada.
- O modelo lê em janelas de 14,9 s. A janela que já tem áudio depois dela não muda mais, então o que saiu dela fica guardado (`ParakeetProgress`) e ninguém a lê de novo. Depois dos 30 s, cada janela que termina é lida em segundo plano, uma por vez, sem publicar nada, até 10 min de fala ou duas falhas. Ao soltar a tecla, falta só o que ainda não foi lido.
- O que ficou guardado só é usado se for deste áudio, desta carga do modelo e com as mesmas palavras da pessoa. Na dúvida, joga tudo fora e lê o áudio inteiro: o pior que acontece é demorar, nunca sair outra palavra.
- Cada janela tem 10 s para ser lida (leva menos de 0,5 s até nos núcleos lentos de um M1). Uma chamada do Core ML já ficou parada sem voltar nunca, e cancelar não adianta: passado o limite, ela é abandonada junto com aquela carga do modelo, outra carga lê o áudio inteiro uma vez e, se parar de novo, o final falha e a pessoa é avisada. A carga abandonada só sai da memória se a chamada voltar. A espera pela carga do modelo não tem esse limite.
- Janela em silêncio só é lida antes do fim se vier voz depois dela: um microfone esquecido aberto não segura o modelo na memória. Se a fala acabar em silêncio, o final lê esse trecho.
- Os modelos carregam sob demanda e são descarregados após 60 s ociosos. A preferência é CPU e Neural Engine, com alternativa para todas as unidades se a carga falhar.
- Cancelar durante a carga devolve o controle na hora; o `MLModel.load` em andamento termina em segundo plano e a chamada seguinte o reaproveita, sem carga dupla.

## Modelo e licença

`FluidInference/parakeet-ultra-coreml`, revisão fixa `5656a47892b4a1f6fa2d4234d1f08abc4900a23a`, derivado de `moondream/parakeet-ultra` e `nvidia/parakeet-tdt-0.6b-v3`. Licença CC-BY-4.0; são 632.163.378 bytes. Partes do pipeline adaptam o FluidAudio (Apache-2.0). Atribuições no `NOTICE`.

## Medição em pt-BR (Mac Apple Silicon M1, 8 GB)

Amostra pequena e sintética (nove frases curtas e um áudio de 15 s, vozes do `say`): serve para regressão e comparação nos mesmos arquivos, não como estimativa de erro em uso real. WER em palavras, sem caixa nem pontuação; "números" iguala números por extenso e em dígitos.

| Conjunto | Parakeet Ultra: bruto / números | Apple Speech: bruto / números |
|---|---|---|
| Média das 9 frases curtas | 19,0% / 9,3% | 30,2% / 32,2% |
| Áudio de 15 s | 3,0% / 3,0% | 9,1% / 9,1% |

Com o modelo quente, o final saiu entre 0,08 e 0,55 s nas frases curtas.

| Memória, processo só com Parakeet | Primeiro final | Pico de footprint | RSS máximo |
|---|---:|---:|---:|
| Carga fria | ~19 a 20 s | ~705 MB | 747 a 852 MB |
| Carga quente | 0,3 a 0,4 s | ~675 MB | ~745 MB |

Com o Apple Speech no mesmo processo o footprint chegou a 1,31 GB. Em 8 GB, planeje com até cerca de 1,3 GB. Descarregar após o ócio reduz o footprint em ~290 MB, mas o RSS cai pouco.

## Palavras da pessoa

O modelo não recebe lista de palavras. `ParakeetWordFixer` pergunta depois: onde o modelo ficou em dúvida e o que ele escreveu soa como uma palavra da lista (`PersonalWords`), ele calcula a chance de o modelo ter escrito essa palavra no mesmo trecho de áudio, já codificado. Só troca quando essa chance é próxima da do texto original. Duas palavras da lista empatadas: nenhuma entra.

Medição com `bench/WordsBench`, lista de 50 palavras, vozes sintéticas, M1 de 8 GB:

| Gravações | Palavras certas, sem → com | Palavra que ninguém disse |
|---|---|---|
| 1.152, usadas para escolher os limites | 491 → 631 de 864 | 0 |
| 768, com outras 24 palavras | 402 → 544 de 768 | 0 |
| 1.095 pedidos comuns, quase todos sem palavra da lista | 91 → 102 de 111 | 1 ("Versalhes", a cidade, virou "Versailles") |

Outros caminhos, nas gravações da primeira linha:

| Caminho | Certas | Inventadas |
|---|---|---|
| Só semelhança do texto, 0,7 / 0,8 / 0,9 | 675 / 608 / 549 de 864 | 52 / 17 / 7 |
| Pontos durante a leitura, 1 / 2 / 3 (metade das gravações) | 259 → 273 / 290 / 298 de 432 | 0, mas mudou 9 / 25 / 39 frases sem palavra da lista |

- **Limite mais apertado:** para "Versalhes" não virar "Versailles", os acertos da primeira linha cairiam de 631 para 533. As duas palavras soam igual.
- **Custo com 50 palavras:** média de 2 ms por leitura e 15 ms na pior, com carga 5 no Mac. Com carga de 7 a 15, média de 3 a 6 ms, até 25% das leituras acima de 10 ms e pior de 74 ms. O número de perguntas ao modelo tem teto (`mostCalls`).
- **Primeira leitura com a lista:** prepara as palavras uma vez.
- **Memória:** cerca de 1,5 MB a mais.
- **Lista vazia:** nada disso roda, e os textos saem iguais aos de antes.

## Recomendação de motor de voz

Nada vem pré-selecionado. A recomendação (`SpeechRecommendation`) é:

| Situação | Recomendado |
|---|---|
| Apple Silicon com Neural Engine e 16 GB ou mais | Parakeet |
| Demais Macs com macOS 26+ | Apple Speech |
| macOS anterior ao 26, Apple Silicon e 8 GB ou mais | Parakeet |
| Demais casos | Nuvem com chave própria |

O Parakeet só fica disponível em Apple Silicon com Neural Engine e pelo menos 7,5 GiB, e só pode ser escolhido com o modelo baixado e verificado.
