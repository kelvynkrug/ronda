# Ronda: plano de implementação da v1

Acompanha `docs/spec-v1.md`. Cada fase termina com algo que roda e pode ser conferido na máquina real. Nenhuma fase depende de decisão em aberto.

Molde: um app anterior. Reaproveitar de lá o `scripts/build-app.sh`, o `packaging/Info.plist` e o padrão `Theme` e `MenuBarIcon`, adaptando nomes. Não copiar Sparkle nem `release.sh`.

Regras de trabalho: Swift 6 com concorrência estrita, zero dependências, PT-BR em UI e mensagens, cores só via `Theme`, sem commit sem pedido.

## Fase 0: snapshot pela linha de comando

Objetivo: `swift run ronda-cli snapshot --json` imprime o estado real da máquina, agrupado por projeto.

| # | Tarefa | Arquivos | Pronto quando |
|---|---|---|---|
| 0.1 | Esqueleto SwiftPM com biblioteca, CLI e target de teste (`RondaApp` entra na 1.1) | `Package.swift`, `Sources/RondaEngine`, `Sources/ronda-cli`, `Tests/RondaEngineTests` | `swift build` e `swift test` passam vazios |
| 0.2 | Modelo de dados, todo `Codable` e `Sendable` | `Snapshot.swift` | Teste de ida e volta em JSON |
| 0.3 | Executor de comandos com timeout, captura de saída e lista de argumentos (nunca string de shell). Resolve na inicialização o caminho absoluto de `git`, `docker`, `gh`, `claude`, `codex` e `orca` | `Shell.swift`, `Tools.swift` | Teste com `echo`, com comando que estoura o tempo e com ferramenta ausente; a CLI roda com `env -i` e ainda acha as ferramentas |
| 0.4 | Processos: lista, `phys_footprint`, cwd, início, pai | `ProcessCollector.swift` | Memória de 3 processos bate com o Monitor de Atividade |
| 0.5 | Sessões: casa processo `claude`/`codex` com `sessions/<pid>.json` de cada pasta de configuração, com todos os campos opcionais e conferência do início do processo; soma a árvore de filhos por processo pai; marca comando repetido entre sessões | `SessionCollector.swift` | Todo processo `claude` aparece, com ou sem arquivo; teste com fixture dos estados `idle`, `busy`, `shell`, `waiting` e tipo `bg`; `exemplo mcp` aparece como repetido |
| 0.6 | Docker: parser de `docker ps` e `docker stats` em JSON, agrupado por label de stack, com caminho do projeto. O parser já aceita a saída contínua do `docker stats`; o processo contínuo entra na 1.4 | `DockerCollector.swift` | Teste com fixture; soma da stack padaria bate com `docker stats` |
| 0.7a | Worktrees: descoberta de repositórios e parser de `worktree list --porcelain` (inclui bloqueada e HEAD destacado), sempre com `GIT_OPTIONAL_LOCKS=0` | `WorktreeCollector.swift` | Teste com fixture do porcelain |
| 0.7b | Fatos de cada worktree: arquivos soltos, ignorados relevantes, merge simulado com código de saída, ancestralidade, rebase ou merge em andamento, submódulos | `WorktreeFacts.swift` | Testes em repositórios temporários |
| 0.7c | Classificador puro: fatos mais PR entram, estado sai | `WorktreeState.swift` | Matriz de testes: squash, squash com a main evoluindo no mesmo trecho, branch sem commit, commits locais depois do merge, HEAD destacado, bloqueada, sem `origin`, nome de branch reutilizado |
| 0.7d | Política de `git fetch`: ao pedir, no máximo a cada 10 minutos por repositório | `FetchPolicy.swift` | Segundo pedido dentro da janela não roda fetch |
| 0.8 | Tamanho em disco em segundo plano com cache | `DiskUsage.swift` | Segunda chamada responde na hora |
| 0.9 | Agrupamento por projeto | `ProjectGrouper.swift` | Teste: worktree em `/private/tmp` cai no projeto certo; stack cai pelo label de caminho |
| 0.10 | Órfãos pela regra da spec | `OrphanCollector.swift` | O script de suporte e o `mysqld` aparecem; processos do sistema não |
| 0.11 | CLI `snapshot` com `--json` e saída em tabela | `ronda-cli/main.swift` | Conferência manual contra `ps`, `docker stats` e `git worktree list` |
| 0.12 | Linha de base da métrica: a CLI conta os itens vencidos e grava um registro por dia | `ronda-cli/main.swift`, `Baseline.swift` | `ronda-cli baseline` gera a contagem de hoje |

