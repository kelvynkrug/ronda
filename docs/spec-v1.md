# Ronda: spec da v1

App pessoal de barra de menu para macOS que mostra o que está pesando na máquina por projeto (sessões de agente, Docker e worktrees) e permite encerrar, parar ou apagar com um clique.

Data: 29/12/2026. Protótipo em vídeo: `prototipo/ronda.mp4`.

## Problema

Medição feita em 29/12/2026 na máquina do autor (M5 Pro, 48 GB):

- 17 processos do Claude somando 4,2 GB, com sessões abertas há 3, 4 e 7 dias.
- 12 containers do Supabase da Padaria no ar há 41 h, somando 4,3 GB.
- 9 repositórios com mais de uma worktree. No Sertão, das 4 worktrees extras, 1 já foi para a main e está limpa, e 3 nunca receberam commit: todo o trabalho delas está em 8 a 12 arquivos soltos.
- MCPs duplicados por sessão (`exemplo mcp` 3 vezes, cerca de 250 MB cada) e um bot arquivado ainda rodando.
- Swap com 5,8 GB de 7 GB em uso.

Hoje descobrir isso exige `ps`, `docker stats` e `git worktree list` em vários repositórios.

## Decisões fechadas

| Tema | Decisão |
|---|---|
| Escopo da v1 | Sessões de agente, Docker e worktrees, mais fechar tarefa, hibernar sessão e listagem de órfãos |
| Layout | Agrupado por projeto, com barra de peso por projeto no topo |
| Marca | Nome Ronda, grafite com verde-menta e âmbar, título monoespaçado, ícone de chave |
| Worktree com arquivos soltos | Mostra o diff e pede ajuda da IA para levar à main |
| IA | Conversa contínua: diagnóstico inicial, dúvidas e pedidos em linguagem natural. Pedido vira cartão de ação e cada ação exige clique. Claude primeiro, Codex como fallback |
| Distribuição | Pessoal, assinatura ad-hoc local, sem Sparkle nem notarização |

## Fora da v1

Portas em escuta, modelo local do `llama-server`, GPU por processo, notificações, perfis, release pública. Ficam anotados para a v2.

## Ideias da análise de produto

Aprovadas para a v1 em 29/12/2026: fechar tarefa, hibernar sessão e órfãos (só listagem). Estão detalhadas nas seções abaixo.

Ficam para a v2:

| Ideia | O que faz |
|---|---|
| Registro na origem | Hooks de início e fim de sessão do Claude Code gravam worktree e tarefa, em vez de o app adivinhar |
| Regras pela conversa | "Supabase parado há 4 h, sugira parar" vira regra visível e editável, que prepara o lote e espera o clique |
| Dieta de MCP | Mostra o custo por MCP e sugere restringir aos projetos que o usam |

## Métricas

- v1: itens vencidos no fim do dia (worktree morta ou vazia, sessão ou stack sem uso há mais de 24 h). Meta: até 2, por 10 dias úteis. A linha de base sai da fase 0.
- Produto: tempo mediano entre o merge e a limpeza completa da tarefa. Meta: menos de 1 dia.
- Limite: o app não pode aumentar o número de paradas diárias.

## Riscos de produto

- Virar mais um painel para cuidar. Mitigação: sem notificações, sugestões em lote e "manter sempre" que não volta a perguntar.
- Perder a confiança num erro de exclusão. Mitigação: histórico com retomada, aviso de arquivos ignorados e estado recalculado antes de cada ação.

## Stack e estrutura

Swift 6, SwiftPM puro, SwiftUI com `MenuBarExtra`, zero dependências, macOS 15 ou superior, sem sandbox (precisa ler processos e rodar `git` e `docker`).

```
Sources/RondaEngine/     biblioteca sem UI
  Snapshot.swift           modelo: Project, AgentSession, DockerStack, Worktree
  RondaMonitor.swift       fachada observável: cadência com o popover aberto e fechado
  Board.swift              o que cada linha mostra, em texto e ordem
  Staleness.swift          regra de "sem uso" e do ponto do ícone
  ProcessCollector.swift   processos, memória, cwd, idade
  DockerCollector.swift    containers e uso por stack
  WorktreeCollector.swift  worktrees, estado em relação à main, tamanho
  ProjectGrouper.swift     atribui cada item a um projeto
  Actions.swift            parar stack, hibernar sessão, apagar worktree, fechar tarefa
  History.swift            registro local das ações, com dados para retomar
  PullRequests.swift       estado do PR por branch, via gh
  Advisor.swift            chamada ao Claude com fallback para o Codex
Sources/RondaApp/        SwiftUI: PopoverView, HeaderView, ProjectGroupView, ItemRow, OrphansView, Theme, MenuBarIcon
Sources/ronda-cli/       `ronda snapshot --json`, para validar coletores e alimentar a IA
Tests/RondaEngineTests/  parsers e agrupamento com fixtures
```

