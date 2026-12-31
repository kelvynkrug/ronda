# Ronda: spec da v1

App pessoal de barra de menu para macOS que mostra o que está pesando na máquina por projeto (sessões de agente, Docker e worktrees) e permite encerrar, parar ou apagar com um clique.

Data: 29/12/2026, com a interface redesenhada em 30/12/2026.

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
| Layout | Quatro mostradores no topo (memória, CPU, GPU e disco) e lista que o usuário agrupa e ordena como quiser. Escolhido entre cinco direções em 30/12/2026 |
| Marca | Nome Ronda, grafite com verde-menta e âmbar, números arredondados, ícone de radar girando devagar na barra de menu |
| Apps do Mac | Entram na lista e podem ser fechados com o equivalente ao ⌘Q, nunca à força. Inclui os que só têm ícone na barra de menu |
| Worktree com arquivos soltos | Mostra o diff e pede ajuda da IA para levar à main |
| IA | Conversa contínua: diagnóstico inicial, dúvidas e pedidos em linguagem natural. Pedido vira cartão de ação e cada ação exige clique. Claude primeiro, Codex como fallback |
| Distribuição | Pessoal, assinatura ad-hoc local, sem Sparkle nem notarização |

## Fora da v1

Modelo local do `llama-server`, notificações, perfis, release pública. Ficam anotados para a v2. As portas em escuta entraram depois da v1.

## Ideias da análise de produto

Aprovadas para a v1 em 29/12/2026: fechar tarefa, hibernar sessão e órfãos (na v1, só listagem). Estão detalhadas nas seções abaixo.

Ficam para a v2:

| Ideia | O que faz |
|---|---|
| Regras pela conversa | "Supabase parado há 4 h, sugira parar" vira regra visível e editável, que prepara o lote e espera o clique |
| Dieta de MCP | Mostra o custo por MCP e sugere restringir aos projetos que o usam |

## Métricas

- v1: itens vencidos no fim do dia (worktree morta ou vazia, sessão ou stack sem uso há mais de 24 h). Meta: até 2, por 10 dias úteis. A linha de base sai da fase 0. O app grava sozinho o registro do dia, no máximo a cada 30 min e só com os repositórios e o Docker lidos (Docker fechado conta como zero stacks, e falha ao consultar o servidor não impede). Com o popover fechado, a varredura das worktrees é refeita a cada 30 min para isso, e o Histórico mostra os últimos 14 dias contra a meta. Dia sem registro fica de fora.
- Produto: tempo mediano entre o merge e a limpeza completa da tarefa. Meta: menos de 1 dia.
- Limite: o app não pode aumentar o número de paradas diárias.

## Riscos de produto

- Virar mais um painel para cuidar. Mitigação: sem notificações, sugestões em lote e "manter sempre" que não volta a perguntar.
- Perder a confiança num erro de exclusão. Mitigação: histórico com retomada, aviso de arquivos ignorados e estado recalculado antes de cada ação.

## Stack e estrutura

Swift 6, SwiftPM puro, SwiftUI com `MenuBarExtra`, zero dependências, macOS 15 ou superior, sem sandbox (precisa ler processos e rodar `git` e `docker`).

```
Sources/RondaEngine/   biblioteca sem UI
  Snapshot/              o retrato da máquina, como ele é montado e a regra de "sem uso"
  Sessions/ Docker/      leitura e ações de cada assunto, juntas
  Worktrees/ Apps/
  Advisor/               conversa com a IA: retrato enviado, chamada isolada e resposta conferida
  Actions/               conduz as ações, junta várias num lote e guarda o histórico
  Board/                 o que cada linha mostra, mostradores e cadência (RondaMonitor)
  System/                processos, carga da máquina, execução de comandos
Sources/RondaApp/      SwiftUI, só desenha o que o quadro decide
Sources/ronda-cli/     `ronda-cli snapshot --json`, para conferir os coletores no terminal
Tests/RondaEngineTests/
```

A lógica é testável: parsers de saída de `git` e `docker`, regra de estado da worktree e agrupamento por projeto têm teste unitário com fixtures.

## Coletores

### Sessões e processos

- Lista de processos do usuário via `libproc`. Memória pelo `phys_footprint` (`proc_pid_rusage`), que é o número do Monitor de Atividade, e não pelo RSS.
- Diretório de trabalho de cada processo via `proc_pidinfo` com `PROC_PIDVNODEPATHINFO`.
- Sessão de agente: processo `claude`, `codex` ou `grok`. O app em que ela está aberta vem dos processos pais e, quando o `login` do terminal, que é do sistema, corta essa linha, do pai dele.
- Para o Claude, o arquivo `sessions/<pid>.json` dentro da pasta de configuração traz ID da sessão, cwd, nome, tipo (`interactive` ou `bg`), estado (`idle`, `busy`, `shell`, `waiting`) e momento da última atualização. O formato não é contrato público: todos os campos são lidos como opcionais, e processo sem arquivo aparece como sessão sem detalhes (hoje são 13 arquivos para 14 processos). As chamadas `claude -p` do próprio Ronda ficam fora da lista. Verificado em 29/12/2026. Há uma pasta de configuração por conta (`CLAUDE_CONFIG_DIR`), e o app lê todas as que estiverem configuradas.
- MCPs e filhos entram no peso da sessão que os abriu. O mesmo comando aberto por várias sessões aparece como duplicado.
- Ociosidade: pelo estado e pela última atualização do arquivo da sessão. Para processos sem esse arquivo, sem consumo de CPU entre amostras.
- Para o Codex, o estado vem da conversa que o processo mantém aberta em `~/.codex/sessions`: o último evento diz se o turno começou, terminou ou foi interrompido. A cada leitura da lista, só o tipo do evento, o horário, o id e o nome são lidos. Esperando uma aprovação, ele aparece como ativo.
- Órfão: processo do usuário com mais de 24 h, fora de qualquer sessão, que seja interpretador ou servidor conhecido (`node`, `python`, `bun`, `mysqld`, `llama-server`) ou tenha cwd dentro de um projeto. "Manter" silencia e "Listar" volta atrás. A v1 só listava; desde 30/12/2026 a linha abre e dá para encerrar o programa inteiro ou um processo dele, com pergunta.