Riscos da fase: `proc_pidinfo` pode falhar para processo de outro usuário (ignorar em silêncio). O `git merge-tree --write-tree` exige git 2.38 ou superior; a máquina tem o 2.98. O `libproc` foi conferido sem entitlements para processos do mesmo usuário.

## Fase 1: popover somente leitura

Objetivo: o app abre na barra de menu e mostra o mesmo que a CLI, com a interface do protótipo.

| # | Tarefa | Arquivos | Pronto quando |
|---|---|---|---|
| 1.1 | App `MenuBarExtra` em estilo janela, tema escuro forçado, `LSUIElement` | `RondaApp.swift`, `packaging/Info.plist` | Ícone aparece sem ícone no Dock |
| 1.2 | `Theme` com as cores do protótipo e fontes do sistema | `Theme.swift` | Nenhuma cor fora do `Theme` |
| 1.3 | Ícone de chave com ponto de estado | `MenuBarIcon.swift` | Ponto muda entre âmbar e verde |
| 1.4 | Fachada observável: amostra a cada 2 s com o popover aberto, uma leve por minuto fechado, varredura de worktrees ao abrir. Mantém um `docker stats` contínuo com o popover aberto e mede ociosidade por CPU entre amostras para sessões sem arquivo | `RondaMonitor.swift`, `Staleness.swift` | Com o popover fechado, o app fica perto de 0% de CPU |
| 1.5 | Cabeçalho: memória em uso, pressão, selo de liberável, barra por projeto | `HeaderView.swift` | Números batem com a CLI |
| 1.6 | Grupos e linhas com ícone, estado, peso e microbarra | `Board.swift` (texto e ordem das linhas, testável), `ProjectGroupView.swift`, `ItemRow.swift` | Visual confere com `prototipo.html?v=D` |
| 1.7 | Seção de órfãos, só leitura, com "manter sempre" | `OrphansView.swift` | Item silenciado não volta |
| 1.8 | Script de build e instalação | `scripts/build-app.sh` | `--install` coloca o app em `/Applications` e abre |

Medido em 29/12/2026: 0% de CPU e 26 MB com o popover fechado, 1,8% de CPU com ele aberto. Para conferir o visual sem abrir o app: `swift build && .build/debug/RondaApp --captura saida.png [--aberto]`.

Pausa de classificação: depois da fase 1, usar o app alguns dias só olhando. Qualquer worktree classificada errado vira caso novo na matriz de testes de 0.7c antes de existir botão de apagar.

Na pré-checagem da 2.1, contar todos os processos dentro da worktree. A varredura ignora os que têm menos de 10 s, para não confundir um `git` ou `find` de passagem com uso.

Ao preencher `mergedPullRequest` na fase 2, fazer isso antes da busca por repositórios em `WorktreeFactsReader.read`. Preenchido depois, uma worktree viva viraria morta sem passar por essa busca.

Caso já conhecido (29/12/2026): a `padaria-antiga` aparece como desconhecida por "commits fora de qualquer branch". São versões antigas de um rebase, de uma branch que já foi apagada, sem trabalho perdido. Resolvido depois da v1: a worktree pode sair com pergunta, e esses commits ficam guardados em `refs/ronda`.

## Fase 2: ações básicas

Objetivo: parar stack, hibernar sessão e apagar worktree, com retorno e desfazer.

Em 30/12/2026 o autor decidiu fazer a fase inteira agora, sem a pausa de classificação. Em troca, apagar relê a worktree do zero na hora do clique e confere de novo depois de mover a pasta.

### Desenho (30/12/2026)

Regras comuns:

