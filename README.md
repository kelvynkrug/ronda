# Ronda

App de barra de menu para macOS que mostra o que está pesando na máquina e ajuda a encerrar com segurança: sessões de agentes de código (Claude, Codex e Grok), stacks do Docker, worktrees do git, apps abertos e espaço em disco.

*A macOS menu bar app that shows what is weighing on your machine (coding agent sessions, Docker stacks, git worktrees, apps, disk) and helps you shut it down safely. The interface is in Brazilian Portuguese only.*

<p align="center">
  <img src="docs/images/popover.png" width="380" alt="A janela da Ronda, com memória, CPU, GPU e disco no topo e os itens agrupados por projeto">
</p>

## O que ela faz

- Junta tudo por projeto e diz o que está parado há tempo demais.
- Fecha sessões de agente. As do Claude podem ser retomadas depois; as do Codex e do Grok, só encerradas.
- Para e sobe de novo stacks do Docker.
- Reconhece worktrees que já foram para a main, mesmo com squash, e manda a pasta para a Lixeira.
- Mostra simuladores, imagens do Docker e cache do npm que ocupam disco.
- Responde perguntas sobre a máquina pelo Claude ou pelo Codex que você já tem instalado. A IA só sugere: nada acontece sem o seu clique.
- Abre inteira num iPhone, pela sua rede do Tailscale: lista, disco, conversa, histórico e regras.

## Antes de usar

A Ronda encerra processos e apaga coisas. Vale saber como:

- Nada sai sozinho. Toda ação vem de um clique, e as arriscadas perguntam antes.
- Apps e programas recebem um pedido para sair, nunca são forçados. A sessão de agente que não sai em alguns segundos é encerrada à força, e o Docker faz o mesmo com um container que não para em 30 segundos.
- Worktrees vão para a Lixeira inteiras, com os arquivos fora do git, e dá para desfazer enquanto ela não for esvaziada.
- Parar uma stack não remove containers nem volumes, com uma exceção: container criado com `--rm` é apagado pelo Docker ao parar. A Ronda avisa antes.
- **Simuladores, imagens do Docker e cache do npm são apagados sem volta**, um item por vez e sempre com pergunta.

É um projeto pessoal, sem garantia. Veja a [licença](LICENSE).

## Instalar

Precisa de macOS 15 e Xcode 16, ou mais novos. Não há versão pronta para baixar: você compila no seu Mac.

```bash
git clone https://github.com/kelvynkrug/ronda.git
cd ronda
scripts/build-app.sh --install   # monta, instala em /Applications e abre
```

A Ronda procura sozinha as pastas da sua pasta pessoal que têm repositórios git. Em Ajustes dá para tirar uma delas ou adicionar outra, inclusive em Mesa, Documentos, Downloads ou num disco externo.

Tudo abaixo é opcional, e o que faltar só desliga a parte que depende dele:

| Ferramenta | Para quê |
|---|---|
| `docker` | Stacks, containers e imagens |
| `git` e `gh` | Worktrees e pull requests já aceitos |
| `claude` ou `codex` | Conversa com a IA |
| Tailscale | Painel no iPhone |

## Painel no iPhone

<p align="center">
  <img src="docs/images/iphone-fechado.png" width="240" alt="O painel num iPhone, com as cinco áreas e o que dá para soltar sem perder nada">
  <img src="docs/images/iphone-aberto.png" width="460" alt="O painel numa tela larga, com a lista de um lado e o detalhe do outro">
</p>

São cinco áreas: Início, Tudo, Disco, Conversa e Mais, com histórico, regras e pastas. O que abre algo diz "no Mac" no botão. Só no Mac ficam escolher uma pasta nova e dar a permissão para ler as abas do navegador.

Vem desligado. A chave em Ajustes publica um endereço só na sua rede do Tailscale, nunca na internet, e mostra um código para parear um iPhone. O endereço usa HTTPS, então a rede precisa ter os certificados do Tailscale ligados. Com eles, o nome do Mac e o da rede ficam em registros públicos de certificados: se o nome do Mac disser mais do que você quer, troque antes. O desenho e a segurança estão em [docs/plano-painel.md](docs/plano-painel.md).

## Privacidade

Não há conta, servidor nem telemetria. A Ronda só usa a rede para:

- atualizar o git e consultar pull requests dos repositórios com worktrees;
- enviar à IA, quando você pergunta, a sua pergunta, as últimas trocas da conversa e um resumo da máquina: nomes e peso de projetos, sessões, branches, stacks, apps e programas, portas em uso e regras de limpeza. O nome de uma sessão costuma ser o título da conversa e pode revelar o assunto. A Ronda não inclui caminhos, linhas de comando nem nomes de arquivos, mas o próprio Claude ou Codex acrescenta dados seus, como o e-mail da conta, a pasta de trabalho (com seu nome de usuário) e, no Codex, o seu `AGENTS.md`;
- levar uma worktree para a main com IA, quando você pede: abre uma sessão normal do Claude na pasta, em modo de plano, com as suas configurações. Ela lê o código e recebe caminhos e nomes de arquivos;
- atender o iPhone pareado, se o painel estiver ligado.

A Ronda roda `git` nos repositórios que encontra, e a configuração de um repositório pode mandar o git executar comandos. Um `git clone` não traz essa configuração, mas uma pasta copiada ou um zip podem trazer. Não deixe repositórios de origem duvidosa nas pastas observadas.

## Desenvolver

```bash
swift test                          # testes
swift run ronda-cli snapshot --json # o que a Ronda enxerga, no terminal
```

A saída do `ronda-cli` tem caminhos, títulos de sessões e nomes de branches. Revise antes de colar numa issue.

- `Sources/RondaEngine`: toda a lógica, sem interface. Uma pasta por assunto: `Snapshot`, `Sessions`, `Docker`, `Worktrees`, `Apps`, `Disk`, `Actions`, `Advisor`, `Board` e `System`.
- `Sources/RondaApp`: SwiftUI, só desenha o que o `Board` decide.
- `Sources/RondaPanel`: o painel para iPhone. Servidor local, pareamento, publicação no Tailscale e a página em `Web`.
- `Sources/ronda-cli`: a mesma leitura no terminal.
- `docs/`: regras do produto e planos de cada fase.

Sem dependências externas. Teste que encerra ou apaga usa só repositórios temporários, processos do próprio teste e ferramentas de mentira.