### Máquina e apps

- CPU: diferença dos contadores do kernel entre duas leituras. A de cada processo é a fatia da CPU inteira, na mesma escala do mostrador. A primeira leitura não tem valor, e aparece como "sem leitura", nunca como zero.
- GPU: ocupação que o driver informa pelo IOKit. O macOS não a separa por programa.
- Disco: espaço livre na conta do Finder, que inclui o que o sistema apaga sozinho. Lido a cada 30 s.
- Cada processo conta para um dono só. O dono vem de `responsibility_get_pid_responsible_for_pid`, a mesma informação do Monitor de Atividade. Não é API pública: se sumir, vale a relação de pai e filho.
- O que pertence a sessão ou órfão não entra no peso do app. App fora do Dock só aparece a partir de 100 MB. O que não tem app vai para a linha "Segundo plano".
- "Segundo plano" abre em programas e simuladores ligados, cada um com a ação dele. O mesmo programa rodando em duas pastas vira dois itens, com o nome da pasta na linha e na pergunta. Ficam fora da conta, só citados no rodapé: processos do macOS, extensões que ele reabre sozinho, terminais e o que está aberto neles, o que um app ou uma sessão abriu, e tudo o que sustenta um terminal, uma sessão ou um app. O `login` de cada terminal é do sistema e não aparece na leitura, então a subida até quem o abriu passa por ele. Sem isso, o programa que segura todos os terminais do Orca parecia vazio.
- A máquina virtual do Docker segura memória além dos containers (medido em 30/12/2026: 15 GB reservados para 6 GB em uso). A diferença ganha linha própria, que abre em: cada stack, a memória guardada, com "Reiniciar", e o Docker inteiro, com "Encerrar".

### Dentro de cada linha

- Clicar numa linha mostra os processos dela, um a um. A classificação lê os argumentos na memória e guarda só o que o processo é: eles podem ter senha e não chegam à tela, ao JSON nem à IA. Programa que já não está no disco aparece só com o nome e não pode ser encerrado, porque o caminho dele vem de um texto que ele mesmo escreveu.
- Navegador: página, extensão, vídeo, rede e outras peças. O sistema não diz qual processo é de qual aba. Navegador aberto sem janela por outro programa, em geral um teste automático, conta inteiro numa linha própria, no topo.
- Sessão: o agente com as peças dele, as ferramentas (MCPs) e os comandos que ele deixou rodando.
- Simulador ligado: os apps que você abriu nele. Os processos do próprio iOS ficam de fora.
- Só dá para encerrar página de navegador, navegador sem janela, ferramenta ou comando de sessão, programa aberto por um app, app de simulador, órfão e filho de programa. Janela de app que não é navegador fica de fora, porque ficaria em branco. Também fica de fora tudo o que sustenta uma sessão, um terminal aberto ou a própria Ronda, e o programa que carrega um agente sem ser sessão, como o Codex que o chat do Orca mantém aberto.
- Do que se tratava a sessão: assunto, último pedido, onde parou e branch, lidos do último 1 MB da conversa (8 MB se não bastar) só quando a linha está aberta. Medido em 30/12/2026: assunto e último pedido ficam nos últimos 31 KB, mesmo em arquivo de 1,5 GB. Mensagens internas, de ajudantes e de aviso ficam de fora.
- Abas do navegador (Chrome, Brave, Edge, Vivaldi e Chromium): título e site, pelo AppleScript, falando com o processo pelo número dele, para não pegar um navegador de teste. O macOS pede a permissão uma vez, só depois do clique em "Ver abas". O app não tem assinatura de desenvolvedor, então pode pedir de novo ao reinstalar. Abas anônimas são só contadas.

### Quem está crescendo

- Sessão, app ou programa cuja memória subiu pelo menos 500 MB e 50% nas últimas 6 horas e não voltou ganha uma seta âmbar e "cresceu 1,1 GB em 2 h" no começo da linha, e conta em "para olhar". O botão é o de sempre.
- Compara o menor peso dos últimos 5 minutos com o menor de antes, para um pico de compilação não contar. Os 10 primeiros minutos do programa ficam de fora, porque todo programa cresce ao abrir. Estável por 6 horas, o tamanho novo vira o normal.
- As leituras, uma por minuto, ficam só na memória da Ronda: ao reabrir o app a contagem recomeça.

### Trabalho esquecido

