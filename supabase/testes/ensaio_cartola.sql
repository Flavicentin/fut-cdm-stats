-- Ensaio do Cartola do CCDM com usuários FANTASMAS.
-- ATENÇÃO: este script é um ensaio e NADA fica gravado: ele termina de propósito com
-- "raise exception 'ENSAIO OK: ...'", o que desfaz tudo. Se aparecer "ENSAIO OK", passou;
-- se aparecer "FALHOU: <nome>", aquela assertiva quebrou.
-- As próximas tarefas acrescentam blocos de assertivas ANTES da linha "-- FIM DAS ASSERTIVAS".
do $ensaio$
declare
  r jsonb := '{}';
  v_beta uuid := gen_random_uuid();
  v_adm uuid := gen_random_uuid();
  n int;
  v_p bigint;
  v_rod bigint;
  v_t1 bigint;
  v_t2 bigint;
  v_cfg_est numeric;
  v_cfg_min numeric;
  v_cfg_max numeric;
  v_cfg_r numeric;
  v_sc jsonb;
  v_pts numeric;
  v_ap jsonb;
  f text;
  -- Task 3
  v_erros0 int := (select count(*) from public.cartola_erros);  -- antes de qualquer trigger do ensaio
  v_orc numeric;
  v_pa bigint;
  v_pb bigint;
  v_pc bigint;
  v_pd bigint;
  v_rod_a bigint;
  v_rod_b bigint;
  v_rod_c bigint;
  v_rod_d bigint;
  v_tb bigint;
  v_ret jsonb;
  v_m jsonb;
  v_msg text;
  v_soma numeric;
  v_patr numeric;
  v_preco_f1 numeric;
  -- Task 4
  v_erros1 int;
  v_pe bigint;
  v_pf bigint;
  v_pg bigint;
  v_ph bigint;
  v_rod_e bigint;
  v_rod_f bigint;
  v_rod_g bigint;
  v_rod_h bigint;
  v_ids text[];
  v_painel jsonb;
  v_parc jsonb;
  v_parc_vivo jsonb;
  v_fix jsonb;
