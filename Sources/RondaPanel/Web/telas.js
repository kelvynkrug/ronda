'use strict';
/* As telas. Leem o estado de app.js e devolvem o desenho; quem age são os toques, lá no fim de app.js. */
const ABAS = [['home', 'Início'], ['all', 'Tudo'], ['disk', 'Disco'], ['talk', 'Conversa'], ['more', 'Mais']];
const TITULO = { watch: 'Vale uma olhada', busy: 'Em uso' };
const COR = { done: 'menta', failed: 'coral', question: 'ambar' };
const hora = d => d.toLocaleTimeString('pt-BR', { hour: '2-digit', minute: '2-digit' });
const partes = texto => { const i = texto.lastIndexOf(' '); return [texto.slice(0, i), texto.slice(i + 1)]; };
// "1 d 17 h" não se parte no fim da linha.
const junta = texto => texto.replace(/(\d) (?=(d|h|min|s|[KMGT]B|%)(?![\p{L}]))/gu, '$1\u00a0').replace(/(\d\u00a0d) (?=\d)/g, '$1\u00a0');
const pct = v => `${Math.max(0, Math.min(1, v)) * 100}%`;

/** Botão que pede algo. `dados` vai junto com o pedido. */
const b = (texto, faz, dados, { classe = '', rotulo, key, livre, desligado } = {}) =>
  h('button', { class: ('b ' + classe).trim(), key, type: 'button', 'data-faz': faz, 'data-d': JSON.stringify(dados || {}), 'aria-label': rotulo, disabled: desligado || (!livre && trava()) }, texto);
const noMac = texto => [h('span', { class: 'duplo' }, texto.replace(/ no Mac$/, ''), h('small', null, 'no Mac'))];
const rotula = texto => / no Mac$/.test(texto) ? noMac(texto) : texto;

function painel() {
  if (!tela) return h('div', { class: 'centro', key: 'espera' }, h('div', { class: 'entrada' }, mudo ? parado() : [h('span', { class: 'gira' }), h('h1', null, 'Dando a primeira volta'), h('p', null, 'Lendo sessões, containers e apps do Mac.')]));
  const aba = lugar.tab, dentro = noDetalhe(), corpo = { home: inicio, all: tudo, disk: disco, talk: conversa, more: mais }[aba]();
  return h('div', { class: 'casca', key: 'casca' },
    h('main', { key: 'aba-' + aba, class: [dentro && 'com-detalhe', aba === 'talk' && 'conversa', (mudo || antigo) && 'velho', chegando && 'chegando'].filter(Boolean).join(' ') },
      h('section', { class: 'painel lista', key: 'lista' }, mudo && parado(), corpo, aba === 'talk' && campo()),
      h('div', { class: 'divisa', key: 'divisa', role: 'separator', 'aria-orientation': 'horizontal', 'aria-label': 'Divisa entre a lista e o detalhe' }),
      h('section', { class: 'painel detalhe', key: 'detalhe', 'aria-label': 'Detalhe' }, mudo && parado(), dentro)),
    h('nav', { class: 'abas', key: 'abas', 'aria-label': 'Áreas' },
      h('div', { class: 'fila' }, ABAS.map(([id, nome]) => h('button', { key: id, type: 'button', 'data-faz': 'aba', 'data-d': JSON.stringify({ id }), 'aria-current': id === aba ? 'page' : null }, naAba(id, nome)))),
      h('div', { class: 'gota', 'aria-hidden': 'true' }, h('div', { class: 'fila' }, ABAS.map(([id, nome]) => h('span', { key: id }, naAba(id, nome)))))));
}
const naAba = (id, nome) => [icone(id), h('span', null, nome), id === 'talk' && lugar.tab !== 'talk' && (tela.isThinking || chegou) && h('i', { class: 'novo' + (tela.isThinking ? ' pensa' : ''), role: 'img', 'aria-label': tela.isThinking ? 'respondendo' : 'resposta nova' })];

const parado = () => h('div', { class: 'parado', key: 'parado', role: 'alert' }, desde ? `O Mac não responde desde ${hora(desde)}. O que aparece aqui é de antes.` : 'O Mac não responde. Ele pode estar dormindo, sem rede ou com o painel desligado na Ronda.');
const esperando = texto => h('div', { class: 'vazio', key: 'espera' }, h('span', { class: 'gira' }), h('p', null, texto));
const nota = (texto, key) => texto && h('p', { class: 'nota', key }, texto);
const cartao = (key, ...kids) => h('div', { class: 'cartao', key }, ...kids);

function cabeca(titulo, ...lado) {
  return h('header', { class: 'cabeca', key: 'cabeca' }, h('h1', null, titulo), h('div', null, ...lado));
}
function avisos() {
  return tela.warnings.length > 0 && h('div', { class: 'alerta', key: 'avisos' }, h('b', null, tela.warnings.length === 1 ? 'Uma leitura falhou' : `${tela.warnings.length} leituras falharam`), tela.warnings.map(w => h('p', null, w)));
}

