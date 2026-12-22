# Redirecionamentos HTTP e credenciais

`Sources/VersaillesProviders/Contracts/HTTP.swift`.

- `URLSessionTransport` **não segue redirecionamento para outra origem** (esquema, host e porta) nem de https para http. A recusa acontece antes de o segundo pedido existir, e o erro é de rede, sem segredos. A comparação vale contra o pedido original e contra o salto anterior.
- Na mesma origem, o pedido é seguido com os headers.
- Ao codificar um `HTTPRequest`, o usuário e a senha da URL são removidos; headers sensíveis saem como `<redacted>`. JSON antigo continua decodificando.
