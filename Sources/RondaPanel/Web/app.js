'use strict';
const CHAVE = 'ronda-segredo', ARRANJO = 'ronda-arranjo', VERSAO = 'ronda-versao';
const segredo = {
  get: () => localStorage.getItem(CHAVE),
  set: v => v ? localStorage.setItem(CHAVE, v) : localStorage.removeItem(CHAVE),
};

/* ---------- estado ---------- */
let tela = null;          // último retrato do Mac, com a aba à vista
let guardadas = {};       // último retrato de cada aba, só em memória
let pilhas = {};          // detalhes que cada aba tinha abertos
let desde = null;         // quando o último retrato chegou
let mudo = false;         // o Mac parou de responder
let antigo = false;       // voltou da suspensão e ainda não chegou retrato novo
let chegando = false;     // trocou de aba e o retrato dela ainda não veio
let tocada = false;       // o detalhe aberto foi escolha da pessoa
let aviso = '';           // texto da tela de pareamento
let noSafari = false;     // escolheu parear sem instalar
let mostrador = null;     // mostrador com a explicação aberta
let novaConversa = false; // perguntando se começa outra conversa
let chegou = false;       // resposta nova com a pessoa em outra aba
let rascunho = '';        // pergunta ainda não enviada
const lugar = { tab: 'home', open: [], grouping: 'project', order: 'memory', ...arranjo() };
const abertas = new Map();  // títulos e listas que a pessoa abriu ou fechou
const pedindo = new Set();  // linhas com pedido a caminho
const quero = new Map();    // como a pessoa deixou uma chave, até o Mac confirmar
const cabeLado = matchMedia('(min-width: 560px) and (min-height: 480px)');
const instalado = matchMedia('(display-mode: standalone)').matches || navigator.standalone === true;

function arranjo() {
  try { const { grouping, order } = JSON.parse(localStorage.getItem(ARRANJO)); return grouping && order ? { grouping, order } : {}; } catch { return {}; }
}
const aberta = () => lugar.open.at(-1);
const trava = () => mudo || antigo || chegando;
const ligada = (chave, padrao = false) => abertas.has(chave) ? abertas.get(chave) : padrao;

/** Linhas e lotes do retrato. */
function todas(t) {
  const achadas = [], anda = v => {
    if (Array.isArray(v)) v.forEach(anda);
    else if (v && typeof v === 'object') { if (v.id && v.title && ('detail' in v || 'phase' in v)) achadas.push(v); Object.values(v).forEach(anda); }
  };
  if (t) anda([t[lugar.tab], t.open]);
  return achadas;
}

/** Botões que agem num toque e onde cada um está na tela. Numa coluna só conta a parte de cima: o detalhe `aberto` ou a lista. */
const DEPRESSA = ['act', 'trash', 'closeTab', 'keep', 'confirm', 'run'];
const postos = aberto => new Map([...document.querySelectorAll(DEPRESSA.map(f => `[data-faz=${f}]`).join())].filter(e => cabeLado.matches || !aberto === !e.closest('.detalhe')).map(e => [(e.closest('.detalhe') ? 'd' : 'l') + e.dataset.faz + JSON.parse(e.dataset.d).row, e.getBoundingClientRect()]).filter(([, r]) => r.height && r.bottom > 0 && r.top < innerHeight));

