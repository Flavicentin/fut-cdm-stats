-- Ensaio da migração 20261209_cartola_leitura.sql + ensaio_cartola.sql, num bloco só. NADA FICA GRAVADO.
-- Rodar DEPOIS de aplicar 20261209_cartola_rodadas.sql e ANTES de aplicar 20261209_cartola_leitura.sql.
-- O que faz: dentro de um único DO, (1) executa a migração cartola_leitura inteira (RPCs de leitura, rodada e
-- temporada atual, salvar_escalacao e cartola_encerrar_rodada novas, permissões), (2) guarda a rodada atual
-- escolhida com os dados reais, (3) liga a fixture (cartola.ensaio_fixture = on) e roda o ensaio_cartola.sql
-- completo (Tasks 1 a 4), que no fim monta a fixture de desenvolvimento como o beta fantasma, e (4) termina
-- com raise exception, o que desfaz TUDO.
-- Saída esperada (como erro, de propósito), numa linha:
--   ENSAIO OK: {...todas as assertivas "ok", inclusive parciais_ao_vivo, parciais_encerrada,
--   direto_aberta_robos_pontuam, duas_agendadas, painel_formato, rodada_mito, leitura_auxiliares_bloqueadas,
--   adm_sem_beta e leitura_sem_erros} || MIGRAÇÃO: rodada_atual={... "st": "aberta" (o fut agendado de 12/12) ...}
--   temporada_atual=2026 abertas=[...] erros=0 || FIXTURE: {"painel": ..., "parciais": ..., "rodada": ...,
--   "atleta": ..., "rodadas": ...}
-- O JSON depois de "|| FIXTURE: " (até o fim da mensagem) vai para site/dev/cartola-fixture.json.
-- Se aparecer "FALHOU: <nome>" no começo, aquela assertiva quebrou (e também nada foi gravado).
-- Gerado a partir dos arquivos da migração e do ensaio; se um deles mudar, gere de novo.
do $mig$
declare
  v_res text;
  v_ensaio text;
  v_fix text;
begin
-- ===== (1) migração 20261209_cartola_leitura.sql =====
-- Cartola do CCDM: RPCs de leitura da página (painel, parciais, rodada, atleta e lista de rodadas).
-- As cinco RPCs exigem is_cartola_beta() (senão 42501), são stable security definer e devolvem jsonb.
-- Também nesta migração:
--   * cartola_rodada_atual / cartola_temporada_atual (internas): qual rodada e qual temporada a página mostra;
--   * salvar_escalacao passa a escalar na rodada aberta do fut de data mais próxima (antes: a de maior id);
--   * cartola_encerrar_rodada escala os robôs se nenhum deles tem escalação na rodada (fut criado direto como
--     aberto, com o mercado fechado antes do sorteio).

-- 1. Rodada atual (interna). Regra, em ordem:
--    a) a rodada 'aberta' (mercado aberto) cujo fut tem a MENOR data (empate: menor id);
--    b) se nenhuma está aberta, a 'fechada' (fut rolando) mais recente (maior data; empate: maior id);
--    c) senão, a 'encerrada' ou 'cancelada' mais recente (maior data; empate: maior id).
--    p_temporada = null olha todas as temporadas. Sem rodada nenhuma = null.
create or replace function public.cartola_rodada_atual(p_temporada text default null)
returns bigint language sql stable security definer set search_path = ''
as $$
  select r.id
    from public.cartola_rodadas r
    join public.partidas p on p.id = r.partida_id
   where p_temporada is null or r.temporada_id = p_temporada
   order by case r.status when 'aberta' then 0 when 'fechada' then 1 else 2 end,
            case when r.status = 'aberta' then p.data end,
            case when r.status = 'aberta' then r.id end,
            p.data desc, r.id desc
   limit 1;
$$;

-- 2. Temporada atual (interna): a da rodada atual; sem rodada nenhuma, a temporada de maior id.
create or replace function public.cartola_temporada_atual()
returns text language sql stable security definer set search_path = ''
as $$
  select coalesce((select r.temporada_id from public.cartola_rodadas r where r.id = public.cartola_rodada_atual()),
                  (select max(t.id) from public.temporadas t));
$$;

