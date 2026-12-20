# Mollier · Erros na Dobra (#60)

A Dobra anuncia o erro ao VoiceOver, mantém Reduzir Movimento e exibe até duas linhas por seis segundos. Fechar dispensa o aviso sem acionar Parar. Um novo estado ativo ou uma confirmação cancela a expiração anterior. A sequência de limpeza da sessão (idle e hide) preserva o aviso.

Foi necessário alterar SessionCoordinator. Ele enviava rótulos técnicos em inglês ao overlay e encaminhava algumas falhas só à fala. Agora usa mensagens em português sem interpolar dados do provedor e mostra também as falhas de ação, limites e confirmação expirada no modo silencioso. ShellModel e InvocationPanel não precisaram mudar.

A [documentação de concorrência do Swift](https://docs.swift.org/swift-book/documentation/the-swift-programming-language/concurrency/) orientou o cancelamento cooperativo da tarefa de expiração no ator principal.

Testes de regressão reproduziram a perda do aviso e o detalhe incorreto antes da correção. Runtime passou com 628 testes e scripts/check-portable.sh passou. Capturas das camadas dos painéis no Aqua em ~/versailles-data/mollier/claro.png e escuro.png. Anúncio implementado sem escuta manual do VoiceOver.

O swift test padrão parou por falta de SwiftUIMacros nas Command Line Tools. Para validar no Aqua, compilei cópias temporárias com um alias para o property wrapper SwiftUI.State e uma EnvironmentKey equivalente ao @Entry. Nenhuma adaptação foi entregue. Dos 372 testes da execução Mac, a Dobra passou e três testes falharam. InvocationPanelWindow passou isolado. Dois de OwnProcessAccessibilityAquaTests continuaram sem área livre para a janela de teste. Para repetir, libere espaço na mesa e rode com Xcode completo.
