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
  insert into public.cartola_rodadas (temporada_id, partida_id, numero) values ('0000-teste', v_p, 1) returning id into v_rod;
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

  -- FIM DAS ASSERTIVAS (acrescente os blocos novos acima desta linha)
  execute 'reset role';
  raise exception 'ENSAIO OK: %', r;
end $ensaio$;