/* ---------- linhas ---------- */
function estado(id, a) {
  return pedindo.has(id) ? { kind: 'running', text: 'Falando com o Mac' } : a;
}

/** Linha de um item, com a pergunta logo abaixo. `valor` troca o peso da direita. */
function linha(r) {
  const a = estado(r.id, r.activity), dica = a ? (a.kind === 'question' ? 'Esperando sua resposta' : a.text) : r.detail;
  const conteudo = [
    h('span', { class: 'ponto ' + (r.presence || '') }),
    h('span', { class: 't' }, h('b', null, r.title), h('small', { class: (COR[a?.kind] || (r.isGrowing ? 'ambar' : '')) + (a && a.kind !== 'question' ? ' solto' : '') }, junta(dica))),
    !a && r.size && h('span', { class: 'v n' }, r.size),
  ];
  return [
    h('div', { class: 'linha' + (lugar.open.includes(r.id) ? ' aberta' : ''), key: r.id },
      r.solta ? h('div', { class: 'abre' }, conteudo) : h('button', { class: 'abre', type: 'button', 'data-faz': 'abre', 'data-d': JSON.stringify({ id: r.id }) }, conteudo),
      botoes(r, a)),
    a?.kind === 'question' && h('div', { class: 'caixa', key: r.id + '|pergunta' }, pergunta(r.id, a)),
  ];
}

/** O que dá para fazer com o item, ou o andamento no lugar. */
function botoes(r, a) {
  if (a?.kind === 'running') return h('span', { class: 'gira', key: 'gira', role: 'progressbar', 'aria-label': a.text });
  if (a?.kind === 'question') return null;
  if (a?.undo) return b(rotula(a.undo.title), 'undo', { row: r.id, entry: a.undo.id }, { key: 'volta', rotulo: `${a.undo.title} ${r.title}` });
  if (a) return b('Ok', 'cancel', { row: r.id }, { key: 'ok', classe: 'oco' });
  const f = r.action;
  return [
    r.trash && b(icone('lixo'), 'trash', { row: r.id }, { key: 'lixo', classe: 'so', rotulo: `${r.trash} ${r.title}` }),
    r.keep && b(r.keep, 'keep', { row: r.id, on: r.keep === 'Manter' }, { key: 'mantem', rotulo: `${r.keep} ${r.title}` }),
    f && (f.kind === 'open' ? b(f.title, 'abre', { id: r.id }, { key: 'age', livre: !mudo, rotulo: `${f.title} ${r.title}` })
      : r.aba ? b(f.title, 'closeTab', { row: r.id }, { key: 'age', rotulo: `${f.title} ${r.title}` })
      : b(f.kind === 'mac' ? noMac(f.title) : f.title, 'act', { row: r.id, seen: f.isFull ? f.title : undefined, noMac: f.kind === 'mac' || undefined }, { key: 'age', classe: f.isFull ? 'cheio' : '', rotulo: `${f.title} ${r.title}${f.kind === 'mac' ? ' no Mac' : ''}` })),
  ];
}

function pergunta(row, a) {
  return h('div', { class: 'pergunta', role: 'group', key: 'pergunta' }, h('p', null, a.text), h('div', null,
    b('Cancelar', 'cancel', { row, question: a.question }, { classe: 'oco' }),
    b(a.confirm || 'Confirmar', 'confirm', { row, question: a.question }, { classe: 'aviso' })));
}

/** Lista comprida mostra os primeiros e guarda o resto atrás de um botão. */
function corta(chave, itens, desenho, maximo = 8) {
  const inteira = ligada(chave), cabe = itens.length <= maximo + 1;
  return [
    (inteira || cabe ? itens : itens.slice(0, maximo)).map(desenho),
    !cabe && h('button', { class: 'mais', key: chave, type: 'button', 'data-faz': 'liga', 'data-d': JSON.stringify({ chave, para: !inteira }) }, inteira ? 'Mostrar menos' : `Ver todos os ${itens.length}`),
  ];
}

/** Lote numa linha: a lista do que entra só aparece no detalhe. */
function lote(o) {
  const a = estado(o.id, null), anda = a || o.phase === 'running', acabou = o.phase === 'done' || o.phase === 'failed';
  return h('div', { class: 'linha lote' + (lugar.open.includes(o.id) ? ' aberta' : ''), key: o.id },
    h('button', { class: 'abre', type: 'button', 'data-faz': o.phase === 'ready' ? 'rever' : 'abre', 'data-d': JSON.stringify({ id: o.id }) },
      h('span', { class: 't' }, h('b', null, o.title), h('small', { class: 'solto ' + (COR[o.phase] || '') }, o.phase === 'question' ? 'Esperando você conferir' : junta(o.text)))),
    anda ? h('span', { class: 'gira', key: 'gira' }) : acabou ? b('Ok', 'cancel', { row: o.id }, { key: 'ok', classe: 'oco' })
      : b(o.phase === 'question' ? 'Conferir' : o.button, 'rever', { id: o.id }, { key: 'rever', classe: o.isFull ? 'cheio' : '', rotulo: `${o.button} ${o.title}` }));
}

