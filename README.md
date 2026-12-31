# Ronda

App de barra de menu para macOS que mostra o que está pesando na máquina e ajuda a encerrar com segurança, inclusive por conversa: sessões de agentes (Claude, Codex e Grok), stacks do Docker, worktrees do git e apps abertos.

Uso pessoal. macOS 15 ou mais novo, Swift 6, sem dependências.

## Rodar

```bash
swift test                          # testes
swift run ronda-cli snapshot --json # o que a Ronda enxerga, no terminal
scripts/build-app.sh --install      # monta e instala em /Applications
```

## Onde fica cada coisa

- `Sources/RondaEngine`: toda a lógica, sem interface. Uma pasta por assunto: `Snapshot`, `Sessions`, `Docker`, `Worktrees`, `Apps`, `Actions`, `Advisor`, `Board` e `System`.
- `Sources/RondaApp`: SwiftUI, só desenha o que o `Board` decide.
- `Sources/RondaPanel`: o painel para iPhone. Servidor local, pareamento, publicação no Tailscale e a página em `Web`.
- `Sources/ronda-cli`: a mesma leitura no terminal.
- `docs/spec-v1.md` e `docs/plano-v1.md`: regras do produto e fases.
- `docs/plano-painel.md`: desenho, segurança e fases do painel.