- Worktrees com arquivos sem commit ou commits fora da main, sem processo dentro, em que ninguém mexe há mais de 3 dias. Vêm da mais antiga para a mais nova, com o botão e a lixeira da linha do projeto. Projeto poupado fica de fora.
- "Mexer" é o mais novo entre a criação da worktree, o commit atual e os arquivos soltos. Abrir a pasta ou atualizar a main não conta. A mesma data ordena as worktrees por tempo parado.

- A folha de qualquer worktree mostra a última conversa do Claude que aconteceu nela, de qualquer conta, e o botão Retomar a abre no terminal. O texto fica só na tela. Conversas do Codex ficam de fora: achá-las pela pasta depende do banco interno dele.

### Disco

O clique no mostrador Disco, ou na linha Disco da lista, abre o que ocupa espaço fora das worktrees. **É a exceção à regra da Lixeira: o que sai por aqui não tem volta.** Por isso sai um item por vez, sempre com pergunta, relido no clique, e nada entra em lote, em regra nem na conversa com a IA.

| Item | Ação |
|---|---|
| Cache do npm | `npm cache clean --force`, na pasta medida. Espera se houver instalação em curso |
| Simuladores | `simctl delete`, só desligado e sem uso desde a leitura. Os mais parados vêm primeiro, contando de quando ligou ou desligou |
| Imagens do Docker | `docker image rm` pelo nome, sem forçar. Só a que nenhum container usa, nem parado. A criada por último de cada nome fica de fora, porque quem remove os containers ao parar, como o Supabase, volta a precisar dela. As que algum projeto pede, no compose, no Dockerfile ou nas versões guardadas em `supabase/.temp`, ficam recolhidas à parte, com o nome dele, e são relidas no clique. Versão em variável sem valor vale para qualquer uma daquela imagem, na dúvida; o `.env` não é lido, porque guarda senhas. Só as pastas de projetos são vistas, e com uma delas tirada, vazia ou sem leitura a Ronda não garante que ninguém pede a imagem. O Docker não guarda o último uso: a data é a de quando a imagem chegou ao Mac. A pergunta e o histórico trazem todos os nomes completos |
| Versões do iOS e Lixeira | Só o tamanho e um botão para o lugar certo |

- Fora: volumes do Docker (guardam bancos), pnpm (projetos podem depender do que ele guarda), Yarn, Homebrew, caches de apps e conversas dos agentes.
- "Liberou até": o Docker devolve o espaço aos poucos, e parte pode ser compartilhada.

### Portas em uso

- TCP em escuta, lido direto do sistema a cada amostra (2 ms para 646 processos em 30/12/2026). Ficam de fora as portas de 49152 em diante, que o macOS sorteia para uso interno, a menos que um container as publique, e as de processos que só o administrador pode ler.
- Cada porta traz o botão e a pergunta de quem a ocupa: o comando dentro da sessão, o container, o programa em segundo plano ou o app. Sem dono conhecido, a linha explica. As portas 5000 e 7000 costumam ser do Receptor AirPlay, que se desliga nos Ajustes.
- "Aberta na rede" quer dizer que ela não escuta só neste Mac.

### Docker

- CLI do Docker (`docker ps` e `docker stats --no-stream`, saída em JSON). Sem Docker rodando, a seção some sem erro.
- Stack é o valor do label `com.docker.compose.project`. Parar a stack é parar todos os containers com esse label.
- O caminho do projeto vem do label `com.docker.compose.project.working_dir` ou, no Supabase, de `com.supabase.cli.workdir`. Verificado em 29/12/2026.
- Memória e CPU por container e somadas por stack.

### Worktrees

- Pastas de projetos: a cada varredura, a Ronda acha sozinha as pastas da pasta pessoal que têm algum repositório git até três níveis. Em Ajustes dá para tirar uma delas ou adicionar outra, e a escolha fica guardada. Tirar só faz a Ronda parar de olhar, e o projeto marcado para nunca ser sugerido continua protegido.
- Mesa, Documentos e Downloads não entram sozinhas, porque olhar lá faz o macOS pedir permissão. A pasta pessoal inteira não é aceita.
- Descoberta: repositórios git até três níveis dentro dessas pastas, depois `git worktree list --porcelain`.
- Estado de cada worktree que não é a principal:

| Estado | Regra | Ação |
|---|---|---|
| Morta | Teve commits próprios, o conteúdo já está na branch padrão, não há arquivo solto nem processo dentro dela | Apagar |
| Estado desconhecido | Rebase ou merge em andamento, worktree bloqueada (`git worktree lock`), submódulos baixados, pasta ausente, leitura do git que falhou, HEAD que mudou durante a leitura, trabalho escondido do `git status` (ver abaixo), commits antigos no histórico, repositório sem `origin` ou sem branch padrão detectável | Revisar |
| Concluída com sessão aberta | Igual à morta, mas ainda há sessão ou processo com cwd nela | Encerrar e apagar |
| Vazia | Nunca recebeu commit, não tem arquivo solto nem processo dentro (com processo, conta como viva) | Apagar. Nas primeiras 24 h aparece como "criada há pouco": o botão não ganha destaque e ela fica fora dos lotes |
| Trabalho sem commit | Há arquivos soltos, com ou sem commits anteriores | Revisar |
| Viva | Tem commits que ainda não estão na branch padrão | Revisar |

