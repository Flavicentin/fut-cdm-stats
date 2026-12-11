/* Cartola do CCDM — acesso aos dados: RPCs do Supabase ou, em desenvolvimento, a fixture local.
   Modo fixture: só em localhost/127.0.0.1 com ?fixture na URL; lê dev/cartola-fixture.json. */
window.CartolaDados = (() => {
  'use strict';

  const LOCAL = ['localhost', '127.0.0.1'].includes(location.hostname);
  const FIXTURE = LOCAL && new URLSearchParams(location.search).has('fixture');
  const CAMINHO_FIXTURE = 'dev/cartola-fixture.json';

  // Mesmo cliente do admin: a sessão salva pelo login do admin.html (localStorage da mesma origem) vale aqui.
  let cliente = null;
  function sb() {
    if (!cliente) {
      if (!window.supabase?.createClient) throw new Error('Não foi possível carregar o Supabase. Confira a conexão e recarregue.');
      const { supabaseUrl, supabaseKey } = window.FUT_CONFIG;
      cliente = window.supabase.createClient(supabaseUrl, supabaseKey);
    }
    return cliente;
  }

  async function rpc(nome, args) {
    const { data, error } = await sb().rpc(nome, args);
    if (error) throw new Error(error.message);
    return data;
  }

  // ---------- Fixture ----------
  let fixture = null;
  function lerFixture() {
    if (!fixture) {
      fixture = fetch(CAMINHO_FIXTURE, { cache: 'no-store' }).then(r => {
        if (!r.ok) throw new Error(`Fixture não encontrada em site/${CAMINHO_FIXTURE}`);
        return r.json();
      });
      fixture.catch(() => { fixture = null; });
    }
    return fixture;
  }
  // cópia, para a tela poder mexer no objeto sem alterar a fixture
  const daFixture = async chave => structuredClone((await lerFixture())[chave] ?? null);

  // Mesmas regras (e mensagens) do salvar_escalacao do banco, sem o banco
  async function validarNaFixture({ titulares, reserva, capitao, nome }) {
    const f = await lerFixture();
    const painel = f.painel;
    const erro = msg => { throw new Error(msg); };
    if (painel.rodada?.status !== 'aberta') erro('O mercado está fechado');
    if (!Array.isArray(titulares) || titulares.length !== 5 || titulares.some(x => !x) || new Set(titulares).size !== 5) {
      erro('Escale 5 titulares diferentes');
    }
    if (!reserva || titulares.includes(reserva)) erro('A reserva precisa ser um jogador que não está entre os titulares');
    if (!capitao || !titulares.includes(capitao)) erro('O capitão precisa ser um dos titulares');
    const todos = [...titulares, reserva];
    const porId = Object.fromEntries(painel.mercado.map(j => [j.id, j]));
    const fora = todos.filter(id => porId[id]?.status !== 'provavel').sort();
    if (fora.length) erro(`Só dá para escalar jogadores sorteados para o fut (fora do sorteio: ${fora.join(', ')})`);
    const nomeLimpo = String(nome ?? '').trim() || null;
    if (nomeLimpo && nomeLimpo.length > 40) erro('O nome do time pode ter até 40 caracteres');
    const patrimonio = painel.meu_time?.patrimonio ?? 100;
    const custo = Math.round(todos.reduce((t, id) => t + porId[id].preco, 0) * 100) / 100;
    const real = v => v.toFixed(2).replace('.', ',');
    if (custo > patrimonio) erro(`A escalação custa C$ ${real(custo)} e o seu patrimônio é C$ ${real(patrimonio)}`);

    // guarda na fixture em memória, para o próximo painel() já vir com a escalação salva
    painel.meu_time = {
      id: 1, pontos_ultima: null, posicao: null, nome: 'Meu time', ...painel.meu_time, patrimonio,
      escalacao: todos.map(id => ({ jogador_id: id, papel: id === reserva ? 'reserva' : 'titular', capitao: id === capitao })),
    };
    if (nomeLimpo) painel.meu_time.nome = nomeLimpo;
    return { custo, patrimonio, saldo: Math.round((patrimonio - custo) * 100) / 100 };
  }

  // ---------- API ----------
  async function sessao() {
    if (FIXTURE) return { email: 'fixture@localhost' };
    // getUser valida o token no servidor (e renova se der): sessão vencida ou revogada vira "sem sessão" → portão.
    // Só a falha de rede vira erro, para não mandar para o portão quem só está sem internet.
    const { data, error } = await sb().auth.getUser();
    if (error?.name === 'AuthRetryableFetchError') throw new Error(error.message);
    const email = !error && data.user?.email;
    return email ? { email } : null;
  }

  async function beta() {
    if (FIXTURE) return true;
    return (await rpc('is_cartola_beta')) === true;
  }

  const painel = () => FIXTURE ? daFixture('painel') : rpc('cartola_painel');
  const parciais = rodadaId => FIXTURE ? daFixture('parciais') : rpc('cartola_parciais', { p_rodada: rodadaId });
  const rodada = rodadaId => FIXTURE ? daFixture('rodada') : rpc('cartola_rodada', { p_rodada: rodadaId });
  const rodadas = () => FIXTURE ? daFixture('rodadas') : rpc('cartola_rodadas_lista');

  async function atleta(jogadorId) {
    if (!FIXTURE) return rpc('cartola_atleta', { p_jogador: jogadorId });
    // a fixture tem um atleta só; os dados de cabeçalho vêm do mercado para o modal bater com o card clicado
    const a = await daFixture('atleta');
    const j = (await lerFixture()).painel.mercado.find(m => m.id === jogadorId);
    if (j && j.id !== a.id) Object.assign(a, { id: j.id, nome: j.nome, foto: j.foto, preco: j.preco, media: j.media, jogos: j.jogos });
    return a;
  }

  async function salvarEscalacao({ titulares, reserva, capitao, nome = null }) {
    if (FIXTURE) return validarNaFixture({ titulares, reserva, capitao, nome });
    return rpc('salvar_escalacao', { p_titulares: titulares, p_reserva: reserva, p_capitao: capitao, p_nome: nome });
  }

  return { fixture: FIXTURE, sessao, beta, painel, parciais, rodada, atleta, rodadas, salvarEscalacao };
})();