let dedo = false, pendente = false, soltando = 0, mexeu = -1e9, falada = '';
/** `pedida`: a própria pessoa mudou a tela, e sabe onde vai tocar. */
function pinta(pedida = false) {
  // Com o dedo na tela nada se mexe: o toque cairia em outra linha.
  if (dedo) { pendente = true; return; }
  pendente = false;
  const antes = !pedida && postos(vista.aberto);
  filhos(document.getElementById('app'), [segredo.get() ? painel() : entrada()]);
  acompanha();
  if (antes && [...postos(aberta())].some(([qual, r]) => !antes.has(qual) || Math.abs(antes.get(qual).top - r.top) > 8)) mexeu = performance.now();
  acomoda();
}
/** A conversa desce até a última pergunta quando algo novo chega nela. */
function acompanha() {
  const turnos = lugar.tab === 'talk' && tela?.talk?.turns, ultimo = turnos && turnos.at(-1);
  const agora = ultimo ? ultimo.id + ultimo.state : '';
  if (ultimo && agora !== falada) document.querySelector('.turno:last-of-type')?.scrollIntoView({ block: 'start' });
  falada = agora;
}
const solta = e => { if (!e.isPrimary) return; clearTimeout(soltando); soltando = setTimeout(() => { dedo = false; if (pendente) pinta(); }, 60); };
addEventListener('pointerdown', e => { if (e.isPrimary) { clearTimeout(soltando); dedo = true; } }, { passive: true });
for (const fim of ['pointerup', 'pointercancel']) addEventListener(fim, solta, { passive: true });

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
      if (novo) recebe(JSON.parse(novo));
      if (novo || mudo) { mudo = false; pinta(); }
    }
  } catch { /* cai na nova tentativa abaixo */ } finally { clearTimeout(vigia); }
  if (!vivo() || document.hidden) return;
  // O fluxo acaba de minuto em minuto, e isso não é falha.
  if (!bem) tentativa++;
  if ((calado || tentativa >= 2) && !mudo) { mudo = true; pinta(); }
  religa = setTimeout(assiste, bem ? 0 : Math.min(1000 * tentativa, 5000));
}

function recebe(novo) {
  atualiza(novo.version);
  if (tela?.isThinking && !novo.isThinking && lugar.tab !== 'talk') chegou = true;
  guardadas[novo.place.tab] = novo;
  // O Mac esquece onde o celular estava quando a tela some por um tempo.
  if (!mesmoLugar(novo.place)) avisa();
  if (novo.place.tab !== lugar.tab) { if (tela) Object.assign(tela, { isThinking: novo.isThinking, isScanning: novo.isScanning }); return; }
  const mesmo = aberta() && novo.open?.id !== aberta() && tela?.open?.id === aberta();
  tela = mesmo && !mesmoLugar(novo.place) ? { ...novo, open: tela.open } : novo;
  // Os botões só voltam com o retrato do lugar certo.
  if (mesmoLugar(novo.place)) chegando = antigo = false;
  // O que estava aberto saiu da máquina.
  if (aberta() && mesmoLugar(novo.place) && !novo.open && novo[novo.place.tab]) { lugar.open = lugar.open.slice(0, -1); foi(); }
  escolhe();
}

const mesmoLugar = p => p.tab === lugar.tab && p.grouping === lugar.grouping && p.order === lugar.order && p.open.join('\n') === lugar.open.join('\n');

/** A Ronda do Mac foi atualizada: a página se recarrega uma vez por versão. */
function atualiza(versao) {
  const minha = document.querySelector('meta[name=versao]')?.content;
  if (!versao || versao === minha || rascunho || pedindo.size || sessionStorage.getItem(VERSAO) === versao) return;
  sessionStorage.setItem(VERSAO, versao);
  location.reload();
}

function esquece() {
  segredo.set(null);
  tela = desde = mostrador = null; guardadas = {}; pilhas = {}; lugar.open = []; lugar.tab = 'home';
  mudo = antigo = chegando = tocada = novaConversa = chegou = false; rascunho = falada = '';
  abertas.clear(); quero.clear(); pedindo.clear(); casa();
  aviso = 'Este iPhone não está mais pareado com o Mac.';
  pinta();
}