A lógica é testável: parsers de saída de `git` e `docker`, regra de estado da worktree e agrupamento por projeto têm teste unitário com fixtures.

## Coletores

### Sessões e processos

- Lista de processos do usuário via `libproc`. Memória pelo `phys_footprint` (`proc_pid_rusage`), que é o número do Monitor de Atividade, e não pelo RSS.
- Diretório de trabalho de cada processo via `proc_pidinfo` com `PROC_PIDVNODEPATHINFO`.
- Sessão de agente: processo `claude` ou `codex`. Origem pelo processo pai (terminal ou Orca).
- Para o Claude, o arquivo `sessions/<pid>.json` dentro da pasta de configuração traz ID da sessão, cwd, nome, tipo (`interactive` ou `bg`), estado (`idle`, `busy`, `shell`, `waiting`) e momento da última atualização. O formato não é contrato público: todos os campos são lidos como opcionais, e processo sem arquivo aparece como sessão sem detalhes (hoje são 13 arquivos para 14 processos). As chamadas `claude -p` do próprio Ronda ficam fora da lista. Verificado em 29/12/2026. Há uma pasta de configuração por conta (`CLAUDE_CONFIG_DIR`), e o app lê todas as que estiverem configuradas.
- MCPs e filhos entram no peso da sessão que os abriu. O mesmo comando aberto por várias sessões aparece como duplicado.
- Ociosidade: pelo estado e pela última atualização do arquivo da sessão. Para processos sem esse arquivo, sem consumo de CPU entre amostras.
- Órfão: processo do usuário com mais de 24 h, fora de qualquer sessão, que seja interpretador ou servidor conhecido (`node`, `python`, `bun`, `mysqld`, `llama-server`) ou tenha cwd dentro de um projeto. A v1 só lista, com "manter sempre" para silenciar. Encerrar órfão fica para depois.

### Docker

- CLI do Docker (`docker ps` e `docker stats --no-stream`, saída em JSON). Sem Docker rodando, a seção some sem erro.
- Stack é o valor do label `com.docker.compose.project`. Parar a stack é parar todos os containers com esse label.
- O caminho do projeto vem do label `com.docker.compose.project.working_dir` ou, no Supabase, de `com.supabase.cli.workdir`. Verificado em 29/12/2026.
- Memória e CPU por container e somadas por stack.

### Worktrees

- Descoberta: repositórios git em `~/Projetos` até três níveis (Padaria e Vitrine ficam em `Pessoal/Lojas/`), depois `git worktree list --porcelain`. Raízes configuráveis.
- Estado de cada worktree que não é a principal:

| Estado | Regra | Ação |
|---|---|---|
| Morta | Teve commits próprios, o conteúdo já está na branch padrão, não há arquivo solto nem processo dentro dela | Apagar |
| Estado desconhecido | HEAD destacado, rebase ou merge em andamento, worktree bloqueada (`git worktree lock`), submódulos baixados, pasta ausente, leitura do git que falhou, HEAD que mudou durante a leitura, trabalho escondido do `git status` (ver abaixo), repositório sem `origin` ou sem branch padrão detectável | Nenhuma |
| Concluída com sessão aberta | Igual à morta, mas ainda há sessão ou processo com cwd nela | Encerrar e apagar |
| Vazia | Nunca recebeu commit, não tem arquivo solto nem processo dentro (com processo, conta como viva) | Apagar |
| Trabalho sem commit | Há arquivos soltos, com ou sem commits anteriores | Revisar |
| Viva | Tem commits que ainda não estão na branch padrão | Nenhuma |

