'use strict';
const CHAVE = 'ronda-segredo', SVG = 'http://www.w3.org/2000/svg';
const segredo = {
  get: () => localStorage.getItem(CHAVE),
  set: v => v ? localStorage.setItem(CHAVE, v) : localStorage.removeItem(CHAVE),
};

/* ---------- desenho: a tela é refeita a cada retrato, mexendo só no que mudou ---------- */
// Tudo o que vem do Mac entra como texto, nunca como HTML.
const h = (tag, props, ...kids) => ({ tag, props: props || {}, kids: kids.flat(2).filter(k => k != null && k !== false && k !== '') });

function nasce(v) {
  if (typeof v !== 'object') return document.createTextNode(v);
  const e = ['svg', 'path'].includes(v.tag) ? document.createElementNS(SVG, v.tag) : document.createElement(v.tag);
  e._tag = v.tag; e._k = v.props.key; e._p = {};
  muda(e, v);
  return e;
}
function muda(e, v) {
  if (typeof v !== 'object') { if (e.data !== String(v)) e.data = v; return; }
  for (const nome of new Set([...Object.keys(e._p), ...Object.keys(v.props)])) {
    const novo = v.props[nome], velho = e._p[nome];
    if (novo === velho || nome === 'key') continue;
    if (nome === 'largura') e.style.width = novo;
    else if (nome === 'disabled') e.disabled = !!novo;
    else if (novo == null || novo === false) e.removeAttribute(nome);
    else e.setAttribute(nome, novo);
  }
  e._p = v.props;
  filhos(e, v.kids);
}
const serve = (n, v) => typeof v === 'object' ? n._tag === v.tag : n.nodeType === 3;
function filhos(pai, kids) {
  const chaves = new Map([...pai.childNodes].filter(n => n._k != null).map(n => [n._k, n]));
  let aqui = pai.firstChild;
  for (const v of kids) {
    const k = typeof v === 'object' ? v.props.key : null;
    let n = k != null ? chaves.get(k) : aqui && aqui._k == null ? aqui : null;
    if (n && serve(n, v)) muda(n, v); else n = nasce(v);
    if (n === aqui) aqui = aqui.nextSibling; else pai.insertBefore(n, aqui);
  }
  while (aqui) { const fora = aqui; aqui = aqui.nextSibling; fora.remove(); }
}

/* ---------- estado ---------- */
let tela = null;          // último retrato do Mac
let desde = null;         // quando ele chegou
let mudo = false;         // o Mac parou de responder
let antigo = false;       // voltou da suspensão e ainda não chegou retrato novo
let tocada = false;       // a linha aberta foi escolha da pessoa
let aberta = null;        // linha com o detalhe à vista
let aviso = '';           // texto da tela de pareamento
let noSafari = false;     // escolheu parear sem instalar
const pedindo = new Set();
const cabeLado = matchMedia('(min-width: 560px) and (min-height: 480px)');
const instalado = matchMedia('(display-mode: standalone)').matches || navigator.standalone === true;

let dedo = false, pendente = false, soltando = 0, ordem = '', mexeu = -1e9;
const trava = () => mudo || antigo;
function pinta() {
  // Com o dedo na tela nada se mexe: o toque cairia em outra linha.
  if (dedo) { pendente = true; return; }
  pendente = false;
  const nova = linhas().map(l => l.id + (l.activity?.kind === 'question')).join();
  if (ordem && nova !== ordem) mexeu = performance.now();
  ordem = nova;
  filhos(document.getElementById('app'), [segredo.get() ? painel() : entrada()]);
}
const solta = () => { clearTimeout(soltando); soltando = setTimeout(() => { dedo = false; if (pendente) pinta(); }, 60); };
addEventListener('pointerdown', () => { clearTimeout(soltando); dedo = true; }, { passive: true });
for (const fim of ['pointerup', 'pointercancel']) addEventListener(fim, solta, { passive: true });

