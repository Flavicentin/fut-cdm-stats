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
  const porId = (p = estado.painel) => Object.fromEntries((p?.mercado || []).map(j => [j.id, j]));

  // ---------- Escalação em edição (rascunho) ----------
  // titulares tem sempre 5 vagas (null = vaga livre): vender alguém não faz os outros trocarem de lugar no campinho.
  // Fica no sessionStorage até ser salvo, preso à rodada, ao time e à escalação salva de quando começou.
  const VAGAS = 5;
  const CHAVE_RASCUNHO = 'cartola-rascunho';

  function rascunhoDoPainel(p) {
    const e = p?.meu_time?.escalacao || [];
    const titulares = e.filter(x => x.papel === 'titular').map(x => x.jogador_id).slice(0, VAGAS);
    return {
      titulares: [...titulares, ...Array(VAGAS - titulares.length).fill(null)],
      reserva: e.find(x => x.papel === 'reserva')?.jogador_id || null,
      capitao: e.find(x => x.capitao)?.jogador_id || null,
      nome: p?.meu_time?.nome || '',
    };
  }
  // a ordem das vagas não importa para o servidor
  const assinatura = r => JSON.stringify([r.titulares.filter(Boolean).sort(), r.reserva || null, r.capitao || null]);
  const alterado = () => !!estado.rascunho && assinatura(estado.rascunho) !== assinatura(rascunhoDoPainel(estado.painel));

  function limparRascunho() {
    try { sessionStorage.removeItem(CHAVE_RASCUNHO); } catch (e) { /* sem storage */ }
  }

  function guardarRascunho() {
    const p = estado.painel;
    if (!alterado()) return limparRascunho();
    try {
      sessionStorage.setItem(CHAVE_RASCUNHO, JSON.stringify({
        rodada: p.rodada?.id ?? null, time: p.meu_time?.id ?? null, base: assinatura(rascunhoDoPainel(p)), rascunho: estado.rascunho,
      }));
    } catch (e) { /* sem storage (aba anônima, cota cheia): o rascunho vive só na memória */ }
  }

  function restaurarRascunho(p) {
    const base = rascunhoDoPainel(p);
    let salvo = null;
    try { salvo = JSON.parse(sessionStorage.getItem(CHAVE_RASCUNHO) || 'null'); } catch (e) { /* sem storage ou JSON quebrado */ }
    if (!salvo) return base;
    const vale = p.rodada?.status === 'aberta' && salvo.rodada === p.rodada.id
      && salvo.time === (p.meu_time?.id ?? null) && salvo.base === assinatura(base);
    if (!vale) { limparRascunho(); return base; }
    // só aceita ids que ainda estão no mercado, sem repetir
    const m = porId(p), vistos = new Set(), s = salvo.rascunho || {};
    const aceita = id => typeof id === 'string' && !!m[id] && !vistos.has(id) && !!vistos.add(id);
    const titulares = Array.from({ length: VAGAS }, (_, i) => (aceita(s.titulares?.[i]) ? s.titulares[i] : null));
    const reserva = aceita(s.reserva) ? s.reserva : null;
    const capitao = titulares.includes(s.capitao) ? s.capitao : null;
    return { titulares, reserva, capitao, nome: base.nome };
  }

  const centavos = v => Math.round(v * 100) / 100;
  const idsDoRascunho = (r = estado.rascunho) => [...r.titulares.filter(Boolean), ...(r.reserva ? [r.reserva] : [])];

  function contas(r = estado.rascunho) {
    const m = porId();
    const patrimonio = estado.painel?.meu_time?.patrimonio ?? 100;
    const custo = centavos(idsDoRascunho(r).reduce((t, id) => t + (m[id]?.preco ?? 0), 0));
    return { patrimonio, custo, saldo: centavos(patrimonio - custo) };
  }

  // Mesmas regras do salvar_escalacao, na ordem em que o cartoleiro resolve; msg = o que falta
  function validar(r = estado.rascunho) {
    const m = porId();
    const c = contas(r);
    const titulares = r.titulares.filter(Boolean);
    const nulos = idsDoRascunho(r).filter(id => m[id]?.status !== 'provavel');
    const faltam = VAGAS - titulares.length;
    let msg = null;
    if (statusMercado().chave !== 'aberto') msg = 'Mercado fechado';
    else if (nulos.length === 1) msg = `${m[nulos[0]]?.nome || nulos[0]} não vai jogar: venda e escale outro`;
    else if (nulos.length) msg = `${nulos.length} jogadores não vão jogar: venda e escale outros`;
    else if (faltam) msg = faltam === 1 ? 'Falta 1 titular' : `Faltam ${faltam} titulares`;
    else if (!r.reserva) msg = 'Falta a reserva de luxo';
    else if (!r.capitao || !titulares.includes(r.capitao)) msg = 'Toque num titular para escolher o capitão';
    else if (c.saldo < 0) msg = `Faltam ${fmtC(-c.saldo)}: troque alguém por um mais barato`;
    return { ...c, ok: !msg, msg };
  }

  // Por que dá (ou não dá) para comprar: {ok, rotulo, dica, destino}
  function podeComprar(j) {
    const r = estado.rascunho;
    if (idsDoRascunho().includes(j.id)) return { ok: false, rotulo: 'No time ✓' };
    if (j.status !== 'provavel') return { ok: false, rotulo: 'Fora do fut' };
    const vaga = r.titulares.includes(null);
    if (!vaga && r.reserva) return { ok: false, rotulo: 'Time cheio' };
    const falta = centavos(j.preco - contas().saldo);
    if (falta > 0) return { ok: false, rotulo: 'Comprar', dica: `Faltam ${fmtC(falta)}` };
    return { ok: true, rotulo: 'Comprar', destino: vaga ? 'titular' : 'reserva' };
  }

  function alterouRascunho() {
    guardarRascunho();
    if (estado.aba) mostrar(estado.aba);
  }

  function comprar(id) {
    const j = porId()[id];
    if (!j || statusMercado().chave !== 'aberto') return;
    const pode = podeComprar(j);
    if (!pode.ok) return;
    const r = estado.rascunho;
    if (pode.destino === 'titular') r.titulares[r.titulares.indexOf(null)] = id;
    else r.reserva = id;
    alterouRascunho();
    const completo = !r.titulares.includes(null) && r.reserva;
    toast(`${j.nome} ${pode.destino === 'titular' ? 'entrou como titular' : 'é a sua reserva de luxo'}${
      completo && !r.capitao ? ' · agora escolha o capitão no Meu time' : ''}`);
  }

  function vender(id) {
    const r = estado.rascunho;
    r.titulares = r.titulares.map(x => (x === id ? null : x));
    if (r.reserva === id) r.reserva = null;
    if (r.capitao === id) r.capitao = null;
    alterouRascunho();
  }

  function tornarCapitao(id) {
    if (!estado.rascunho.titulares.includes(id)) return;
    estado.rascunho.capitao = id;
    alterouRascunho();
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
      v(b) - v(a) || (b.patrimonio ?? 0) - (a.patrimonio ?? 0) || (b.eu === true) - (a.eu === true) || (a.nome || '').localeCompare(b.nome || '', 'pt-BR'));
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

  // ---------- Peças comuns do time e do mercado ----------
  const nomesTimes = () => estado.painel?.rodada?.times_nomes || [];
  // chip do time sorteado, com a cor do time no fut (mesmas cores do admin: --time-0..3)
  function chipTime(j) {
    const t = Number(j.time);
    if (!(t >= 1 && t <= 4)) return '<span class="c-chip-time fora">Fora do fut</span>';
    return `<span class="c-chip-time pt-cor-${t - 1}">${esc(nomesTimes()[t - 1] || `Time ${t}`)}</span>`;
  }
  const statusHtml = j => (j.status === 'provavel'
    ? '<span class="c-status ok" title="Provável: sorteado para o fut">✓<span class="c-sr"> Provável</span></span>'
    : '<span class="c-status nulo" title="Nulo: fora do sorteio">✗<span class="c-sr"> Nulo</span></span>');
  const classeVar = v => (v > 0 ? 'sobe' : v < 0 ? 'desce' : 'igual');
  const fmtPct = v => `${nfPts.format(Math.round(v ?? 0))}%`;

  function numerosHtml(j, cls = 'c-nums') {
    return `
      <dl class="${cls}">
        <div><dt>Média</dt><dd class="num">${fmtPts(j.media)}</dd></div>
        <div><dt>Último</dt><dd class="num">${fmtPts(j.ultimo)}</dd></div>
        <div><dt title="Mínimo para valorizar">MPV</dt><dd class="num">${fmtPts(j.mpv)}</dd></div>
        <div><dt>Escalado</dt><dd class="num">${fmtPct(j.escalados_pct)}</dd></div>
      </dl>`;
  }

  const mercadoAberto = () => statusMercado().chave === 'aberto';

  // ---------- Meu time (campinho) ----------
  // vagas em arco 2-1-2, em % do gramado (x, y do topo da foto)
  const POSICOES = [[24, 9], [76, 9], [50, 36], [19, 63], [81, 63]];
  let salvando = false;

  function vagaJogador(j, { capitao = false, banco = false, pos = '' } = {}) {
    const nulo = j.status !== 'provavel';
    const rotulo = `${j.nome}, ${fmtC(j.preco)}${capitao ? ', capitão' : ''}${nulo ? ', não vai jogar' : ''}${banco ? ', reserva de luxo' : ''}`;
    return `
      <button class="c-vaga${banco ? ' c-vaga-banco' : ''}${nulo ? ' nulo' : ''}${capitao ? ' capitao' : ''}" type="button"
        ${pos} data-jogador="${esc(j.id)}" aria-label="${esc(rotulo)}">
        <span class="c-vaga-foto">
          ${fotoHtml(j, 'c-foto c-foto-g')}
          ${capitao ? '<b class="c-cap" aria-hidden="true">C</b>' : ''}
          ${nulo ? '<span class="c-selo-nulo" aria-hidden="true">✗ não vai</span>' : ''}
        </span>
        <span class="c-vaga-nome">${esc(j.nome)}</span>
        <span class="c-vaga-preco num">${esc(fmtC(j.preco))}</span>
      </button>`;
  }

  function vagaLivre({ banco = false, pos = '' } = {}) {
    const rotulo = banco ? 'Reserva de luxo' : 'Titular';
    if (!mercadoAberto()) {
      return `<div class="c-vaga vazia travada${banco ? ' c-vaga-banco' : ''}" ${pos}>
        <span class="c-vaga-foto"><span class="c-vaga-mais" aria-hidden="true">–</span></span><span class="c-vaga-nome">Vaga livre</span></div>`;
    }
    return `
      <button class="c-vaga vazia${banco ? ' c-vaga-banco' : ''}" type="button" ${pos} data-ir="mercado" aria-label="${rotulo}: vaga livre, escolher no mercado">
        <span class="c-vaga-foto"><span class="c-vaga-mais" aria-hidden="true">+</span></span>
        <span class="c-vaga-nome">${banco ? 'Escolher' : 'Escalar'}</span>
      </button>`;
  }

  function renderTime(el) {
    const p = estado.painel, r = estado.rascunho, m = porId();
    const aberto = mercadoAberto();
    const v = validar();
    const sujo = alterado();
    const jog = id => m[id] || { id, nome: id, status: 'nulo' };
    const vagas = r.titulares.map((id, i) => {
      const pos = `style="--x:${POSICOES[i][0]}%;--y:${POSICOES[i][1]}%"`;
      return id ? vagaJogador(jog(id), { capitao: r.capitao === id, pos }) : vagaLivre({ pos });
    }).join('');
    const vazio = !idsDoRascunho().length;
    const sub = !p.rodada ? 'Sem fut agendado'
      : aberto ? `Rodada ${p.rodada.numero} · fecha quando o fut começar · ${fmtDia(p.rodada.data)}`
        : `Rodada ${p.rodada.numero} · escalação travada`;
    let aviso = '';
    if (!p.rodada) {
      aviso = '<p class="c-aviso c-aviso-fechado">Sem fut agendado — o mercado abre quando os times forem sorteados</p>';
    } else if (!aberto) {
      aviso = `<p class="c-aviso c-aviso-fechado">Mercado fechado — acompanhe no Ao vivo
        ${statusMercado().chave === 'aovivo' ? '<button class="c-link" type="button" data-ir="aovivo">Ver parciais</button>' : ''}</p>`;
    } else if (vazio) {
      aviso = `<p class="c-aviso">Monte o seu time: <b>5 titulares</b> e <b>1 reserva de luxo</b>, com ${esc(fmtC(v.patrimonio))} para gastar. Toque no <b>+</b> para ir ao mercado.</p>`;
    }
    const saldoNeg = v.saldo < 0;
    const msg = v.ok ? (sujo ? 'Pronto para salvar' : 'Escalação salva ✓') : v.msg;

    el.innerHTML = `
      <div class="c-time">
        <header class="c-time-cab">
          <h1 class="c-time-nome">${esc(p.meu_time?.nome || 'Meu time')}</h1>
          ${sujo && aberto ? '<span class="c-nao-salvo">Não salvo</span>' : ''}
          <p class="c-time-sub">${esc(sub)}</p>
        </header>
        ${aviso}
        <div class="c-campo" role="group" aria-label="Titulares">
          <div class="c-campo-linhas" aria-hidden="true"><i></i></div>
          ${vagas}
        </div>
        <section class="c-banco" aria-label="Reserva de luxo">
          <div class="c-banco-info">
            <span class="c-selo-luxo">★ Reserva de luxo</span>
            <p>Troca de lugar com o titular que pontuar menos, se fizer mais pontos que ele. Se o capitão não jogar, ela herda a braçadeira.</p>
          </div>
          ${r.reserva ? vagaJogador(jog(r.reserva), { banco: true }) : vagaLivre({ banco: true })}
        </section>
        ${aberto && !vazio ? '<p class="c-dica">Toque num jogador para torná-lo capitão (pontos x1,5), vender ou ver os números.</p>' : ''}
      </div>
      <div class="c-rodape" role="region" aria-label="Orçamento e salvar">
        <dl class="c-contas">
          <div><dt>Patrimônio</dt><dd class="num">${esc(fmtC(v.patrimonio))}</dd></div>
          <div><dt>Custo</dt><dd class="num">${esc(fmtC(v.custo))}</dd></div>
          <div class="${saldoNeg ? 'neg' : ''}"><dt>Saldo</dt><dd class="num">${esc(fmtC(v.saldo))}</dd></div>
        </dl>
        <div class="c-rodape-acao">
          <p class="c-rodape-msg${v.ok ? ' ok' : ''}" aria-live="polite">${esc(msg)}</p>
          <button class="c-btn c-btn-primario c-btn-salvar" type="button" data-salvar ${v.ok && !salvando ? '' : 'disabled'}>
            ${salvando ? 'Salvando…' : 'Salvar escalação'}
          </button>
        </div>
      </div>`;
  }

  function abrirAcoes(id) {
    const r = estado.rascunho;
    const j = porId()[id] || { id, nome: id, status: 'nulo' };
    const titular = r.titulares.includes(id);
    const capitao = r.capitao === id;
    const nulo = j.status !== 'provavel';
    const aberto = mercadoAberto();
    const papel = `${titular ? 'Titular' : 'Reserva de luxo'}${capitao ? ' · capitão' : ''}`;
    abrirModal(`
      <div class="c-acoes">
        <header class="c-ficha-cab">
          ${fotoHtml(j, 'c-foto c-foto-g')}
          <div class="c-ficha-id">
            <h2 id="c-modal-titulo">${esc(j.nome)}</h2>
            <p>${chipTime(j)}<span>${esc(papel)}</span></p>
          </div>
          <b class="c-ficha-preco num">${esc(fmtC(j.preco))}</b>
        </header>
        ${nulo ? '<p class="c-aviso c-aviso-nulo">✗ Não foi sorteado para este fut: não pontua. Venda e escale outro.</p>' : ''}
        <div class="c-acoes-botoes">
          ${aberto && titular && !nulo ? `
            <button class="c-btn c-btn-cheio c-btn-cap" type="button" data-acao="capitao" ${capitao ? 'disabled' : ''}>
              <b class="c-cap" aria-hidden="true">C</b>${capitao ? 'Já é o capitão' : 'Tornar capitão · pontos x1,5'}
            </button>` : ''}
          ${aberto ? `<button class="c-btn c-btn-cheio c-btn-vender" type="button" data-acao="vender">Vender · volta ${esc(fmtC(j.preco))}</button>` : ''}
          <button class="c-btn c-btn-cheio" type="button" data-acao="atleta">Ver atleta</button>
        </div>
      </div>`);
    $$('#c-modal-corpo [data-acao]').forEach(b => b.addEventListener('click', () => {
      const acao = b.dataset.acao;
      if (acao === 'atleta') return abrirAtleta(id);
      fecharModal();
      if (acao === 'capitao') { tornarCapitao(id); toast(`${j.nome} é o capitão`); }
      if (acao === 'vender') { vender(id); toast(`${j.nome} vendido · ${fmtC(j.preco)} de volta`); }
    }));
  }

  // Ficha do atleta com os números do mercado (o modal completo, com histórico e gráfico, é da Task 7)
  function abrirAtleta(id) {
    const j = porId()[id] || { id, nome: id, status: 'nulo' };
    abrirModal(`
      <div class="c-ficha">
        <header class="c-ficha-cab">
          ${fotoHtml(j, 'c-foto c-foto-g')}
          <div class="c-ficha-id">
            <h2 id="c-modal-titulo">${esc(j.nome)}</h2>
            <p>${chipTime(j)}${j.status === 'provavel' ? '<span class="c-status ok">✓ Provável</span>' : '<span class="c-status nulo">✗ Nulo</span>'}</p>
          </div>
          <div class="c-ficha-preco">
            <b class="num">${esc(fmtC(j.preco))}</b>
            <span class="c-var ${classeVar(j.variacao)}">${esc(fmtVar(j.variacao ?? 0))}</span>
          </div>
        </header>
        ${numerosHtml(j, 'c-nums c-nums-ficha')}
        <p class="c-nota">${j.jogos ?? 0} ${j.jogos === 1 ? 'jogo' : 'jogos'} na temporada. MPV é o mínimo de pontos para valorizar na próxima rodada.</p>
      </div>`);
  }

  async function salvar() {
    if (salvando || !validar().ok) return;
    const r = estado.rascunho;
    salvando = true;
    mostrar('time');
    try {
      await CartolaDados.salvarEscalacao({
        titulares: r.titulares.filter(Boolean), reserva: r.reserva, capitao: r.capitao, nome: r.nome || null,
      });
    } catch (e) {
      // a mensagem do servidor (regra do salvar_escalacao) vai direto para o cartoleiro
      console.error(e);
      salvando = false;
      toast(e.message || 'Não deu para salvar. Tente de novo.');
      if (estado.aba === 'time') mostrar('time');
      return;
    }
    limparRascunho();
    salvando = false;
    try {
      await recarregar();
      toast('Escalação salva ✓');
    } catch (e) {
      console.error(e);
      toast('Escalação salva ✓ · não deu para atualizar a tela, recarregue a página');
    }
  }

  $('#c-time').addEventListener('click', e => {
    const alvo = e.target.closest('[data-jogador], [data-ir], [data-salvar]');
    if (!alvo) return;
    if (alvo.dataset.ir) irAba(alvo.dataset.ir);
    else if (alvo.dataset.jogador) abrirAcoes(alvo.dataset.jogador);
    else salvar();
  });

  // ---------- Mercado ----------
  const filtro = { time: 0, ordem: 'preco' };   // time 0 = todos
  const ORDENS = {
    preco: ['Preço', j => j.preco ?? 0],
    media: ['Média', j => j.media ?? 0],
    ultimo: ['Último', j => j.ultimo ?? -Infinity],
    escalados: ['Mais escalados', j => j.escalados_pct ?? 0],
  };

  function cardMercado(j, aberto) {
    const noTime = idsDoRascunho().includes(j.id);
    const pode = podeComprar(j);
    const acao = !aberto ? '' : `
      <div class="c-card-acao">
        <button class="c-btn ${pode.ok ? 'c-btn-primario' : ''} c-btn-comprar" type="button" data-comprar="${esc(j.id)}"
          ${pode.ok ? '' : 'disabled'} aria-label="${esc(`${pode.rotulo} ${j.nome}${pode.dica ? `, ${pode.dica.toLowerCase()}` : ''}`)}">${esc(pode.rotulo)}</button>
        ${pode.dica ? `<small class="c-card-dica">${esc(pode.dica)}</small>` : ''}
      </div>`;
    return `
      <li class="c-card${j.status !== 'provavel' ? ' nulo' : ''}${noTime ? ' no-time' : ''}" data-card="${esc(j.id)}">
        <button class="c-card-foto" type="button" data-atleta="${esc(j.id)}" aria-label="Ver ${esc(j.nome)}">${fotoHtml(j, 'c-foto c-foto-m')}</button>
        <div class="c-card-id">
          <p class="c-card-nome"><span>${esc(j.nome)}</span>${statusHtml(j)}</p>
          <p class="c-card-meta">${chipTime(j)}</p>
        </div>
        <div class="c-card-preco">
          <b class="num">${esc(fmtC(j.preco))}</b>
          <span class="c-var ${classeVar(j.variacao)}">${esc(fmtVar(j.variacao ?? 0))}</span>
        </div>
        ${numerosHtml(j, 'c-nums c-card-nums')}
        ${acao}
      </li>`;
  }

  function renderMercado(el) {
    const p = estado.painel, r = p.rodada;
    const aberto = mercadoAberto();
    if (!r) {
      el.innerHTML = `
        <div class="c-embreve">
          <h1>Mercado</h1>
          <p>Sem fut agendado. O mercado abre quando os times do próximo fut forem sorteados.</p>
          <button class="c-btn" type="button" data-ir="inicio">Voltar ao início</button>
        </div>`;
      return;
    }
    const todos = p.mercado || [];
    const times = [...new Set(todos.map(j => Number(j.time)).filter(t => t >= 1 && t <= 4))].sort((a, b) => a - b);
    if (filtro.time && !times.includes(filtro.time)) filtro.time = 0;
    const chave = ORDENS[filtro.ordem][1];
    // sorteados primeiro; dentro deles a ordem escolhida (maior primeiro), empate pelo nome
    const lista = todos
      .filter(j => !filtro.time || Number(j.time) === filtro.time)
      .sort((a, b) => (b.status === 'provavel') - (a.status === 'provavel') || chave(b) - chave(a)
        || (a.nome || '').localeCompare(b.nome || '', 'pt-BR'));
    const c = contas();
    const n = idsDoRascunho().length;
    const chipFiltro = (valor, texto, cls = '') =>
      `<button class="c-chip ${cls}" type="button" data-filtro-time="${valor}" aria-pressed="${filtro.time === valor}">${texto}</button>`;

    el.innerHTML = `
      <div class="c-merc">
        <header class="c-merc-cab">
          <div>
            <h1>Mercado</h1>
            <p class="c-time-sub">Rodada ${esc(r.numero)} · ${esc(String(todos.filter(j => j.status === 'provavel').length))} sorteados</p>
          </div>
          <div class="c-merc-saldo${c.saldo < 0 ? ' neg' : ''}">
            <span>Saldo</span>
            <b class="num">${esc(fmtC(c.saldo))}</b>
            <small>${n}/6 no time</small>
          </div>
        </header>
        ${aberto ? '' : `<p class="c-aviso c-aviso-fechado">Mercado fechado — acompanhe no Ao vivo
          ${statusMercado().chave === 'aovivo' ? '<button class="c-link" type="button" data-ir="aovivo">Ver parciais</button>' : ''}</p>`}
        <div class="c-filtros">
          <div class="c-chips" role="group" aria-label="Filtrar por time sorteado">
            ${chipFiltro(0, 'Todos')}
            ${times.map(t => chipFiltro(t, esc(nomesTimes()[t - 1] || `Time ${t}`), `pt-cor-${t - 1}`)).join('')}
          </div>
          <div class="c-ordem" role="group" aria-label="Ordenar por">
            <span class="c-ordem-rotulo" title="Ordenar" aria-hidden="true"><svg viewBox="0 0 24 24"><path d="M7 4v16M3.5 16.5 7 20l3.5-3.5M17 20V4M13.5 7.5 17 4l3.5 3.5"/></svg></span>
            ${Object.entries(ORDENS).map(([k, [rot]]) =>
              `<button class="c-ordem-op" type="button" data-ordem="${k}" aria-pressed="${filtro.ordem === k}">${esc(rot)}</button>`).join('')}
          </div>
        </div>
        ${lista.length ? `<ul class="c-merc-lista">${lista.map(j => cardMercado(j, aberto)).join('')}</ul>`
          : '<p class="c-vazio">Ninguém sorteado neste time.</p>'}
      </div>`;
  }

  $('#c-mercado').addEventListener('click', e => {
    const alvo = e.target.closest('[data-comprar], [data-atleta], [data-filtro-time], [data-ordem], [data-ir]');
    if (!alvo) return;
    const d = alvo.dataset;
    if (d.ir) return irAba(d.ir);
    if (d.atleta) return abrirAtleta(d.atleta);
    if (d.filtroTime !== undefined) filtro.time = Number(d.filtroTime);
    else if (d.ordem && ORDENS[d.ordem]) filtro.ordem = d.ordem;
    if (d.comprar) {
      comprar(d.comprar);   // re-renderiza
      // o botão foi recriado: devolve o foco ao card para quem navega por teclado
      $(`#c-mercado [data-card="${CSS.escape(d.comprar)}"] .c-card-foto`)?.focus({ preventScroll: true });
      return;
    }
    mostrar('mercado');
  });

  // ---------- Abas ainda em construção (Task 7) ----------
  function emBreve(el, titulo, texto) {
    el.innerHTML = `
      <div class="c-embreve">
        <h1>${esc(titulo)}</h1>
        <p>${esc(texto)}</p>
        <button class="c-btn" type="button" data-ir="inicio">Voltar ao início</button>
      </div>`;
    $('[data-ir]', el).addEventListener('click', () => irAba('inicio'));
  }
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
    document.body.dataset.aba = nome;
    $$('.cartola-painel').forEach(s => { s.hidden = s.id !== `c-${nome}`; });
    $$('#c-abas a').forEach(a => {
      if (a.dataset.aba === nome) a.setAttribute('aria-current', 'page');
      else a.removeAttribute('aria-current');
    });
    const el = $(`#c-${nome}`);
    try {
      RENDER[nome](el);
    } catch (e) {
      // uma tela quebrada não derruba a página: mostra o estado de erro com "Tentar de novo"
      console.error(e);
      $$('.cartola-painel').forEach(s => { s.hidden = true; });
      erro(e.message);
      return;
    }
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
    estado.rascunho = restaurarRascunho(estado.painel);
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
