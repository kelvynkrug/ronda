'use strict';
/* Movimento: a gota do menu, o detalhe que entra por cima da lista e a troca de áreas. Nada aqui decide o que aparece. */
const calmo = matchMedia('(prefers-reduced-motion: reduce)');
const deLado = matchMedia('(orientation: landscape), (max-width: 559px) and (min-aspect-ratio: 2/3)');
const acha = seletor => document.querySelector('#app ' + seletor);
const entre = (a, v, z) => Math.max(a, Math.min(v, z));

/** Mola que aceita outro alvo no meio do caminho, sem parar nem perder a velocidade. `fino`: quão perto conta como chegada. */
function mola(aplica, { forca, freio, fino, fim }) {
  let x = 0, v = 0, alvo = 0, quadro = 0, antes = 0;
  function poe(para) { cancelAnimationFrame(quadro); quadro = 0; x = alvo = para; v = 0; aplica(); fim?.(); }
  function anda(agora) {
    let falta = Math.min(.05, (agora - antes) / 1000);
    antes = agora;
    for (; falta > 0; falta -= .004) { const dt = Math.min(falta, .004); v += ((alvo - x) * forca - v * freio) * dt; x += v * dt; }
    if (Math.abs(alvo - x) < fino && Math.abs(v) < fino * 12) return poe(alvo);
    aplica(); quadro = requestAnimationFrame(anda);
  }
  function vai(para, veloz) {
    if (calmo.matches) return poe(para);
    alvo = para; if (veloz != null) v = veloz;
    aplica();
    if (!quadro && (x !== alvo || v)) { antes = performance.now(); quadro = requestAnimationFrame(anda); }
  }
  return { vai, poe, get x() { return x; }, get v() { return v; } };
}

/* ---------- menu ---------- */
/* A gota é uma lente: por dentro dela há uma cópia dos ícones, maior e mais clara, e a fila de baixo ganha um furo no mesmo lugar. */
const gota = mola(molda, { forca: 340, freio: 27, fino: .3 });
const ergue = mola(molda, { forca: 420, freio: 26, fino: .004 });
let vao = 0;  // de um ícone ao próximo
function mede() {
  const medida = parseFloat(getComputedStyle(acha('.gota'))[deLado.matches ? 'height' : 'width']);
  // Com o teclado aberto o menu não tem medida, e vale a última.
  if (medida && acha('.abas').offsetWidth) vao = medida;
}

function molda() {
  const menu = acha('.abas');
  if (!menu) return;
  const g = menu.querySelector('.gota'), fila = menu.querySelector('.fila'), dentro = g.firstChild, lado = deLado.matches, eixo = lado ? 'Y' : 'X';
  const x = gota.x, alto = ergue.x, meio = vao / 2, estica = Math.min(.3, Math.abs(gota.v) / 4200), cresce = 1 + .24 * alto;
  const longo = cresce * (1 + estica), curto = cresce * (1 - estica * .4), centro = x + meio;
  g.style.transform = `translate${eixo}(${x}px) scale(${lado ? `${curto},${longo}` : `${longo},${curto}`})`;
  // A cópia desfaz o esticão, para a lente deformar o vidro e não as letras.
  dentro.style.transformOrigin = lado ? `50% ${centro}px` : `${centro}px 50%`;
  dentro.style.transform = `translate${eixo}(${-x}px) scale(${lado ? `${cresce / curto},${cresce / longo}` : `${cresce / longo},${cresce / curto}`})`;
  fila.style.setProperty('--a', centro - meio * longo + 'px');
  fila.style.setProperty('--b', centro + meio * longo + 'px');
  menu.style.setProperty('--alto-da-gota', alto);
}

/* ---------- detalhe ---------- */
/** 0 é a lista, 1 é o detalhe por cima dela. Com os dois lado a lado não há o que mover. */
const passo = mola(() => {
  const lista = acha('.lista'), det = acha('.detalhe'), p = cabeLado.matches ? null : entre(0, passo.x, 1), anda = p > 0 && p < 1;
  if (!det) return;
  det.style.transform = anda || p === 0 ? `translateX(${(1 - p) * 100}%)` : '';
  lista.style.transform = anda ? `translateX(${p * -28}%)` : '';
  lista.style.opacity = anda ? 1 - p * .55 : '';
  lista.style.visibility = p === 1 ? 'hidden' : '';
}, { forca: 420, freio: 39, fino: .002, fim: () => { if (!passo.x && !aberta() && saindo) { saindo = null; pinta(true); } } });
let saindo = null;  // o detalhe que ainda está deslizando para fora

/** O que o detalhe mostra: o aberto ou, enquanto ele sai, o último que esteve ali, já sem responder. A folha em volta segura o toque. */
function noDetalhe() {
  if (aberta()) return saindo = detalhe();
  if (cabeLado.matches || !passo.x) saindo = null;
  return saindo && { ...saindo, props: { ...saindo.props, inert: true } };
}

function entra(alvo, eixo, de) {
  if (!alvo || calmo.matches) return;
  alvo.animate([{ opacity: 0, transform: `translate${eixo}(${de}px)` }, { opacity: 1, transform: 'none' }], { duration: 340, easing: 'cubic-bezier(.2,.85,.25,1)' });
}