- "Teve commits próprios" vem de um PR mergeado da branch ou, na falta dele, do reflog. "Vazia" exige que a ponta da branch seja ancestral da branch padrão (`git merge-base --is-ancestor`) e que não exista PR. Sem isso, uma worktree recém-criada pareceria morta, porque o conteúdo dela é igual ao da main.
- "Conteúdo já está na branch padrão" não pode depender de `git branch --merged`, porque merge com squash não preserva os commits. A regra é: o merge simulado da branch na `origin/<padrão>` (`git merge-tree --write-tree`) termina com código 0 e produz a mesma árvore da `origin/<padrão>`. O código de saída é obrigatório, porque com conflito o comando também imprime uma árvore. Testado em repositório temporário em 29/12/2026: squash dá código 0 e árvore igual.
- Se a main mexeu nos mesmos trechos depois do squash, o merge simulado dá conflito (código 1, também testado) e a worktree pareceria viva para sempre. Nesse caso vale o segundo sinal: PR mergeado na branch padrão, vindo do próprio repositório, cujo último commit (`headRefOid`) contém a ponta local da branch, ou seja, sem commits locais depois dele.
- HEAD destacado segue as mesmas regras: com o commit na branch padrão, é morta. Nunca é vazia, porque sem branch não dá para saber se já teve commits, mas nas primeiras 24 h vale a mesma regra da vazia: "criada há pouco", sem destaque e fora dos lotes.
- Terminal parado no prompt dentro da worktree não conta como uso, mesmo com o inshellisense no meio. Ele não é fechado: a pasta muda de lugar com ele e volta no desfazer.
- O estado depende de `origin` atualizado. O app roda `git fetch` do repositório ao abrir o popover, no máximo uma vez a cada 10 minutos, e mostra a idade do último fetch quando passar disso.
- Trabalho escondido do `git status`, encontrado nas revisões da fase 0 e coberto por teste. Qualquer um destes casos torna a worktree desconhecida:
  - arquivo editado com `--skip-worktree` ou `--assume-unchanged`;
  - outro repositório dentro da pasta, comum ou bare, em qualquer nível (menos os clones que SwiftPM e Xcode baixam sozinhos), ou alguma pasta que não pôde ser lida;
  - commit que só existe no histórico do HEAD da worktree, fora de qualquer branch, inclusive o atual com HEAD destacado, que precisa de uma ref: histórico de branch expira. Ele some quando o registro dela sai do repositório;
  - submódulo baixado, ou desativado com histórico ainda na pasta git da worktree.
- Commit que ficou para trás no histórico (por rebase, amend ou troca de branch) não impede: a worktree não é apagada em um clique, mas pode sair com pergunta. Antes de mover a pasta, a Ronda cria um commit de apoio em `refs/ronda/<id>` com esses commits, o atual quando nem branch nem a main o seguram e o que está preparado para commit. Sem isso o `git gc` apagaria tudo depois que o registro sai, o que foi reproduzido na revisão de 30/12/2026. Restaurar remove a ref; se a pasta não voltar, ela fica no repositório (`git for-each-ref refs/ronda`). Reconhecer versão antiga pelo título ou por `git cherry` foi descartado: um amend com mais conteúdo passaria por antigo.
- Lugar seguro para um commit é branch, tag ou branch remota. Stash e `refs/original` não contam, porque somem sem aviso.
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
- Diretório dentro de uma pasta de projetos que não é de nenhum repositório agrupa pela pasta de primeiro nível.
- O que não casa vai para "Sem projeto".

## Ações