-- 3. Painel: temporada, rodada atual, mercado, meu time e liga.
--    Mercado = sorteados do fut da rodada atual ('provavel', com o time 1-4) + os jogadores da minha escalação
--    nessa rodada que não foram sorteados ('nulo', time null). media/jogos/ultimo contam só rodadas encerradas da
--    temporada (ultimo = pontos do jogo mais recente do jogador); variacao = a da última linha de preço;
--    mpv = ceil(r × preço); escalados_pct = % dos times escalados na rodada que têm o jogador.
--    Liga: pontos_rodada = última rodada encerrada da temporada; pontos_mes = rodadas encerradas do mês da data
--    dessa rodada; pontos_temporada = todas as encerradas. por_rodada = [{numero, pontos}] (gráfico da liga).
--    meu_time.posicao = posição por pontos_temporada (empate = mesma posição); pontos_ultima = pontos na última
--    rodada encerrada (null se não escalou nela).
create or replace function public.cartola_painel()
returns jsonb language plpgsql stable security definer set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_temp text;
  v_rod bigint;
  v_partida bigint;
  v_rodada jsonb;
  v_ult bigint;        -- última rodada encerrada da temporada
  v_mes date;          -- mês da data dessa rodada
  v_cfg_r numeric;
  v_time bigint;       -- meu time na temporada
  v_n_times int;       -- times escalados na rodada atual
  v_pos bigint;
  v_mercado jsonb;
  v_liga jsonb;
  v_meu jsonb;
begin
  if not public.is_cartola_beta() then
    raise exception 'Apenas quem está no beta do Cartola pode ver o Cartola' using errcode = '42501';
  end if;

  v_rod := public.cartola_rodada_atual();
  v_temp := public.cartola_temporada_atual();

  select jsonb_build_object('id', r.id, 'numero', r.numero, 'partida_id', r.partida_id, 'data', p.data,
                            'status', r.status, 'times_nomes', to_jsonb(p.times_nomes)),
         r.partida_id
    into v_rodada, v_partida
    from public.cartola_rodadas r
    join public.partidas p on p.id = r.partida_id
   where r.id = v_rod;

  select r.id, date_trunc('month', p.data)::date into v_ult, v_mes
    from public.cartola_rodadas r
    join public.partidas p on p.id = r.partida_id
   where r.temporada_id = v_temp and r.status = 'encerrada'
   order by r.numero desc
   limit 1;

  select c.valor into v_cfg_r from public.cartola_config c where c.chave = 'r';
  select t.id into v_time from public.cartola_times t where t.temporada_id = v_temp and t.dono = v_uid;
  select count(distinct e.time_id) into v_n_times from public.cartola_escalacoes e where e.rodada_id = v_rod;

  -- mercado
  with m as (
    select pj.jogador_id, pj.time::int as tm
      from public.partida_jogadores pj
     where pj.partida_id = v_partida
    union all
    select e.jogador_id, null::int
      from public.cartola_escalacoes e
     where e.rodada_id = v_rod and e.time_id = v_time
       and not exists (select 1 from public.partida_jogadores pj where pj.partida_id = v_partida and pj.jogador_id = e.jogador_id)
  )
  select coalesce(jsonb_agg(jsonb_build_object(
           'id', j.id, 'nome', j.nome, 'foto', j.foto, 'time', m.tm, 'preco', x.preco,
           'variacao', coalesce(v.variacao, 0), 'media', coalesce(s.media, 0), 'jogos', coalesce(s.jogos, 0),
           'ultimo', s.ultimo, 'mpv', ceil(v_cfg_r * x.preco),
           'status', case when m.tm is null then 'nulo' else 'provavel' end,
           'escalados_pct', coalesce(round(100.0 * esc.n / nullif(v_n_times, 0)), 0))
         order by x.preco desc, j.nome), '[]'::jsonb)
    into v_mercado
    from m
    join public.jogadores j on j.id = m.jogador_id
   cross join lateral (select public.cartola_preco_atual(v_temp, m.jogador_id) as preco) x
    left join lateral (
      select count(*)::int as jogos, round(avg(po.pontos), 2) as media,
             (array_agg(po.pontos order by r.numero desc))[1] as ultimo
        from public.cartola_pontuacoes po
        join public.cartola_rodadas r on r.id = po.rodada_id
       where r.temporada_id = v_temp and r.status = 'encerrada' and po.jogador_id = m.jogador_id
    ) s on true
    left join lateral (
      select p.variacao from public.cartola_precos p
       where p.temporada_id = v_temp and p.jogador_id = m.jogador_id
       order by p.rodada_numero desc
       limit 1
    ) v on true
    left join lateral (
      select count(*) as n from public.cartola_escalacoes e where e.rodada_id = v_rod and e.jogador_id = m.jogador_id
    ) esc on true;

  -- liga
  with res as (
    select rs.time_id, rs.rodada_id, rs.pontos, r.numero, date_trunc('month', p.data)::date as mes
      from public.cartola_resultados rs
      join public.cartola_rodadas r on r.id = rs.rodada_id and r.status = 'encerrada'
      join public.partidas p on p.id = r.partida_id
  ), tot as (
    select t.id, t.nome, t.robo, t.dono, t.patrimonio,
           coalesce(sum(res.pontos) filter (where res.rodada_id = v_ult), 0) as pontos_rodada,
           coalesce(sum(res.pontos) filter (where res.mes = v_mes), 0) as pontos_mes,
           coalesce(sum(res.pontos), 0) as pontos_temporada,
           coalesce(jsonb_agg(jsonb_build_object('numero', res.numero, 'pontos', res.pontos) order by res.numero)
                      filter (where res.rodada_id is not null), '[]'::jsonb) as por_rodada
      from public.cartola_times t
      left join res on res.time_id = t.id
     where t.temporada_id = v_temp
     group by t.id
  ), pos as (
    select tot.*, rank() over (order by tot.pontos_temporada desc) as posicao from tot
  )
  select coalesce(jsonb_agg(jsonb_build_object(
           'time_id', pos.id, 'nome', pos.nome, 'robo', pos.robo, 'eu', coalesce(pos.dono = v_uid, false),
           'pontos_rodada', pos.pontos_rodada, 'pontos_mes', pos.pontos_mes, 'pontos_temporada', pos.pontos_temporada,
           'patrimonio', pos.patrimonio, 'por_rodada', pos.por_rodada)
         order by pos.posicao, pos.patrimonio desc, pos.nome), '[]'::jsonb),
         max(pos.posicao) filter (where pos.id = v_time)
    into v_liga, v_pos
    from pos;

  -- meu time
  if v_time is not null then
    select jsonb_build_object(
             'id', t.id, 'nome', t.nome, 'patrimonio', t.patrimonio,
             'escalacao', coalesce((select jsonb_agg(jsonb_build_object('jogador_id', e.jogador_id, 'papel', e.papel, 'capitao', e.capitao)
                                                     order by e.papel desc, e.capitao desc, e.jogador_id)
                                      from public.cartola_escalacoes e
                                     where e.rodada_id = v_rod and e.time_id = t.id), '[]'::jsonb),
             'pontos_ultima', (select rs.pontos from public.cartola_resultados rs where rs.rodada_id = v_ult and rs.time_id = t.id),
             'posicao', v_pos)
      into v_meu
      from public.cartola_times t
     where t.id = v_time;
  end if;

  return jsonb_build_object('temporada', v_temp, 'rodada', v_rodada, 'mercado', v_mercado, 'meu_time', v_meu, 'liga', v_liga);