/* ---------- início ---------- */
function inicio() {
  const v = tela.home;
  if (!v) return esperando('Lendo o que está pesando');
  const m = v.memory, solto = v.sections.find(s => s.id === 'safe'), tem = !!solto.size;
  const [n, un] = partes(tem ? solto.size : m.used), cor = { warning: 'ambar', critical: 'coral' }[m.level] || '';
  return [
    h('div', { class: 'alivio', key: 'alivio' },
      h('div', { class: 'rotulo' }, tem ? 'Dá para soltar agora, sem perder nada' : 'Nada parado para soltar. Memória em uso'),
      h('div', { class: 'numero n' }, n, h('small', null, un)),
      h('div', { class: 'nivel', 'aria-hidden': 'true' }, h('i', { largura: pct(m.share - solto.share) }), h('i', { class: 'sai', largura: pct(solto.share) })),
      h('div', { class: 'faixa' }, h('span', null, h('span', { class: cor }, m.text), ` · ${m.usage}`), v.cpu && h('span', { class: 'n' }, `CPU ${v.cpu}`)),
      v.sweep && (v.sweep.phase === 'ready'
        ? b(h('span', { class: 'duplo' }, 'Rever e soltar tudo', h('small', null, junta(v.sweep.text))), 'rever', { id: v.sweep.id }, { classe: 'cheio largo', key: 'rever' })
        : h('div', { class: 'cartao', key: 'lote' }, lote(v.sweep)))),
    v.sections.filter(s => s.rows.length).map(s => [
      TITULO[s.id] && h('div', { class: 'grupo', key: 'titulo-' + s.id }, h('h2', null, TITULO[s.id]), h('span', { class: 'n mudo' }, s.size || '')),
      cartao('cartao-' + s.id, s.rows.map(linha)),
    ]),
  ];
}

/* ---------- tudo ---------- */
const mistura = (a, z, t) => `rgb(${a.map((v, i) => Math.round(v + (z[i] - v) * t)).join(',')})`;
const grau = p => { const M = [95, 211, 154], A = [240, 179, 74], C = [242, 113, 107]; return p < 55 ? mistura(M, M, 0) : p < 78 ? mistura(M, A, (p - 55) / 23) : p < 92 ? mistura(A, C, (p - 78) / 14) : mistura(C, C, 0); };
const ARCO = 'M14.3 49.7A25 25 0 1 1 49.700 49.700';

function mostradores(lista) {
  const g = lista.find(x => x.id === mostrador);
  return [
    h('div', { class: 'mostradores', key: 'mostradores' }, lista.map(x => h('button', { key: x.id, type: 'button', class: x.id === mostrador ? 'sim' : '', 'data-faz': 'mostrador', 'data-d': JSON.stringify({ id: x.id }), 'aria-expanded': String(x.id === mostrador), 'aria-label': `${x.title}, ${x.value || 'sem leitura'}, ${x.status}` },
      h('span', { class: 'arco' }, h('svg', { viewBox: '0 0 64 64', 'aria-hidden': 'true' }, h('path', { d: ARCO, pathLength: '100', class: 'trilho' }), x.percent != null && h('path', { d: ARCO, pathLength: '100', stroke: grau(x.severity), 'stroke-dasharray': `${Math.max(.5, x.percent)} 200` })), h('b', { class: 'n' }, x.percent == null ? '··' : x.percent, x.percent != null && h('small', null, '%'))),
      h('span', null, x.title), h('small', null, x.caption)))),
    g && h('div', { class: 'explica', key: 'explica' },
      h('b', null, h('span', { cor: grau(g.severity) }, `${g.title} ${g.value}`), ' ', g.status), h('p', null, g.info),
      g.trend.length > 1 && h('div', { class: 'tendencia' }, h('svg', { viewBox: '0 0 100 30', preserveAspectRatio: 'none', 'aria-hidden': 'true' }, h('path', { d: 'M' + g.trend.map((v, i) => `${(i / (g.trend.length - 1) * 100).toFixed(1)} ${(29 - v * .28).toFixed(1)}`).join('L'), stroke: grau(g.severity) })), h('div', null, h('span', null, g.since), h('span', null, 'agora'))),
      g.detail && h('p', { class: 'mudo' }, g.detail),
      g.id === 'disk' && b('Ver o que ocupa', 'aba', { id: 'disk' }, { livre: true })),
  ];
}

const escolha = (nome, chave, opcoes, atual) => h('label', { class: 'escolha' }, h('span', null, nome), h('select', { 'data-muda': chave, 'aria-label': nome, value: atual }, opcoes.map(o => h('option', { value: o.id }, o.title))));

function tudo() {
  const v = tela.all, cabo = cabeca('Tudo', tela.freshness && h('span', { class: 'mudo' }, tela.freshness),
    b(tela.isScanning ? h('span', { class: 'gira' }) : icone('gira'), 'refresh', {}, { classe: 'so', rotulo: 'Varrer de novo', desligado: tela.isScanning }));
  if (!v) return [cabo, esperando('Montando a lista')];
  return [
    cabo, avisos(), mostradores(v.gauges),
    v.sweep && h('div', { class: 'cartao solte', key: 'solte' }, lote(v.sweep)),
    h('div', { class: 'arranjo', key: 'arranjo' }, escolha('Agrupar', 'grouping', v.groupings, lugar.grouping), escolha('Ordenar', 'order', v.orders, lugar.order)),
    v.cards.length > 0 && cartao('lotes', v.cards.map(lote)),
    v.groups.map(grupo), v.lists.map(seccao),
  ];
}

