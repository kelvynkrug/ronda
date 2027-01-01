# Painel da Ronda no iPhone

Data: 31/12/2026, com o desenho das cinco abas em 01/01/2027. Situação: P0 e P1 entregues; P2 e P3 prontas, juntas, à espera do teste no aparelho.

## Objetivo

Ver o que pesa no Mac e agir pelo iPhone, pela rede do Tailscale, quando não se está na frente dele. A escolha, em 31/12/2026, foi levar tudo o que o app faz, inclusive o que apaga sem desfazer.

## O que já existe e será reaproveitado

- `RondaEngine` não depende da tela: quadro, perguntas, travas, histórico e conversa ficam no `RondaMonitor` e na `Conversation`.
- O Mac já publica serviços na tailnet pelo `tailscale serve`.

## Arquitetura

| Peça | Decisão | Motivo |
|---|---|---|
| Onde roda | Dentro da Ronda, num alvo novo `RondaPanel`, que depende só do `RondaEngine` | Um segundo processo teria outro monitor, e as travas entre ações não valeriam entre os dois |
| Estado | O mesmo `RondaMonitor` do popover. O celular é outra janela para ele | Pergunta aberta, ação em curso e retorno são os mesmos nos dois lugares |
| Servidor | `NWListener` com `requiredLocalEndpoint` em `127.0.0.1:47381`, HTTP/1.1 mínimo, sem dependência | Sem fixar o endereço ele escutaria em todas as redes. Um pedido por conexão, sem `Transfer-Encoding` nem `Content-Length` repetido. Limites: 16 KB de cabeçalho, 64 KB de corpo, 16 conexões, 10 s para o pedido chegar |
| Publicação | `tailscale serve --https=8445`, porta própria, feita e desfeita pela chave em Ajustes. Se a porta for de outro serviço ou estiver no Funnel, a Ronda não mexe nela | Na 443 podem morar outros serviços do Mac. Mesma origem deixaria uma página de lá chamar o painel |
| Leitura | Um fluxo por `fetch`, com o retrato da tela aberta assim que ele muda, no máximo 5 por segundo, e um sinal de vida a cada 5 s | `EventSource` não aceita cabeçalho de autorização |
| Ação | `POST /command` com um comando de uma lista fechada | O celular aponta algo que estava no último retrato enviado a ele, e a Ronda procura o alvo no estado do Mac. Caminho livre, pid e texto de comando não entram |
| Página | HTML, CSS e JavaScript próprios, sem framework, em `Sources/RondaPanel/Web` | Mesma regra de zero dependência |

### Mais de uma tela olhando

Hoje `setOpen` é um booleano: um popover que fecha limpa as linhas abertas e dispensa as perguntas. Passa a guardar um conjunto de telas (popover, celular), porque o popover avisa que fechou mais de uma vez, e só limpa quando a última sai.

O Mac não percebe que o iPhone foi suspenso. Por isso o fluxo dura 60 s e o celular o renova; sem renovação, a Ronda volta ao ritmo de fundo.

- **Folha da worktree:** uma por tela. Todo comando dela leva a worktree e o commit vistos, e é recusado se algo mudou. "Levar para a main" leva também a conta que estava na tela.
- **Linhas abertas:** o celular pede "abrir" ou "fechar", nunca "inverter".
- **Ordem da lista:** no celular ela não muda enquanto o dedo está na tela.
- **Rascunho da pergunta à IA:** fica em cada tela. A conversa é a mesma.

## Segurança

O celular passa a encerrar processos e a apagar sem volta, então o painel nasce desligado e só liga na Ronda.

1. **Rede:** escuta só em `127.0.0.1`. Nunca Funnel.
2. **Pareamento:** a Ronda mostra um código de 8 caracteres, de uso único, que vale 2 minutos e aceita 5 tentativas. O celular recebe um segredo de 256 bits. No Mac fica só o hash, em arquivo 0600. Um aparelho por vez: parear outro desliga o anterior, e "Desparear" vale na hora e derruba o fluxo aberto.
3. **O segredo vai em `Authorization`, não em cookie.** Cookie não separa por porta e iria junto nos pedidos aos outros serviços deste Mac. Guardado no armazenamento da página, ele é só daquela origem, e outra página não consegue mandá-lo. Por isso o pareamento é feito dentro do app já instalado na tela de início.
4. **Identidade do Tailscale:** o login do cabeçalho tem de ser o do dono, só como reforço. Qualquer processo do Mac fala com a porta local e pode inventar o cabeçalho. `Host` tem de ser o endereço do painel, com a porta.
5. **Página:** CSP sem script embutido nem origem externa. Nomes de worktree, títulos de abas e respostas da IA entram só como texto.
6. **Cache:** `no-store` em tudo o que tem dado. O service worker guarda só a casca do app.
7. **Rastro:** o histórico marca as ações feitas pelo celular. Desfazer e mudar regra ou pasta não ganham marca.

