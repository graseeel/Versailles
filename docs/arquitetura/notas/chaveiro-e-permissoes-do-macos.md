# Chaveiro, permissões e hardware no macOS

## Chaveiro (`KeychainSecretStore`)

Há dois backends, escolhidos pela assinatura do processo:

- **Data protection:** app assinado com o entitlement `keychain-access-groups` (distribuição com Developer ID).
- **Chaveiro de login:** builds sem o entitlement (assinatura local, desenvolvimento e testes).

No modo automático a escolha segue os entitlements, antes de qualquer chamada. Sondar com uma leitura não serve: sem o entitlement ela responde "item não encontrado", e toda chave salva parecia ausente.

No chaveiro de login, um item fica preso ao `cdhash` do build que o criou. Por isso o app nunca abre diálogo do chaveiro, nunca atualiza um item que não consegue ler (grava uma cópia própria) e o `KeychainHandoff` leva as cópias para o build novo na instalação. Segredos nunca aparecem em logs nem em erros.

## Painéis de permissão no macOS 27

O link profundo não muda entre versões; o nome visível do painel muda.

| macOS | Painel para controlar outros apps |
|---|---|
| até 26 | Acessibilidade |
| 27.0 a 27.2 | Device Control and Data Access (Controle de Dispositivo e Acesso a Dados) |
| 27.3 | System & App Protection Override |

A âncora é `Privacy_Accessibility`. `Privacy_AccessibilityApps`, que aparece no 27.3, é a lista de apps assistivos com entitlement da Apple e não é usada. As demais são `Privacy_ScreenCapture`, `Privacy_Microphone`, `Privacy_SpeechRecognition` e `Privacy_ListenEvent`. O app só abre o painel: nunca clica nem aprova nada.

## Detalhes das APIs

- As checagens de Acessibilidade, Gravação de Tela e Monitoramento de Entrada são booleanas: não distinguem "nunca perguntado" de "negado".
- Antes de pedir microfone ou reconhecimento de fala, o app confere se a descrição de uso existe no bundle; sem ela o framework derruba o processo.
- `kAXTrustedCheckOptionPrompt` é um global C que o Swift 6 estrito recusa; usa-se o literal `"AXTrustedCheckOptionPrompt"`.
- Testes que dependem de permissões precisam rodar na sessão gráfica (ver [`../testhost.md`](../testhost.md)). Por SSH o resultado é falso negativo.

## Hardware

Chip, arquitetura, RAM e núcleos vêm de `sysctl`. Quando `hw.optional.neural_engine` não existe (caso de um M1 no macOS 27.3), assume-se Neural Engine em todo `arm64`. É uma heurística.