| Ação | Como | Salvaguarda |
|---|---|---|
| Parar stack | `docker stop` nos containers do label | Mostra progresso; não remove containers nem volumes; desfazer sobe os mesmos containers |
| Fechar sessão (na v1, "Hibernar") | Guarda ID, cwd, conta, nome e última atividade no histórico. Depois encerra a árvore de processos percorrendo por processo pai (TERM, e KILL para o que sobrar), porque filhos como `zsh` rodam em grupo próprio e sobrariam como órfãos. Ficam de fora o `claude daemon` e outras sessões. Confere o início do processo contra o arquivo da sessão para não acertar um PID reutilizado | "Retomar" abre `claude --resume <id>` numa aba do iTerm, na mesma pasta e conta. Sem o iTerm, abre no Terminal. Sessão ocupada, com comando aberto ou sem retomada pede confirmação. A que mantém outra em segundo plano não tem botão |
| Apagar worktree morta ou vazia | Pasta para a Lixeira e registro retirado do git | Estado recalculado antes e conferido depois de mover; a branch continua existindo; arquivos ignorados pedem confirmação; desfazer restaura da Lixeira |
| Apagar só a pasta | Lixeira na linha de toda worktree que ainda tem trabalho, ao lado de "Revisar", e na folha quando não há arquivo solto | Sempre pergunta, dizendo quantos arquivos sem commit vão junto, onde ficam os commits, quantos commits antigos ficam guardados e o que há fora do git. Recusa, com o motivo, quando há commit que só existe nela, outro repositório dentro, submódulo, operação do git em andamento, conflito não resolvido, bloqueio ou processo aberto. Se o número de arquivos soltos mudou, pede para conferir de novo. A pasta vai para a Lixeira; desfazer restaura tudo, inclusive os arquivos soltos |
| Fechar app | Pedido de saída igual ao ⌘Q, em app do Dock ou da barra de menu | Nunca força. App com sessão de agente dentro e app de barra de menu pedem confirmação. Serviço que outro programa mantém e app do macOS que o sistema reabre só explicam o motivo. Se ele continuar aberto, nada vai para o histórico. Desfazer abre de novo |
| Encerrar o Docker | `docker desktop stop`, que espera os containers pararem | Sempre pergunta, com quantos containers param e quantos temporários são apagados. Relê os containers antes de agir e pergunta de novo se mudaram. Só no Docker Desktop. Desfazer abre o Docker de novo; as stacks, o usuário sobe |
| Reiniciar o Docker | `docker desktop restart` e, em seguida, `docker start` nos containers que estavam no ar | Sempre pergunta. Confere se o comando fala com o Docker deste Mac, e se os containers ficaram no ar. Os temporários são apagados. Espera outra ação em curso no Docker. Parando no meio, o histórico permite subir os containers |
| Encerrar programa em segundo plano | Pedido de saída quando é um app, TERM nos outros | Sempre pergunta, com o número de processos. Nunca força. Avisa se o macOS o abrir de novo |
| Desligar simulador | `simctl shutdown` | Sempre pergunta. Desfazer liga de novo |
| Encerrar um processo de dentro de uma linha | TERM nele e nos que ele abriu | Sempre pergunta, dizendo o que para de funcionar. Antes de agir relê tudo, com o mesmo início, caminho e classificação, e recusa se ele passou a sustentar uma sessão ou um terminal. Espera a ação da linha de fora terminar. Nunca força. Sem desfazer |
| Parar um container | `docker stop` só nele | Pergunta quando a stack tem outros containers ou quando ele é temporário. Desfazer sobe o mesmo container |
| Fechar aba | Pelo AppleScript, na aba escolhida | Sem pergunta, porque ⇧⌘T no navegador reabre. Confere se a aba ainda está no mesmo site e se ela fechou mesmo. No histórico entra só "Aba do navegador" |
| Liberar o que está parado | Sessões e stacks paradas além do prazo das regras (24 h, se o usuário não mudar) e worktrees já na main ou vazias há mais de 24 h, de todos os projetos que não foram poupados | Mostra a lista antes, e o usuário desmarca o que quiser. O que voltou a ser usado sai da lista antes de rodar. O que tem risco fica de fora, com o motivo |
| Encerrar projeto | As três primeiras para o projeto | Também mostra a lista e deixa desmarcar. Pula worktrees vivas, com trabalho sem commit e de estado desconhecido, e lista o que pulou |

Toda ação recalcula o estado do item antes de executar, porque o popover pode estar desatualizado.

### Regras de limpeza

- Dizem quando algo entra em "Liberar o que está parado". Nada roda sozinho, não há notificação e nenhuma trava afrouxa: o clique confere tudo de novo, pelo prazo com que o item entrou.
- Prazos de 4 h, 8 h, 1 dia ou 3 dias, um para sessões e um para stacks. Um não depende do outro. O padrão dos dois é 1 dia.
- Sessão conta da última atividade. A que espera resposta aparece como "esperando você" e fica fora do lote.
- Stack conta do tempo no ar, sem sessão ativa no projeto nesse tempo e sem CPU relevante. O Docker não diz o último uso, e antes de 1 dia isso não basta: ela pode estar servindo só ao navegador. Num prazo menor, ela só entra se a Ronda viu a rede de todos os containers parada pelo prazo inteiro. Sem isso, vale 1 dia. A que voltou a ser usada dentro do prazo sai da sugestão, mesmo no ar há dias.
- O botão "Parar" da linha também relê a rede quando a stack aparece parada por um prazo menor que 1 dia. Se ela andou, ou se não deu para ler, pergunta antes.
- Rede parada não é o mesmo que sem uso: um `docker exec` ou um container que só mexe em disco não aparecem nela. Por isso CPU e sessões do projeto também contam. O tempo com o Mac dormindo conta como parado.
- A rede vem do contador exato da API do Docker, no socket local, só leitura, a cada 5 min e de novo no clique. O do `docker stats` é arredondado e esconderia um uso pequeno. Só é lido com prazo menor que 1 dia. Stack cujos containers conversam entre si o tempo todo nunca fica com a rede parada e continua no prazo de 1 dia.
- Projeto poupado: sessões, stacks, worktrees e tarefas concluídas dele não são sugeridas nem contam em "para olhar". Os botões de cada linha continuam, e o aviso de quem está crescendo também, porque não é sobre limpeza.
- O ícone da barra não acende por prazo menor que 1 dia, e a métrica diária usa sempre 1 dia.
- Worktree não tem prazo: sai da frente assim que o trabalho chega à main.

### Fechar tarefa

Uma tarefa é uma worktree mais o que está pendurado nela: sessões com cwd dentro dela e stacks cujo caminho de projeto é o dela.

1. Para cada worktree com branch enviada, o app consulta o PR pelo `gh` (com cache e só com o popover aberto). O nome de branch que nunca foi enviada não sai da máquina.
2. O cartão "Tarefa concluída" aparece quando a worktree está no estado "morta" ou "concluída com sessão aberta" e ainda há sessão ou stack pendurada nela. Com PR, mostra o número e há quanto tempo foi mergeado. Sem PR, vale a prova pelo conteúdo ("já na main"). Nome de branch igual não basta, porque nomes são reutilizados.
3. Antes de tocar em qualquer coisa, a worktree é conferida: fechar a sessão para depois não poder apagar a pasta seria à toa. Um clique fecha as sessões, para as stacks da worktree e apaga a worktree, nessa ordem, mostrando cada passo.
4. Se algum passo falhar, os seguintes não rodam e o cartão mostra onde parou.