Fora do alcance: um programa malicioso rodando neste Mac. Com a Ronda fechada, o endereço continua publicado e sem resposta; desligar a chave é o que o tira do ar.

Com o painel no ar, a Ronda reconfere o Tailscale a cada 5 minutos e publica de novo se precisar. Se algo falhar, tenta sozinha, espaçando até 5 minutos.

## Agir de longe sem errar

- **Pergunta certa:** cada pergunta ganha um número ao nascer. O celular confirma o número que está na tela dele; se a pergunta mudou, nada acontece e a nova aparece.
- **Botão sem pergunta:** só o botão cheio, que não perde nada, age num toque. O celular manda também o rótulo que viu; se a linha mudou, ou se o botão não é o cheio, a Ronda pergunta.
- **Rede ruim:** cada comando leva um id. Repetido, devolve o que aconteceu com o primeiro.
- **Lotes:** pelo celular sempre perguntam, e a confirmação leva os itens vistos. Se a lista mudou, volta a perguntar.
- **Não cortar o acesso:** o motor passa a saber de onde veio o comando. Vindo do celular, recusa encerrar qualquer processo do Tailscale ou da Ronda. A trava fica em `Actions.perform`, porque o mesmo processo aparece como app, segundo plano, cópia, órfão e dono de porta. O Orca pergunta antes, dizendo que a sessão remota pode cair.
- **Permissão do navegador:** o macOS a pede na tela do Mac. Sem ela já dada, o celular só explica isso.
- **O que abre no Mac** (Finder, iTerm, Retomar, Levar para a main): o botão diz "no Mac", e o retorno também.

## Telas

Três tamanhos, sem perder função em nenhum: fechado (466 × 678), aberto em pé (626 × 890) e aberto deitado (890 × 626). O desenho segue o espaço, não o modelo, então serve também para um iPhone comum.

| Situação | Navegação | Conteúdo |
|---|---|---|
| Fechado | À direita, embaixo do relógio | Uma coluna; o detalhe cobre a lista |
| Aberto em pé | Embaixo | Lista e detalhe, com divisa que se arrasta, encaixa na dobra e fica onde a pessoa deixou |
| Aberto deitado | À direita, embaixo do relógio | Lista e detalhe, com a divisa na dobra |

O menu é uma peça de vidro que flutua sobre o conteúdo, sem cor própria: cor continua a dizer só estado. Alvos de toque de 44 pontos. Sem dica ao passar o mouse: o que ela dizia vai para o detalhe da linha.

## Quando não dá

- **Mac dormindo ou sem rede:** a casca abre e diz desde quando não há resposta. Os últimos números ficam apagados e os botões, travados.
- **Mac sem reação:** o painel roda nele e para junto. Serve para agir antes.

## Fases

Cada uma termina com suíte verde, `cr`, capturas nos três tamanhos e aprovação para commit.

| Fase | Entrega | Pronto quando |
|---|---|---|
| P0 | No motor, sem tela nova: conjunto de telas, número da pergunta, origem do comando e a trava do acesso | O popover se comporta como antes; Tailscale e Ronda são recusados por todos os caminhos |
| P1 | Servidor, pareamento, liga e desliga na Ronda, tela inicial; encerrar sessão, parar stack e fechar app, com pergunta, retorno e desfazer | Sem parear nada responde, inclusive pelo endereço da rede local; pergunta velha, comando repetido e linha que mudou não agem |
| P2 e P3 | Juntas, numa entrega: o app inteiro no iPhone, em cinco abas. Desenho abaixo | O que se faz no popover se faz no celular, menos o que está em "Só no Mac"; uma tela não mexe no que a outra tem aberto |

A publicação no Tailscale acontece ao fim da P1, quando a chave é ligada em Ajustes.

## O app inteiro no iPhone

### Abas

| Aba | Conteúdo |
|---|---|
| Início | O Alívio, mais "Rever e soltar", que abre o lote do que está parado |
| Tudo | Mostradores, agrupamento, ordem, grupos, tarefas concluídas, encerrar projeto, trabalho esquecido, MCPs repetidos, portas e órfãos |
| Disco | Cache do npm, Lixeira, simuladores, imagens do Docker e versões do iOS |
| Conversa | A mesma conversa do popover, com os cartões de ação e de regra |
| Mais | Histórico com desfazer e sobras por dia, regras de limpeza, projetos e pastas |

Menu na lateral com ele fechado ou deitado, embaixo com ele aberto em pé. Num iPhone comum, embaixo. Na lateral, o menu ocupa a faixa que o iOS já reserva para a câmera e o relógio, como as barras do sistema no Duo, e a lista fica com o resto da largura. Se o iOS reservar a faixa do lado esquerdo, o menu vai junto. Tocar numa linha abre o detalhe: processos, containers, trechos da conversa, abas do navegador, lote ou folha da worktree. O detalhe de dentro empilha, e o gesto de voltar desfaz um passo.