end;
$$;

-- 4. Parciais de uma rodada. Antes de encerrar: ao vivo (cartola_pontos_partida + cartola_apurar_time dos times
--    escalados). Encerrada: o que ficou gravado em cartola_pontuacoes e cartola_resultados.
create or replace function public.cartola_parciais(p_rodada bigint)
returns jsonb language plpgsql stable security definer set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_r public.cartola_rodadas;
  v_pontos jsonb;
  v_jog jsonb;
  v_times jsonb;
begin
  if not public.is_cartola_beta() then
    raise exception 'Apenas quem está no beta do Cartola pode ver o Cartola' using errcode = '42501';
  end if;
  select * into v_r from public.cartola_rodadas r where r.id = p_rodada;
  if not found then
    raise exception 'A rodada % não existe', p_rodada using errcode = '22023';
  end if;

  if v_r.status = 'encerrada' then
    select coalesce(jsonb_agg(jsonb_build_object('id', po.jogador_id, 'pontos', po.pontos, 'scouts', po.scouts)
                              order by po.pontos desc, po.jogador_id), '[]'::jsonb)
      into v_jog
      from public.cartola_pontuacoes po
     where po.rodada_id = p_rodada;
    select coalesce(jsonb_agg(jsonb_build_object('time_id', t.id, 'nome', t.nome, 'robo', t.robo,
                                                 'eu', coalesce(t.dono = v_uid, false), 'pontos', rs.pontos)
                              order by rs.pontos desc, t.nome), '[]'::jsonb)
      into v_times
      from public.cartola_resultados rs
      join public.cartola_times t on t.id = rs.time_id
     where rs.rodada_id = p_rodada;
  else
    select coalesce(jsonb_agg(jsonb_build_object('id', x.jogador_id, 'pontos', x.pontos, 'scouts', x.scouts)
                              order by x.pontos desc, x.jogador_id), '[]'::jsonb),
           coalesce(jsonb_object_agg(x.jogador_id, x.pontos), '{}'::jsonb)
      into v_jog, v_pontos
      from public.cartola_pontos_partida(v_r.partida_id) x;
    select coalesce(jsonb_agg(jsonb_build_object('time_id', t.id, 'nome', t.nome, 'robo', t.robo,
                                                 'eu', coalesce(t.dono = v_uid, false), 'pontos', a.pontos)
                              order by a.pontos desc, t.nome), '[]'::jsonb)
      into v_times
      from public.cartola_times t
     cross join lateral (select (public.cartola_apurar_time(p_rodada, t.id, v_pontos) ->> 'pontos')::numeric as pontos) a
     where exists (select 1 from public.cartola_escalacoes e where e.rodada_id = p_rodada and e.time_id = t.id);
  end if;

  return jsonb_build_object('status', v_r.status, 'jogadores', v_jog, 'times', v_times);