function titulo(chave, nome, { peso, aviso, ok, ponto, sim }) {
  return h('button', { class: 'grupo dobra', key: 'titulo-' + chave, type: 'button', 'data-faz': 'liga', 'data-d': JSON.stringify({ chave, para: !sim }), 'aria-expanded': String(sim) },
    h('h2', null, nome), !sim && ponto && h('span', { class: 'ponto ' + ponto }), h('span', { class: 'n ' + (!sim && aviso ? (ok ? 'menta' : 'ambar') : 'mudo') }, !sim && aviso ? aviso : peso), icone('segue'));
}

function grupo(g) {
  const sem = !g.title, sim = sem || ligada(g.id, g.hasPending), calados = ligada('calados|' + g.id), vivo = g.closing && g.closing.phase !== 'ready';
  return [
    !sem && titulo(g.id, g.title, { peso: g.weight, aviso: g.notice, ok: g.isSafe, ponto: g.presence, sim }),
    (sim || vivo) && cartao('cartao-' + g.id,
      vivo && lote(g.closing),
      sim && [
        g.tasks.map(lote), g.rows.map(linha),
        g.hasPending && g.quiet.length > 0 && h('button', { class: 'mais', key: 'calados', type: 'button', 'data-faz': 'liga', 'data-d': JSON.stringify({ chave: 'calados|' + g.id, para: !calados }) }, calados ? 'Esconder os sem pendência' : g.quietTitle),
        (!g.hasPending || calados) && g.quiet.map(linha),
        g.closing && !vivo && h('div', { class: 'pe', key: 'pe' }, h('span', { class: 'mudo' }, g.closing.text + ' sem perda'), b('Encerrar projeto', 'rever', { id: g.closing.id }, { rotulo: `Encerrar projeto ${g.title}` })),
      ]),
  ];
}

function seccao(s) {
  const sim = ligada(s.id, false), mantidos = ligada('mantidos|' + s.id);
  return [
    titulo(s.id, s.title, { peso: s.weight, sim }),
    sim && [nota(s.note, 'nota-' + s.id), cartao('cartao-' + s.id, corta('todos|' + s.id, s.rows, linha),
      s.kept.length > 0 && h('button', { class: 'mais', key: 'mantidos', type: 'button', 'data-faz': 'liga', 'data-d': JSON.stringify({ chave: 'mantidos|' + s.id, para: !mantidos }) }, s.kept.length === 1 ? '1 mantido por você' : `${s.kept.length} mantidos por você`),
      mantidos && s.kept.map(linha))],
  ];
}

/* ---------- disco ---------- */
function disco() {
  const v = tela.disk, cabo = cabeca('Disco', v?.isReading ? h('span', { class: 'mudo' }, 'Medindo…') : b(icone('gira'), 'measure', {}, { classe: 'so', rotulo: 'Medir de novo' }));
  if (!v) return [cabo, esperando('Medindo o que ocupa espaço')];
  return [
    cabo, nota(v.note, 'nota'), v.warning && nota(v.warning, 'falha'), v.single.length > 0 && cartao('avulsos', v.single.map(linha)),
    v.sections.map(s => {
      const sim = ligada('disco|' + s.id, false), lado = ligada('lado|' + s.id);
      return [
        titulo('disco|' + s.id, s.title, { peso: s.size, aviso: s.notice, sim }),
        sim && [nota(s.note, 'nota-' + s.id), s.rows.length > 0 && cartao('cartao-' + s.id, corta('todos|' + s.id, s.rows, linha)),
          s.aside.length > 0 && h('button', { class: 'b', key: 'lado-' + s.id, type: 'button', 'data-faz': 'liga', 'data-d': JSON.stringify({ chave: 'lado|' + s.id, para: !lado }) }, lado ? 'Esconder' : s.asideTitle),
          lado && cartao('lado-cartao-' + s.id, s.aside.map(linha))],
      ];
    }),
  ];
}

/* ---------- conversa ---------- */
function conversa() {
  const v = tela.talk, cabo = cabeca('Conversa', v?.turns.length > 0 && !novaConversa && b('Nova', 'nova', {}, { classe: 'oco', rotulo: 'Nova conversa' }));
  if (!v) return [cabo, esperando('Abrindo a conversa')];
  return [
    cabo,
    novaConversa && h('div', { class: 'pergunta', key: 'nova' }, h('p', null, 'Começar outra conversa? Esta some daqui e do Mac.'), h('div', null, b('Cancelar', 'fica', {}, { classe: 'oco', livre: true }), b('Começar outra', 'reset', { turn: v.turns.at(-1)?.id }, { classe: 'aviso' }))),
    !v.turns.length && h('div', { class: 'convite', key: 'convite' }, h('h2', null, 'Tire uma dúvida ou peça uma limpeza'), h('p', null, 'A resposta usa o estado de agora. Quando houver algo a encerrar, o botão vem junto, e nada roda sem o seu toque.'),
      v.starters.map(s => h('button', { class: 'sugestao', type: 'button', key: s, 'data-faz': 'ask', 'data-d': JSON.stringify({ text: s }), disabled: trava() }, s, icone('segue'))), h('p', { class: 'nota' }, v.privacy)),
    v.turns.map((t, i) => turno(t, i === v.turns.length - 1)),
  ];
}