/* ---------- depois de cada desenho ---------- */
const rolagens = {};  // onde a lista de cada aba parou
let vista = {};       // como a tela estava no desenho anterior
function acomoda() {
  const menu = acha('.abas'), main = acha('main');
  if (!menu) { vista = {}; return; }
  const indice = ABAS.findIndex(([id]) => id === lugar.tab), agora = { menu, main, indice, lado: deLado.matches, largo: cabeLado.matches, aberto: aberta(), fundo: lugar.open.length };
  const antes = vista, outra = main !== antes.main;
  vista = agora;
  mede();
  if (menu !== antes.menu || agora.lado !== antes.lado) gota.poe(indice * vao); else if (!pega) gota.vai(indice * vao);
  if (outra || agora.largo !== antes.largo) passo.poe(agora.aberto ? 1 : 0); else if (!puxa?.solto) passo.vai(agora.aberto ? 1 : 0);
  if (outra) {
    if (lugar.tab !== 'talk') acha('.lista').scrollTop = rolagens[lugar.tab] || 0;
    // A área nova vem do lado em que ela está no menu.
    if (antes.main && agora.lado === antes.lado) entra(main, agora.lado ? 'Y' : 'X', indice > antes.indice ? 34 : -34);
  } else if (agora.aberto && antes.aberto && agora.aberto !== antes.aberto && !antes.mostrada) {
    entra(acha('.det'), 'X', (agora.fundo < antes.fundo ? -1 : 1) * (agora.largo ? 18 : 60));
  }
}
addEventListener('resize', () => { if (pega || !vista.menu) return; mede(); gota.poe(vista.indice * vao); });

/* ---------- dedo ---------- */
let pega = null, puxa = null, soltou = -1e9;
const medeVelocidade = (d, agora, quando) => { const dt = quando - d.quando; if (dt > 0) { d.v = d.v * .4 + (agora - d.onde) / dt * .6; d.onde = agora; d.quando = quando; } };

document.addEventListener('pointerdown', e => {
  if (!e.isPrimary) return;
  if (e.target.closest('.abas')) { pega = { id: e.pointerId, x: e.clientX, y: e.clientY, mexeu: false }; ergue.vai(1); }
  else if (!cabeLado.matches && aberta() && e.target.closest('.detalhe')) puxa = { id: e.pointerId, x: e.clientX, y: e.clientY, aberto: aberta(), dentro: lugar.open.length > 1, solto: false, v: 0, onde: e.clientX, quando: e.timeStamp };
}, { passive: true });

document.addEventListener('pointermove', e => {
  if (e.pointerId === pega?.id) {
    const lado = deLado.matches, andou = lado ? e.clientY - pega.y : e.clientX - pega.x;
    if (!pega.mexeu && Math.abs(andou) < 8) return;
    pega.mexeu = true;
    const caixa = acha('.fila').getBoundingClientRect();
    pega.alvo = entre(0, (lado ? e.clientY - caixa.top : e.clientX - caixa.left) - vao / 2, vao * (ABAS.length - 1));
    gota.vai(pega.alvo);
  } else if (e.pointerId === puxa?.id) {
    const andou = e.clientX - puxa.x;
    if (!puxa.solto) {
      if (andou < 10 || andou < Math.abs(e.clientY - puxa.y) * 1.3) return;
      // Agarrado ainda entrando, ele segue de onde está.
      puxa.solto = true; puxa.x = e.clientX; puxa.de = puxa.dentro ? 1 : passo.x;
    }
    medeVelocidade(puxa, e.clientX, e.timeStamp);
    const p = entre(0, 1 - puxa.de + (e.clientX - puxa.x) / innerWidth, 1);
    puxa.p = p;
    // De um detalhe dentro de outro, volta-se ao de fora, e não à lista.
    if (puxa.dentro) { const det = acha('.det'); det.style.transform = `translateX(${p * 100}%)`; det.style.opacity = 1 - p; } else passo.poe(1 - p);
  }
}, { passive: true });

function larga(e) {
  const foi = e.type === 'pointerup';
  if (e.pointerId === pega?.id) {
    const { mexeu, alvo } = pega;
    pega = null; ergue.vai(0);
    if (!mexeu) return;
    soltou = performance.now();
    const indice = foi ? Math.round(alvo / vao) : vista.indice;
    if (indice === vista.indice) gota.vai(indice * vao); else { dedo = false; vaiPara(ABAS[indice][0]); }
  } else if (e.pointerId === puxa?.id) {
    const { solto, aberto, dentro, p = 0, v, quando } = puxa, veloz = e.timeStamp - quando < 80 ? v : 0;
    // O Mac pode ter fechado este detalhe durante o arrasto, e então não há o que voltar.
    const sai = foi && aberto === aberta() && veloz > -.15 && (p > .36 || veloz > .45);
    puxa = null;
    if (!solto) return;
    soltou = performance.now();
    if (dentro) {
      const det = acha('.det'), de = { transform: det.style.transform, opacity: det.style.opacity };
      det.style.transform = det.style.opacity = '';
      if (!sai) { if (!calmo.matches) det.animate([de, { transform: 'none', opacity: 1 }], { duration: 240, easing: 'ease-out' }); return; }
    } else passo.vai(sai || !aberta() ? 0 : 1, -veloz * 1000 / innerWidth);
    if (sai) { dedo = false; volta(); }
  }
}
for (const fim of ['pointerup', 'pointercancel']) document.addEventListener(fim, larga, { passive: true });
// Com o aparelho bloqueado no meio do gesto, o fim dele não chega.
document.addEventListener('visibilitychange', () => { for (const gesto of [pega, puxa]) if (gesto) larga({ type: 'pointercancel', pointerId: gesto.id, timeStamp: performance.now() }); });
// O dedo que arrastou não toca no botão que ficou embaixo dele.
document.addEventListener('click', e => { if (performance.now() - soltou < 80) { e.stopPropagation(); e.preventDefault(); } }, true);
