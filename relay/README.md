# Relatos de falha

Um servidor pequeno que recebe o "Relatar falha" do app e abre uma issue pública neste
repositório. É um arquivo só (`server.mjs`), sem pacotes e sem banco de dados.

Para colocar no ar: [PUBLICAR.md](PUBLICAR.md). Para testar: `node --test` nesta pasta
(Node 24.2 ou mais novo; o GitHub dos testes é de mentira).

## O que ele faz

1. Aceita só `POST` com JSON de até 256 KB, no formato exato do relatório do app.
2. Mascara de novo e-mails, chaves, CPF, cartões, telefones e caminhos `/Users/nome`.
3. Confere os limites: 5 relatos por pessoa e 50 no total, por dia (UTC).
4. Cria a issue com o relatório dentro de um bloco de código e responde
   `{"reference": "issue-62", "issueURL": "https://github.com/..."}`.

Se o registro de erros não couber em uma issue, ficam as linhas mais recentes.

| Resposta | Motivo |
| --- | --- |
| 400 | formato errado |
| 405 | não é `POST` |
| 413 | passa de 256 KB |
| 415 | não é JSON |
| 429 | limite do dia |
| 502 | o GitHub recusou, demorou mais de 8 s ou falta a chave |

## Configuração (variáveis de ambiente)

| Nome | Padrão | Para que serve |
| --- | --- | --- |
| `GITHUB_TOKEN` | — | Segredo. Chave que só mexe em **Issues** deste repositório. Nunca no repositório. |
| `MAX_PER_PERSON` | 5 | Relatos por pessoa, por dia |
| `MAX_PER_DAY` | 50 | Relatos no total, por dia |
| `ADDRESS_HEADER` | vazio | Cabeçalho em que a hospedagem informa o endereço de quem envia |
| `CHECK_ADDRESS` | vazio | Com `1`, abrir o endereço no navegador mostra o seu próprio IP. Só para o teste da publicação. |

## O que é bom saber

- **Uma instância só.** A contagem fica na memória. Com duas instâncias, cada uma contaria
  sozinha. Reiniciar ou publicar de novo zera a contagem do dia.
- **Endereço de quem envia.** Ele só é usado embaralhado, com um sal sorteado a cada dia, e
  some da memória no primeiro relato do dia seguinte. Sem `ADDRESS_HEADER`, vale o endereço
  da conexão; atrás de um proxy, isso faz todo mundo contar como uma pessoa só.
- **Só use um cabeçalho que a hospedagem escreva por cima.** Se a pessoa puder inventar o
  valor, ela escapa do limite por pessoa (o total do dia continua valendo).
- **Registros.** O servidor só escreve o tipo do erro quando o GitHub falha, por exemplo
  `relay: status 401`. Nunca o relato, o endereço ou a chave. A hospedagem vê os dados de
  rede, como qualquer hospedagem.