end;
$$;

-- 5. Uma rodada vista pelo beta: o meu total e os meus jogadores (ao vivo antes de encerrar, gravado depois),
--    o mito (só encerrada; null antes) e os destaques (top 5 de cada: mais escalados, maior valorização > 0 e
--    maior pontuador). total = null se não escalei nessa rodada. meus traz também o papel (titular/reserva).
create or replace function public.cartola_rodada(p_rodada bigint)
returns jsonb language plpgsql stable security definer set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_r public.cartola_rodadas;
  v_data date;
  v_time bigint;
  v_pontos jsonb;     -- {jogador: pontos}
  v_scouts jsonb;     -- {jogador: scouts}
  v_ap jsonb;
  v_total numeric;
  v_det jsonb;
  v_meus jsonb;
  v_mito jsonb;
  v_n_times int;
  v_dest jsonb;
begin
  if not public.is_cartola_beta() then
    raise exception 'Apenas quem está no beta do Cartola pode ver o Cartola' using errcode = '42501';
  end if;
  select * into v_r from public.cartola_rodadas r where r.id = p_rodada;
  if not found then
    raise exception 'A rodada % não existe', p_rodada using errcode = '22023';
  end if;
  select p.data into v_data from public.partidas p where p.id = v_r.partida_id;
  select t.id into v_time from public.cartola_times t where t.temporada_id = v_r.temporada_id and t.dono = v_uid;

  if v_r.status = 'encerrada' then
    select coalesce(jsonb_object_agg(po.jogador_id, po.pontos), '{}'::jsonb),
           coalesce(jsonb_object_agg(po.jogador_id, po.scouts), '{}'::jsonb)
      into v_pontos, v_scouts
      from public.cartola_pontuacoes po
     where po.rodada_id = p_rodada;
    select rs.pontos, rs.detalhes into v_total, v_det
      from public.cartola_resultados rs
     where rs.rodada_id = p_rodada and rs.time_id = v_time;
  else
    select coalesce(jsonb_object_agg(x.jogador_id, x.pontos), '{}'::jsonb),
           coalesce(jsonb_object_agg(x.jogador_id, x.scouts), '{}'::jsonb)
      into v_pontos, v_scouts
      from public.cartola_pontos_partida(v_r.partida_id) x;
    if exists (select 1 from public.cartola_escalacoes e where e.rodada_id = p_rodada and e.time_id = v_time) then
      v_ap := public.cartola_apurar_time(p_rodada, v_time, v_pontos);
      v_total := (v_ap ->> 'pontos')::numeric;
      v_det := v_ap -> 'detalhes';
    end if;
  end if;

  -- meus jogadores, na ordem do detalhamento (titulares, capitão primeiro; reserva por último)
  select coalesce(jsonb_agg(jsonb_build_object(
           'jogador_id', o.d ->> 'jogador_id', 'nome', j.nome, 'foto', j.foto, 'papel', e.papel,
           'pontos', o.d -> 'pontos', 'scouts', coalesce(v_scouts -> (o.d ->> 'jogador_id'), '{}'::jsonb),
           'capitao', o.d -> 'capitao', 'efetivo', o.d -> 'efetivo', 'entrou', o.d -> 'entrou')
         order by o.n), '[]'::jsonb)
    into v_meus
    from jsonb_array_elements(coalesce(v_det, '[]'::jsonb)) with ordinality o(d, n)
    left join public.jogadores j on j.id = o.d ->> 'jogador_id'
    left join public.cartola_escalacoes e on e.rodada_id = p_rodada and e.time_id = v_time and e.jogador_id = o.d ->> 'jogador_id';

  -- mito (gravado ao encerrar)
  if v_r.mito is not null then
    select jsonb_build_object(
             'jogadores', coalesce(jsonb_agg(jsonb_build_object('id', o.id, 'nome', j.nome, 'foto', j.foto,
                                                                'pontos', coalesce((v_pontos ->> o.id)::numeric, 0))
                                             order by o.n), '[]'::jsonb),
             'capitao', v_r.mito -> 'capitao', 'pontos', v_r.mito -> 'pontos', 'custo', v_r.mito -> 'custo')
      into v_mito
      from jsonb_array_elements_text(v_r.mito -> 'jogadores') with ordinality o(id, n)
      left join public.jogadores j on j.id = o.id;
  end if;

  -- destaques
  select count(distinct e.time_id) into v_n_times from public.cartola_escalacoes e where e.rodada_id = p_rodada;
  v_dest := jsonb_build_object(
    'mais_escalados', (
      select coalesce(jsonb_agg(jsonb_build_object('id', x.jogador_id, 'nome', j.nome,
                                                   'pct', round(100.0 * x.n / nullif(v_n_times, 0)))
                                order by x.n desc, j.nome), '[]'::jsonb)
        from (select e.jogador_id, count(*) as n
                from public.cartola_escalacoes e
               where e.rodada_id = p_rodada
               group by e.jogador_id
               order by count(*) desc, e.jogador_id
               limit 5) x
        join public.jogadores j on j.id = x.jogador_id),
    'maior_valorizacao', (
      select coalesce(jsonb_agg(jsonb_build_object('id', x.jogador_id, 'nome', j.nome, 'variacao', x.variacao)
                                order by x.variacao desc, j.nome), '[]'::jsonb)
        from (select pr.jogador_id, pr.variacao
                from public.cartola_precos pr
               where pr.temporada_id = v_r.temporada_id and pr.rodada_numero = v_r.numero and pr.variacao > 0
               order by pr.variacao desc, pr.jogador_id
               limit 5) x
        join public.jogadores j on j.id = x.jogador_id),
    'maior_pontuador', (
      select coalesce(jsonb_agg(jsonb_build_object('id', x.jogador_id, 'nome', j.nome, 'pontos', x.pontos)
                                order by x.pontos desc, j.nome), '[]'::jsonb)
        from (select k.key as jogador_id, k.value::numeric as pontos
                from jsonb_each_text(v_pontos) k
               order by k.value::numeric desc, k.key
               limit 5) x
        join public.jogadores j on j.id = x.jogador_id));

  return jsonb_build_object('id', v_r.id, 'numero', v_r.numero, 'data', v_data, 'status', v_r.status, 'total', v_total,
                            'meus', v_meus, 'mito', v_mito, 'destaques', v_dest);