- "Teve commits próprios" vem de um PR mergeado da branch ou, na falta dele, do reflog. "Vazia" exige que a ponta da branch seja ancestral da branch padrão (`git merge-base --is-ancestor`) e que não exista PR. Sem isso, uma worktree recém-criada pareceria morta, porque o conteúdo dela é igual ao da main.
- "Conteúdo já está na branch padrão" não pode depender de `git branch --merged`, porque merge com squash não preserva os commits. A regra é: o merge simulado da branch na `origin/<padrão>` (`git merge-tree --write-tree`) termina com código 0 e produz a mesma árvore da `origin/<padrão>`. O código de saída é obrigatório, porque com conflito o comando também imprime uma árvore. Testado em repositório temporário em 29/12/2026: squash dá código 0 e árvore igual.
- Se a main mexeu nos mesmos trechos depois do squash, o merge simulado dá conflito (código 1, também testado) e a worktree pareceria viva para sempre. Nesse caso vale o segundo sinal: PR mergeado cujo último commit (`headRefOid`) é ancestral ou igual à ponta local da branch, sem commits locais depois dele.
- O estado depende de `origin` atualizado. O app roda `git fetch` do repositório ao abrir o popover, no máximo uma vez a cada 10 minutos, e mostra a idade do último fetch quando passar disso.
- Trabalho escondido do `git status`, encontrado nas revisões da fase 0 e coberto por teste. Qualquer um destes casos torna a worktree desconhecida:
  - arquivo editado com `--skip-worktree` ou `--assume-unchanged`;
  - outro repositório dentro da pasta, comum ou bare, em qualquer nível (menos os clones que SwiftPM e Xcode baixam sozinhos), ou alguma pasta que não pôde ser lida;
  - commit que só existe no histórico do HEAD da worktree, fora de qualquer branch. Ele some quando o registro dela sai do repositório;
  - submódulo baixado, ou desativado com histórico ainda na pasta git da worktree.
- A busca por repositórios percorre a worktree inteira, então só roda quando ela seria dada como descartável.
- O merge simulado grava objetos. Eles vão para uma pasta temporária (`GIT_OBJECT_DIRECTORY`), para a leitura não escrever no repositório.
- Toda leitura de git usa `GIT_OPTIONAL_LOCKS=0`, para não disputar o `index.lock` com os agentes que estão trabalhando na worktree.
- Arquivos ignorados pelo git (como `.env`, ou `docs/` e `CLAUDE.md` em alguns repositórios) não aparecem no `git status`, e o `git worktree remove` os apaga sem avisar (testado: código 0 e pasta removida com `.env` dentro). Por isso o app move a pasta da worktree para a Lixeira e só depois tira o registro dela em `.git/worktrees`, sem usar esse comando. O `git worktree prune` não serve, porque tira também o de outras worktrees com a pasta ausente. O desfazer traz a pasta e o registro de volta.
- Worktrees dentro de `~/orca/workspaces` pertencem ao Orca, que monta a lista dele a partir do git. A remoção é a mesma das outras, sem `orca worktree rm`.
- Tamanho em disco calculado em segundo plano e guardado em cache, porque `du` é lento.

### Agrupamento por projeto

- Projeto é o repositório principal. Worktrees herdam o projeto do repositório de origem, mesmo fora da pasta dele (há worktree em `/private/tmp` e em `~/orca/workspaces`).
- Processo entra no projeto cujo caminho contém o cwd dele.
- Stack do Docker entra pelo diretório do compose. O nome igual ao da pasta só vale quando não há diretório informado.
- Diretório dentro de `~/Projetos` que não é de nenhum repositório (como `~/Projetos/Acme`) agrupa pela pasta de primeiro nível.
- O que não casa vai para "Sem projeto".

## Ações

| Ação | Como | Salvaguarda |
|---|---|---|
| Parar stack | `docker stop` nos containers do label | Mostra progresso; não remove containers nem volumes; desfazer sobe os mesmos containers |
| Hibernar sessão | Guarda ID, cwd, conta, nome e última atividade no histórico. Depois encerra a árvore de processos percorrendo por processo pai (TERM, e KILL para o que sobrar), porque filhos como `zsh` rodam em grupo próprio e sobrariam como órfãos. Ficam de fora o `claude daemon` e outras sessões. Confere o início do processo contra o arquivo da sessão para não acertar um PID reutilizado | "Retomar" abre `claude --resume <id>` na mesma pasta e conta. Sessão ocupada, com comando aberto ou sem retomada pede confirmação. A que mantém outra em segundo plano não tem botão |
| Apagar worktree morta ou vazia | Pasta para a Lixeira e registro retirado do git | Estado recalculado antes e conferido depois de mover; a branch continua existindo; arquivos ignorados pedem confirmação; desfazer restaura da Lixeira |
| Encerrar projeto | As três acima para o projeto | Pula worktrees vivas, com trabalho sem commit e de estado desconhecido, e lista o que pulou |