### Movimento

Fica em `movimento.js`, que não decide o que aparece: só leva a tela de um desenho ao outro.

- **Mola própria:** a gota do menu e o detalhe andam por uma mola que aceita outro alvo no meio do caminho. Nenhuma transição prende o toque nem precisa terminar para a próxima começar.
- **Gota:** toque ou arraste o menu. Por dentro dela há uma cópia dos ícones, maior, e a fila de baixo ganha um furo no mesmo lugar. O Safari do iPhone não aplica filtro SVG ao que está atrás do elemento, então a lente é desenhada, não refratada.
- **Detalhe numa coluna só:** entra por cima da lista, que fica montada e guarda a rolagem. Arrastar para a direita, de qualquer ponto, volta um passo.
- **Troca de área:** a nova entra pelo lado em que está no menu, e cada uma lembra a rolagem.
- **App instalado:** não cria passos no histórico, para o gesto do iOS não animar por cima do nosso. No navegador o histórico continua, e a volta que o Safari já mostrou não se repete.
- **Segurança do toque:** enquanto a lista desliza, botão que age não aceita toque.
- **Ajustes do iPhone:** com movimento reduzido tudo salta; com transparência reduzida o vidro fica opaco.

### O que é de cada tela e o que é dos dois

| Coisa | De quem |
|---|---|
| Ações em curso, retorno, histórico, regras, pastas, órfãos mantidos e conversa | Dos dois |
| Pergunta aberta e lote em conferência | De quem abriu. A outra tela continua vendo o botão, e o pedido dela toma o lugar |
| Folha da worktree, linhas abertas, agrupamento e ordem | Uma de cada |

- O lote em conferência tem dono e um número, que nasce com ele. A confirmação do celular leva o número e os itens marcados que estavam na tela. Se algo for diferente, nada roda.
- Lote pedido pelo celular roda com a origem dele: vale a trava do Tailscale e o histórico diz "pelo iPhone".
- A folha do celular é lida por um `Review` próprio. As perguntas dela passam pelo mesmo caminho das outras, e a folha e a linha da mesma worktree esperam uma pela outra.

### Fluxo

O celular manda o lugar inteiro a cada troca (`open`): aba, detalhes abertos, agrupamento e ordem. O retrato traz só isso. O retrato repete o lugar: se não for o que o celular quer, porque o Mac esqueceu ou um pedido se perdeu, ele pede de novo. Ao trocar de aba aparece na hora o último retrato dela, com os botões travados até o novo chegar. Por isso todo `open` recebe um retrato inteiro de volta, mesmo que nada tenha mudado.

O toque é recusado por 400 ms quando um botão que age mudou de lugar na tela sem a pessoa ter pedido. O histórico do navegador guarda só a profundidade, sem nenhum id, e o gesto de voltar fecha o detalhe de cima.

O retrato leva também a versão da página. Se a Ronda for atualizada com o app aberto no celular, ele se recarrega, uma vez por versão e nunca com uma pergunta pela metade.

### Perguntas

Só o botão cheio age num toque. O resto pergunta, inclusive fechar aba, que no Mac não pergunta. Não perguntam, por não encerrarem nem apagarem: desfazer, manter órfão, regras, pastas, abrir algo no Mac e falar com a IA. Começar outra conversa pergunta, porque ela some também do Mac.

### Só no Mac

- Adicionar pasta nova: depende da janela de escolha do macOS. Tirar e pôr de volta funciona no celular, e uma pasta escolhida no Mac pode ser devolvida por ele até a Ronda fechar ou o iPhone ser despareado.
- Dar a permissão para ler as abas do navegador.
- Sair da Ronda, ligar o painel e parear.
- Mostrar no Finder um arquivo específico da folha. A pasta inteira e o terminal dá para abrir, no Mac.

## Decisões de 31/12/2026

- Desenho B, "Alívio": abre com quanto dá para soltar sem perder nada, e os botões logo abaixo.
- Títulos de abas e trechos de conversa podem aparecer na tela do iPhone pareado, sem ser guardados nele.
- Commit, instalação e publicação no Tailscale são aprovados a cada etapa.

## Conferir no aparelho

O tamanho real da página no iPhone Duo fechado e aberto, o recorte da câmera no app instalado e o fluxo passando pelo Tailscale sem ficar retido.

## Decisões de 01/01/2027

- Textos e decisões que as duas telas mostram ficam no motor (`ScreenText.swift`), para não haver duas versões.
- O celular recusa apagar a pasta que contém a própria Ronda.
- Cinco abas fixas, com o Alívio como tela inicial.
- P2 e P3 numa entrega só.
- Menu de vidro e navegação por gestos, feitos na própria página: um app web não tem acesso ao material do sistema.
