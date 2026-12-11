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