const espera = ms => new Promise(r => setTimeout(r, ms));
/** Devolve o texto do que deu errado, ou vazio. Repete com o mesmo id, e o Mac não faz duas vezes. */
async function pede(kind, dados) {
  const pedido = JSON.stringify({ id: crypto.randomUUID(), kind, ...dados });
  for (let vez = 0; vez < 3; vez++) {
    if (vez) await espera(700 * vez);
    try {
      const r = await fetch('command', { method: 'POST', headers: { Authorization: 'Bearer ' + segredo.get(), 'Content-Type': 'application/json' }, body: pedido, signal: AbortSignal.timeout(8000) });
      if (r.status === 401) { esquece(); return ''; }
      if (!r.ok) continue;
      const fala = await r.json();
      return fala.ok ? '' : fala.text;
    } catch { /* tenta de novo */ }
  }
  return 'O Mac não respondeu. Confira antes de tentar de novo.';
}

/** Conta ao Mac onde o celular está, um aviso de cada vez e sempre com o lugar mais novo. */
let avisando = false, denovo = false;
async function avisa() {
  denovo = true;
  if (avisando) return;
  avisando = true;
  while (denovo && segredo.get() && !document.hidden) {
    denovo = false;
    if (await pede('open', { place: lugar })) { denovo = true; await espera(2000); }
  }
  avisando = false;
}

const NO_MAC = ['reveal', 'revealFolder', 'terminal', 'resume'];
async function manda(kind, dados, marca = dados.row || kind) {
  if (pedindo.has(marca)) return false;
  pedindo.add(marca); pinta();
  const texto = await pede(kind, dados);
  // O retrato com o resultado vem pelo fluxo, logo em seguida.
  if (!texto) await espera(450);
  pedindo.delete(marca); quero.delete(marca);
  if (texto || NO_MAC.includes(kind) || dados.noMac) diz(texto || 'Abrindo no Mac.');
  pinta();
  return !texto;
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
  const caixa = document.getElementById('codigo');
  if (caixa) { caixa.value = ''; caixa.focus(); }
}

/* ---------- onde a pessoa está ---------- */
/* O navegador guarda só a profundidade, nunca o que estava aberto: o gesto de voltar fecha o detalhe de cima. */
const fundo = () => history.state?.fundo || 0;
/** Com lista e detalhe à vista sempre há um escolhido, e ele não conta como passo. Em Disco e Conversa o detalhe pode faltar. */
const fixo = () => cabeLado.matches && lugar.tab !== 'talk' && lugar.tab !== 'disk' ? 1 : 0;
let recuando = 0;
function casa() {
  const quer = Math.max(0, lugar.open.length - fixo()), tem = fundo();
  // No app instalado quem volta é o arrasto do próprio detalhe. Sem passos no histórico, o iOS não anima outro por cima.
  if (instalado || recuando || quer === tem) return;
  if (quer < tem) { recuando = setTimeout(() => { recuando = 0; }, 600); history.go(quer - tem); } else for (let n = tem + 1; n <= quer; n++) history.pushState({ fundo: n }, '');
}
/** Depois de mudar o que está aberto. */
function foi() { tocada = lugar.open.length > 0; casa(); avisa(); escolhe(); }

function vaiPara(tab) {
  if (tab === lugar.tab) { document.querySelector('.lista')?.scrollTo({ top: 0, behavior: 'smooth' }); return; }
  rolagens[lugar.tab] = acha('.lista')?.scrollTop;
  pilhas[lugar.tab] = tocada ? lugar.open.slice(0, 1) : [];
  lugar.tab = tab;
  lugar.open = cabeLado.matches ? pilhas[tab] || [] : [];
  novaConversa = false;
  if (tab === 'talk') chegou = false;
  // Enquanto o retrato novo não chega vale o último desta aba, com os botões travados.
  const antes = guardadas[tab];
  if (tela) { const { home, all, disk, talk, more, open, ...comum } = tela; tela = { ...comum, [tab]: antes?.[tab], open: antes?.open }; }
  chegando = true;
  foi(); pinta(true);
}

