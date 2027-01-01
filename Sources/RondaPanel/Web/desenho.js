'use strict';
/* ---------- desenho: a tela é refeita a cada retrato, mexendo só no que mudou ---------- */
// Tudo o que vem do Mac entra como texto, nunca como HTML.
const SVG = 'http://www.w3.org/2000/svg';
const h = (tag, props, ...kids) => ({ tag, props: props || {}, kids: kids.flat(Infinity).filter(k => k != null && k !== false && k !== '') });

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
    else if (nome === 'altura') e.style.height = novo;
    else if (nome === 'cor') e.style.color = novo;
    else if (nome === 'disabled') e.disabled = !!novo;
    else if (nome === 'value' && v.tag !== 'option') continue;
    else if (novo == null || novo === false) e.removeAttribute(nome);
    else e.setAttribute(nome, novo);
  }
  e._p = v.props;
  filhos(e, v.kids);
  // Depois dos filhos: a escolha só existe quando as opções já estão lá.
  if (v.props.value != null && v.tag !== 'option' && e.value !== v.props.value) e.value = v.props.value;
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

const TRACO = {
  home: 'M12 20a8 8 0 1 1 8-8M12 12l5.5-5.5M12 15.5a3.5 3.5 0 1 1 3.5-3.5',
  all: 'M8.5 6.5H20M8.5 12H20M8.5 17.5H20M4.5 6.5h.01M4.5 12h.01M4.5 17.5h.01',
  disk: 'M5.5 5h13L21 13.5V18a1.5 1.5 0 0 1-1.5 1.5h-15A1.5 1.5 0 0 1 3 18v-4.500zM3 13.500h18M16.500 16.500h.01',
  talk: 'M12 3.500l1.900 5.100a3 3 0 0 0 1.800 1.800l5.100 1.900-5.100 1.900a3 3 0 0 0-1.800 1.800L12 21l-1.900-5a3 3 0 0 0-1.800-1.800l-5.100-1.900 5.100-1.900a3 3 0 0 0 1.800-1.800z',
  more: 'M12 7.500V12l3 2M4.500 9A8 8 0 1 1 4 12M4 5v4.200h4.200',
  volta: 'M14.5 5.5 8 12l6.5 6.5',
  segue: 'M9.5 6l6 6-6 6',
  lixo: 'M5 7h14M10 7V4.500h4V7M7 7l.8 12.500h8.400L17 7M10.500 10.500v5.500M13.500 10.500v5.500',
  gira: 'M19.500 12a7.500 7.500 0 1 1-2.200-5.300L19.500 9M19.500 4.500V9H15',
  sobe: 'M12 19V5.500M6 11l6-6 6 6',
  para: 'M7.500 7.500h9v9h-9z',
  feito: 'M6 12.500l4 4 8.500-9',
};
const icone = nome => h('svg', { viewBox: '0 0 24 24', 'aria-hidden': 'true', class: 'i' }, h('path', { d: TRACO[nome] }));