end;
$$;

-- 6. Atleta na temporada atual: preço atual, média e jogos (rodadas encerradas), histórico por rodada jogada
--    (preco/variacao = o preço depois daquela rodada) e scouts somados.
create or replace function public.cartola_atleta(p_jogador text)
returns jsonb language plpgsql stable security definer set search_path = ''
as $$
declare
  v_temp text;
  v_id text;
  v_nome text;
  v_foto text;
  v_hist jsonb;
  v_jogos int;
  v_media numeric;
  v_tot jsonb;
begin
  if not public.is_cartola_beta() then
    raise exception 'Apenas quem está no beta do Cartola pode ver o Cartola' using errcode = '42501';
  end if;
  select j.id, j.nome, j.foto into v_id, v_nome, v_foto from public.jogadores j where j.id = p_jogador;
  if not found then
    raise exception 'O jogador % não existe', p_jogador using errcode = '22023';
  end if;
  v_temp := public.cartola_temporada_atual();

  select coalesce(jsonb_agg(jsonb_build_object('numero', r.numero, 'data', p.data, 'pontos', po.pontos,
                                               'preco', pr.preco, 'variacao', pr.variacao, 'scouts', po.scouts)
                            order by r.numero), '[]'::jsonb),
         count(*)::int,
         round(avg(po.pontos), 2)
    into v_hist, v_jogos, v_media
    from public.cartola_pontuacoes po
    join public.cartola_rodadas r on r.id = po.rodada_id
    join public.partidas p on p.id = r.partida_id
    left join public.cartola_precos pr on pr.temporada_id = r.temporada_id and pr.jogador_id = po.jogador_id
                                       and pr.rodada_numero = r.numero
   where r.temporada_id = v_temp and r.status = 'encerrada' and po.jogador_id = p_jogador;

  select coalesce(jsonb_object_agg(s.scout, s.n), '{}'::jsonb) into v_tot
    from (select k.key as scout, sum(k.value::numeric) as n
            from public.cartola_pontuacoes po
            join public.cartola_rodadas r on r.id = po.rodada_id
           cross join lateral jsonb_each_text(po.scouts) k
           where r.temporada_id = v_temp and r.status = 'encerrada' and po.jogador_id = p_jogador
           group by k.key) s;

  return jsonb_build_object('id', v_id, 'nome', v_nome, 'foto', v_foto,
                            'preco', public.cartola_preco_atual(v_temp, p_jogador),
                            'media', coalesce(v_media, 0), 'jogos', v_jogos,
                            'historico', v_hist, 'scouts_total', v_tot);