- Cada linha do quadro traz a ação que cabe nela: rótulo, destaque e, quando houver risco, o texto da confirmação. A decisão fica em `Board.swift`, testável.
- O clique leva o item como estava na tela. A ação relê o estado e recusa se ele mudou, com o motivo na linha.
- O registro entra no histórico antes de executar, com os dados para desfazer, e depois muda para feito, falhou ou desfeito. Se o app cair no meio, o registro fica.
- Uma ação por item de cada vez. As ações e o retorno vivem no monitor, porque a janela do popover é desmontada ao fechar.
- As ações usam um `Shell` próprio, para não ocupar a fila das leituras da tela.
- A confirmação vale para a pergunta que estava na tela. Se o aviso mudou, pergunta de novo. A pergunta sai sozinha em 60 s (180 s nos lotes, que têm lista para ler) ou ao fechar o popover.
- Desfazer relê a ação no histórico, recusa a que ainda está em curso e roda uma vez só, mesmo que o botão apareça em dois lugares.
- A linha em ação não sai do lugar nem some do quadro até o retorno acabar.

Parar stack:

1. Relê os containers no ar da stack. Se o conjunto mudou, recusa.
2. Container criado com `--rm` some ao parar: pede confirmação e fica fora do desfazer.
3. `docker stop --time 30` por container, em paralelo, com contagem na linha. Não remove nada.
4. Desfazer: `docker start` nos mesmos ids, na ordem em que tinham subido.

Hibernar sessão:

1. Relê o processo pelo pid e pelo início. Ocupada, rodando comando, esperando resposta ou com comando deixado aberto pede confirmação. Se ela abriu o daemon que mantém outra sessão viva, recusa: não há garantia de que a outra sobreviva.
2. "Fechar" (na v1, "Hibernar") só aparece quando há id e a transcrição existe em `<conta>/projects/<cwd codificado>/<id>.jsonl`. Sem isso (Codex, processo sem arquivo) o botão é "Encerrar" e a confirmação avisa que não há retomada automática.
3. O que é encerrado: a árvore da sessão, menos o `claude daemon`, menos outras sessões e menos todo processo que sustenta outra sessão. Verificado: o daemon das sessões em segundo plano é filho de uma sessão interativa comum, e encerrar a árvore inteira derrubaria as demais. A Ronda e os pais dela nunca entram.
4. TERM no processo da sessão e espera de até 5 s. TERM no que sobrou e mais 2 s. KILL no resto. Antes de cada sinal, confere pid e início.
5. Sessão em segundo plano: `claude stop <jobId>` com a pasta da conta, em vez de sinais.
6. Retomar: no Orca quando a pasta pertence a um espaço dele, senão num arquivo `.command` aberto no Terminal. O comando usa o atalho da conta quando ele existe no shell (`claude-trabalho`, `claude-local`), porque alguns levam opções próprias, e senão `CLAUDE_CONFIG_DIR`. Na conta padrão a variável não é definida. O texto só aceita id em formato UUID, nome de conta com letras, números e hífen, e pasta entre aspas simples escapadas. A volta só é marcada como feita quando a sessão aparece.

Apagar worktree (só morta ou vazia):

1. Lista de novo as worktrees do repositório e acha a entrada pelo caminho.
2. Recusa se uma stack no ar usa a pasta. Conta todos os processos dentro, menos os da própria Ronda, e as sessões que apontam para ela. Se os que há têm menos de 10 s, espera até 3 s para saírem.
3. Lê os fatos e classifica. Exige estado descartável, a mesma branch e o mesmo commit da tela, e nenhum arquivo ignorado que o usuário não viu.
4. Copia o registro da worktree (`.git/worktrees/<id>`, com índice e histórico do HEAD) para a pasta de dados da Ronda. Antes de mover, porque com a pasta fora do lugar qualquer `git worktree prune` leva o registro.
5. Move a pasta para a Lixeira e grava no histórico onde ela ficou e o número dela no disco.
6. Confere de novo, já na Lixeira, HEAD, branch, `git status` e processos. Se algo entrou entre a leitura e a mudança, devolve a pasta e recusa.
7. Retira só o registro dela, direto na pasta `.git/worktrees/<id>`. O `git worktree remove` apagaria a pasta, com os ignorados, se ela reaparecesse no lugar. O `git worktree prune` tiraria também o de qualquer outra worktree com a pasta ausente, como as de um disco desmontado.
8. Vale igual para as worktrees do Orca, que monta a lista dele a partir do git. O `orca worktree rm` saiu do desenho: as duas revisões reproduziram perda de `.env` quando ele demora ou falha no meio, e ele fecha terminais do espaço e pode apagar a branch.
9. Desfazer: exige a mesma pasta na Lixeira, pelo número no disco, o caminho livre, a branch no mesmo commit e fora de outra worktree. Devolve pasta e registro. Aceita também a pasta que o usuário já trouxe pelo Finder. Se outra worktree ficou com o nome do registro, usa um nome livre e nunca toca no dela. Se a branch sumiu e o commit existe, recria a branch.