/** `dentro`: aberto a partir de outro detalhe, e Voltar leva a ele. */
function abre(id, dentro = false) {
  if (aberta() === id) return;
  lugar.open = (dentro ? [...lugar.open, id] : [id]).slice(-6);
  foi();
}
function volta() { lugar.open = lugar.open.slice(0, -1); foi(); pinta(true); }

addEventListener('popstate', e => {
  if (recuando) { clearTimeout(recuando); recuando = 0; return casa(); }
  const cabem = fundo() + fixo();
  if (lugar.open.length <= cabem) return casa();
  lugar.open = lugar.open.slice(0, cabem);
  // O Safari já mostrou a volta junto com o dedo.
  if (e.hasUAVisualTransition) { vista.mostrada = true; passo.poe(aberta() ? 1 : 0); }
  foi(); pinta(true);
});

/** Com as duas partes à vista, o detalhe nunca fica vazio onde há o que mostrar. */
function escolhe() {
  if (!cabeLado.matches || aberta() || !tela?.[lugar.tab]) return;
  // Ao abrir o aparelho com uma pergunta à espera, é ela que aparece.
  const pergunta = todas(tela).find(l => l.activity?.kind === 'question' || l.phase === 'question');
  const primeira = { home: () => todas(tela).find(l => 'detail' in l), all: () => tela.all.groups.filter(g => !g.title || ligada(g.id, g.hasPending)).flatMap(g => g.rows)[0], more: () => ({ id: 'regras' }) }[lugar.tab];
  const alvo = pergunta || primeira?.();
  if (!alvo) return;
  lugar.open = [alvo.id]; tocada = false;
  casa(); avisa();
}

cabeLado.addEventListener('change', () => {
  // Abrir ou fechar o aparelho no meio do uso mantém o que a pessoa escolheu.
  if (!cabeLado.matches && !tocada) lugar.open = [];
  casa(); avisa(); escolhe(); pinta();
});

/* ---------- toques ---------- */
const faco = {
  safari: () => { noSafari = true; },
  aba: d => vaiPara(d.id),
  volta,
  liga: d => { abertas.set(d.chave, d.para); },
  mostrador: d => { mostrador = mostrador === d.id ? null : d.id; },
  nova: () => { novaConversa = true; document.querySelector('.lista')?.scrollTo(0, 0); },
  fica: () => { novaConversa = false; },
  abre: (d, alvo) => mostra(d.id, alvo),
  rever: (d, alvo) => {
    mostra(d.id, alvo);
    if (!trava() && todas(tela).find(l => l.id === d.id)?.phase === 'ready') manda('start', { row: d.id });
  },
  // Terminada a conferência, o celular volta para de onde veio.
  deixa: d => { manda('cancel', d); if (!cabeLado.matches || lugar.open.length > 1) volta(); },
  reset: d => { novaConversa = false; manda('reset', d); },
  ask: d => pergunta_(d.text),
  step: d => { const marca = d.row + '|' + d.step; quero.set(marca, d.on); manda('step', d, marca); },
  rule: d => { quero.set(d.row, d.hours ?? d.on); manda('rule', d); },
};
function mostra(id, alvo) {
  abre(id, !!alvo.closest('.detalhe'));
  dedo = false; pinta(true);
  document.querySelector('.detalhe')?.scrollTo(0, 0);
}
async function pergunta_(text) {
  const guarda = rascunho;
  rascunho = '';
  if (!await manda('ask', { text }) && !rascunho) { rascunho = guarda; pinta(); }
}

document.addEventListener('click', e => {
  const alvo = e.target.closest('[data-faz]');
  if (!alvo || alvo.disabled) return;
  const { faz } = alvo.dataset, dados = JSON.parse(alvo.dataset.d || '{}');
  if (faco[faz]) { dedo = false; faco[faz](dados, alvo); pinta(true); return; }
  // A lista se moveu debaixo do dedo, ou ainda desliza: o toque podia ser para outra linha.
  if (DEPRESSA.includes(faz)) {
    if ((passo.x > .02 && passo.x < .98) || performance.now() - mexeu < 400) return diz('A lista acabou de mudar. Toque de novo.');
    if (faz === 'act' && cabeLado.matches && alvo.closest('.lista') && lugar.tab !== 'talk' && lugar.tab !== 'disk') abre(dados.row);
  }
  manda(faz, dados);
});