function turno(t, ultimo) {
  return h('article', { class: 'turno', key: 'turno-' + t.id },
    h('p', { class: 'fala' }, t.question),
    t.state === 'thinking' ? h('div', { class: 'pensando' }, h('span', { class: 'gira' }), t.text)
      : t.state === 'answered' ? h('p', { class: 'resposta' }, t.text)
      : h('div', { class: 'pensando' }, h('span', { class: t.state === 'failed' ? 'coral' : '' }, t.text), ultimo && b('Tentar de novo', 'retry', { turn: t.id })),
    t.rule && h('div', { class: 'cartao' }, h('div', { class: 'linha' }, h('div', { class: 'abre' }, h('span', { class: 't' }, h('b', { class: 'solto' }, t.rule.title), h('small', { class: 'solto ' + (t.rule.isApplied ? 'menta' : '') }, t.rule.text))),
      !t.rule.isApplied ? b('Aplicar', 'applyRule', { turn: t.id }, { classe: 'cheio' }) : t.rule.canUndo && b('Desfazer', 'undoRule', { turn: t.id }))),
    t.cards.length > 0 && h('div', { class: 'cartao' }, t.cards.map(c => c.batch ? lote(c.batch) : [linha({ ...c.row, solta: !c.row.action && !c.row.opens }), c.reason && h('p', { class: 'motivo', key: 'motivo-' + c.row.id }, icone('talk'), h('span', null, c.reason))])),
    t.past && h('p', { class: 'nota' }, t.past),
    t.old && h('div', { class: 'pensando' }, h('span', null, t.old), b('Atualizar', 'renew', { turn: t.id })),
    t.provider && h('p', { class: 'nota' }, t.provider));
}

function campo() {
  const pensa = tela.talk?.isThinking;
  return h('form', { class: 'campo', key: 'campo', id: 'perguntar' },
    h('textarea', { id: 'pergunta', rows: '1', maxlength: '2000', value: rascunho, placeholder: tela.talk?.turns.length ? 'Pergunte mais' : 'Pergunte ou peça algo', 'aria-label': 'Pergunta', enterkeyhint: 'send' }),
    pensa ? b(icone('para'), 'stop', {}, { classe: 'so', rotulo: 'Parar a pergunta', key: 'para' }) : h('button', { class: 'b so cheio', type: 'submit', key: 'envia', 'aria-label': 'Enviar', disabled: trava() || pedindo.has('ask') }, icone('sobe')));
}

/* ---------- mais ---------- */
function mais() {
  const v = tela.more, cabo = cabeca('Mais');
  if (!v) return [cabo, esperando('Lendo o histórico')];
  const porta = (id, nome, texto) => h('div', { class: 'linha' + (lugar.open.includes(id) ? ' aberta' : ''), key: id }, h('button', { class: 'abre', type: 'button', 'data-faz': 'abre', 'data-d': JSON.stringify({ id }) }, h('span', { class: 't' }, h('b', null, nome), h('small', null, texto)), icone('segue')));
  return [
    cabo, cartao('portas', porta('regras', 'Regras de limpeza', v.rules), porta('pastas', 'Pastas de projetos', v.folders)),
    v.metric && h('div', { class: 'cartao metrica', key: 'metrica' }, h('div', null, h('b', null, 'Sobras por dia'), h('small', null, v.metric.note)),
      h('div', { class: 'dias', role: 'img', 'aria-label': v.metric.days.slice(-1).map(d => `Último dia, ${d.date}: ${d.text}`).join() }, v.metric.days.map(d => h('i', { class: d.isOver ? 'acima' : '', altura: pct(Math.max(.09, d.share)) })))),
    h('div', { class: 'grupo', key: 'titulo-historico' }, h('h2', null, 'Histórico')),
    !v.history ? nota('Não foi possível ler o histórico. As ações ficam bloqueadas até o arquivo voltar a abrir.', 'falha')
      : !v.history.length ? nota('Nada por aqui ainda. O que você fechar, parar ou apagar aparece aqui, com como desfazer.', 'vazio')
      : cartao('historico', corta('historico', v.history, feito, 30)),
  ];
}