O retorno diz "na Lixeira", e não "liberou", porque o espaço só volta quando ela é esvaziada.

Verificado em 30/12/2026, com um app assinado localmente e sem permissão especial: mover para a Lixeira, rodar `git status` lá dentro e trazer de volta funcionam, embora listar a Lixeira seja negado.

### Tarefas

| # | Tarefa | Arquivos | Pronto quando |
|---|---|---|---|
| 2.1 | Protocolo de ação com pré-checagem obrigatória do estado atual | `Actions.swift` | Teste: ação recusa item cujo estado mudou |
| 2.2 | Histórico local em JSON, com os dados para retomar | `History.swift` | Teste de gravação e leitura |
| 2.3 | Parar stack, com progresso e "Subir de novo" | `StackActions.swift` | Stack de teste para e volta |
| 2.4 | Hibernar sessão: grava no histórico, encerra a árvore por processo pai (TERM, depois KILL), confere o início do processo, confirma se estiver ocupada | `SessionActions.swift` | Sessão de teste some sem deixar filho vivo, e o registro fica |
| 2.5 | Retomar: abre terminal na pasta e conta da sessão com `claude --resume <id>`, pelo `orca terminal create` quando o Orca estiver disponível e pelo Terminal do sistema caso contrário, sempre com lista de argumentos | `SessionActions.swift` | Conversa volta no ponto em que parou |
| 2.6 | Apagar worktree morta ou vazia: pasta para a Lixeira e registro retirado, inclusive nas do Orca. Desfazer traz pasta e registro de volta | `WorktreeActions.swift` | Teste em repositório temporário: `.env` sobrevive na Lixeira e o desfazer devolve a worktree funcionando |
| 2.7 | Retorno na linha: confirmação, o que liberou, desfazer, erro com a saída do comando | `ActionRow.swift` | Os três fluxos do vídeo funcionam de verdade |
| 2.8 | Tela de histórico com retomar | `HistoryView.swift` | Lista as ações do dia |

## Fase 3: fechar tarefa

| # | Tarefa | Arquivos | Pronto quando |
|---|---|---|---|
| 3.1 | Estado do PR por branch via `gh pr list --head`, com `headRefOid`, e cache de 5 minutos. Entra como fato no classificador de 0.7c | `PullRequests.swift` | Teste com fixture de JSON do `gh`; sem `gh`, devolve "desconhecido"; PR de branch homônima antiga é rejeitado |
| 3.2 | Montagem da tarefa: worktree, sessões dentro dela e stacks do caminho dela | `Batch.swift` | Teste de agrupamento |
| 3.3 | Cartão "Tarefa concluída", só para worktree morta ou concluída com sessão aberta, com execução em ordem e parada no primeiro erro | `Batch.swift`, `BatchCard.swift` | PR de teste mergeado gera o cartão; um clique limpa tudo; commit local depois do merge impede o cartão |
| 3.5 | Encerrar projeto: as ações da fase 2 em lote, pulando o que não é seguro e listando o que pulou | `Batch.swift` | Projeto de teste com um item de cada estado |
| 3.4 | Estado "concluída com sessão aberta" na interface | `Board.swift` | Worktree mergeada com sessão aparece no cartão da tarefa, que faz as duas coisas |

## Fase 3b: novo visual, pedido em 30/12/2026

