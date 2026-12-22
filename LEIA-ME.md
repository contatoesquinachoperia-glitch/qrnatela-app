# QRNATELA — versão 0.3.0 (build 3)

Projeto iOS nativo, separado de PAPOU, concebido para um primeiro teste real via TestFlight.
**Status:** código-fonte de desenvolvimento, não é um IPA assinado, ainda não compilado em Xcode nem enviado à Apple. A execução real em segundo plano precisa ser validada em um iPhone com iOS 27 ou superior.

## Identidade visual

Nome de exibição: **QRNATELA**. Interface inicial minimalista, azul-marinho quase preto, verde menta como cor de ação e branco. A tela inicial dá prioridade ao estado da leitura contínua e à ação de ativar/desativar. O ícone oficial escolhido pelo usuário é a opção A: a silhueta de um celular com quatro cantos de leitura e dois pixels diagonais, em verde menta sobre fundo escuro. O ícone está integrado ao catálogo de ativos de instalação (1024 × 1024, opaco) e à interface do aplicativo. A versão V03 conserva o serviço de leitura da versão anterior.

## Experiência planejada

1. Abra o QRNATELA uma primeira vez, permita notificações e toque em **Ativar leitor**.
2. No painel oficial do iOS, autorize a captura da tela inteira.
3. Saia do app (não force o encerramento) e navegue normalmente entre os aplicativos.
4. Quando um QR Code aparecer, o leitor analisa os quadros localmente e oferece uma notificação. Para links HTTP/HTTPS, ela mostra o domínio; toque no banner para abrir o navegador, ou expanda a notificação e toque em **Ver conteúdo** para conferir o endereço completo antes de abri-lo.
5. Toque em **Desativar leitor** ou encerre a captura pelos controles do iOS.

O monitor usa ScreenCaptureKit (iOS 27) com o modo de segundo plano `screen-capture`. Não existe captura invisível, nem reativação automática após encerramento forçado/reinicialização. O iOS pode suspender ou encerrar sessões, e não entrega banners quando notificações, ajustes de Foco ou outros controles impedem. Conteúdo protegido pode não ser capturado. Não há uma janela flutuante arbitrária sobre outros apps no iPhone.

## Privacidade e segurança

- Visão computacional nativa Vision, sem bibliotecas externas ou servidor.
- Captura somente com consentimento explícito via painel do sistema.
- Nenhum áudio, câmera, vídeo gravado ou screenshot armazenado pelo leitor. Digitalizações de imagem passam pelo seletor de fotos do iOS.
- A leitura é limitada a aproximadamente dois quadros por segundo para reduzir consumo; a frequência e desempenho reais dependem do dispositivo.
- Notificações não contêm o QR completo: apenas domínio (links) ou aviso genérico e identificador local; a tela de resultado mostra o texto completo.
- Resultados temporários em memória (até 20). São perdidos se o processo for encerrado. Limpar também remove os avisos associados. A opção copiar é local ao dispositivo e expira em cinco minutos.
- Não abre links sem ação do usuário. Somente http/https com host, sem credenciais embutidas; outros códigos são texto, inclusive Pix. O usuário verifica o destino.
- A mesma imagem não gera avisos continuamente; cooldown de 30 segundos e detecção da permanência do código.
- Leitura em segundo plano permanece ativa durante uma sessão autorizada; pode ser parada manualmente.

## Preparação do build

**Requisitos:** Mac ou ambiente CI macOS com Xcode 27+, conta Apple Developer, iPhone com iOS 27+, acesso ao App Store Connect do seu negócio. Não é possível compilar ou assinar este app iOS em Windows/Linux sem um ambiente de build macOS/Xcode.

1. Extraia este ZIP no Mac e abra `QRnaTela.xcodeproj`.
2. Selecione o target QRnaTela > Signing & Capabilities. Ative assinatura automática, escolha sua equipe Apple Developer e substitua o identificador provisório `br.com.qrnatela.app` por um identificador único da sua conta.
3. Confirme o deployment target iOS 27.0, a versão 0.3.0 e build 3; o Info.plist já declara `screen-capture`.
4. Selecione um iPhone físico e faça Build/Run (a captura real não pode ser validada no simulador).
5. Registre o app, com o mesmo Bundle ID e nome escolhido, no App Store Connect.
6. Em Xcode selecione Any iOS Device, Product > Archive; revise em Organizer e use Distribute App > App Store Connect > Upload. Resolva eventuais exigências da Apple e aguarde processamento.
7. No App Store Connect, selecione o **novo app**, TestFlight > grupo de testers internos, adicione o build e o testador, então abra TestFlight no iPhone. O grupo PAPOU é de outro app: não reutilize seu Bundle ID nem seu build.

Se estiver usando apenas Windows, um Mac remoto/CI com Xcode 27 e assinatura Apple vai ser necessário. Não foram incluídas credenciais, certificados ou perfis de provisionamento.

## Validação no aparelho (obrigatória)

- Ativar leitor e autorizar tela inteira; confirmar indicador de captura do iOS.
- Abrir no app Fotos os três PNGs da pasta Teste (salvar sem distorcer previamente). Alternar do app para Fotos, Safari, WhatsApp ou outro app e confirmar aviso sem retorno manual ao QRNATELA.
- Abrir a primeira e segunda imagens: verificar destinos https://example.com/ e https://example.org/ no resultado; clicar em Abrir link na expansão do banner. Nenhum link deve abrir sozinho.
- Abrir terceira imagem para verificar texto sem ação de abrir URL.
- Manter QR visível por um minuto: não deve gerar repetidamente avisos.
- Alternar QR Codes, navegar para outra tela e voltar; verificar ausência de alertas repetidos indevidos.
- Negar captura e notificações: estado deve retornar a desativado ou indicar ajustes.
- Encerrar pelo controle de captura do iOS e depois reativar.
- Desativar leitor e confirmar que nenhum novo QR é lido. Forçar encerramento/reiniciar o telefone, confirmar que a captura não reinicia sem consentimento.
- Validar orientações, QR pequeno, Modo Foco, baixo consumo e sessões de 10 e 30 minutos. Verificar comportamento de banners e navegação no hardware.
- Testar fallback "Ler captura de tela" com um QR de teste.

## Referências técnicas

- Apple, Capturing screen content on iOS: https://developer.apple.com/documentation/screencapturekit/capturing-screen-content-on-ios
- Apple, Vision — VNDetectBarcodesRequest: https://developer.apple.com/documentation/vision/vndetectbarcodesrequest
- Apple, notificações com ações: https://developer.apple.com/documentation/usernotifications/handling-notifications-and-notification-related-actions

Para passar de fonte a TestFlight, o próximo passo é a primeira compilação e a assinatura no ambiente Xcode associado à sua conta. O suporte efetivo e a política de distribuição da Apple precisam ser confirmados no aparelho e no processo de revisão.
