# Olhos do Versailles — permissões, AX e captura (19/12/2026)

Spike (`spikes/EyesSpike/`) executado num Mac mini M1 de 8 GB, macOS 27.2.1, Swift 6.4.2, a partir de um terminal remoto sobre SSH. É somente leitura: não clica, não digita, não mexe no TCC e não grava capturas.

Convenções: **[FATO]** = observado no spike; **[EXTERNO]** = documentado fora do projeto; **[INFERÊNCIA]** = conclusão ou recomendação.

## 1. Veredito

- **[FATO]** No contexto remoto (`launchctl managername` = `Background`), `AXIsProcessTrusted()` e `CGPreflightScreenCaptureAccess()` devolvem `false`, e `SCShareableContent.current` falha com `SCStreamErrorDomain` -3801.
- **[FATO]** Por isso **não há medição real** de árvore AX, hit-test, `SCScreenshotManager`, `SCStream`, CPU ou memória neste estudo. Só o baseline sintético da seção 3.

## 2. Quem o TCC responsabiliza numa sessão SSH

- **[FATO]** O processo responsável não é o binário que pede a permissão, e sim o wrapper da sessão: `/usr/libexec/sshd-keygen-wrapper`. O log do `tccd` mostra o spike como `accessing` e o wrapper como `responsible`/`subject`, mesmo com o processo pai já desligado do `sshd` por `nohup`.
- **[FATO]** O macOS não abre um prompt para esse binário: `Platform binary prompting is 'Deny'`; para captura de tela, `does not allow prompting; returning denied`.
- **[EXTERNO]** O mesmo comportamento está descrito em [`zzjcool/krd#219`](https://github.com/zzjcool/krd/issues/219), no [`DEPLOY.md` do krd](https://github.com/zzjcool/krd/blob/main/docs/DEPLOY.md) e em [“Taking Mac App Screenshots In A VM”](https://deallocatedobjects.com/posts/taking-mac-app-screenshots-in-a-vm).

Para repetir a evidência:

```bash
log show --last 20m --info --debug \
  --predicate 'subsystem == "com.apple.TCC"' \
  | grep -E 'eyes-spike|sshd-keygen-wrapper|AUTHREQ_(ATTRIBUTION|SUBJECT|RESULT)'
```

### Opções de permissão

| Opção | A favor | Contra |
|---|---|---|
| Liberar o `sshd-keygen-wrapper` | destrava o terminal remoto sem mudar código | muito ampla: **qualquer comando** por SSH daquele usuário passa a ler AX e ver a tela |
| Rodar num terminal gráfico e liberar esse app | o consentimento segue o app | todo CLI filho do terminal herda |
| **App `.app` assinado, na sessão Aqua** | concessão estreita, identidade estável entre recompilações | exige empacotamento e assinatura |

**Recomendação:** o app assinado no produto; para testes, o [`VersaillesTestHost`](../arquitetura/testhost.md). Editar `TCC.db`, usar `tccutil reset` ou mexer no SIP está proibido.

## 3. Baseline sintético em memória (não é captura de tela)

Imagem determinística de 2880×1800 gerada em memória (gradiente, grade, retângulos e detalhe de alta frequência), JPEG com qualidade 0,8. 15 iterações para JPEG e 30 para o diff.

| Pipeline | Saída | p50 resize | p95 resize | p50 encode | p95 encode | p50 resize+encode | p95 resize+encode | bytes (mediana) |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| `maxDimension=1280` | 1280×800 | 0,451 ms | 0,546 ms | 3,505 ms | 4,666 ms | **4,099 ms** | **4,778 ms** | 241.549 B |
| `maxDimension=1568` | 1568×980 | 0,643 ms | 0,686 ms | 5,123 ms | 5,260 ms | **6,048 ms** | **6,133 ms** | 372.446 B |

| Diff reduzido | Entrada | Redução | p50 por quadro | p95 por quadro | sem mudança | com mudança |
|---|---:|---:|---:|---:|---:|---:|
| `CGImage` → cinza reduzido + comparação | 2880×1800 | 96×60, limiar 12/255 | **0,773 ms** | 0,817 ms | 0,000 | 0,010416 |
| `CVPixelBuffer` BGRA → amostragem direta + comparação | 1280×800 | 96×60, limiar 12/255 | **1,417 ms** | 1,442 ms | 0,000 | 0,010416 |

- **[FATO]** A mudança de teste era um marcador central de 10%×10% da imagem. Ela altera cerca de 1% das amostras da grade reduzida.
- **[FATO]** Passar de 1280 para 1568 custou ~47,5% a mais de tempo e ~54,2% a mais de bytes.
- **[INFERÊNCIA]** JPEG 1280 mais diff somam ~5,52 ms por quadro: ~1,1% de um núcleo a 2 fps e ~6,6% a 12 fps, sem o custo real de `SCStream`, compositor ou redação.
- **[INFERÊNCIA]** Os bytes do JPEG sintético não preveem o custo de rede ou de tokens de uma tela real.

## 4. Implicações para o produto

1. O `PermissionsProvider` precisa explicar qual é o processo responsável e abrir o painel certo.
2. Começar com `maxDimension=1280` e JPEG q0.8; 1568 só se a qualidade de decisão melhorar de forma mensurável.
3. Manter o portão de mudança no produtor: não gastar CPU em quadro parado nem mandar quadro repetido ao modelo.
4. Podar a árvore AX para até 50 elementos interativos ([`latencia-jev.md`](latencia-jev.md) §2).
5. Calibrar `changeThreshold` com telas reais: mudanças pequenas e nítidas geram razões baixas na grade reduzida.
6. Registrar o `SCFrameStatus` de cada quadro.

## 5. Como reproduzir

```bash
swift run --package-path spikes/EyesSpike eyes-spike probe      # só permissões e contexto
swift run --package-path spikes/EyesSpike eyes-spike ax         # AX, se permitido
swift run --package-path spikes/EyesSpike eyes-spike capture    # captura real, se permitida
swift run --package-path spikes/EyesSpike eyes-spike synthetic  # baseline sintético, sem TCC
swift run --package-path spikes/EyesSpike eyes-spike all --jpeg-quality 0.8 --stream-duration 4
```

`--no-write` evita gravar o JSON de resultado.