begin
  insert into auth.users (instance_id, id, aud, role, email, raw_user_meta_data, created_at, updated_at)
  values ('00000000-0000-0000-0000-000000000000', v_beta, 'authenticated', 'authenticated', 'fantasma.beta@teste.invalid', '{}', now(), now()),
         ('00000000-0000-0000-0000-000000000000', v_adm, 'authenticated', 'authenticated', 'fantasma.adm@teste.invalid', '{}', now(), now());
  update public.profiles set papel = 'admin' where id in (v_beta, v_adm);
  insert into public.cartola_beta (email) values ('fantasma.beta@teste.invalid');

  -- ===== Como o admin beta =====
  perform set_config('request.jwt.claims', jsonb_build_object('sub', v_beta, 'email', 'fantasma.beta@teste.invalid', 'role', 'authenticated')::text, true);
  execute 'set local role authenticated';

  select count(*) into n from public.cartola_scouts;
  if n <> 7 then raise exception 'FALHOU: beta_le_scouts (leu %)', n; end if;
  r := r || '{"beta_le_scouts":"ok"}';

  if not public.is_cartola_beta() then raise exception 'FALHOU: beta_true'; end if;
  r := r || '{"beta_true":"ok"}';

  begin
    insert into public.cartola_scouts (scout, nome, pontos) values ('fantasma', 'Fantasma', 1);
    raise exception 'FALHOU: api_nao_escreve';
  exception
    when insufficient_privilege then r := r || '{"api_nao_escreve":"ok"}';
  end;

  -- ===== Como o admin comum (não beta) =====
  perform set_config('request.jwt.claims', jsonb_build_object('sub', v_adm, 'email', 'fantasma.adm@teste.invalid', 'role', 'authenticated')::text, true);

  select count(*) into n from public.cartola_scouts;
  if n <> 0 then raise exception 'FALHOU: adm_nao_le (leu %)', n; end if;
  r := r || '{"adm_nao_le":"ok"}';

  if public.is_cartola_beta() then raise exception 'FALHOU: adm_false'; end if;
  r := r || '{"adm_false":"ok"}';

  -- ===== Apuração (Task 2): roda como superusuário, porque as funções auxiliares não são da API =====
  execute 'reset role';

  select valor into v_cfg_est from public.cartola_config where chave = 'preco_estreante';
  if public.cartola_preco_atual('2026', 'fantasma-x') is distinct from v_cfg_est then raise exception 'FALHOU: preco_estreante'; end if;
  r := r || '{"preco_estreante":"ok"}';

  -- Temporada, jogadores e números fantasmas. fantasma-1 é o melhor; fantasma-8 tem 1 jogo (estreante).
  insert into public.temporadas (id, nome) values ('0000-teste', 'Temporada fantasma');
  insert into public.jogadores (id, nome) select 'fantasma-' || i, 'Fantasma ' || i from generate_series(1, 8) i;
  insert into public.estatisticas_temporada (temporada_id, jogador_id, partidas, gols, assist)
  select '0000-teste', 'fantasma-' || i, case when i = 8 then 1 else 4 + i end, (8 - i) * 6, (8 - i) * 3
    from generate_series(1, 8) i;
  insert into public.honrarias_temporada (temporada_id, jogador_id, tipo_id, quantidade)
  values ('0000-teste', 'fantasma-1', 'mvp_s', 3), ('0000-teste', 'fantasma-1', 'totw', 4);

  -- precos_iniciais: confere as linhas gravadas (rodada 0), não só o retorno; a função é idempotente
  select valor into v_cfg_min from public.cartola_config where chave = 'preco_ini_min';
  select valor into v_cfg_max from public.cartola_config where chave = 'preco_ini_max';
  n := public.cartola_gerar_precos_iniciais('0000-teste', '0000-teste');
  if n <> 8 then raise exception 'FALHOU: precos_iniciais (inseriu %)', n; end if;
  n := public.cartola_gerar_precos_iniciais('0000-teste', '0000-teste');
  if n <> 0 then raise exception 'FALHOU: precos_iniciais idempotente (inseriu % na 2a vez)', n; end if;
  if (select count(*) from public.cartola_precos where temporada_id = '0000-teste' and rodada_numero = 0) <> 8
     or (select preco from public.cartola_precos where temporada_id = '0000-teste' and jogador_id = 'fantasma-8' and rodada_numero = 0) <> v_cfg_est
     or exists (select 1 from public.cartola_precos where temporada_id = '0000-teste' and rodada_numero = 0 and jogador_id <> 'fantasma-8'
                  and (preco < v_cfg_min or preco > v_cfg_max or variacao <> 0))
     or (select preco from public.cartola_precos where temporada_id = '0000-teste' and jogador_id = 'fantasma-1' and rodada_numero = 0) <> v_cfg_max
     or (select preco from public.cartola_precos where temporada_id = '0000-teste' and jogador_id = 'fantasma-7' and rodada_numero = 0) <> v_cfg_min then
    raise exception 'FALHOU: precos_iniciais %', (select jsonb_object_agg(jogador_id, preco) from public.cartola_precos where temporada_id = '0000-teste');
  end if;
  r := r || '{"precos_iniciais":"ok"}';

  -- Partida fantasma: 4 times. Time 1 (f1, f2) marca 3; time 2 (f3, f4) 1; time 3 (f5, f6) 1; time 4 (f7, f8) 0.
  insert into public.partidas (temporada_id, data) values ('0000-teste', '2026-12-01') returning id into v_p;
  insert into public.partida_jogadores (partida_id, jogador_id, time)
  select v_p, 'fantasma-' || i, (i + 1) / 2 from generate_series(1, 8) i;
  insert into public.partida_eventos (partida_id, jogador_id, tipo) values
    (v_p, 'fantasma-1', 'gol'), (v_p, 'fantasma-1', 'gol'), (v_p, 'fantasma-1', 'assist'), (v_p, 'fantasma-2', 'gol'),
    (v_p, 'fantasma-3', 'gol'), (v_p, 'fantasma-4', 'assist'), (v_p, 'fantasma-4', 'assist'), (v_p, 'fantasma-5', 'gol');

  -- pontos_ao_vivo: partida aberta, sem honrarias
  select count(*) into n from public.cartola_pontos_partida(v_p);
  select x.scouts, x.pontos into v_sc, v_pts from public.cartola_pontos_partida(v_p) x where x.jogador_id = 'fantasma-1';
  if n <> 8 or v_pts <> 24 or v_sc <> '{"gol":2,"assist":1,"time_top":1}'::jsonb then
    raise exception 'FALHOU: pontos_ao_vivo (n=%, f1=% %)', n, v_pts, v_sc;
  end if;
  select x.scouts, x.pontos into v_sc, v_pts from public.cartola_pontos_partida(v_p) x where x.jogador_id = 'fantasma-7';
  if v_pts <> 0 or v_sc <> '{}'::jsonb then raise exception 'FALHOU: pontos_ao_vivo (f7=% %)', v_pts, v_sc; end if;
  r := r || '{"pontos_ao_vivo":"ok"}';

  -- pontos_final: encerrar_partida chamada pelo admin fantasma
  perform set_config('request.jwt.claims', jsonb_build_object('sub', v_adm, 'email', 'fantasma.adm@teste.invalid', 'role', 'authenticated')::text, true);
  execute 'set local role authenticated';
  perform public.encerrar_partida(v_p);
  execute 'reset role';
  select x.scouts, x.pontos into v_sc, v_pts from public.cartola_pontos_partida(v_p) x where x.jogador_id = 'fantasma-1';
  if v_pts <> 34 or v_sc <> '{"gol":2,"assist":1,"time_top":1,"mvp":1,"art":1,"totw":1}'::jsonb then
    raise exception 'FALHOU: pontos_final (f1=% %)', v_pts, v_sc;
  end if;
  select x.scouts, x.pontos into v_sc, v_pts from public.cartola_pontos_partida(v_p) x where x.jogador_id = 'fantasma-4';
  if v_pts <> 15 or v_sc <> '{"assist":2,"gar":1,"totw":1}'::jsonb then raise exception 'FALHOU: pontos_final (f4=% %)', v_pts, v_sc; end if;
  if exists (
    select 1 from public.cartola_pontos_partida(v_p) x
     where (x.scouts ? 'totw') <> exists (select 1 from public.partidas p, jsonb_array_elements(p.resumo -> 'premios' -> 'totw') t
                                           where p.id = v_p and t ->> 'id' = x.jogador_id)) then
    raise exception 'FALHOU: pontos_final (totw diferente de resumo.premios.totw)';
  end if;
  r := r || '{"pontos_final":"ok"}';

  -- Escalações fantasmas: A..E = fantasma-1..5 (A capitão), R = fantasma-6 (reserva).
  -- Time 1: titulares a C$ 10 e reserva a C$ 5. Time 2: A custou C$ 4 e a reserva C$ 8 (reserva mais cara que A).
  -- a rodada da partida já existe quando o trigger da Task 3 está instalado (ele a cria no insert da partida)
  select id into v_rod from public.cartola_rodadas where partida_id = v_p;
  if v_rod is null then
    insert into public.cartola_rodadas (temporada_id, partida_id, numero) values ('0000-teste', v_p, 1) returning id into v_rod;
  end if;
  insert into public.cartola_times (temporada_id, dono, nome, patrimonio) values ('0000-teste', v_beta, 'Fantasma FC', 100) returning id into v_t1;
  insert into public.cartola_times (temporada_id, robo, nome, patrimonio) values ('0000-teste', 'teste', 'Robô Fantasma', 100) returning id into v_t2;
  insert into public.cartola_escalacoes (rodada_id, time_id, jogador_id, papel, capitao, preco_pago)
  select v_rod, t.id, 'fantasma-' || i, case when i = 6 then 'reserva' else 'titular' end, i = 1,
         case when i = 6 then (case when t.id = v_t1 then 5 else 8 end) when i = 1 and t.id = v_t2 then 4 else 10 end
    from generate_series(1, 6) i cross join (values (v_t1), (v_t2)) t(id);

  -- capitao: R (1) supera E (0), o titular de menor pontuação que não é capitão
  v_ap := public.cartola_apurar_time(v_rod, v_t1, '{"fantasma-1":10,"fantasma-2":4,"fantasma-3":4,"fantasma-4":2,"fantasma-5":0,"fantasma-6":1}');
  if (v_ap ->> 'pontos')::numeric <> 26
     or not exists (select 1 from jsonb_array_elements(v_ap -> 'detalhes') d where d ->> 'jogador_id' = 'fantasma-6' and (d ->> 'efetivo')::boolean and (d ->> 'entrou')::boolean)
     or not exists (select 1 from jsonb_array_elements(v_ap -> 'detalhes') d where d ->> 'jogador_id' = 'fantasma-5' and not (d ->> 'efetivo')::boolean) then
    raise exception 'FALHOU: capitao %', v_ap;
  end if;
  -- reserva fraca fica no banco: R (2) não supera E (3)
  v_ap := public.cartola_apurar_time(v_rod, v_t1, '{"fantasma-1":10,"fantasma-2":4,"fantasma-3":4,"fantasma-4":2,"fantasma-5":3,"fantasma-6":2}');
  if (v_ap ->> 'pontos')::numeric <> 28
     or not exists (select 1 from jsonb_array_elements(v_ap -> 'detalhes') d where d ->> 'jogador_id' = 'fantasma-6' and not (d ->> 'efetivo')::boolean) then
    raise exception 'FALHOU: capitao (reserva fraca) %', v_ap;
  end if;
  r := r || '{"capitao":"ok"}';

  -- reserva_herda_braçadeira: A ausente, R (6) custou menos que A
  v_ap := public.cartola_apurar_time(v_rod, v_t1, '{"fantasma-2":4,"fantasma-3":4,"fantasma-4":2,"fantasma-5":0,"fantasma-6":6}');
  if (v_ap ->> 'pontos')::numeric <> 6 * 1.5 + 4 + 4 + 2 + 0
     or not exists (select 1 from jsonb_array_elements(v_ap -> 'detalhes') d where d ->> 'jogador_id' = 'fantasma-6'
                      and (d ->> 'capitao')::boolean and (d ->> 'efetivo')::boolean and (d ->> 'entrou')::boolean)
     or not exists (select 1 from jsonb_array_elements(v_ap -> 'detalhes') d where d ->> 'jogador_id' = 'fantasma-1' and not (d ->> 'efetivo')::boolean) then
    raise exception 'FALHOU: reserva_herda_braçadeira %', v_ap;
  end if;
  r := r || '{"reserva_herda_braçadeira":"ok"}';

  -- reserva_cara_nao_entra: A ausente e R mais cara que A. R não herda a braçadeira (ninguém tem x1,5),
  -- mas entra como reserva de luxo no lugar de E (0), o titular de menor pontuação que não é capitão.
  v_ap := public.cartola_apurar_time(v_rod, v_t2, '{"fantasma-2":4,"fantasma-3":4,"fantasma-4":2,"fantasma-5":0,"fantasma-6":6}');
  if (v_ap ->> 'pontos')::numeric <> 4 + 4 + 2 + 6
     or not exists (select 1 from jsonb_array_elements(v_ap -> 'detalhes') d where d ->> 'jogador_id' = 'fantasma-6'
                      and not (d ->> 'capitao')::boolean and (d ->> 'efetivo')::boolean and (d ->> 'entrou')::boolean)
     or not exists (select 1 from jsonb_array_elements(v_ap -> 'detalhes') d where d ->> 'jogador_id' = 'fantasma-5' and not (d ->> 'efetivo')::boolean)
     or not exists (select 1 from jsonb_array_elements(v_ap -> 'detalhes') d where d ->> 'jogador_id' = 'fantasma-1' and not (d ->> 'efetivo')::boolean) then
    raise exception 'FALHOU: reserva_cara_nao_entra %', v_ap;
  end if;
  r := r || '{"reserva_cara_nao_entra":"ok"}';

  -- variacao_limites
  select valor into v_cfg_r from public.cartola_config where chave = 'r';
  if public.cartola_variacao(10, 1000) <> 3 or public.cartola_variacao(10, -1000) <> -3
     or public.cartola_variacao(3, 0) < -1 or 3 + public.cartola_variacao(3, 0) < 2
     or public.cartola_variacao(10, v_cfg_r * 10 + 5) <= 0 or public.cartola_variacao(10, v_cfg_r * 10 - 5) >= 0
     or public.cartola_variacao(10, v_cfg_r * 10) <> 0
     or public.cartola_variacao(10, v_cfg_r * 10 + 1) <> round(public.cartola_variacao(10, v_cfg_r * 10 + 1), 2) then
    raise exception 'FALHOU: variacao_limites';
  end if;
  r := r || '{"variacao_limites":"ok"}';

  -- ===== Segurança (extras) =====
  -- auxiliares_bloqueadas: o beta (authenticated) não chama as funções internas
  perform set_config('request.jwt.claims', jsonb_build_object('sub', v_beta, 'email', 'fantasma.beta@teste.invalid', 'role', 'authenticated')::text, true);
  execute 'set local role authenticated';
  foreach f in array array['select public.cartola_preco_atual(''2026'', ''x'')',
                           'select public.cartola_pontos_partida(1)',
                           'select public.cartola_apurar_time(1, 1, ''{}'')',
                           'select public.cartola_variacao(10, 10)',
                           'select public.cartola_gerar_precos_iniciais(''0000-teste'', ''2026'')'] loop
    begin
      execute f;
      raise exception 'FALHOU: auxiliares_bloqueadas (%)', f;
    exception
      when insufficient_privilege then null;
    end;
  end loop;
  r := r || '{"auxiliares_bloqueadas":"ok"}';

  -- adm_nao_escreve: nem o beta grava direto em cartola_times
  begin
    insert into public.cartola_times (temporada_id, dono, nome, patrimonio) values ('0000-teste', v_beta, 'Invasor', 1000);
    raise exception 'FALHOU: adm_nao_escreve';
  exception
    when insufficient_privilege then r := r || '{"adm_nao_escreve":"ok"}';
  end;

  -- anon_nao_le: anônimo não lê nem os scouts
  execute 'reset role';
  execute 'set local role anon';
  begin
    perform count(*) from public.cartola_scouts;
    raise exception 'FALHOU: anon_nao_le';
  exception
    when insufficient_privilege then r := r || '{"anon_nao_le":"ok"}';
  end;

  -- ===== Ciclo da rodada (Task 3): temporada fantasma 0001-teste, o beta fantasma escala =====
  -- A 0000-teste já tem a rodada 1 (criada pelo trigger no bloco da Task 2); aqui começa uma temporada nova,
  -- cuja temporada anterior com estatísticas é a 0000-teste (preços iniciais dos fantasma-1..8).
  execute 'reset role';
  -- isola o ensaio das rodadas reais abertas: o mercado do ensaio é o único aberto (tudo volta no fim)
  update public.cartola_rodadas set status = 'fechada' where status = 'aberta';
  select valor into v_orc from public.cartola_config where chave = 'orcamento_inicial';
  insert into public.temporadas (id, nome) values ('0001-teste', 'Temporada fantasma 2');
  insert into public.jogadores (id, nome) values ('fantasma-9', 'Fantasma 9');  -- nunca é sorteado
  perform set_config('request.jwt.claims', jsonb_build_object('sub', v_beta, 'email', 'fantasma.beta@teste.invalid', 'role', 'authenticated')::text, true);

  -- abre_ao_agendar: o beta (que também é admin) sorteia o fut como agendado
  execute 'set local role authenticated';
  insert into public.partidas (temporada_id, data, status) values ('0001-teste', '2026-12-19', 'agendada') returning id into v_pa;
  insert into public.partida_jogadores (partida_id, jogador_id, time)
  select v_pa, 'fantasma-' || i, (i + 1) / 2 from generate_series(1, 8) i;
  execute 'reset role';
  select id into v_rod_a from public.cartola_rodadas
   where partida_id = v_pa and temporada_id = '0001-teste' and status = 'aberta' and numero = 1;
  if v_rod_a is null
     or (select count(*) from public.cartola_precos where temporada_id = '0001-teste' and rodada_numero = 0) <> 8
     or (select count(*) from public.cartola_times where temporada_id = '0001-teste' and robo is not null) <> 5 then
    raise exception 'FALHOU: abre_ao_agendar (rodada=%, erros=%)', v_rod_a, (select jsonb_agg(mensagem) from public.cartola_erros);
  end if;
  r := r || '{"abre_ao_agendar":"ok"}';

  -- escalacao_valida: titulares f2..f6, reserva f7, capitão f2
  execute 'set local role authenticated';
  v_ret := public.salvar_escalacao(array['fantasma-2', 'fantasma-3', 'fantasma-4', 'fantasma-5', 'fantasma-6'], 'fantasma-7', 'fantasma-2');
  execute 'reset role';
  select id into v_tb from public.cartola_times where temporada_id = '0001-teste' and dono = v_beta;
  if v_tb is null or (v_ret ->> 'saldo')::numeric < 0 or (v_ret ->> 'patrimonio')::numeric <> v_orc
     or (v_ret ->> 'custo')::numeric <> (select sum(public.cartola_preco_atual('0001-teste', 'fantasma-' || i)) from generate_series(2, 7) i)
     or (select count(*) from public.cartola_escalacoes where rodada_id = v_rod_a and time_id = v_tb) <> 6
     or (select jogador_id from public.cartola_escalacoes where rodada_id = v_rod_a and time_id = v_tb and capitao) <> 'fantasma-2'
     or (select jogador_id from public.cartola_escalacoes where rodada_id = v_rod_a and time_id = v_tb and papel = 'reserva') <> 'fantasma-7' then
    raise exception 'FALHOU: escalacao_valida %', v_ret;
  end if;
  r := r || '{"escalacao_valida":"ok"}';

  -- escalacao_cara: o fantasma-1 passa a custar o orçamento inteiro
  select preco into v_preco_f1 from public.cartola_precos where temporada_id = '0001-teste' and jogador_id = 'fantasma-1' and rodada_numero = 0;
  update public.cartola_precos set preco = v_orc where temporada_id = '0001-teste' and jogador_id = 'fantasma-1' and rodada_numero = 0;
  execute 'set local role authenticated';
  begin
    perform public.salvar_escalacao(array['fantasma-1', 'fantasma-2', 'fantasma-3', 'fantasma-4', 'fantasma-5'], 'fantasma-6', 'fantasma-1');
    raise exception 'FALHOU: escalacao_cara (salvou)';
  exception when sqlstate '22023' then
    get stacked diagnostics v_msg = message_text;
    if v_msg not like 'A escalação custa C$ % e o seu patrimônio é C$ %' then raise exception 'FALHOU: escalacao_cara (%)', v_msg; end if;
  end;
  execute 'reset role';
  update public.cartola_precos set preco = v_preco_f1 where temporada_id = '0001-teste' and jogador_id = 'fantasma-1' and rodada_numero = 0;
  r := r || '{"escalacao_cara":"ok"}';

  execute 'set local role authenticated';
  -- jogador_fora_do_sorteio
  begin
    perform public.salvar_escalacao(array['fantasma-2', 'fantasma-3', 'fantasma-4', 'fantasma-5', 'fantasma-9'], 'fantasma-7', 'fantasma-2');
    raise exception 'FALHOU: jogador_fora_do_sorteio (salvou)';
  exception when sqlstate '22023' then
    get stacked diagnostics v_msg = message_text;
    if v_msg <> 'Só dá para escalar jogadores sorteados para o fut (fora do sorteio: fantasma-9)' then
      raise exception 'FALHOU: jogador_fora_do_sorteio (%)', v_msg;
    end if;
  end;
  r := r || '{"jogador_fora_do_sorteio":"ok"}';
  -- capitao_reserva
  begin
    perform public.salvar_escalacao(array['fantasma-2', 'fantasma-3', 'fantasma-4', 'fantasma-5', 'fantasma-6'], 'fantasma-7', 'fantasma-7');
    raise exception 'FALHOU: capitao_reserva (salvou)';
  exception when sqlstate '22023' then
    get stacked diagnostics v_msg = message_text;
    if v_msg <> 'O capitão precisa ser um dos titulares' then raise exception 'FALHOU: capitao_reserva (%)', v_msg; end if;
  end;
  r := r || '{"capitao_reserva":"ok"}';
  -- repetido: titular repetido e reserva que já é titular
  begin
    perform public.salvar_escalacao(array['fantasma-2', 'fantasma-2', 'fantasma-4', 'fantasma-5', 'fantasma-6'], 'fantasma-7', 'fantasma-2');
    raise exception 'FALHOU: repetido (titular repetido salvou)';
  exception when sqlstate '22023' then
    get stacked diagnostics v_msg = message_text;
    if v_msg <> 'Escale 5 titulares diferentes' then raise exception 'FALHOU: repetido (%)', v_msg; end if;
  end;
  begin
    perform public.salvar_escalacao(array['fantasma-2', 'fantasma-3', 'fantasma-4', 'fantasma-5', 'fantasma-6'], 'fantasma-6', 'fantasma-2');
    raise exception 'FALHOU: repetido (reserva titular salvou)';
  exception when sqlstate '22023' then
    get stacked diagnostics v_msg = message_text;
    if v_msg <> 'A reserva precisa ser um jogador que não está entre os titulares' then raise exception 'FALHOU: repetido (%)', v_msg; end if;
  end;
  r := r || '{"repetido":"ok"}';
  execute 'reset role';
  -- as recusas não mexeram na escalação salva
  if (select count(*) from public.cartola_escalacoes where rodada_id = v_rod_a and time_id = v_tb and jogador_id in ('fantasma-1', 'fantasma-9')) <> 0
     or (select count(*) from public.cartola_escalacoes where rodada_id = v_rod_a and time_id = v_tb) <> 6 then
    raise exception 'FALHOU: recusas mexeram na escalação';
  end if;

  -- fecha_ao_iniciar
  execute 'set local role authenticated';
  perform public.iniciar_partida(v_pa);
  begin
    perform public.salvar_escalacao(array['fantasma-2', 'fantasma-3', 'fantasma-4', 'fantasma-5', 'fantasma-6'], 'fantasma-7', 'fantasma-3');
    raise exception 'FALHOU: fecha_ao_iniciar (salvou com o mercado fechado)';
  exception when sqlstate '22023' then
    get stacked diagnostics v_msg = message_text;
    if v_msg <> 'O mercado está fechado' then raise exception 'FALHOU: fecha_ao_iniciar (%)', v_msg; end if;
  end;
  execute 'reset role';
  -- cada robô: 6 sorteados, 1 reserva (a mais barata), capitão titular e o mais caro, custo <= patrimônio
  if (select status from public.cartola_rodadas where id = v_rod_a) <> 'fechada'
     or (select count(*) from (
           select e.time_id
             from public.cartola_escalacoes e join public.cartola_times t on t.id = e.time_id
            where e.rodada_id = v_rod_a and t.robo is not null
            group by e.time_id
           having count(*) = 6
              and count(*) filter (where e.papel = 'reserva') = 1
              and count(*) filter (where e.capitao and e.papel = 'titular') = 1
              and max(e.preco_pago) filter (where e.capitao) = max(e.preco_pago)
              and max(e.preco_pago) filter (where e.papel = 'reserva') = min(e.preco_pago)
              and sum(e.preco_pago) <= max(t.patrimonio)
              and bool_and(exists (select 1 from public.partida_jogadores pj where pj.partida_id = v_pa and pj.jogador_id = e.jogador_id))
         ) x) <> 5
     or (select jogador_id from public.cartola_escalacoes where rodada_id = v_rod_a and time_id = v_tb and capitao) <> 'fantasma-2' then
    raise exception 'FALHOU: fecha_ao_iniciar (robôs %)', (select jsonb_agg(jsonb_build_object('t', e.time_id, 'j', e.jogador_id, 'p', e.papel, 'c', e.capitao, 'r', e.preco_pago))
                                                        from public.cartola_escalacoes e where e.rodada_id = v_rod_a);
  end if;
  r := r || '{"fecha_ao_iniciar":"ok"}';

  -- encerra: time 1 (f1, f2) faz 3, time 2 (f3, f4) 1, time 3 (f5, f6) 1, time 4 (f7, f8) 0
  execute 'set local role authenticated';
  insert into public.partida_eventos (partida_id, jogador_id, tipo) values
    (v_pa, 'fantasma-1', 'gol'), (v_pa, 'fantasma-1', 'gol'), (v_pa, 'fantasma-2', 'gol'), (v_pa, 'fantasma-2', 'assist'),
    (v_pa, 'fantasma-3', 'gol'), (v_pa, 'fantasma-5', 'assist'), (v_pa, 'fantasma-6', 'gol');
  execute 'reset role';
  -- encerrar_partida cria tabelas temporárias "on commit drop"; numa transação só, a 2ª chamada colidiria
  drop table if exists pg_temp._tot;
  drop table if exists pg_temp._premios;
  execute 'set local role authenticated';
  perform public.encerrar_partida(v_pa);
  execute 'reset role';
  select coalesce(sum(p.variacao), 0) into v_soma
    from public.cartola_escalacoes e
    join public.cartola_precos p on p.temporada_id = '0001-teste' and p.jogador_id = e.jogador_id and p.rodada_numero = 1
   where e.rodada_id = v_rod_a and e.time_id = v_tb;
  select patrimonio into v_patr from public.cartola_times where id = v_tb;
  if (select status from public.cartola_rodadas where id = v_rod_a) <> 'encerrada'
     or (select count(*) from public.cartola_pontuacoes where rodada_id = v_rod_a) <> 8
     or (select count(*) from public.cartola_resultados where rodada_id = v_rod_a) <> 6
     or not exists (select 1 from public.cartola_resultados where rodada_id = v_rod_a and time_id = v_tb)
     or (select count(*) from public.cartola_precos where temporada_id = '0001-teste' and rodada_numero = 1) <> 8
     or exists (select 1 from public.cartola_precos p1
                  join public.cartola_precos p0 on p0.temporada_id = p1.temporada_id and p0.jogador_id = p1.jogador_id and p0.rodada_numero = 0
                 where p1.temporada_id = '0001-teste' and p1.rodada_numero = 1
                   and (p1.preco <> p0.preco + p1.variacao or p1.variacao <> public.cartola_variacao(p0.preco,
                          (select po.pontos from public.cartola_pontuacoes po where po.rodada_id = v_rod_a and po.jogador_id = p1.jogador_id))))
     or v_patr = v_orc or v_patr <> v_orc + v_soma
     or (select patrimonio_antes from public.cartola_resultados where rodada_id = v_rod_a and time_id = v_tb) <> v_orc
     or (select patrimonio_depois from public.cartola_resultados where rodada_id = v_rod_a and time_id = v_tb) <> v_patr
     or exists (select 1 from public.cartola_resultados res join public.cartola_times t on t.id = res.time_id
                 where res.rodada_id = v_rod_a and t.patrimonio <> res.patrimonio_depois) then
    raise exception 'FALHOU: encerra (patrimônio %, soma %, erros %)', v_patr, v_soma, (select jsonb_agg(mensagem) from public.cartola_erros);
  end if;
  -- mito: 5 jogadores, custo <= orçamento, pontos = soma + 0,5 × maior, custo = preços de antes da rodada
  select mito into v_m from public.cartola_rodadas where id = v_rod_a;
  if v_m is null or jsonb_array_length(v_m -> 'jogadores') <> 5 or (v_m ->> 'custo')::numeric > v_orc
     or not ((v_m -> 'jogadores') ? (v_m ->> 'capitao'))
     or (v_m ->> 'pontos')::numeric <> (select sum(po.pontos) + 0.5 * max(po.pontos) from public.cartola_pontuacoes po
                                          where po.rodada_id = v_rod_a and (v_m -> 'jogadores') ? po.jogador_id)
     or (select po.pontos from public.cartola_pontuacoes po where po.rodada_id = v_rod_a and po.jogador_id = v_m ->> 'capitao')
        <> (select max(po.pontos) from public.cartola_pontuacoes po where po.rodada_id = v_rod_a and (v_m -> 'jogadores') ? po.jogador_id)
     or (v_m ->> 'custo')::numeric <> (select sum(p.preco) from public.cartola_precos p
                                         where p.temporada_id = '0001-teste' and p.rodada_numero = 0 and (v_m -> 'jogadores') ? p.jogador_id)
     -- quando os 8 juntos cabem no orçamento, o mito são os 5 que mais pontuaram
     or ((select sum(p.preco) from public.cartola_precos p where p.temporada_id = '0001-teste' and p.rodada_numero = 0) <= v_orc
         and exists (select 1 from public.cartola_pontuacoes o
                      where o.rodada_id = v_rod_a and not ((v_m -> 'jogadores') ? o.jogador_id)
                        and o.pontos > (select min(po.pontos) from public.cartola_pontuacoes po
                                         where po.rodada_id = v_rod_a and (v_m -> 'jogadores') ? po.jogador_id))) then
    raise exception 'FALHOU: encerra (mito %)', v_m;
  end if;
  r := r || '{"encerra":"ok"}';

  -- removido_do_sorteio: 2º fut agendado herda a escalação; o titular f3 sai do sorteio e a reserva f7 entra
  execute 'set local role authenticated';
  insert into public.partidas (temporada_id, data, status) values ('0001-teste', '2026-12-26', 'agendada') returning id into v_pb;
  insert into public.partida_jogadores (partida_id, jogador_id, time)
  select v_pb, 'fantasma-' || i, (i + 1) / 2 from generate_series(1, 8) i;
  execute 'reset role';
  select id into v_rod_b from public.cartola_rodadas where partida_id = v_pb and status = 'aberta' and numero = 2;
  if v_rod_b is null
     or (select count(*) from public.cartola_escalacoes e
          where e.rodada_id = v_rod_b and e.time_id = v_tb
            and e.preco_pago = public.cartola_preco_atual('0001-teste', e.jogador_id)
            and exists (select 1 from public.cartola_escalacoes a
                         where a.rodada_id = v_rod_a and a.time_id = v_tb and a.jogador_id = e.jogador_id
                           and a.papel = e.papel and a.capitao = e.capitao)) <> 6 then
    raise exception 'FALHOU: removido_do_sorteio (herança, rodada=%)', v_rod_b;
  end if;
  execute 'set local role authenticated';
  delete from public.partida_jogadores where partida_id = v_pb and jogador_id = 'fantasma-3';
  perform public.iniciar_partida(v_pb);
  insert into public.partida_eventos (partida_id, jogador_id, tipo) values (v_pb, 'fantasma-7', 'gol');
  execute 'reset role';
  drop table if exists pg_temp._tot;
  drop table if exists pg_temp._premios;
  execute 'set local role authenticated';
  perform public.encerrar_partida(v_pb);
  execute 'reset role';
  select detalhes into v_ap from public.cartola_resultados where rodada_id = v_rod_b and time_id = v_tb;
  if v_ap is null
     or not exists (select 1 from jsonb_array_elements(v_ap) d where d ->> 'jogador_id' = 'fantasma-3'
                      and (d ->> 'pontos')::numeric = 0 and not (d ->> 'efetivo')::boolean)
     or not exists (select 1 from jsonb_array_elements(v_ap) d where d ->> 'jogador_id' = 'fantasma-7'
                      and (d ->> 'efetivo')::boolean and (d ->> 'entrou')::boolean)
     or exists (select 1 from public.cartola_pontuacoes where rodada_id = v_rod_b and jogador_id = 'fantasma-3')
     or exists (select 1 from public.cartola_precos where temporada_id = '0001-teste' and rodada_numero = 2 and jogador_id = 'fantasma-3') then
    raise exception 'FALHOU: removido_do_sorteio %', v_ap;
  end if;
  r := r || '{"removido_do_sorteio":"ok"}';

  -- direto_aberta: "Começar agora" cria a partida já aberta (os times entram depois do insert)
  execute 'set local role authenticated';
  insert into public.partidas (temporada_id, data) values ('0001-teste', '2026-12-27') returning id into v_pc;
  execute 'reset role';
  select id into v_rod_c from public.cartola_rodadas where partida_id = v_pc and status = 'fechada' and numero = 3;
  if v_rod_c is null
     or (select count(*) from public.cartola_escalacoes e
          where e.rodada_id = v_rod_c and e.time_id = v_tb
            and exists (select 1 from public.cartola_escalacoes b where b.rodada_id = v_rod_b and b.time_id = v_tb
                          and b.jogador_id = e.jogador_id and b.papel = e.papel and b.capitao = e.capitao)) <> 6
     or (select count(*) from (select e.time_id from public.cartola_escalacoes e join public.cartola_times t on t.id = e.time_id
                                where e.rodada_id = v_rod_c and t.robo is not null group by e.time_id having count(*) = 6) x) <> 5 then
    raise exception 'FALHOU: direto_aberta (rodada=%)', v_rod_c;
  end if;
  r := r || '{"direto_aberta":"ok"}';

  -- cancelada
  select sum(patrimonio) into v_patr from public.cartola_times where temporada_id = '0001-teste';
  execute 'set local role authenticated';
  insert into public.partida_jogadores (partida_id, jogador_id, time)
  select v_pc, 'fantasma-' || i, (i + 1) / 2 from generate_series(1, 8) i;
  perform public.cancelar_partida(v_pc);
  execute 'reset role';
  if (select status from public.cartola_rodadas where id = v_rod_c) <> 'cancelada'
     or exists (select 1 from public.cartola_escalacoes where rodada_id = v_rod_c)
     or exists (select 1 from public.cartola_resultados where rodada_id = v_rod_c)
     or (select sum(patrimonio) from public.cartola_times where temporada_id = '0001-teste') <> v_patr then
    raise exception 'FALHOU: cancelada';
  end if;
  r := r || '{"cancelada":"ok"}';

  -- falha_nao_quebra_fut (e, de quebra: a herança pula a rodada cancelada; time_top com empate)
  execute 'set local role authenticated';
  insert into public.partidas (temporada_id, data) values ('0001-teste', '2026-12-28') returning id into v_pd;
  insert into public.partida_jogadores (partida_id, jogador_id, time)
  select v_pd, 'fantasma-' || i, (i + 1) / 2 from generate_series(1, 8) i;
  insert into public.partida_eventos (partida_id, jogador_id, tipo) values (v_pd, 'fantasma-1', 'gol'), (v_pd, 'fantasma-3', 'gol');
  execute 'reset role';
  select id into v_rod_d from public.cartola_rodadas where partida_id = v_pd and status = 'fechada' and numero = 4;
  if v_rod_d is null
     or (select count(*) from public.cartola_escalacoes e
          where e.rodada_id = v_rod_d and e.time_id = v_tb
            and exists (select 1 from public.cartola_escalacoes b where b.rodada_id = v_rod_b and b.time_id = v_tb
                          and b.jogador_id = e.jogador_id and b.papel = e.papel and b.capitao = e.capitao)) <> 6 then
    raise exception 'FALHOU: herda_pulando_cancelada (rodada=%)', v_rod_d;
  end if;
  r := r || '{"herda_pulando_cancelada":"ok"}';
  -- time_top_empate: times 1 e 2 empatados com 1 gol, os 4 jogadores deles ganham time_top
  if exists (select 1 from public.cartola_pontos_partida(v_pd) x
              where (x.scouts ? 'time_top') <> (x.jogador_id in ('fantasma-1', 'fantasma-2', 'fantasma-3', 'fantasma-4')))
     or (select count(*) from public.cartola_pontos_partida(v_pd) x where x.scouts ? 'time_top') <> 4 then
    raise exception 'FALHOU: time_top_empate';
  end if;
  r := r || '{"time_top_empate":"ok"}';
  -- nenhum trigger do ensaio falhou até aqui
  if (select count(*) from public.cartola_erros) <> v_erros0 then
    raise exception 'FALHOU: sem_erros %', (select jsonb_agg(jsonb_build_object('partida', partida_id, 'etapa', etapa, 'msg', mensagem)) from public.cartola_erros);
  end if;
  r := r || '{"sem_erros":"ok"}';
  alter table public.cartola_scouts rename to cartola_scouts_ensaio;
  drop table if exists pg_temp._tot;
  drop table if exists pg_temp._premios;
  execute 'set local role authenticated';
  perform public.encerrar_partida(v_pd);
  execute 'reset role';
  alter table public.cartola_scouts_ensaio rename to cartola_scouts;
  if (select status from public.partidas where id = v_pd) <> 'encerrada'
     or (select count(*) from public.cartola_erros where partida_id = v_pd and etapa = 'encerrar') <> 1
     or (select count(*) from public.cartola_erros) <> v_erros0 + 1
     or (select status from public.cartola_rodadas where id = v_rod_d) <> 'fechada'
     or exists (select 1 from public.cartola_pontuacoes where rodada_id = v_rod_d) then
    raise exception 'FALHOU: falha_nao_quebra_fut';
  end if;
  r := r || '{"falha_nao_quebra_fut":"ok"}';

  -- variacao_piso: preço 2,20 sem pontos cai só até o mínimo (C$ 2)
  if public.cartola_variacao(2.2, 0) <> -0.2 then raise exception 'FALHOU: variacao_piso (%)', public.cartola_variacao(2.2, 0); end if;
  r := r || '{"variacao_piso":"ok"}';

  -- rodada_bloqueada: o beta (authenticated) não chama as funções internas da rodada
  execute 'set local role authenticated';
  foreach f in array array['select public.cartola_abrir_rodada(1)',
                           'select public.cartola_fechar_rodada(1)',
                           'select public.cartola_encerrar_rodada(1)',
                           'select public.cartola_cancelar_rodada(1)',
                           'select public.cartola_escalar_robos(1)',
                           'select public.cartola_calcular_mito(''{}'', ''{}'', 100)',
                           'select public.cartola_ao_mudar_partida()'] loop
    begin
      execute f;
      raise exception 'FALHOU: rodada_bloqueada (%)', f;
    exception
      when insufficient_privilege then null;
    end;
  end loop;
  r := r || '{"rodada_bloqueada":"ok"}';

  -- nao_beta_nao_escala: o admin comum recebe 42501
  perform set_config('request.jwt.claims', jsonb_build_object('sub', v_adm, 'email', 'fantasma.adm@teste.invalid', 'role', 'authenticated')::text, true);
  begin
    perform public.salvar_escalacao(array['fantasma-2', 'fantasma-3', 'fantasma-4', 'fantasma-5', 'fantasma-6'], 'fantasma-7', 'fantasma-2');
    raise exception 'FALHOU: nao_beta_nao_escala';
  exception
    when insufficient_privilege then r := r || '{"nao_beta_nao_escala":"ok"}';
  end;
  execute 'reset role';

  -- ===== RPCs de leitura (Task 4) =====
  -- A rodada 4 ficou "fechada" de propósito (falha_nao_quebra_fut). Aqui ela é reprocessada, como num reparo
  -- manual, para a temporada 0001-teste ficar com as rodadas resolvidas em ordem (e a fixture sair limpa).
  perform public.cartola_encerrar_rodada(v_rod_d);
  v_erros1 := (select count(*) from public.cartola_erros);
  perform set_config('request.jwt.claims', jsonb_build_object('sub', v_beta, 'email', 'fantasma.beta@teste.invalid', 'role', 'authenticated')::text, true);

  -- parciais_ao_vivo: fut criado direto como aberto (rodada 5, fechada), times montados e 1 gol lançado
  execute 'set local role authenticated';
  insert into public.partidas (temporada_id, data) values ('0001-teste', '2026-12-29') returning id into v_pe;
  insert into public.partida_jogadores (partida_id, jogador_id, time)
  select v_pe, 'fantasma-' || i, (i + 1) / 2 from generate_series(1, 8) i;
  insert into public.partida_eventos (partida_id, jogador_id, tipo) values (v_pe, 'fantasma-1', 'gol');
  execute 'reset role';
  select id into v_rod_e from public.cartola_rodadas where partida_id = v_pe and status = 'fechada';
  if v_rod_e is null then
    raise exception 'FALHOU: parciais_ao_vivo (rodada não abriu, erros %)', (select jsonb_agg(mensagem) from public.cartola_erros);
  end if;
  execute 'set local role authenticated';
  v_parc := public.cartola_parciais(v_rod_e);
  execute 'reset role';
  if v_parc ->> 'status' is distinct from 'fechada'
     or coalesce((select (j ->> 'pontos')::numeric from jsonb_array_elements(v_parc -> 'jogadores') j where j ->> 'id' = 'fantasma-1'), 0) < 8
     or jsonb_array_length(v_parc -> 'times') is distinct from 6
     or (select count(*) from jsonb_array_elements(v_parc -> 'times') t where (t ->> 'eu')::boolean) <> 1 then
    raise exception 'FALHOU: parciais_ao_vivo %', v_parc;
  end if;
  r := r || '{"parciais_ao_vivo":"ok"}';

  -- mais lances (a fixture de desenvolvimento guarda esta parcial ao vivo) e o fut acaba
  execute 'set local role authenticated';
  insert into public.partida_eventos (partida_id, jogador_id, tipo) values
    (v_pe, 'fantasma-2', 'assist'), (v_pe, 'fantasma-3', 'gol'), (v_pe, 'fantasma-4', 'assist'),
    (v_pe, 'fantasma-5', 'gol'), (v_pe, 'fantasma-1', 'gol'), (v_pe, 'fantasma-6', 'assist');
  v_parc_vivo := public.cartola_parciais(v_rod_e);
  execute 'reset role';
  drop table if exists pg_temp._tot;
  drop table if exists pg_temp._premios;
  execute 'set local role authenticated';
  perform public.encerrar_partida(v_pe);
  v_parc := public.cartola_parciais(v_rod_e);
  execute 'reset role';
  -- parciais_encerrada: depois de encerrar, lê o que foi gravado
  if v_parc ->> 'status' is distinct from 'encerrada'
     or jsonb_array_length(v_parc -> 'jogadores') is distinct from (select count(*)::int from public.cartola_pontuacoes where rodada_id = v_rod_e)
     or jsonb_array_length(v_parc -> 'times') is distinct from 6
     or (select (t ->> 'pontos')::numeric from jsonb_array_elements(v_parc -> 'times') t where (t ->> 'eu')::boolean)
        is distinct from (select pontos from public.cartola_resultados where rodada_id = v_rod_e and time_id = v_tb) then
    raise exception 'FALHOU: parciais_encerrada % (erros %)', v_parc, (select jsonb_agg(mensagem) from public.cartola_erros);
  end if;
  r := r || '{"parciais_encerrada":"ok"}';

  -- direto_aberta_robos_pontuam: temporada nova cujo 1º fut nasce aberto e sem times. Os robôs (sem escalação
  -- herdada) não escalaram ao fechar o mercado; ao encerrar, escalam com os sorteados e pontuam.
  insert into public.temporadas (id, nome) values ('0002-teste', 'Temporada fantasma 3');
  execute 'set local role authenticated';
  insert into public.partidas (temporada_id, data) values ('0002-teste', '2026-12-30') returning id into v_ph;
  insert into public.partida_jogadores (partida_id, jogador_id, time)
  select v_ph, 'fantasma-' || i, (i + 1) / 2 from generate_series(1, 8) i;
  insert into public.partida_eventos (partida_id, jogador_id, tipo) values (v_ph, 'fantasma-1', 'gol'), (v_ph, 'fantasma-3', 'assist');
  execute 'reset role';
  select id into v_rod_h from public.cartola_rodadas where partida_id = v_ph and status = 'fechada';
  if v_rod_h is null or exists (select 1 from public.cartola_escalacoes where rodada_id = v_rod_h) then
    raise exception 'FALHOU: direto_aberta_robos_pontuam (antes de encerrar: rodada=%, erros %)', v_rod_h, (select jsonb_agg(mensagem) from public.cartola_erros);
  end if;
  drop table if exists pg_temp._tot;
  drop table if exists pg_temp._premios;
  execute 'set local role authenticated';
  perform public.encerrar_partida(v_ph);
  execute 'reset role';
  if (select status from public.cartola_rodadas where id = v_rod_h) is distinct from 'encerrada'
     or (select count(*) from public.cartola_resultados res join public.cartola_times t on t.id = res.time_id
          where res.rodada_id = v_rod_h and t.robo is not null) <> 5
     or (select count(*) from public.cartola_escalacoes e join public.cartola_times t on t.id = e.time_id
          where e.rodada_id = v_rod_h and t.robo is not null) <> 30 then
    raise exception 'FALHOU: direto_aberta_robos_pontuam (erros %)', (select jsonb_agg(mensagem) from public.cartola_erros);
  end if;
  r := r || '{"direto_aberta_robos_pontuam":"ok"}';

  -- duas_agendadas: com dois futs agendados, a escalação vai para o de data mais próxima, mesmo que o outro
  -- tenha id maior (o de 02/01 é criado antes do de 09/01)
  execute 'set local role authenticated';
  insert into public.partidas (temporada_id, data, status) values ('0001-teste', '2027-01-02', 'agendada') returning id into v_pf;
  insert into public.partidas (temporada_id, data, status) values ('0001-teste', '2027-01-09', 'agendada') returning id into v_pg;
  insert into public.partida_jogadores (partida_id, jogador_id, time)
  select p.id, 'fantasma-' || i, (i + 1) / 2 from generate_series(1, 8) i cross join (values (v_pf), (v_pg)) p(id);
  execute 'reset role';
  select id into v_rod_f from public.cartola_rodadas where partida_id = v_pf and status = 'aberta';
  select id into v_rod_g from public.cartola_rodadas where partida_id = v_pg and status = 'aberta';
  -- os 6 mais baratos: titulares os 5 primeiros (capitão o mais barato), reserva o 6º
  select array_agg(x.j order by x.p, x.j) into v_ids
    from (select 'fantasma-' || i as j, public.cartola_preco_atual('0001-teste', 'fantasma-' || i) as p from generate_series(1, 8) i) x;
  execute 'set local role authenticated';
  v_ret := public.salvar_escalacao(v_ids[1:5], v_ids[6], v_ids[1]);
  execute 'reset role';
  if v_rod_f is null or v_rod_g is null
     or public.cartola_rodada_atual() is distinct from v_rod_f
     or (select count(*) from public.cartola_escalacoes where rodada_id = v_rod_f and time_id = v_tb and jogador_id = any(v_ids[1:6])) <> 6
     or (select jogador_id from public.cartola_escalacoes where rodada_id = v_rod_f and time_id = v_tb and capitao) is distinct from v_ids[1]
     or (select jogador_id from public.cartola_escalacoes where rodada_id = v_rod_f and time_id = v_tb and papel = 'reserva') is distinct from v_ids[6]
     -- o fut de 09/01 ficou com a escalação herdada da rodada 5
     or (select count(*) from public.cartola_escalacoes g
          where g.rodada_id = v_rod_g and g.time_id = v_tb
            and exists (select 1 from public.cartola_escalacoes e where e.rodada_id = v_rod_e and e.time_id = v_tb
                          and e.jogador_id = g.jogador_id and e.papel = g.papel and e.capitao = g.capitao)) <> 6 then
    raise exception 'FALHOU: duas_agendadas (f=%, g=%, salvou %)', v_rod_f, v_rod_g, v_ret;
  end if;
  r := r || '{"duas_agendadas":"ok"}';

  -- a reserva desmarcou: sai do sorteio do fut de 02/01 e aparece no mercado como "nulo"
  execute 'set local role authenticated';
  delete from public.partida_jogadores where partida_id = v_pf and jogador_id = v_ids[6];

  -- painel_formato
  v_painel := public.cartola_painel();
  execute 'reset role';
  if not (v_painel ? 'rodada' and v_painel ? 'mercado' and v_painel ? 'meu_time' and v_painel ? 'liga')
     or v_painel ->> 'temporada' is distinct from '0001-teste'
     or (v_painel -> 'rodada' ->> 'id')::bigint is distinct from v_rod_f
     or v_painel -> 'rodada' ->> 'status' is distinct from 'aberta'
     or jsonb_array_length(v_painel -> 'liga') is distinct from 6
     or (select count(*) from jsonb_array_elements(v_painel -> 'liga') t where (t ->> 'eu')::boolean) <> 1
     or (select (t ->> 'time_id')::bigint from jsonb_array_elements(v_painel -> 'liga') t where (t ->> 'eu')::boolean) is distinct from v_tb
     or (v_painel -> 'meu_time' ->> 'id')::bigint is distinct from v_tb
     or jsonb_array_length(v_painel -> 'meu_time' -> 'escalacao') is distinct from 6
     or jsonb_array_length(v_painel -> 'mercado') is distinct from 8
     or (select string_agg(m ->> 'id', ',') from jsonb_array_elements(v_painel -> 'mercado') m where m ->> 'status' = 'nulo') is distinct from v_ids[6]
     or exists (select 1 from jsonb_array_elements(v_painel -> 'mercado') m
                 where (m ->> 'mpv')::numeric is distinct from ceil(v_cfg_r * (m ->> 'preco')::numeric)) then
    raise exception 'FALHOU: painel_formato %', v_painel;
  end if;
  r := r || '{"painel_formato":"ok"}';

  -- rodada_mito: a rodada 1 encerrada tem o mito com 5 jogadores, e o meu total é o gravado
  execute 'set local role authenticated';
  v_ret := public.cartola_rodada(v_rod_a);
  execute 'reset role';
  if jsonb_array_length(v_ret -> 'mito' -> 'jogadores') is distinct from 5
     or jsonb_array_length(v_ret -> 'meus') is distinct from 6
     or (v_ret ->> 'total')::numeric is distinct from (select pontos from public.cartola_resultados where rodada_id = v_rod_a and time_id = v_tb) then
    raise exception 'FALHOU: rodada_mito %', v_ret;
  end if;
  r := r || '{"rodada_mito":"ok"}';

  -- leitura_auxiliares_bloqueadas: o beta não chama as auxiliares internas da leitura
  execute 'set local role authenticated';
  foreach f in array array['select public.cartola_rodada_atual()', 'select public.cartola_temporada_atual()'] loop
    begin
      execute f;
      raise exception 'FALHOU: leitura_auxiliares_bloqueadas (%)', f;
    exception
      when insufficient_privilege then null;
    end;
  end loop;
  execute 'reset role';
  r := r || '{"leitura_auxiliares_bloqueadas":"ok"}';

  -- adm_sem_beta: as cinco RPCs de leitura dão 42501 para o admin comum
  perform set_config('request.jwt.claims', jsonb_build_object('sub', v_adm, 'email', 'fantasma.adm@teste.invalid', 'role', 'authenticated')::text, true);
  execute 'set local role authenticated';
  foreach f in array array['select public.cartola_painel()',
                           format('select public.cartola_parciais(%s)', v_rod_a),
                           format('select public.cartola_rodada(%s)', v_rod_a),
                           'select public.cartola_atleta(''fantasma-1'')',
                           'select public.cartola_rodadas_lista()'] loop
    begin
      execute f;
      raise exception 'FALHOU: adm_sem_beta (%)', f;
    exception
      when insufficient_privilege then null;
    end;
  end loop;
  execute 'reset role';
  r := r || '{"adm_sem_beta":"ok"}';

  -- leitura_sem_erros: nenhum trigger falhou no bloco da leitura
  if (select count(*) from public.cartola_erros) <> v_erros1 then
    raise exception 'FALHOU: leitura_sem_erros %', (select jsonb_agg(jsonb_build_object('partida', partida_id, 'etapa', etapa, 'msg', mensagem)) from public.cartola_erros);
  end if;
  r := r || '{"leitura_sem_erros":"ok"}';

  -- FIM DAS ASSERTIVAS (acrescente os blocos novos acima desta linha)
  execute 'reset role';
  -- Fixture de desenvolvimento (site/dev/cartola-fixture.json): só quando quem roda pede, com
  -- set_config('cartola.ensaio_fixture', 'on', true) antes do ensaio (o ensaio_migracao_leitura.sql faz isso).
  -- Cenário: temporada 0001-teste com a rodada 5 encerrada e o fut de 02/01 agendado (mercado aberto, a reserva
  -- do beta fora do sorteio); "parciais" é a foto ao vivo da rodada 5 tirada antes de encerrar.
  if current_setting('cartola.ensaio_fixture', true) = 'on' then
    perform set_config('request.jwt.claims', jsonb_build_object('sub', v_beta, 'email', 'fantasma.beta@teste.invalid', 'role', 'authenticated')::text, true);
    execute 'set local role authenticated';
    v_fix := jsonb_build_object('painel', public.cartola_painel(), 'parciais', v_parc_vivo,
                                'rodada', public.cartola_rodada(v_rod_e), 'atleta', public.cartola_atleta('fantasma-1'),
                                'rodadas', public.cartola_rodadas_lista());
    execute 'reset role';
    raise exception 'ENSAIO OK: % || FIXTURE: %', r, v_fix;
  end if;
  raise exception 'ENSAIO OK: %', r;
end $ensaio$;