Toda ação recalcula o estado do item antes de executar, porque o popover pode estar desatualizado.

### Fechar tarefa

Uma tarefa é uma worktree mais o que está pendurado nela: sessões com cwd dentro dela e stacks cujo caminho de projeto é o dela.

1. Para cada worktree com branch enviada, o app consulta o PR pelo `gh` (com cache e só com o popover aberto).
2. O cartão "Tarefa concluída" só aparece quando a worktree está no estado "morta" ou "concluída com sessão aberta" e o PR mergeado é de fato desta branch: o `headRefOid` do PR é ancestral ou igual à ponta local. Nome de branch igual não basta, porque nomes são reutilizados.
3. Um clique hiberna as sessões, para as stacks da worktree e apaga a worktree, nessa ordem, mostrando cada passo.
4. Se algum passo falhar, os seguintes não rodam e o cartão mostra onde parou.

Sem `gh` autenticado, o cartão não aparece e o resto do app segue normal.

Toda ação entra num histórico local (o que foi encerrado, quando, e como retomar). É o que sustenta a confiança para clicar.

## IA

A IA explica, prioriza e transforma pedido em ação. Decidir o que está morto continua sendo regra fixa do app, nunca julgamento da IA.

### Isolamento da chamada

Sem cuidado, `claude -p` sobe como agente completo, com as ferramentas e os MCPs do usuário (WhatsApp, Gmail, Slack). Um nome de branch, de arquivo ou de sessão com texto malicioso poderia fazer o próprio conselheiro agir antes de responder. Por isso:

- Claude: `--tools ""`, `--strict-mcp-config` e `--no-session-persistence` (as três existem na versão instalada). Sem ferramentas e sem MCPs, a chamada também não carrega o `exemplo mcp` de 250 MB nem estoura os 20 s. `--bare` não serve, porque exige chave de API.
- Codex: `--sandbox read-only`.
- O snapshot enviado não leva linha de comando de processos nem variáveis de ambiente, só nome, peso, idade e estado. Os itens vão com ids opacos gerados pelo app.
- O texto da resposta é mostrado como texto puro, sem links clicáveis.
- Nada que venha da IA, do git ou de nome de sessão é interpolado em string de shell. Todo comando é executado com lista de argumentos.

### Conversa

1. O botão "Perguntar à IA" abre a conversa e envia o snapshot em JSON (o mesmo do `ronda snapshot --json`). A primeira resposta é o diagnóstico: análise curta e ações sugeridas.
2. O campo de texto fica disponível o tempo todo. O usuário pode tirar dúvida ("perco a conversa se encerrar?") ou pedir ("fecha os MCPs repetidos").
3. Cada turno leva um snapshot novo, para a IA não responder sobre um estado que já mudou.
4. Quando a resposta envolve agir, a IA devolve ações que apontam para identificadores de itens do snapshot e para tipos de ação que o app já conhece. O app mostra cada uma como cartão com botão. Nenhum comando vindo da IA é executado.
5. Chamada via `claude -p`. Sem resposta em 20 s ou com erro, repete com `codex exec`. A conversa vale enquanto o popover estiver aberto e não é guardada na v1.

### Levar para a main

1. A folha da worktree mostra os arquivos soltos e o diffstat.
2. "Levar para a main com IA" pede ao agente, em modo somente leitura e rodando dentro da worktree, um plano: o que é novo, o que já existe na main e como levar (commit e PR, por padrão).
3. O app mostra o plano. Aprovado, o app abre uma sessão de agente na worktree com o plano como pedido, e o usuário acompanha por lá. O app não executa commit nem push por conta própria na v1.
4. Com o trabalho commitado e enviado, a worktree muda de estado sozinha na próxima varredura.

Descartar os arquivos fica num ícone secundário, com a lista de arquivos e confirmação. Antes de descartar, o app salva um patch das alterações e uma cópia dos arquivos novos no histórico. Não há opção de stash, que só esconderia o lixo.