end;
$$;

-- 7. Rodadas da temporada atual, em ordem de número.
create or replace function public.cartola_rodadas_lista()
returns jsonb language plpgsql stable security definer set search_path = ''
as $$
declare
  v_temp text;
begin
  if not public.is_cartola_beta() then
    raise exception 'Apenas quem está no beta do Cartola pode ver o Cartola' using errcode = '42501';
  end if;
  v_temp := public.cartola_temporada_atual();
  return (select coalesce(jsonb_agg(jsonb_build_object('id', r.id, 'numero', r.numero, 'data', p.data, 'status', r.status)
                                    order by r.numero), '[]'::jsonb)
            from public.cartola_rodadas r
            join public.partidas p on p.id = r.partida_id
           where r.temporada_id = v_temp);
end;
$$;

-- 8. Escalação do beta: igual à da migração cartola_rodadas, mas na rodada aberta do fut de data mais próxima
--    (empate: menor id), a mesma regra de cartola_rodada_atual. Antes era a rodada aberta de maior id.
create or replace function public.salvar_escalacao(p_titulares text[], p_reserva text, p_capitao text, p_nome text default null)
returns jsonb language plpgsql volatile security definer set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_nome text := nullif(btrim(p_nome), '');
  v_rod record;
  v_time record;
  v_todos text[];
  v_fora text[];
  v_custo numeric;
begin
  if v_uid is null or not public.is_cartola_beta() then
    raise exception 'Apenas quem está no beta do Cartola pode escalar' using errcode = '42501';
  end if;

  -- trava a rodada: o fechamento do mercado espera esta escalação terminar (ou ela vê o mercado fechado)
  select r.id, r.temporada_id, r.partida_id into v_rod
    from public.cartola_rodadas r
    join public.partidas p on p.id = r.partida_id
   where r.status = 'aberta'
   order by p.data, r.id
   limit 1
   for update of r;
  if not found then
    raise exception 'O mercado está fechado' using errcode = '22023';
  end if;

  if p_titulares is null or cardinality(p_titulares) <> 5 or array_position(p_titulares, null) is not null
     or (select count(distinct x) from unnest(p_titulares) x) <> 5 then
    raise exception 'Escale 5 titulares diferentes' using errcode = '22023';
  end if;
  if p_reserva is null or p_reserva = any(p_titulares) then
    raise exception 'A reserva precisa ser um jogador que não está entre os titulares' using errcode = '22023';
  end if;
  if p_capitao is null or not (p_capitao = any(p_titulares)) then
    raise exception 'O capitão precisa ser um dos titulares' using errcode = '22023';
  end if;
  v_todos := p_titulares || p_reserva;
  select array_agg(x order by x) into v_fora
    from unnest(v_todos) x
   where not exists (select 1 from public.partida_jogadores pj where pj.partida_id = v_rod.partida_id and pj.jogador_id = x);
  if v_fora is not null then
    raise exception 'Só dá para escalar jogadores sorteados para o fut (fora do sorteio: %)', array_to_string(v_fora, ', ')
      using errcode = '22023';
  end if;
  if char_length(v_nome) > 40 then
    raise exception 'O nome do time pode ter até 40 caracteres' using errcode = '22023';
  end if;

  select t.id, t.patrimonio into v_time
    from public.cartola_times t
   where t.temporada_id = v_rod.temporada_id and t.dono = v_uid
   for update;
  if not found then
    insert into public.cartola_times (temporada_id, dono, nome, patrimonio)
    values (v_rod.temporada_id, v_uid,
            coalesce(v_nome, 'Time do ' || initcap(split_part(split_part(coalesce(auth.jwt() ->> 'email', ''), '@', 1), '.', 1))),
            (select c.valor from public.cartola_config c where c.chave = 'orcamento_inicial'))
    returning id, patrimonio into v_time;
  elsif v_nome is not null then
    update public.cartola_times set nome = v_nome where id = v_time.id;
  end if;

  select sum(public.cartola_preco_atual(v_rod.temporada_id, x)) into v_custo from unnest(v_todos) x;
  if v_custo > v_time.patrimonio then
    raise exception 'A escalação custa C$ % e o seu patrimônio é C$ %',
      replace(to_char(v_custo, 'FM999990.00'), '.', ','), replace(to_char(v_time.patrimonio, 'FM999990.00'), '.', ',')
      using errcode = '22023';
  end if;

  delete from public.cartola_escalacoes e where e.rodada_id = v_rod.id and e.time_id = v_time.id;
  insert into public.cartola_escalacoes (rodada_id, time_id, jogador_id, papel, capitao, preco_pago)
  select v_rod.id, v_time.id, x, case when x = p_reserva then 'reserva' else 'titular' end, x = p_capitao,
         public.cartola_preco_atual(v_rod.temporada_id, x)
    from unnest(v_todos) x;

  return jsonb_build_object('custo', v_custo, 'patrimonio', v_time.patrimonio, 'saldo', v_time.patrimonio - v_custo);