Sem `gh` autenticado, só se perde a prova pelo PR. O resto do app segue normal.

Toda ação entra num histórico local (o que foi encerrado, quando, e como retomar). É o que sustenta a confiança para clicar.

## IA

A IA explica, prioriza e transforma pedido em ação. Decidir o que está morto continua sendo regra fixa do app, nunca julgamento da IA.

### Isolamento da chamada

Sem cuidado, `claude -p` sobe como agente completo, com as ferramentas e os MCPs do usuário (WhatsApp, Gmail, Slack). Um nome de branch, de arquivo ou de sessão com texto malicioso poderia fazer o próprio conselheiro agir antes de responder. Por isso:

- Claude: `--safe-mode`, `--setting-sources ""`, `--tools ""`, `--strict-mcp-config`, `--disable-slash-commands` e `--no-session-persistence`. Sem ferramentas, MCPs, hooks, plugins, skills nem configurações do usuário. Medido em 30/12/2026: nenhum processo filho, 5 a 7 s com o estado real da máquina. Do usuário, entram no pedido o e-mail da própria conta e a pasta de trabalho da Ronda, que leva o nome de usuário do Mac. Os dois são postos pelo próprio agente. `--bare` não serve, porque exige chave de API.
- Codex: `--sandbox read-only` não basta. No teste ele leu um arquivo fora da pasta de trabalho, e listou Gmail, Google Drive e outros conectores da conta entre as ferramentas. A Ronda desliga cada um desses recursos com `--disable`, e com isso o mesmo teste não leu nada. Recurso que uma versão nova não reconheça dá erro, e a pergunta falha em vez de sair sem a proteção. Além disso, resposta que tenha usado qualquer ferramenta é descartada.
- O pedido vai pela entrada padrão, nunca nos argumentos, que outros processos leem.
- O processo recebe só o ambiente mínimo. Uma chave de API herdada do terminal mudaria a conta e a cobrança. Vale a conta padrão, `~/.claude`.
- Os dois rodam numa pasta fixa e sem projeto, `~/Library/Application Support/Ronda/ia`, para nenhum `CLAUDE.md` ou `AGENTS.md` de repositório entrar. O `~/.codex/AGENTS.md` do usuário entra no pedido do Codex.
- O que a Ronda abre não aparece na lista de sessões.
- O texto da resposta é mostrado como texto puro, sem links clicáveis, sem caracteres de controle ou que invertem a leitura e com tamanho limitado.
- Nada que venha da IA, do git ou de nome de sessão é interpolado em string de shell. Todo comando é executado com lista de argumentos. A exceção é retomar uma sessão, que digita uma linha no shell do usuário: id, conta e pasta são validados e a pasta vai entre aspas.

### O que sai da máquina

- Vai: nome de projeto, sessão, branch, stack e app, com peso, CPU, estado em texto, se está em uso, se sai sem perda e a ação que o app oferece. Também os mostradores, os MCPs repetidos e os órfãos, só com nome e peso, e as portas em uso, só com número e nome do programa. Das regras de limpeza vão os prazos e quais projetos são poupados.
- Não vai: caminho de projeto, linha de comando, variável de ambiente, pid, conta, id de conversa e nome de arquivo. Dos arquivos fora do git vai só a contagem. Os itens levam ids opacos, que só valem naquela conversa.
- Também não vai nada do que aparece ao abrir uma linha: processos de dentro, trechos da conversa, títulos e sites das abas. Trechos e abas existem só na tela, enquanto a linha está aberta: não entram no retrato, no JSON do `ronda-cli` nem no histórico.
- O nome de uma sessão é o título da conversa, e pode dizer sobre o que ela é. A tela avisa, antes da primeira pergunta, o que vai e para onde.

### Conversa

1. "Pergunte ou peça algo à Ronda" fica no pé da lista e abre a conversa (⌘K). Vazia, ela oferece três perguntas prontas.
2. O usuário pode tirar dúvida ("perco a conversa se fechar?") ou pedir ("libera o que está parado"). Uma pergunta por vez, e dá para parar. Esc para a pergunta em curso e, sem ela, volta para a lista.
3. Cada pergunta leva um retrato novo e as três últimas trocas, para a IA não responder sobre um estado que já mudou.
4. A IA não escolhe a ação. Ela aponta até cinco itens do retrato e diz o motivo, e cada item tem uma ação só, a do botão dele na lista. Id que não foi enviado, repetido ou sem ação é descartado. Pode apontar também o lote "Liberar o que está parado" e uma tarefa concluída. Quando o usuário pede, propõe uma regra de limpeza, num cartão que só vale depois do clique.
5. O cartão mostra estado, risco e botão lidos do app na hora, e o motivo da IA à parte. O clique passa pelo mesmo caminho da lista, com a mesma pergunta quando há risco. Nada roda sem clique, e só a última resposta tem botões.
6. Item encerrado pelo cartão continua dizendo o que houve e como desfazer.
7. `claude -p` com o Sonnet em esforço baixo, limite de 20 s. Se falhar, `codex exec`, limite de 40 s, com aviso na tela. Depois de uma falha, as perguntas dos 5 minutos seguintes vão direto ao Codex.
8. A conversa fica na memória até "Nova conversa" ou o app sair, mesmo com o popover fechado. A saída do agente passa por um arquivo temporário só do usuário, que perde o nome no disco antes de o agente abrir: some sozinho, mesmo se o app cair.