function feito(e) {
  const a = estado(e.id, e.activity);
  return h('div', { class: 'linha' + (e.state === 'undone' ? ' apagada' : ''), key: e.id },
    h('div', { class: 'abre' }, h('span', { class: 't' }, h('b', null, e.title), h('small', { class: 'solto ' + (COR[a?.kind] || (e.state === 'failed' ? 'coral' : '')) }, a ? a.text : e.text))),
    a ? botoes({ id: e.id, title: e.title }, a) : e.undo && b(rotula(e.undo.title), 'undo', { row: e.id, entry: e.undo.id }, { rotulo: `${e.undo.title} ${e.title}` }));
}

/* ---------- detalhe ---------- */
function detalhe() {
  const id = aberta(), d = tela.open?.id === id ? tela.open : null;
  const volta = h('button', { class: 'b oco volta' + (lugar.open.length > 1 || lugar.tab === 'talk' || lugar.tab === 'disk' ? ' sempre' : ''), key: 'volta', type: 'button', 'data-faz': 'volta' }, icone('volta'), 'Voltar');
  if (!d) {
    const r = todas(tela).find(l => l.id === id);
    return h('div', { class: 'det', key: id }, volta, r && cima(r.title, r.detail || r.text), !mudo && h('span', { class: 'gira' }));
  }
  return h('div', { class: 'det', key: id }, volta, d.batch ? conferencia(id, d.batch) : d.sheet ? folha(id, d.sheet) : d.rules ? regras(d.rules) : d.folders ? pastas(d.folders) : item(d));
}

const cima = (nome, sub, lado) => h('header', { key: 'cima' }, h('div', null, h('h1', null, nome), sub && h('div', { class: 'sub' }, sub)), lado);
const falas = linhas => linhas.map(l => h('div', { class: 'dito', key: l.title }, h('small', null, l.title), h('p', null, l.text)));
const subtitulo = (texto, conta) => h('h2', { key: 'h-' + texto }, texto, conta != null && h('span', { class: 'n mudo' }, ` ${conta}`));

function item(d) {
  const r = d.row, a = estado(r.id, r.activity), pede = a?.kind === 'question';
  return [
    cima(r.title, r.detail, pede && r.size && h('span', { class: 'peso n' }, r.size)),
    pede ? pergunta(r.id, a) : h('div', { class: 'age', key: 'age' }, a ? h('p', { class: COR[a.kind] || 'mudo', key: 'fala' }, a.text) : h('p', { class: 'peso n', key: 'peso' }, r.size), (a || r.action?.kind !== 'open') && botoes(r, a)),
    d.story && h('div', { class: 'cartao conto', key: 'conto' }, falas(d.story.lines), d.story.note && h('p', { class: 'mudo' }, d.story.note),
      d.story.folder && h('div', { class: 'onde' }, h('span', null, d.story.folder, d.story.branch && h('small', null, `branch ${d.story.branch}`)), b(noMac('Abrir pasta'), 'revealFolder', { row: r.id }, { rotulo: 'Abrir a pasta no Mac' }))),
    d.tabs && [subtitulo(d.tabs.title), nota(d.tabs.note, 'nota-abas'), d.tabs.rows.length > 0 && cartao('abas', corta('abas|' + r.id, d.tabs.rows, t => linha({ ...t, solta: true, aba: true })))],
    d.parts.length > 0 && [(d.story || d.tabs) && subtitulo('Processos'), cartao('dentro', corta('dentro|' + r.id, d.parts, p => linha({ ...p, solta: !p.opens })))],
    d.pieces && [h('button', { class: 'b', key: 'pecas', type: 'button', 'data-faz': 'liga', 'data-d': JSON.stringify({ chave: 'pecas|' + r.id, para: !ligada('pecas|' + r.id) }) }, ligada('pecas|' + r.id) ? 'Esconder as peças' : d.pieces.title), ligada('pecas|' + r.id) && cartao('pecas-cartao', d.pieces.rows.map(p => linha({ ...p, solta: !p.opens })))],
    nota(d.footnote, 'pe'), d.help && h('p', { class: 'ajuda', key: 'ajuda' }, d.help),
  ];
}