end;
$$;

-- 9. Encerrar a rodada: igual à da migração cartola_rodadas, com um passo a mais. Se nenhum robô tem escalação
--    nessa rodada (fut criado direto como aberto: o mercado fechou antes do sorteio e os robôs não tinham em quem
--    votar), os robôs escalam agora, com os sorteados, antes da pontuação.
create or replace function public.cartola_encerrar_rodada(p_rodada bigint)
returns void language plpgsql volatile security definer set search_path = ''
as $$
declare
  v_r public.cartola_rodadas;
  v_pontos jsonb;
  v_precos jsonb;
  v_var jsonb;
  v_orc numeric;
  v_ap jsonb;
  v_soma numeric;
  t record;
begin
  select * into v_r from public.cartola_rodadas where id = p_rodada for update;
  if not found then
    raise exception 'A rodada % não existe', p_rodada using errcode = '22023';
  end if;
  if v_r.status in ('encerrada', 'cancelada') then
    return;
  end if;
  if v_r.status = 'aberta' then
    perform public.cartola_fechar_rodada(p_rodada);
  end if;
  -- fut criado direto como aberto: os robôs escalam agora (com a escalação herdada, não mexem)
  if not exists (select 1 from public.cartola_escalacoes e join public.cartola_times ct on ct.id = e.time_id
                  where e.rodada_id = p_rodada and ct.robo is not null) then
    perform public.cartola_escalar_robos(p_rodada);
  end if;

  -- 1) pontuação de cada jogador que jogou
  insert into public.cartola_pontuacoes (rodada_id, jogador_id, scouts, pontos)
  select p_rodada, x.jogador_id, x.scouts, x.pontos from public.cartola_pontos_partida(v_r.partida_id) x
  on conflict (rodada_id, jogador_id) do update set scouts = excluded.scouts, pontos = excluded.pontos;

  select coalesce(jsonb_object_agg(x.jogador_id, x.pontos), '{}'::jsonb),
         coalesce(jsonb_object_agg(x.jogador_id, x.preco), '{}'::jsonb),
         coalesce(jsonb_object_agg(x.jogador_id, public.cartola_variacao(x.preco, x.pontos)), '{}'::jsonb)
    into v_pontos, v_precos, v_var
    from (select po.jogador_id, po.pontos, public.cartola_preco_atual(v_r.temporada_id, po.jogador_id) as preco
            from public.cartola_pontuacoes po where po.rodada_id = p_rodada) x;

  -- 2) e 4) resultado e patrimônio de cada time escalado
  for t in select ct.id, ct.patrimonio from public.cartola_times ct
            where exists (select 1 from public.cartola_escalacoes e where e.rodada_id = p_rodada and e.time_id = ct.id)
            order by ct.id loop
    v_ap := public.cartola_apurar_time(p_rodada, t.id, v_pontos);
    select coalesce(sum((v_var ->> e.jogador_id)::numeric), 0) into v_soma
      from public.cartola_escalacoes e
     where e.rodada_id = p_rodada and e.time_id = t.id and v_var ? e.jogador_id;
    insert into public.cartola_resultados (rodada_id, time_id, pontos, detalhes, patrimonio_antes, patrimonio_depois)
    values (p_rodada, t.id, (v_ap ->> 'pontos')::numeric, v_ap -> 'detalhes', t.patrimonio, t.patrimonio + v_soma)
    on conflict (rodada_id, time_id) do update
      set pontos = excluded.pontos, detalhes = excluded.detalhes,
          patrimonio_antes = excluded.patrimonio_antes, patrimonio_depois = excluded.patrimonio_depois;
    update public.cartola_times set patrimonio = t.patrimonio + v_soma where id = t.id;
  end loop;

  -- 3) preço novo de quem jogou
  insert into public.cartola_precos (temporada_id, jogador_id, rodada_numero, preco, variacao)
  select v_r.temporada_id, k.k, v_r.numero, (v_precos ->> k.k)::numeric + (v_var ->> k.k)::numeric, (v_var ->> k.k)::numeric
    from jsonb_object_keys(v_var) k(k)
  on conflict (temporada_id, jogador_id, rodada_numero) do update set preco = excluded.preco, variacao = excluded.variacao;

  -- 5) e 6) mito e status
  select c.valor into v_orc from public.cartola_config c where c.chave = 'orcamento_inicial';
  update public.cartola_rodadas
     set mito = public.cartola_calcular_mito(v_pontos, v_precos, v_orc), status = 'encerrada'
   where id = p_rodada;