### Levar para a main

1. "Revisar", na linha de toda worktree com trabalho pendente ou sem veredito, abre a folha dela. A que já está na main e ainda tem processo aberto continua com "Abrir".
2. A folha compara o conteúdo de cada arquivo solto, sem IA: quantos já estão iguais na main, quantos se repetem em outra worktree do projeto e quantos só existem ali. Diz se a repetição está em commit ou também solta, porque a solta some se a outra pasta for limpa. Mostra também os commits fora da main.
3. "Levar para a main com IA" abre uma sessão do Claude na worktree, numa aba do iTerm (ou no Terminal, sem ele), em modo de plano e com esse diagnóstico como pedido. O plano é lido, ajustado e aprovado por lá. A Ronda não faz commit nem push.
4. A conta é a da última conversa na pasta ou no projeto, aparece na folha e pode ser trocada. Sem conversa anterior, a Ronda pergunta antes de abrir. Também pergunta se já há sessão aberta ali, e recusa se ela estiver trabalhando.
5. Com o trabalho commitado e enviado, a worktree muda de estado sozinha na próxima varredura.

O plano não é mais feito dentro do app, como previa o protótipo: as worktrees reais têm até 188 arquivos e 3 MB, a sessão enxerga o projeto inteiro e o código deixa de sair por um segundo caminho. Em troca, ela sobe com os MCPs, hooks e permissões de sempre do usuário, e "confirme antes do push" é um pedido, não uma trava. O texto do pedido fica num arquivo da pasta de dados da Ronda, para o shell não interpretar nada dele. O arquivo é apagado quando a Ronda abre, ou no pedido seguinte, se já tiver mais de um dia.

### Descartar arquivos

1. Fica num ícone secundário e sempre pergunta, dizendo quantos são e quantos só existem ali.
2. Relê tudo e recusa se um arquivo, a branch ou o commit mudou desde a folha, se há processo, sessão ou stack na pasta, operação do git no meio, versão preparada diferente do arquivo ou nomes que só diferem em maiúsculas.
3. Os arquivos são movidos, e não copiados, para `descartes/` na pasta de dados da Ronda. Entre copiar e apagar, a gravação de outro programa se perderia. Só depois o git volta os rastreados ao último commit, sem rodar hooks e sem sobrescrever o que alguém tenha gravado nesse intervalo. Se algo falhar no meio, tudo volta. Se nem a volta der certo, a ação fica no histórico como falha, com a cópia guardada e "Restaurar" disponível.
4. Arquivos ignorados, como `.env`, não são tocados.
5. "Restaurar", no histórico, devolve bytes, permissão de execução e links. O que estava preparado volta sem preparo. Arquivo editado depois do descarte fica como está, e a versão guardada continua guardada. Pode ser repetido.
6. "Restaurar" precisa da worktree no mesmo lugar e na mesma branch. Se não estiver, a mensagem diz em que pasta a cópia está.
7. Quando o registro deixa de estar entre as 200 ações mais recentes, a cópia vai para a Lixeira. A Ronda nunca a apaga em definitivo.

Não há opção de stash, que só esconderia o lixo.

## Interface