function conferencia(id, c) {
  const pede = c.phase === 'question', marcado = s => quero.get(id + '|' + s.id) ?? s.isIncluded;
  const marcados = c.steps.filter(marcado).map(s => s.id), espera = pedindo.has(id), marcando = [...pedindo].some(p => p.startsWith(id + '|'));
  return [
    cima(c.title),
    h('p', { key: 'texto', class: pede && c.hasRisk ? 'ambar' : COR[c.phase] && !pede ? COR[c.phase] : 'mudo', role: 'status' }, c.text),
    h('div', { class: 'cartao passos', key: 'passos' }, c.steps.map(s => {
      const troca = pede && c.canChoose, sinal = { done: 'feito', running: 'gira' }[s.state];
      const conteudo = [
        h('span', { class: 'marca' + (pede ? (marcado(s) ? ' sim' : '') : ' ' + s.state) }, sinal === 'gira' ? h('span', { class: 'gira' }) : (pede ? marcado(s) : sinal) && icone('feito')),
        h('span', { class: 't' }, h('b', null, s.title), s.note && h('small', { class: 'solto ' + (s.state === 'failed' ? 'coral' : 'ambar') }, s.note)), h('span', { class: 'mudo d' }, s.detail),
      ];
      return troca ? h('button', { key: s.id, type: 'button', class: 'passo' + (marcado(s) ? '' : ' fora'), role: 'checkbox', 'aria-checked': String(marcado(s)), 'data-faz': 'step', 'data-d': JSON.stringify({ row: id, question: c.number, step: s.id, on: !marcado(s) }), disabled: trava() || espera || pedindo.has(id + '|' + s.id) }, conteudo) : h('div', { key: s.id, class: 'passo' }, conteudo);
    })),
    c.left.length > 0 && [subtitulo('Ficam como estão'), h('div', { class: 'cartao ficam', key: 'ficam' }, corta('ficam|' + id, c.left.map((l, i) => ({ ...l, id: i })), l => h('div', { key: 'fica-' + l.id, class: 'passo' }, h('span', { class: 't' }, l.title), h('span', { class: 'mudo d' }, l.text)), 5))],
    h('div', { class: 'barra', key: 'barra' },
      espera || c.phase === 'running' ? h('span', { class: 'gira' })
        : pede ? [b('Cancelar', 'deixa', { row: id, question: c.number }, { classe: 'oco' }), b(c.button, 'run', { row: id, question: c.number, steps: marcados }, { classe: c.hasRisk ? 'aviso' : 'cheio', desligado: !marcados.length || marcando || trava() })]
        : c.phase === 'ready' ? b(c.button, 'start', { row: id }, { classe: 'cheio' }) : b('Ok', 'deixa', { row: id }, {})),
  ];
}

const LUGAR = { here: 'ambar', twin: 'claro', main: 'menta', deleted: 'escuro' };
function folha(id, f) {
  const a = estado(f.row, f.activity), base = { row: id, commit: f.commit || undefined }, pede = a?.kind === 'question', anda = a?.kind === 'running' || pedindo.has(id) || pedindo.has(id + '|conta');
  const acao = { delete: ['Apagar a worktree', 'act', { ...base, seen: 'Apagar' }], trash: [f.trashTitle, 'trashSheet', base], take: [noMac('Levar para a main com IA'), 'take', { ...base, account: f.account.name }] }[f.main];
  return [
    cima(f.title, f.detail),
    f.past && h('div', { class: 'cartao conto', key: 'passada' }, h('div', { class: 'onde' }, h('b', null, 'Última conversa', h('small', null, f.past.when)), f.past.isOpen ? h('span', { class: 'mudo' }, 'aberta agora') : b(noMac('Retomar'), 'resume', base, { desligado: anda || trava(), rotulo: 'Retomar a conversa no Mac' })), falas(f.past.lines)),
    f.notice && h('div', { class: 'vazio', key: 'aviso' }, f.isReading && !f.isGone && h('span', { class: 'gira' }), h('b', null, f.notice.title), h('p', null, f.notice.text)),
    !f.isGone && f.count > 0 && h('div', { class: 'cartao onde-esta', key: 'onde-esta' },
      h('div', { class: 'conta' }, h('span', null, h('b', { class: 'n' }, f.count), f.count === 1 ? ' arquivo sem commit' : ' arquivos sem commit'), h('span', { class: 'n mudo' }, f.numbers)),
      h('div', { class: 'nivel fino', 'aria-hidden': 'true' }, f.places.map(p => h('i', { key: p.kind, class: LUGAR[p.kind], largura: pct(p.count / f.count) }))),
      f.places.map(p => h('div', { class: 'parte', key: 'parte-' + p.kind }, h('i', { class: LUGAR[p.kind] }), h('span', null, h('b', null, p.count), ' ' + p.text, p.note && h('small', null, p.note)))),
      !f.hasBase && h('small', { class: 'mudo' }, 'Sem uma main remota conhecida, não há com o que comparar.')),
    !f.isGone && f.commits.length > 0 && [subtitulo('Commits fora da main', f.commits.length + f.moreCommits), h('div', { class: 'cartao arquivos', key: 'commits' }, corta('commits|' + id, f.commits.map((t, i) => ({ t, i })), c => h('div', { key: 'c' + c.i }, h('span', null, c.t)), 4))],
    !f.isGone && f.files.map(g => [subtitulo(g.title, g.count), h('div', { class: 'cartao arquivos', key: 'arquivos-' + g.title }, corta('arquivos|' + id + g.title, g.files, x => h('div', { key: x.path }, h('span', { class: 'caminho' }, h('bdi', null, x.path)), x.isInMain ? h('small', { class: 'menta' }, 'na main') : h('small', { class: 'n' }, x.numbers || ''))),
      g.count > g.files.length && h('div', { key: 'resto' }, h('span', { class: 'mudo' }, `e mais ${g.count - g.files.length}`)))]),
    h('p', { class: 'ajuda', key: 'caminho' }, f.path),
    h('div', { class: 'barra folha', key: 'barra' },
      a && !pede && h('div', { class: 'age', key: 'fala' }, h('p', { class: COR[a.kind] || 'mudo' }, a.text), botoes({ id: f.row, title: f.title }, a)),
      pede ? pergunta(f.row, a) : !f.isGone && [
        acao && b(acao[0], acao[1], acao[2], { classe: 'cheio largo', key: 'principal', desligado: anda || trava() || (f.main === 'take' && !f.hasWork) }),
        f.main === 'take' && f.hasWork && h('label', { class: 'conta-ia', key: 'conta' }, h('span', null, f.account.isKnown ? 'Modo de plano, na conta' : 'Confira a conta:'), h('select', { 'data-conta': JSON.stringify(base), 'aria-label': 'Conta', value: quero.get(id + '|conta') ?? f.account.name, disabled: anda || trava() }, f.account.names.map(n => h('option', { value: n }, n)))),
        h('div', { class: 'outras', key: 'outras' },
          b(noMac('Terminal'), 'terminal', base, { desligado: anda || trava(), rotulo: 'Abrir no terminal, no Mac' }), b(noMac('Pasta'), 'reveal', base, { desligado: anda || trava(), rotulo: 'Mostrar a pasta no Finder, no Mac' }),
          f.canDiscard ? b('Descartar', 'discard', base, { desligado: anda || trava(), rotulo: 'Descartar os arquivos. A Ronda guarda uma cópia' }) : f.canTrash && f.main === 'take' && b('Apagar a pasta', 'trashSheet', base, { desligado: anda || trava(), rotulo: f.trashTitle })),
      ]),
  ];
}

