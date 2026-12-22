# Gate de segurança: decisões de implementação

A política está em [`../../seguranca/politica-safetygate.md`](../../seguranca/politica-safetygate.md) e os vetores em [`../../seguranca/vetores-de-teste.md`](../../seguranca/vetores-de-teste.md) (fixture `Tests/Fixtures/safety-vectors.json`). O `SafetyGate` é uma função pura e síncrona, sem rede, modelo ou I/O.

## Classificação

- **Shell:** sem a linha final reconstruída, o comando é desconhecido e de risco alto. O texto digitado ainda passa pelos bloqueios absolutos, e a incerteza não rebaixa uma sabotagem conhecida. Digitar em fragmentos e apertar Return não contorna a regra.
- **Contra evasão:** comandos e rótulos são normalizados (invisíveis, largura total, aspas, escapes, continuação de linha, confusáveis cirílicos e gregos, `${IFS}`, `${HOME}`, caminho do executável, wrappers como `sudo`, `env` e `xargs`). O classificador de shell não é um interpretador: o que escapa às famílias cobertas fica no piso de risco alto, com confirmação, nunca em liberação.
- **Campo seguro** é reconhecido também pelo papel `AXSecureTextField` e por rótulos de senha ou código, mesmo sem a marca de quem resolveu o alvo.
- **Rótulos** casam por fronteira de palavra ("apagar" não casa com "pagar").
- **Score de injeção `NaN`** conta como contaminado.
- **Fatos de hit-test** (ponto sobre campo seguro ou sobre a interface de confirmação do próprio app) valem para clique, rolagem e as duas pontas de um arraste.
- **Diálogo de segurança:** bundle exatamente `com.apple.securityagent`, qualquer que seja o nome exibido.
- **Colar** é reconhecido por Command+V (com outros modificadores), pelas ações `AXPaste` e pelo item de menu Colar/Paste.
- **Voz:** em risco alto, um "sim" genérico não aprova; em sessão contaminada, voz nunca aprova.
- **Logs e resumos** descrevem a ação e o alvo sem copiar texto digitado, valor, comando ou URL completa.

Riscos residuais aceitos: o gate não consulta o bit de execução de um `file://` sem extensão, e não detecta exfiltração fatiada em muitos pedaços pequenos.

## Cartão no clipboard (`ClipboardClassifier`)

O classificador junta os dígitos ignorando separadores e invisíveis e procura de 13 a 19 dígitos que passem no Luhn. Separadores podem ser misturados e o agrupamento pode ser irregular, porque são disfarces triviais. Há só duas exclusões, contra falsos positivos com IDs de pedido e rastreio:

1. dígitos colados a letra ou sublinhado (`PEDIDO4111…`);
2. fatia de uma sequência contínua maior de dígitos.

Não há filtro por prefixo de bandeira: ele perderia Elo e Hipercard. Na dúvida, pede confirmação. Ficam de fora, conscientemente, cartões de 12 dígitos e separadores como `/`, vírgula ou parênteses. O redator, que esconde dados, é mais conservador que o classificador.

Custo linear: 1 MB hostil levou de 1 a 4,5 s em build debug (Mac Apple Silicon de desenvolvimento).

## Desempenho do redator

Medido em build debug, num Mac Apple Silicon de desenvolvimento, depois de compilar as regex uma única vez e pular as categorias impossíveis com uma passada barata sobre os bytes (o resultado é idêntico ao anterior):

| Medição | Antes | Depois |
|---|---:|---:|
| `PlannerPromptBuilder`, 100 elementos | 51,4 ms | 8,4 ms |
| `PlannerPromptBuilder`, 500 elementos | 234,4 ms | 31,1 ms |
| `PlannerPromptBuilder`, 2.000 elementos | 924,5 ms | 117,1 ms |
| Redação de um snapshot, ×500 | 207,7 ms | 5,5 ms |

A meta de 25 ms para 500 elementos não foi atingida nessa rodada.