| # | Tarefa | Arquivos | Pronto quando |
|---|---|---|---|
| 3b.1 | Carga da máquina: CPU, GPU e disco, e a fatia de CPU de cada item | `MachineLoad.swift` | Teste da conta entre leituras; leitura que falta não vira zero |
| 3b.2 | Apps do Mac com dono único por processo, e fechar pelo equivalente ao ⌘Q | `AppCollector.swift`, `AppActions.swift` | Teste: aba do navegador conta para o navegador; app que não sai continua aberto e não vai para o histórico |
| 3b.3 | Agrupar por projeto, provider, tipo ou nada, e ordenar por memória, CPU, disco ou tempo parado | `Arrangement.swift`, `Board.swift` | Teste de cada vista; a escolha sobrevive a reabrir o app |
| 3b.4 | Mostradores com explicação e tendência | `Meter.swift`, `GaugesView.swift` | Captura confere com a direção escolhida |
| 3b.5 | "Dá para liberar", com lista e itens desmarcáveis | `Batch.swift`, `HeaderView.swift` | Teste: nada roda antes de confirmar e o desmarcado fica de fora |
| 3b.6 | Ícone de radar na barra de menu e no app | `MenuBarIcon.swift`, `generate-icon.swift` | Legível em barra clara e escura |

A pausa de uso real prevista aqui foi dispensada em 30/12/2026. A métrica da spec continua sendo medida.

## Fase 4: conversa com a IA

Feita em `feat/ai-conversation`. O plano foi revisado antes de codar, e mudou nestes pontos:

- a IA aponta só o item, sem escolher o tipo de ação;
- o clique resolve linha e alvo no mesmo retrato, por id (`RondaMonitor.act(on:)`). Com a linha guardada na resposta, um `.env` criado depois iria para a Lixeira sem pergunta;
- o Codex precisou de mais do que o `--sandbox read-only`, como está na spec;
- a conversa continua ao fechar o popover.

| # | Tarefa | Arquivos | Pronto quando |
|---|---|---|---|
| 4.1 | Chamada isolada ao Claude e ao Codex, com limite, cancelamento e reserva | `Advisor.swift`, `Shell.ask` | Com executáveis falsos: erro, demora e resposta inválida levam ao Codex; cancelar encerra o processo; pedido e chaves não vazam |
| 4.2 | Retrato para a IA, com campos próprios e ids opacos | `Brief.swift` | Teste: caminho, pid, conta, argumento e nome de arquivo não aparecem no JSON |
| 4.3 | Conversa: retrato novo por pergunta, resposta conferida, parar e tentar de novo | `Conversation.swift` | Teste: id inexistente, repetido ou sem ação é descartado |
| 4.4 | Interface: campo com ⌘K, perguntas prontas, cartões com o botão da lista, retorno e desfazer | `ConversationView.swift` | Fluxo do vídeo funciona com resposta real |

Junto entrou o acerto de tela pedido depois do uso real: cor só para estado, botão em toda linha, "Encerrar" para o Docker inteiro, "Sair" em app de barra de menu, aviso do triângulo que se explica e a mesma altura em todas as telas. Na janela real da barra de menu, a altura, o ⌘Y e o Esc do histórico foram conferidos. Falta conferir as dicas ao passar o mouse, o ⌘K e o Esc da folha.

## Fase 5: levar para a main com IA

| # | Tarefa | Arquivos | Pronto quando |
|---|---|---|---|
| 5.1 | Folha da worktree: onde está cada arquivo solto, commits fora da main e ações em uma linha | `WorktreeSheet.swift`, `LooseWork.swift`, `Review.swift` | Leitura em repositório temporário e captura com dados reais |
| 5.2 | Diagnóstico local vira o pedido, com a conta certa | `Mainline.swift` | Nome de arquivo não vira instrução nem comando |
| 5.3 | Abrir sessão em modo de plano na worktree | `SessionActions.swift` | Pasta e texto certos, com `orca` e `claude` de mentira |
| 5.4 | Descartar com confirmação, guardando os arquivos, e restaurar pelo histórico | `DiscardActions.swift` | Teste em repositório temporário: tudo volta igual, inclusive após falha no meio |