end;
$$;

-- 10. Permissões: as cinco RPCs de leitura e salvar_escalacao são da API; o resto é interno
revoke execute on function public.cartola_rodada_atual(text) from public, anon, authenticated;
revoke execute on function public.cartola_temporada_atual() from public, anon, authenticated;
revoke execute on function public.cartola_painel() from public, anon;
grant execute on function public.cartola_painel() to authenticated;
revoke execute on function public.cartola_parciais(bigint) from public, anon;
grant execute on function public.cartola_parciais(bigint) to authenticated;
revoke execute on function public.cartola_rodada(bigint) from public, anon;
grant execute on function public.cartola_rodada(bigint) to authenticated;
revoke execute on function public.cartola_atleta(text) from public, anon;
grant execute on function public.cartola_atleta(text) to authenticated;
revoke execute on function public.cartola_rodadas_lista() from public, anon;
grant execute on function public.cartola_rodadas_lista() to authenticated;
revoke execute on function public.salvar_escalacao(text[], text, text, text) from public, anon;
grant execute on function public.salvar_escalacao(text[], text, text, text) to authenticated;
revoke execute on function public.cartola_encerrar_rodada(bigint) from public, anon, authenticated;

-- ===== (2) rodada atual com os dados reais =====
v_res := format('MIGRAÇÃO: rodada_atual=%s temporada_atual=%s abertas=%s erros=%s',
  (select jsonb_build_object('id', ra.id, 'num', ra.numero, 'st', ra.status, 'partida', ra.partida_id, 't', ra.temporada_id)
     from public.cartola_rodadas ra where ra.id = public.cartola_rodada_atual()),
  public.cartola_temporada_atual(),
  (select jsonb_agg(jsonb_build_object('id', ra.id, 'partida', ra.partida_id, 'data', pa.data) order by pa.data, ra.id)
     from public.cartola_rodadas ra join public.partidas pa on pa.id = ra.partida_id where ra.status = 'aberta'),
  (select count(*) from public.cartola_erros));

-- ===== (3) ensaio_cartola.sql com a fixture ligada (termina com raise 'ENSAIO OK', capturado aqui) =====
perform set_config('cartola.ensaio_fixture', 'on', true);
begin
  execute $e$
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
end $ensaio$
$e$;
exception when others then
  v_ensaio := sqlerrm;
end;

-- ===== (4) desfaz tudo (a fixture vai por último, para ser fácil de recortar) =====
if position(' || FIXTURE: ' in coalesce(v_ensaio, '')) > 0 then
  v_fix := split_part(v_ensaio, ' || FIXTURE: ', 2);
  v_ensaio := split_part(v_ensaio, ' || FIXTURE: ', 1);
end if;
raise exception '% || % || FIXTURE: %', coalesce(v_ensaio, 'ENSAIO NÃO TERMINOU'), v_res, coalesce(v_fix, '(sem fixture)');
end $mig$;