Flags que existem nas versões instaladas em 29/12/2026: no `claude`, `-p`, `--output-format`, `--json-schema`, `--permission-mode` e `--resume`; no `codex exec`, `--json`, `--output-schema`, `--sandbox` e `-C`. Os valores aceitos por cada uma devem ser conferidos na documentação na fase 4.

## Interface

Referência visual: `prototipo/ronda.mp4` e `prototipo/prototipo.html?v=D`.

- Ícone na barra de menu com ponto de estado: âmbar quando há mais de 1 GB liberável, verde quando não há. Pressão de memória alta também acende o âmbar. Swap não entra no gatilho: hoje há 5,8 GB de swap com 62% de memória livre, e o alerta ficaria aceso à toa.
- Sem notificações na v1. O app só fala quando é aberto.
- Cabeçalho: memória em uso em destaque, pressão do sistema, selo com o total liberável e barra segmentada por projeto.
- Corpo: um grupo por projeto, ordenado por peso. Cada linha tem ícone do tipo (sessão, stack, worktree, bot), título, estado com ponto colorido, peso com microbarra proporcional e uma ação.
- Hierarquia de ação: só a ação recomendada (item comprovadamente seguro de encerrar) ganha botão destacado. As demais ficam em contorno. Item sem pendência fica recolhido numa linha por projeto ("1 sessão e 2 worktrees sem pendência") e, aberto, aparece esmaecido, com o botão visível só ao passar o mouse. Projeto só com itens assim ocupa uma linha. Com o popover aberto as linhas não trocam de lugar; a ordem por peso é refeita ao abrir.
- Pergunta, andamento e retorno aparecem na própria linha, nunca em alerta. A linha vira confirmação com o que foi liberado e um link para desfazer (subir a stack de novo, retomar a sessão, restaurar a worktree), e some depois de alguns segundos. O histórico, no rodapé (⌘Y), mantém o desfazer.
- Folha da worktree: caminho de volta, branch, selo de estado, arquivos separados em alterados e novos, e uma única linha de ações: "Levar para a main com IA" como principal, abrir no terminal e descartar como ícones com tooltip.
- Conversa: fluxo único de mensagens, com cartões de ação dentro da conversa, sugestões de pergunta em um toque e campo de texto sempre visível. O rodapé do popover é o próprio campo de pergunta, com atalho ⌘K.
- Tema fixo escuro, cores só via `Theme`. Tipografia do sistema, com monoespaçada para números, pesos e nomes de branch.

## Custo do próprio app

- Com o popover aberto, processos e sessões atualizam a cada 2 s. O Docker tem cadência própria, porque `docker stats --no-stream` leva cerca de 2 s com 12 containers: o app mantém um `docker stats` contínuo enquanto o popover está aberto.
- O app resolve o caminho absoluto de `docker`, `gh`, `claude`, `codex`, `orca` e `git` na inicialização, porque app gráfico não herda o PATH do terminal. Ferramenta ausente desliga só o recurso que depende dela.
- Com o popover fechado, uma amostra leve por minuto para o ponto do ícone, sem `git` e sem `du`.
- Varredura de worktrees ao abrir o popover, com cache.

## Erros

- Docker ausente ou parado: seção oculta.
- Repositório sem `origin` ou sem branch padrão detectável: worktree marcada como "estado desconhecido", sem botão de apagar.
- Falha em ação: mensagem na própria linha com a saída do comando, e o item permanece.
- Claude e Codex sem resposta: mensagem na folha, com opção de tentar de novo.

## Fases

| Fase | Entrega | Como validar |
|---|---|---|
| 0 | `ronda-cli snapshot --json` com os três coletores e o agrupamento | Comparar com `ps`, `docker stats` e `git worktree list` |
| 1 | Popover somente leitura, incluindo órfãos | Números batem com a fase 0; alguns dias conferindo a classificação antes de existir botão |
| 2 | Ações com histórico e desfazer: parar stack, hibernar e retomar sessão, apagar worktree | Rodar em itens reais descartáveis |
| 3 | Fechar tarefa e encerrar projeto | Mergear um PR de teste e fechar a tarefa |
| 4 | Conversa com a IA: diagnóstico, dúvidas, pedidos e fallback | Derrubar o Claude de propósito e ver o Codex assumir |
| 5 | Levar para a main com IA | Worktree de teste com arquivos soltos |

As fases 0 a 3 rodam alguns dias em uso real antes de começar a 4.