document.addEventListener('change', e => {
  const { muda: chave, conta } = e.target.dataset;
  if (chave) {
    lugar[chave] = e.target.value;
    localStorage.setItem(ARRANJO, JSON.stringify({ grouping: lugar.grouping, order: lugar.order }));
    chegando = true;
    avisa(); dedo = false; pinta(true);
  } else if (conta) {
    const base = JSON.parse(conta), marca = base.row + '|conta';
    quero.set(marca, e.target.value);
    dedo = false;
    manda('account', { ...base, account: e.target.value }, marca);
  }
});

document.addEventListener('submit', e => {
  e.preventDefault();
  if (e.target.id === 'perguntar') { if (rascunho.trim() && !trava() && !tela?.talk?.isThinking) pergunta_(rascunho.trim()); return; }
  const codigo = document.getElementById('codigo').value;
  if (codigo.replace(/[^a-z0-9]/gi, '').length === 8) pareia(codigo); else { aviso = 'O código tem 8 caracteres.'; pinta(); }
});
document.addEventListener('keydown', e => {
  if (e.target.id !== 'pergunta' || e.key !== 'Enter' || e.shiftKey || e.isComposing) return;
  e.preventDefault();
  e.target.form.requestSubmit();
});
document.addEventListener('input', e => {
  if (e.target.id === 'pergunta') { rascunho = e.target.value; return; }
  if (e.target.id !== 'codigo') return;
  const limpo = e.target.value.replace(/[^a-z0-9]/gi, '').toUpperCase().slice(0, 8);
  e.target.value = limpo.length > 4 ? limpo.slice(0, 4) + '-' + limpo.slice(4) : limpo;
});

/* Com o aparelho aberto em pé, a divisa vai para onde a pessoa arrastar e fica lá nas próximas vezes. */
const DIVISA = 'ronda-divisa';
const reparte = parte => document.documentElement.style.setProperty('--corte', parte * 100 + 'vh');
if (+localStorage.getItem(DIVISA)) reparte(+localStorage.getItem(DIVISA));
document.addEventListener('pointerdown', e => {
  const divisa = e.target.closest('.divisa');
  if (!divisa || !e.isPrimary) return;
  const folga = e.clientY - divisa.offsetTop;
  let parte = null;
  const arrasta = m => {
    parte = (m.clientY - folga) / innerHeight;
    // Perto da dobra ela encaixa no meio.
    if (Math.abs(parte - .5) < .015) parte = .5;
    reparte(parte);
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
    if (parte !== .5) parte = divisa.offsetTop / innerHeight;
    reparte(parte);
    localStorage.setItem(DIVISA, parte);
  }, { once: true });
});

/* O teclado do iPhone cobre a página em vez de encolhê-la. */
visualViewport?.addEventListener('resize', () => {
  const coberto = innerHeight - visualViewport.height > 120;
  document.documentElement.classList.toggle('teclado', coberto);
  document.documentElement.style.setProperty('--alto', visualViewport.height + 'px');
  if (coberto) scrollTo(0, 0);
});

document.addEventListener('visibilitychange', () => {
  dedo = false;
  if (document.hidden) { clearTimeout(religa); fluxo?.abort(); fluxo = null; return; }
  antigo = !!desde && Date.now() - desde > 15000;
  pinta(); assiste();
});
addEventListener('online', assiste);

history.replaceState({ fundo: 0 }, '');
if ('serviceWorker' in navigator) navigator.serviceWorker.register('sw.js').catch(() => {});
pinta();
assiste();