/* ---------- telas ---------- */
const TITULO = { watch: 'Vale uma olhada', busy: 'Em uso' };
const hora = d => d.toLocaleTimeString('pt-BR', { hour: '2-digit', minute: '2-digit' });
const linhas = () => tela?.sections?.flatMap(s => s.rows) || [];
const partes = texto => { const i = texto.lastIndexOf(' '); return [texto.slice(0, i), texto.slice(i + 1)]; };

function painel() {
  if (!tela?.memory) return h('div', { class: 'centro', key: 'espera' }, h('div', { class: 'entrada' }, mudo ? parado() : [h('span', { class: 'gira' }), h('h1', null, 'Dando a primeira volta'), h('p', null, 'Lendo sessões, containers e apps do Mac.')]));
  return h('main', { key: 'painel', class: (aberta ? 'com-detalhe' : '') + (trava() ? ' velho' : '') },
    h('section', { class: 'painel lista', key: 'lista' }, mudo && parado(), alivio(), tela.sections.map(secao)),
    h('div', { class: 'divisa', key: 'divisa', role: 'separator', 'aria-orientation': 'horizontal', 'aria-label': 'Divisa entre a lista e o detalhe' }),
    h('section', { class: 'painel detalhe', key: 'detalhe', 'aria-label': 'Detalhe' }, detalhe()));
}

function parado() {
  return h('div', { class: 'parado', key: 'parado', role: 'alert' }, desde ? `O Mac não responde desde ${hora(desde)}. O que aparece aqui é de antes.` : 'O Mac não responde. Ele pode estar dormindo, sem rede ou com o painel desligado na Ronda.');
}

function alivio() {
  const m = tela.memory, solto = tela.sections.find(s => s.id === 'safe'), tem = !!solto.size;
  const [n, un] = partes(tem ? solto.size : m.used), cor = { warning: 'ambar', critical: 'coral' }[m.level] || '';
  return h('div', { class: 'alivio', key: 'alivio' },
    h('div', { class: 'rotulo' }, tem ? 'Dá para soltar agora, sem perder nada' : 'Nada parado para soltar. Memória em uso'),
    h('div', { class: 'numero n' }, n, h('small', null, un)),
    h('div', { class: 'nivel', 'aria-hidden': 'true' },
      h('i', { largura: `${Math.max(0, m.share - solto.share) * 100}%` }), h('i', { class: 'sai', largura: `${solto.share * 100}%` })),
    h('div', { class: 'faixa' }, h('span', null, h('span', { class: cor }, m.text), ` · ${m.usage}`), tela.cpu && h('span', { class: 'n' }, `CPU ${tela.cpu}`)));
}

function secao(s) {
  if (!s.rows.length) return null;
  return [
    TITULO[s.id] && h('div', { class: 'grupo', key: 'titulo-' + s.id }, h('h2', null, TITULO[s.id]), h('span', { class: 'n mudo' }, s.size || '')),
    h('div', { class: 'cartao', key: 'cartao-' + s.id }, s.rows.map(linha)),
  ];
}

const COR = { done: 'menta', failed: 'coral', question: 'ambar' };
function estado(r) {
  if (pedindo.has(r.id)) return { kind: 'running', text: 'Falando com o Mac' };
  return r.activity;
}

function linha(r) {
  const a = estado(r), dica = a ? (a.kind === 'question' ? 'Esperando sua resposta' : a.text) : r.detail;
  return [
    h('div', { class: 'linha' + (r.id === aberta ? ' aberta' : ''), key: r.id },
      h('button', { class: 'abre', 'data-faz': 'abre', 'data-linha': r.id },
        h('span', { class: 'ponto ' + (r.presence || '') }),
        h('span', { class: 't' }, h('b', null, r.title), h('small', { class: (COR[a?.kind] || (r.isGrowing ? 'ambar' : '')) + (a && a.kind !== 'question' ? ' solto' : '') }, dica)),
        !a && h('span', { class: 'v n' }, r.size)),
      botao(r, a)),
    a?.kind === 'question' && h('div', { class: 'caixa', key: r.id + '|pergunta' }, pergunta(r, a)),
  ];
}

