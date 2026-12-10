/* Cartola do CCDM — página do beta: portão de acesso, roteamento por abas e telas.
   Cada aba tem a sua função render*(el); as que ainda não existem mostram um aviso. */
window.Cartola = (() => {
  'use strict';

  const $ = (s, el = document) => el.querySelector(s);
  const $$ = (s, el = document) => [...el.querySelectorAll(s)];
  const esc = s => String(s ?? '').replace(/[&<>"']/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
  const iniciais = nome => {
    const p = String(nome || '?').trim().split(/\s+/);
    return (p.length > 1 ? p[0][0] + p.at(-1)[0] : p[0].slice(0, 2)).toUpperCase();
  };
  const semMovimento = () => matchMedia('(prefers-reduced-motion: reduce)').matches;

  const ABAS = ['inicio', 'time', 'mercado', 'aovivo', 'rodada', 'liga'];
  const ROBOS = {
    craques: 'Só craques', garimpeiro: 'Garimpeiro', fiel: 'Fiel ao Time 1', feeling: 'No feeling', mito: 'Copia o mito',
  };

  const estado = {
    painel: null,     // retorno de cartola_painel()
    rascunho: null,   // escalação em edição: {titulares: [id], reserva, capitao, nome}
    aba: null,
  };

  // ---------- Formatação ----------
  const nf2 = new Intl.NumberFormat('pt-BR', { minimumFractionDigits: 2, maximumFractionDigits: 2 });
  const nfPts = new Intl.NumberFormat('pt-BR', { maximumFractionDigits: 2 });
  const fmtC = v => `C$ ${nf2.format(v ?? 0)}`;
  const fmtPts = v => (v == null ? '—' : nfPts.format(v));
  const fmtVar = v => (v > 0 ? `▲ ${nf2.format(v)}` : v < 0 ? `▼ ${nf2.format(-v)}` : nf2.format(0));
  const SEMANA = ['dom', 'seg', 'ter', 'qua', 'qui', 'sex', 'sáb'];
  const dataLocal = iso => { const [a, m, d] = String(iso).split('-').map(Number); return new Date(a, m - 1, d); };
  const doisDig = n => String(n).padStart(2, '0');
  const fmtDia = iso => { const d = dataLocal(iso); return `${SEMANA[d.getDay()]} ${doisDig(d.getDate())}/${doisDig(d.getMonth() + 1)}`; };
  const diasAte = iso => { const h = new Date(); h.setHours(0, 0, 0, 0); return Math.round((dataLocal(iso) - h) / 864e5); };

  // Foto do jogador: iniciais por baixo, a foto por cima (some se não carregar)
  const fotoHtml = (j, cls = 'c-foto') => `
    <span class="${cls}" aria-hidden="true"><span>${esc(iniciais(j.nome))}</span>${
      j.foto ? `<img src="${esc(j.foto)}" alt="" loading="lazy" onerror="this.remove()">` : ''}</span>`;

  // ---------- Status do mercado ----------
  // rodada aberta = mercado aberto; fechada = fut rolando (ao vivo); encerrada/cancelada/sem rodada = fechado
  function statusMercado(rodada = estado.painel?.rodada) {
    if (rodada?.status === 'aberta') return { chave: 'aberto', rotulo: 'Aberto' };
    if (rodada?.status === 'fechada') return { chave: 'aovivo', rotulo: 'Ao vivo' };
    return { chave: 'fechado', rotulo: 'Fechado' };
  }
  const pilulaHtml = (st = statusMercado()) =>
    `<span class="c-pilula c-pilula-${st.chave}"><i aria-hidden="true"></i>${st.chave === 'aovivo' ? '' : '<span class="c-sr">Mercado </span>'}${st.rotulo}</span>`;

  function renderPlacar() {
    const r = estado.painel?.rodada;
    const st = statusMercado(r);
    document.body.dataset.mercado = st.chave;
    $('#c-placar').innerHTML = `${r ? `<span class="c-placar-rodada">Rodada <b class="num">${r.numero}</b></span>` : ''}${pilulaHtml(st)}`;
    $('#c-placar').hidden = false;
  }

  // ---------- Dados derivados ----------
  const porId = () => Object.fromEntries((estado.painel?.mercado || []).map(j => [j.id, j]));

  function rascunhoDoPainel(p) {
    const e = p.meu_time?.escalacao || [];
    return {
      titulares: e.filter(x => x.papel === 'titular').map(x => x.jogador_id),
      reserva: e.find(x => x.papel === 'reserva')?.jogador_id || null,
      capitao: e.find(x => x.capitao)?.jogador_id || null,
      nome: p.meu_time?.nome || '',
    };
  }

  // Situação da escalação salva, para o atalho da tela inicial
  function situacaoEscalacao() {
    const m = porId();
    const e = estado.painel?.meu_time?.escalacao || [];
    const titulares = e.filter(x => x.papel === 'titular');
    const reserva = e.find(x => x.papel === 'reserva');
    const capitao = e.find(x => x.capitao);
    const nulos = e.filter(x => m[x.jogador_id]?.status !== 'provavel');
    const jogadores = [...titulares, ...(reserva ? [reserva] : [])]
      .map(x => ({ ...(m[x.jogador_id] || { id: x.jogador_id, nome: x.jogador_id }), capitao: x.capitao, nulo: nulos.includes(x) }));
    let texto, ok = false;
    if (!e.length) texto = 'Você ainda não escalou ninguém';
    else if (nulos.length) texto = nulos.length === 1 ? '1 jogador está fora do sorteio e precisa sair' : `${nulos.length} jogadores estão fora do sorteio e precisam sair`;
    else if (titulares.length < 5) texto = 5 - titulares.length === 1 ? 'Falta 1 titular' : `Faltam ${5 - titulares.length} titulares`;
    else if (!reserva) texto = 'Falta a reserva de luxo';
    else if (!capitao) texto = 'Falta escolher o capitão';
    else { texto = `Time completo · capitão ${m[capitao.jogador_id]?.nome || capitao.jogador_id}`; ok = true; }
    return { jogadores, texto, ok };
  }

  // Empate: patrimônio, depois o seu time na frente, depois o nome. pos = posição com empate (1, 1, 3...).
  function ligaOrdenada(campo = 'pontos_temporada') {
    const v = t => t[campo] ?? 0;
    const lista = [...(estado.painel?.liga || [])].sort((a, b) =>
      v(b) - v(a) || (b.patrimonio ?? 0) - (a.patrimonio ?? 0) || (b.eu === true) - (a.eu === true) || a.nome.localeCompare(b.nome, 'pt-BR'));
    let pos = 0;
    return lista.map((t, i) => {
      if (!i || v(lista[i - 1]) !== v(t)) pos = i + 1;
      return { ...t, pos };
    });
  }
  const rotuloTime = t => (t.eu ? 'Você' : t.robo ? `Robô · ${ROBOS[t.robo] || t.robo}` : 'Cartoleiro');

  // ---------- Início ----------
  let contouPatrimonio = false;

  function renderInicio(el) {
    const p = estado.painel;
    const r = p.rodada;
    const st = statusMercado(r);
    const meu = p.meu_time;
    const patrimonio = meu?.patrimonio ?? 100;
    const [inteiro, centavos] = nf2.format(patrimonio).split(',');
    const nTimes = p.liga?.length || 0;
    const escalacao = situacaoEscalacao();

    el.innerHTML = `
      <div class="c-inicio">
        <article class="c-clube" aria-label="Seu clube">
          <div class="c-clube-campo" aria-hidden="true"></div>
          <header class="c-clube-cab">
            <h1 class="c-clube-nome">${esc(meu?.nome || 'Seu time')}</h1>
            <span class="c-clube-temp">Temporada ${esc(p.temporada)}</span>
          </header>
          <div class="c-patrimonio">
            <span class="c-patrimonio-rotulo">Patrimônio</span>
            <p class="c-patrimonio-valor num" aria-label="${esc(fmtC(patrimonio))}">
              <span class="c-moeda">C$</span><span class="c-patrimonio-int" data-alvo="${patrimonio}">${inteiro}</span><span class="c-cent">,${centavos}</span>
            </p>
          </div>
          <dl class="c-clube-nums">
            <div><dt>Última rodada</dt><dd class="num">${meu?.pontos_ultima == null ? '—' : `${fmtPts(meu.pontos_ultima)}<small>pts</small>`}</dd></div>
            <div><dt>Posição na liga</dt><dd class="num">${meu?.posicao ? `${meu.posicao}º<small>de ${nTimes}</small>` : '—'}</dd></div>
          </dl>
        </article>

        ${blocoMercado(r, st, escalacao)}

        ${blocoRanking()}
      </div>`;

    $$('[data-ir]', el).forEach(b => b.addEventListener('click', () => irAba(b.dataset.ir)));
    if (!contouPatrimonio) { contouPatrimonio = true; contarAte($('.c-patrimonio-int', el), patrimonio); }
  }

  function blocoMercado(r, st, escalacao) {
    if (!r) {
      return `
        <article class="c-mercado c-mercado-fechado">
          <div class="c-mercado-topo">${pilulaHtml(st)}</div>
          <p class="c-mercado-titulo">Sem fut agendado</p>
          <p class="c-mercado-sub">O mercado abre quando os times do próximo fut forem sorteados.</p>
        </article>`;
    }
    const dia = fmtDia(r.data);
    if (st.chave === 'aovivo') {
      return `
        <article class="c-mercado c-mercado-aovivo">
          <div class="c-mercado-topo">${pilulaHtml(st)}<span class="c-mercado-dia">${dia}</span></div>
          <p class="c-mercado-titulo">O fut está rolando</p>
          <p class="c-mercado-sub">As parciais sobem a cada gol lançado. A escalação está travada até o fim do fut.</p>
          <button class="c-btn c-btn-primario c-btn-cheio" type="button" data-ir="aovivo">Ver parciais</button>
        </article>`;
    }
    if (st.chave === 'fechado') {
      return `
        <article class="c-mercado c-mercado-fechado">
          <div class="c-mercado-topo">${pilulaHtml(st)}<span class="c-mercado-dia">${dia}</span></div>
          <p class="c-mercado-titulo">Rodada ${r.numero} ${r.status === 'cancelada' ? 'cancelada' : 'encerrada'}</p>
          <p class="c-mercado-sub">O mercado reabre quando os times do próximo fut forem sorteados.</p>
          ${r.status === 'encerrada' ? '<button class="c-btn c-btn-primario c-btn-cheio" type="button" data-ir="rodada">Ver como foi a rodada</button>' : ''}
        </article>`;
    }
    // aberto: contagem só até o dia (o fut não tem horário)
    const dias = diasAte(r.data);
    const contagem = dias > 1
      ? `<span class="c-contagem-num num">${dias}</span><span class="c-contagem-txt">dias<br>para o fut</span>`
      : dias === 1 ? '<span class="c-contagem-num">Amanhã</span><span class="c-contagem-txt">é dia<br>de fut</span>'
        : dias === 0 ? '<span class="c-contagem-num">Hoje</span><span class="c-contagem-txt">é dia<br>de fut</span>'
          : '<span class="c-contagem-num c-contagem-num-menor">Aguardando</span><span class="c-contagem-txt">o fut<br>começar</span>';
    const rostos = escalacao.jogadores.map(j =>
      `<li class="${j.nulo ? 'nulo' : ''}${j.capitao ? ' capitao' : ''}" title="${esc(j.nome)}${j.capitao ? ' (capitão)' : ''}${j.nulo ? ' (nulo)' : ''}">${fotoHtml(j)}</li>`).join('');
    return `
      <article class="c-mercado c-mercado-aberto">
        <div class="c-mercado-topo">${pilulaHtml(st)}<span class="c-mercado-dia">Rodada ${r.numero}</span></div>
        <div class="c-contagem">${contagem}</div>
        <p class="c-mercado-sub">Fecha quando o fut começar · ${dia}</p>
        <div class="c-escalacao ${escalacao.ok ? 'ok' : 'pendente'}">
          ${rostos ? `<ul class="c-rostos">${rostos}</ul>` : ''}
          <p>${esc(escalacao.texto)}</p>
        </div>
        <button class="c-btn c-btn-primario c-btn-cheio" type="button" data-ir="time">Escalar time</button>
      </article>`;
  }

  function blocoRanking() {
    const liga = ligaOrdenada();
    if (!liga.length) return '';
    const semPontos = liga.every(t => !t.pontos_temporada);
    const top = liga.slice(0, 3);
    const posEu = liga.findIndex(t => t.eu);
    // antes da primeira rodada todo mundo empata em 0: sem números de posição
    const linha = t => `
      <li class="c-rank-linha${t.eu ? ' eu' : ''}" data-pos="${semPontos ? '' : t.pos}">
        <b class="c-rank-pos num">${semPontos ? '–' : t.pos}</b>
        <span class="c-rank-time"><span class="c-rank-nome">${esc(t.nome)}</span><small>${esc(rotuloTime(t))}</small></span>
        <b class="c-rank-pts num">${fmtPts(t.pontos_temporada ?? 0)}<small>pts</small></b>
      </li>`;
    const proxima = estado.painel.rodada?.data ? ` no fut de ${fmtDia(estado.painel.rodada.data)}` : ' no próximo fut';
    return `
      <article class="c-ranking">
        <header class="c-sec-cab">
          <h2>Liga do beta</h2>
          <button class="c-link" type="button" data-ir="liga">Classificação</button>
        </header>
        <ol class="c-rank">
          ${top.map(linha).join('')}
          ${posEu >= 3 ? `<li class="c-rank-sep" aria-hidden="true"></li>${linha(liga[posEu])}` : ''}
        </ol>
        ${semPontos ? `<p class="c-nota">Ninguém pontuou ainda. A liga começa a valer${esc(proxima)}.</p>` : ''}
      </article>`;
  }

  // Única animação de entrada: o patrimônio sobe até o valor
  function contarAte(alvoEl, valor) {
    if (!alvoEl || semMovimento() || valor <= 0) return;
    const fim = Math.floor(valor), t0 = performance.now(), dur = 900;
    const passo = t => {
      const k = Math.min(1, (t - t0) / dur), e = 1 - (1 - k) ** 3;
      alvoEl.textContent = Math.round(fim * e).toLocaleString('pt-BR');
      if (k < 1) requestAnimationFrame(passo);
    };
    requestAnimationFrame(passo);
  }

  // ---------- Abas ainda em construção (Tasks 6 e 7) ----------
  function emBreve(el, titulo, texto) {
    el.innerHTML = `
      <div class="c-embreve">
        <h1>${esc(titulo)}</h1>
        <p>${esc(texto)}</p>
        <button class="c-btn" type="button" data-ir="inicio">Voltar ao início</button>
      </div>`;
    $('[data-ir]', el).addEventListener('click', () => irAba('inicio'));
  }
  function renderTime(el) { emBreve(el, 'Meu time', 'O campinho para escalar os 5 titulares, a reserva de luxo e o capitão chega na próxima versão do beta.'); }
  function renderMercado(el) { emBreve(el, 'Mercado', 'A lista dos sorteados com preço, média e MPV chega na próxima versão do beta.'); }
  function renderAoVivo(el) { emBreve(el, 'Ao vivo', 'As parciais do seu time e dos rivais durante o fut chegam na próxima versão do beta.'); }
  function renderRodada(el) { emBreve(el, 'Rodada', 'A pontuação por scout e o mito da rodada chegam na próxima versão do beta.'); }
  function renderLiga(el) { emBreve(el, 'Liga', 'A classificação por rodada, mês, temporada e patrimônio chega na próxima versão do beta.'); }

  const RENDER = { inicio: renderInicio, time: renderTime, mercado: renderMercado, aovivo: renderAoVivo, rodada: renderRodada, liga: renderLiga };

  // ---------- Roteamento ----------
  const abaDoHash = () => { const h = location.hash.slice(1); return ABAS.includes(h) ? h : 'inicio'; };

  function irAba(nome) {
    if (!ABAS.includes(nome)) nome = 'inicio';
    if (location.hash.slice(1) === nome) mostrar(nome);
    else location.hash = nome;   // o hashchange chama mostrar()
  }

  function mostrar(nome) {
    if (!estado.painel) return;
    const trocou = estado.aba !== nome;
    estado.aba = nome;
    $$('.cartola-painel').forEach(s => { s.hidden = s.id !== `c-${nome}`; });
    $$('#c-abas a').forEach(a => {
      if (a.dataset.aba === nome) a.setAttribute('aria-current', 'page');
      else a.removeAttribute('aria-current');
    });
    const el = $(`#c-${nome}`);
    RENDER[nome](el);
    if (trocou) {
      el.classList.remove('entrando');
      void el.offsetWidth;   // reinicia a animação de troca de aba
      el.classList.add('entrando');
      window.scrollTo({ top: 0, behavior: 'instant' });
    }
  }

  window.addEventListener('hashchange', () => mostrar(abaDoHash()));

  // ---------- Modal e aviso (usados pelas telas) ----------
  let focoAntes = null;
  function abrirModal(html) {
    focoAntes = document.activeElement;
    $('#c-modal-corpo').innerHTML = html;
    $('#c-modal').hidden = false;
    document.body.classList.add('c-modal-aberto');
    $('.c-modal-fechar').focus();
  }
  function fecharModal() {
    if ($('#c-modal').hidden) return;
    $('#c-modal').hidden = true;
    $('#c-modal-corpo').innerHTML = '';
    document.body.classList.remove('c-modal-aberto');
    focoAntes?.focus?.();
  }
  $('#c-modal').addEventListener('click', e => { if (e.target.closest('[data-fechar]')) fecharModal(); });
  document.addEventListener('keydown', e => { if (e.key === 'Escape') fecharModal(); });

  let toastTimer;
  function toast(msg) {
    const t = $('#c-toast');
    t.textContent = msg;
    t.hidden = false;
    clearTimeout(toastTimer);
    toastTimer = setTimeout(() => { t.hidden = true; }, 3200);
  }

  // ---------- Telas de estado ----------
  function so(id) {
    ['#c-carregando', '#c-portao', '#c-erro'].forEach(s => { $(s).hidden = s !== id; });
  }

  function portao(motivo) {
    so('#c-portao');
    $('#c-portao-motivo').textContent = motivo;
    $('#c-portao-motivo').hidden = !motivo;
  }

  function erro(msg) {
    so('#c-erro');
    $('#c-erro-msg').textContent = msg || 'Tente de novo em instantes.';
  }

  // ---------- Carga ----------
  async function recarregar() {
    estado.painel = await CartolaDados.painel();
    estado.rascunho = rascunhoDoPainel(estado.painel);
    renderPlacar();
    if (estado.aba) mostrar(estado.aba);
    return estado.painel;
  }

  async function iniciar() {
    so('#c-carregando');
    try {
      const s = await CartolaDados.sessao();
      if (!s) return portao('Entre no admin com o e-mail liberado para o beta e volte para esta página.');
      if (!(await CartolaDados.beta())) return portao(`Seu acesso ainda não foi liberado (${s.email}).`);
      await recarregar();
      so(null);
      $('#c-abas').hidden = false;
      document.body.classList.add('c-pronto');
      mostrar(abaDoHash());
    } catch (e) {
      console.error(e);
      erro(e.message);
    }
  }

  $('#c-erro-tentar').addEventListener('click', iniciar);
  iniciar();

  return {
    estado, irAba, recarregar, abrirModal, fecharModal, toast, statusMercado,
    util: { $, $$, esc, iniciais, fotoHtml, fmtC, fmtPts, fmtVar, fmtDia, diasAte, pilulaHtml, ligaOrdenada, rotuloTime, porId, ROBOS },
  };
})();