function regras(r) {
  return [
    cima('Regras de limpeza'), nota(r.note, 'nota'),
    r.limits.map(l => h('div', { class: 'cartao limite', key: l.target }, h('b', null, l.title),
      h('div', { class: 'fatias', role: 'radiogroup', 'aria-label': l.title }, l.choices.map(c => h('button', { key: c.hours, type: 'button', role: 'radio', 'aria-checked': String(c.hours === (quero.get(l.target) ?? l.hours)), 'data-faz': 'rule', 'data-d': JSON.stringify({ row: l.target, hours: c.hours }), disabled: trava() || pedindo.has(l.target) }, c.title))), h('p', null, l.detail))),
    subtitulo('Projetos'), nota(r.projectsNote, 'nota-projetos'),
    cartao('projetos', r.projects.map(p => h('button', { class: 'chave', key: p.id, type: 'button', role: 'switch', 'aria-checked': String(quero.get(p.id) ?? p.isOn), 'data-faz': 'rule', 'data-d': JSON.stringify({ row: p.id, on: !p.isOn }), disabled: trava() || pedindo.has(p.id) }, h('span', null, p.name), h('i')))),
  ];
}

function pastas(lista) {
  return [
    cima('Pastas de projetos'), nota('A Ronda acha sozinha as que têm repositórios git, dentro da sua pasta pessoal. Tirar uma daqui só faz a Ronda parar de olhar: nada é apagado.', 'nota'),
    lista.length > 0 && cartao('pastas', lista.map(p => h('div', { class: 'linha' + (p.isRemoved ? ' apagada' : ''), key: p.id }, h('div', { class: 'abre' }, h('span', { class: 't' }, h('b', null, p.name), h('small', null, p.text))),
      pedindo.has(p.id) ? h('span', { class: 'gira' }) : b(p.isRemoved ? 'Incluir' : 'Tirar', 'folder', { row: p.id, on: p.isRemoved }, { rotulo: `${p.isRemoved ? 'Incluir' : 'Tirar'} ${p.name}` })))),
    nota('Para escolher outra pasta, abra Ajustes na Ronda do Mac.', 'so-mac'),
  ];
}

/* ---------- parear ---------- */
function entrada() {
  const marca = h('img', { src: 'icon-180.png', alt: '' });
  if (!instalado && !noSafari) return h('div', { class: 'centro', key: 'instala' }, h('div', { class: 'entrada' }, marca,
    h('h1', null, 'Ponha a Ronda na Tela de Início'),
    h('p', null, 'O pareamento vale só para o app instalado, então instale antes.'),
    h('ol', null, h('li', null, 'Toque em Compartilhar.'), h('li', null, 'Escolha Adicionar à Tela de Início.'), h('li', null, 'Abra a Ronda por lá e digite o código.')),
    h('button', { class: 'b oco', 'data-faz': 'safari' }, 'Usar aqui no navegador')));
  return h('form', { class: 'centro', key: 'parear', id: 'parear' }, h('div', { class: 'entrada' }, marca,
    h('h1', null, 'Digite o código do Mac'),
    h('p', null, 'Na Ronda, abra Ajustes e veja o código em Painel no iPhone. Ele vale por 2 minutos.'),
    h('input', { id: 'codigo', autocomplete: 'off', autocapitalize: 'characters', autocorrect: 'off', spellcheck: 'false', maxlength: '9', placeholder: 'ABCD-EFGH', 'aria-label': 'Código', 'aria-describedby': 'erro' }),
    h('div', { class: 'erro', id: 'erro', role: 'alert' }, aviso),
    h('button', { class: 'b cheio', type: 'submit', disabled: pedindo.has('parear') }, 'Parear')));
}