function botao(r, a) {
  if (a?.kind === 'running') return h('span', { class: 'gira', key: 'gira', role: 'progressbar', 'aria-label': a.text });
  if (a?.kind === 'question') return null;
  if (a?.undo) return h('button', { class: 'b', key: 'volta', 'data-faz': 'undo', 'data-linha': r.id, 'data-registro': a.undo.id, disabled: trava() }, a.undo.title);
  if (a) return h('button', { class: 'b oco', key: 'ok', 'data-faz': 'cancel', 'data-linha': r.id, disabled: trava() }, 'Ok');
  return r.action && h('button', { class: 'b' + (r.action.isFull ? ' cheio' : ''), key: 'age', 'data-faz': 'act', 'data-linha': r.id, 'data-visto': r.action.isFull ? r.action.title : null, 'aria-label': `${r.action.title} ${r.title}`, disabled: trava() }, r.action.title);
}

function pergunta(r, a) {
  return h('div', { class: 'pergunta', role: 'group' }, h('p', null, a.text), h('div', null,
    h('button', { class: 'b oco', 'data-faz': 'cancel', 'data-linha': r.id, 'data-pergunta': a.question, disabled: trava() }, 'Cancelar'),
    h('button', { class: 'b aviso', 'data-faz': 'confirm', 'data-linha': r.id, 'data-pergunta': a.question, disabled: trava() }, r.action?.title || 'Confirmar')));
}

function detalhe() {
  const r = linhas().find(l => l.id === aberta);
  if (!r) return null;
  const a = estado(r), dentro = tela.open?.row.id === r.id ? tela.open : null;
  return h('div', { class: 'det', key: r.id },
    h('button', { class: 'b oco volta', 'data-faz': 'volta' }, h('svg', { viewBox: '0 0 24 24', 'aria-hidden': 'true' }, h('path', { d: 'M14.5 5.5 8 12l6.5 6.5' })), 'Voltar'),
    h('header', null, h('div', null, h('h1', null, r.title), h('div', { class: 'sub' }, r.detail)), a?.kind === 'question' && h('span', { class: 'peso n' }, r.size)),
    a?.kind === 'question' ? pergunta(r, a) : h('div', { class: 'age' }, a ? h('p', { class: COR[a.kind] || 'mudo', key: 'fala' }, a.text) : h('p', { class: 'peso n', key: 'peso' }, r.size), botao(r, a)),
    dentro?.parts.length > 0 && h('div', { class: 'cartao' }, dentro.parts.map(p => h('div', { class: 'peca', key: p.id }, h('span', null, p.title, h('small', null, p.detail)), h('span', { class: 'n mudo' }, p.size)))),
    dentro?.help && h('p', { class: 'ajuda' }, dentro.help));
}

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

/* ---------- conversa com o Mac ---------- */
let fluxo = null, tentativa = 0, religa = 0;

async function assiste() {
  clearTimeout(religa);
  fluxo?.abort();
  if (!segredo.get() || document.hidden) return;
  const meu = fluxo = new AbortController(), vivo = () => fluxo === meu;
  let vigia, bem = false;
  // O Mac dá sinal a cada 5 s, mesmo sem novidade. Dormindo, ele não recusa: só não responde.
  let calado = false;
  const vigiar = ms => { clearTimeout(vigia); vigia = setTimeout(() => { calado = true; meu.abort(); }, ms); };
  try {
    vigiar(7000);
    const r = await fetch('stream', { headers: { Authorization: 'Bearer ' + segredo.get() }, signal: meu.signal, cache: 'no-store' });
    if (r.status === 401) { if (vivo()) esquece(); return; }
    if (!r.ok) throw new Error(r.status);
    const leitor = r.body.pipeThrough(new TextDecoderStream()).getReader();
    let resto = '';
    for (;;) {
      const { value, done } = await leitor.read();
      if (done || !vivo()) break;
      vigiar(13000);
      const pedacos = (resto + value).split('\n');
      resto = pedacos.pop();
      const novo = pedacos.filter(Boolean).pop();
      bem = true; tentativa = 0; desde = new Date();
      if (novo) { tela = JSON.parse(novo); escolhe(); }
      if (novo || mudo) { mudo = false; if (novo) antigo = false; pinta(); }
    }
  } catch { /* cai na nova tentativa abaixo */ } finally { clearTimeout(vigia); }
  if (!vivo() || document.hidden) return;
  // O fluxo acaba de minuto em minuto, e isso não é falha.
  if (!bem) tentativa++;
  if ((calado || tentativa >= 2) && !mudo) { mudo = true; pinta(); }
  religa = setTimeout(assiste, bem ? 0 : Math.min(1000 * tentativa, 5000));
}