## Depois da v1

| Entrega | Arquivos | Pronto quando |
|---|---|---|
| Presença: ativa, em pausa ou fora de uso, com estado também para o Codex | `Board.swift`, `CodexConversation.swift`, `ItemRow.swift` | Teste por estado e captura com dados reais |
| Docker e Segundo plano abrem em itens com ação | `Board.swift`, `BackgroundCollector.swift`, `BackgroundActions.swift`, `AppActions.swift` | Nada que sustente terminal, sessão ou app é oferecido; ações testadas só com processos do próprio teste e Docker de mentira |
| "Hibernar" vira "Fechar": o nome não dizia que a sessão encerra e a conversa fica salva. Sem retomada, segue "Encerrar" | `Board.swift`, `Actions.swift` | O retorno diz "conversa salva" e traz "Retomar" |
| Apagar só a pasta da worktree fora da main | `WorktreeActions.swift`, `WorktreeSheet.swift` | Teste em repositório temporário: a branch guarda os commits e a pasta volta igual |
| Lixeira na linha de toda worktree, mesmo com arquivos soltos ou HEAD destacado | `WorktreeFacts.swift`, `WorktreeState.swift`, `WorktreeActions.swift`, `Board.swift`, `ActionRow.swift` | Commit que só existe nela sempre recusa; arquivos soltos vão e voltam iguais; commits antigos e o que está preparado para commit sobrevivem a um `git gc` |
| Grupo recolhido diz o que há nele e dicas aparecem ao passar o mouse | `Board.swift`, `Controls.swift`, `Hint.swift` | Captura com dados reais e conferência no uso |
| Conversas e pastas abrem em abas do iTerm | `SessionActions.swift` | Teste com abridor de mentira e um arquivo inofensivo aberto no iTerm real |
| Clicar numa linha abre o que há dentro: do que se tratava a sessão, processos, containers, cópias de MCP, órfãos e abas do navegador | `Interior.swift`, `InteriorSimulator.swift`, `ProcessActions.swift`, `SessionStory.swift`, `BrowserTabs.swift`, `InsideViews.swift`, `Board.swift`, `RondaMonitor.swift` | Encerrar um filho não derruba o irmão nem o pai; o que sustenta sessão, terminal ou agente não ganha botão; nada de dentro chega à IA nem ao JSON; ações testadas só com processos do próprio teste, Docker e navegador de mentira |
| Aviso de quem está crescendo | `Growth.swift`, `Board.swift` | Vazamento lento aparece; pico, abertura e crescimento pequeno não |
| Portas em uso, com o botão de quem ocupa cada uma | `ListeningPorts.swift`, `PortUse.swift`, `Board.swift`, `RondaMonitor.swift` | A porta de um container para o container, a de um comando encerra o comando, e a sessão continua aberta |
| Regras de limpeza, na tela e pela conversa | `CleaningRules.swift`, `DockerTraffic.swift`, `RulesView.swift`, `Conversation.swift` | Stack usada só pelo navegador não entra num prazo curto; projeto poupado não é sugerido; a IA propõe e só o clique grava |
| Fila de trabalho esquecido | `WorktreeFacts.swift`, `Board.swift` | A data vem do git e dos arquivos, em repositório temporário |
| Métrica diária gravada pelo app | `Baseline.swift`, `RondaMonitor.swift`, `MetricCard.swift` | Leitura incompleta não grava, e arquivo ilegível é preservado |
| Tela Disco | `Disk/`, `DiskRows.swift`, `DiskView.swift` | Ferramentas de mentira nos testes: nada chega ao Docker, ao Xcode ou ao npm de verdade |
| Última conversa da worktree | `PastConversation.swift`, `WorktreeSheet.swift` | Substitui o registro por hooks: o Claude Code já grava pasta, nome e estado das sessões |

## Revisão

- Ao fim de cada fase: `swift build`, `swift test` e revisão do diff pelo agente `cr`.
- Antes de começar a fase 0 e ao fim das fases 2 e 5: revisão de arquitetura e de risco de perda de dados.
- Toda ação que apaga algo tem teste automatizado em repositório ou diretório temporário, nunca em projeto real.
