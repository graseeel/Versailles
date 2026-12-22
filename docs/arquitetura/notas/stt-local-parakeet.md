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
- O TDT é em lote, sem parciais: `finishInput()` transcreve o enunciado inteiro e emite um final. Sem áudio, não emite nada.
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

## Recomendação de motor de voz

Nada vem pré-selecionado. A recomendação (`SpeechRecommendation`) é:

| Situação | Recomendado |
|---|---|
| Apple Silicon com Neural Engine e 16 GB ou mais | Parakeet |
| Demais Macs com macOS 26+ | Apple Speech |
| macOS anterior ao 26, Apple Silicon e 8 GB ou mais | Parakeet |
| Demais casos | Nuvem com chave própria |

O Parakeet só fica disponível em Apple Silicon com Neural Engine e pelo menos 7,5 GiB, e só pode ser escolhido com o modelo baixado e verificado.