function esquece() {
  segredo.set(null);
  tela = desde = aberta = null; mudo = false;
  aviso = 'Este iPhone não está mais pareado com o Mac.';
  pinta();
}

/** Com as duas partes à vista, o detalhe nunca fica vazio. */
function escolhe() {
  const todas = linhas();
  if (aberta && !todas.some(l => l.id === aberta)) { aberta = null; tocada = false; if (history.state?.detalhe) history.back(); }
  // Ao abrir o aparelho com uma pergunta à espera, é ela que aparece.
  if (!aberta && cabeLado.matches && todas.length) abre((todas.find(l => l.activity?.kind === 'question') || todas[0]).id);
  // O Mac esquece a linha aberta quando a tela some por um tempo.
  else if (aberta && tela.open?.row.id !== aberta) manda('open', { row: aberta });
}

function abre(id) {
  aberta = id;
  manda('open', { row: id });
}

const espera = ms => new Promise(r => setTimeout(r, ms));
async function manda(kind, dados) {
  const pedido = JSON.stringify({ id: crypto.randomUUID(), kind, ...dados }), silencioso = kind === 'open';
  if (!silencioso) { if (pedindo.has(dados.row)) return; pedindo.add(dados.row); pinta(); }
  let texto = 'O Mac não respondeu. Confira a linha antes de tentar de novo.';
  // Repete com o mesmo id: o Mac não faz duas vezes.
  for (let vez = 0; vez < 3; vez++) {
    if (vez) await espera(700 * vez);
    try {
      const r = await fetch('command', { method: 'POST', headers: { Authorization: 'Bearer ' + segredo.get(), 'Content-Type': 'application/json' }, body: pedido, signal: AbortSignal.timeout(8000) });
      if (r.status === 401) { esquece(); texto = ''; break; }
      if (!r.ok) continue;
      const fala = await r.json();
      texto = fala.ok ? '' : fala.text;
      break;
    } catch { /* tenta de novo */ }
  }
  if (silencioso) return;
  // O retrato com o resultado vem pelo fluxo, logo em seguida.
  if (!texto) await espera(350);
  pedindo.delete(dados.row);
  if (texto) diz(texto);
  pinta();
}

let some = 0;
function diz(texto) {
  const t = document.getElementById('toast');
  t.textContent = texto; t.className = 'sim';
  clearTimeout(some); some = setTimeout(() => { t.className = ''; }, 5000);
}

async function pareia(codigo) {
  aviso = ''; pedindo.add('parear'); pinta();
  try {
    const r = await fetch('pair', { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ code: codigo }), signal: AbortSignal.timeout(8000) });
    const fala = await r.json();
    if (fala.secret) { segredo.set(fala.secret); } else aviso = fala.text || 'Não deu para parear.';
  } catch { aviso = 'O Mac não respondeu. Confira se o painel está ligado na Ronda.'; }
  pedindo.delete('parear'); pinta();
  if (segredo.get()) return assiste();
  const campo = document.getElementById('codigo');
  if (campo) { campo.value = ''; campo.focus(); }
}