- Ícone na barra de menu com ponto de estado: âmbar quando há mais de 1 GB liberável, verde quando não há. Pressão de memória alta também acende o âmbar. Swap não entra no gatilho: hoje há 5,8 GB de swap com 62% de memória livre, e o alerta ficaria aceso à toa.
- O radar do ícone dá uma volta a cada 5 s, com o ponto parado. O giro é do Core Animation: refeito pelo app, custaria 15% de um núcleo. Fica parado em pouca energia, com "Reduzir movimento" ligado e nas telas sem foco, onde o macOS só mostra uma cópia.
- Sem notificações na v1. O app só fala quando é aberto.
- Topo: quatro mostradores com a porcentagem no centro. A cor vai do verde (até 55%) ao âmbar (78%) e ao coral (92%), sem degrau. Pressão de memória acusada pelo macOS sobe a cor mesmo com porcentagem baixa. Passar o mouse, ou clicar, abre a explicação: o que a medida é, no que afeta, os últimos 15 minutos e quem mais usa.
- "Dá para liberar até": o total do que está parado sem risco, com "Rever". Some quando não há nada. O "até" é porque o peso inclui memória comprimida ou em disco, e porque o Docker pode segurar a parte dele.
- "Tarefa concluída" aparece em qualquer agrupamento. "Encerrar projeto" só na vista por projeto.
- Lista: agrupada por projeto, provider (Claude, Codex, Grok, Docker, worktrees e máquina), tipo, ou sem grupo, e ordenada por memória, CPU, disco ou tempo parado. A escolha fica guardada. Por projeto, a máquina vem por último, porque o que dá para encerrar está nos projetos. Dela aparecem os 5 maiores. Nos outros agrupamentos aparecem os 8 maiores, ou 40 sem grupo, e o resto recolhe.
- Todo grupo abre e fecha pelo título, e a escolha fica guardada. Recolhido, mostra o peso, a presença das sessões e, por extenso, o que há nele: "3 para olhar" em âmbar, ou "2 podem sair" em menta.
- Cada linha tem ícone do tipo, título, estado, uma ação e o valor da medida escolhida com barra proporcional. A que tem algo dentro mostra uma seta ao lado do título, e clicar em qualquer ponto dela abre, inclusive nos cartões da conversa com a IA. Clicar numa worktree abre a folha.
- Aberta, a linha mostra primeiro o que dá para encerrar. As peças que só se explicam ficam juntas numa linha recolhida ("mais 14 que fazem parte dele"), para não virar uma parede de "Ver".
- Bolinha é presença, para saber se dá para fechar: menta com halo, há algo rodando agora; âmbar, aberta e sem nada rodando; anel cinza, sem uso além do prazo das regras. Vale para sessões, stacks e worktrees em uso. Sem como saber, não há bolinha.
- Símbolo é veredito: visto em menta, pode sair; exclamação em âmbar, pede uma olhada.
- Cor quer dizer estado, e só isso. No que não é bolinha, menta pode sair, âmbar pede uma olhada, coral falhou. Ícones, barras e títulos são neutros. A menta aparece também na marca e no que é da IA (faísca e campo de pergunta).
- Toda linha tem botão. Onde não há o que encerrar com segurança, ele explica ("Ver") ou mostra a pasta no Finder ("Abrir"). Esses dois nunca são sugeridos pela IA.
- "MCPs repetidos" fica recolhido. O botão encerra todas as cópias de uma vez, e clicar na linha mostra cada uma, com o nome da sessão que a usa. Encerrar pergunta antes, dizendo quais sessões podem ficar sem a ferramenta e quais estão trabalhando.
- Hierarquia de ação: só a ação recomendada (item comprovadamente seguro de encerrar) ganha botão destacado. As demais ficam em cinza. Item sem pendência fica recolhido numa linha por projeto ("1 sessão e 2 worktrees sem pendência") e, aberto, aparece esmaecido. Projeto só com itens assim ocupa uma linha. Com o popover aberto as linhas não trocam de lugar; a ordem por peso é refeita ao abrir.
- Pergunta, andamento e retorno aparecem na própria linha, nunca em alerta. A linha vira confirmação com o que foi liberado e um link para desfazer (subir a stack de novo, retomar a sessão, restaurar a worktree), e some depois de alguns segundos. O histórico, no topo (⌘Y), mantém o desfazer.
- Folha da worktree: caminho de volta, branch, projeto e estado; total de arquivos com uma barra do que só existe ali, do que se repete, do que já está na main e do que foi apagado; commits fora da main; arquivos separados em alterados, novos e apagados, dobrados por pasta quando são muitos. As ações ficam numa linha só, sempre à vista: "Levar para a main com IA" como principal e, como ícones com dica, terminal, Finder e descartar.
- Conversa: fluxo único de mensagens, com cartões de ação dentro da conversa, sugestões de pergunta em um toque e campo de texto sempre visível. O rodapé do popover é o próprio campo de pergunta, com atalho ⌘K.
- O popover tem a mesma altura em todas as telas. A janela da barra de menu não encolhe com o conteúdo, e a sobra ficava transparente.
- Leitura que falhou acende um triângulo no topo. Passar o mouse, ou clicar, diz qual repositório e por quê.
- Dica ao passar o mouse é desenhada pela própria Ronda, porque a do macOS não aparece de forma confiável num app que nunca vira o ativo. Com uma dica dentro da outra, vale a de dentro.
- Tema fixo escuro, cores só via `Theme`. Tipografia do sistema, com a versão arredondada em títulos e números. Cantos bem arredondados, botões em pílula e ícones em círculo.

### Painel no iPhone

- Desligado de fábrica. A chave em Ajustes sobe o servidor, só neste Mac, e publica o endereço na rede do Tailscale. Desligar desfaz os dois. O desenho e a segurança estão em `plano-painel.md`.
- É outra tela para o mesmo motor: a ação em curso e o retorno são os mesmos nos dois lugares. A pergunta é de quem a abriu, e fechar uma tela não dispensa a da outra.
- Pelo celular, só o botão cheio age num toque. O resto pergunta, mesmo o que no Mac não pergunta.
- Pelo celular não se encerra nada que contenha um processo do Tailscale ou da Ronda. O Orca avisa que a sessão remota cai.
- O histórico marca o que foi feito pelo iPhone.

## Custo do próprio app

- Com o popover aberto, processos e sessões atualizam a cada 2 s. O Docker tem cadência própria, porque `docker stats --no-stream` leva cerca de 2 s com 12 containers: o app mantém um `docker stats` contínuo enquanto o popover está aberto.
- O app resolve o caminho absoluto de `docker`, `gh`, `claude`, `codex` e `git` na inicialização, porque app gráfico não herda o PATH do terminal. Ferramenta ausente desliga só o recurso que depende dela.
- Com o popover fechado, uma amostra leve por minuto para o ponto do ícone, sem `git` e sem `du`.
- Varredura de worktrees ao abrir o popover, com cache.

## Erros

- Docker ausente ou parado: seção oculta.
- Repositório sem `origin` ou sem branch padrão detectável: worktree marcada como "estado desconhecido", sem botão de apagar.
- Falha em ação: mensagem na própria linha com a saída do comando, e o item permanece.
- Leitura dos arquivos falhou, por conflito ou repositório dentro: a folha avisa e só oferece abrir a pasta.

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