/* ---------- toques ---------- */
document.addEventListener('click', e => {
  const alvo = e.target.closest('[data-faz]');
  if (!alvo || alvo.disabled) return;
  const { faz, linha: row, pergunta: question, registro: entry, visto: seen } = alvo.dataset;
  if (faz === 'safari') { noSafari = true; pinta(); }
  else if (faz === 'volta') history.back();
  else if (faz === 'abre') {
    if (!cabeLado.matches && !history.state?.detalhe) history.pushState({ detalhe: true }, '');
    tocada = true; abre(row); dedo = false; pinta();
    document.querySelector('.detalhe')?.scrollTo(0, 0);
  } else {
    // A lista se moveu debaixo do dedo: o toque podia ser para outra linha.
    if (faz === 'act' && performance.now() - mexeu < 400) return diz('A lista acabou de mudar. Toque de novo.');
    if (faz === 'act' && cabeLado.matches) { tocada = true; if (aberta !== row) abre(row); }
    manda(faz, { row, question, entry, seen });
  }
});

/* Aberto em pé, a divisa vai para onde a pessoa arrastar e fica lá nas próximas vezes. */
const DIVISA = 'ronda-divisa';
const corta = parte => document.documentElement.style.setProperty('--corte', parte * 100 + '%');
if (+localStorage.getItem(DIVISA)) corta(+localStorage.getItem(DIVISA));
document.addEventListener('pointerdown', e => {
  const divisa = e.target.closest('.divisa');
  if (!divisa || !e.isPrimary) return;
  const inteiro = divisa.parentElement, folga = e.clientY - divisa.offsetTop;
  let parte = null;
  const arrasta = m => {
    parte = (m.clientY - folga) / inteiro.offsetHeight;
    // Perto da dobra ela encaixa no meio.
    if (Math.abs(parte - .5) < .015) parte = .5;
    corta(parte);
  };
  divisa.setPointerCapture(e.pointerId);
  divisa.classList.add('pega');
  divisa.addEventListener('pointermove', arrasta);
  divisa.addEventListener('lostpointercapture', () => {
    divisa.removeEventListener('pointermove', arrasta);
    divisa.classList.remove('pega');
    // Fechar ou girar o aparelho no meio do arrasto esconde a divisa: não há posição para guardar.
    if (parte === null || !divisa.offsetParent) return;
    // Guarda onde ela parou de fato, já dentro dos limites.
    if (parte !== .5) parte = divisa.offsetTop / inteiro.offsetHeight;
    corta(parte);
    localStorage.setItem(DIVISA, parte);
  }, { once: true });
});
addEventListener('popstate', () => { if (!cabeLado.matches) { aberta = null; tocada = false; pinta(); } });
cabeLado.addEventListener('change', () => {
  // Abrir ou fechar o aparelho no meio do uso mantém a linha que a pessoa escolheu.
  if (tela) { 
    if (cabeLado.matches) escolhe();
    else if (aberta && !history.state?.detalhe) { if (tocada) history.pushState({ detalhe: true }, ''); else aberta = null; }
  }
  pinta();
});
document.addEventListener('submit', e => {
  e.preventDefault();
  const codigo = document.getElementById('codigo').value;
  if (codigo.replace(/[^a-z0-9]/gi, '').length === 8) pareia(codigo); else { aviso = 'O código tem 8 caracteres.'; pinta(); }
});
document.addEventListener('input', e => {
  if (e.target.id !== 'codigo') return;
  const limpo = e.target.value.replace(/[^a-z0-9]/gi, '').toUpperCase().slice(0, 8);
  e.target.value = limpo.length > 4 ? limpo.slice(0, 4) + '-' + limpo.slice(4) : limpo;
});
document.addEventListener('visibilitychange', () => { 
  dedo = false;
  if (document.hidden) { clearTimeout(religa); fluxo?.abort(); fluxo = null; return; }
  antigo = !!desde && Date.now() - desde > 15000;
  pinta(); assiste();
});
addEventListener('online', assiste);

if (history.state?.detalhe) history.replaceState(null, '');
if ('serviceWorker' in navigator) navigator.serviceWorker.register('sw.js').catch(() => {});
pinta();
assiste();
