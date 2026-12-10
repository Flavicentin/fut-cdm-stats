-- Cartola do CCDM: apuração (pontos por fut, capitão, reserva de luxo, valorização e preços iniciais).
-- Todas as funções daqui são internas: só outras funções security definer (trigger e RPCs das próximas
-- tarefas) as chamam. Nenhum usuário da API (anon/authenticated) pode executá-las.

-- 1. Scouts com as mesmas chaves usadas na pontuação (plano: mvp, art, gar vêm de mvp_s, art_s, gar_s)
update public.cartola_scouts set scout = 'mvp' where scout = 'mvp_s';
update public.cartola_scouts set scout = 'art' where scout = 'art_s';
update public.cartola_scouts set scout = 'gar' where scout = 'gar_s';

-- 2. Calibração com os 6 futs encerrados de 2026 (ver spec, "Preços e valorização"):
--    faixa de preço inicial C$ 3 a C$ 33 (interpolação geométrica pelo percentil), k = 0,1 e r = 1,6.
update public.cartola_config set valor = 0.1 where chave = 'k';
update public.cartola_config set valor = 1.6 where chave = 'r';
insert into public.cartola_config (chave, valor) values ('preco_ini_min', 3), ('preco_ini_max', 33)
on conflict (chave) do update set valor = excluded.valor;

-- 3. Pontos de cada jogador de uma partida (ao vivo ou encerrada).
--    gol/assist vêm dos lances; time_top é do time com mais gols no momento (ninguém ganha se ninguém marcou);
--    mvp/art/gar/totw vêm de resumo.premios (só existe depois de encerrar). scouts só tem chaves > 0.
create or replace function public.cartola_pontos_partida(p_partida bigint)
returns table (jogador_id text, scouts jsonb, pontos numeric)
language sql stable security definer set search_path = ''
as $$
  with tot as (
    select pj.jogador_id, pj.time,
           count(e.id) filter (where e.tipo = 'gol')::int as gol,
           count(e.id) filter (where e.tipo = 'assist')::int as assist
      from public.partida_jogadores pj
      left join public.partida_eventos e on e.partida_id = pj.partida_id and e.jogador_id = pj.jogador_id
     where pj.partida_id = p_partida
     group by pj.jogador_id, pj.time
  ), por_time as (
    select t.time, sum(t.gol) as gols from tot t group by t.time
  ), topo as (
    select max(pt.gols) as gols from por_time pt
  ), premios as (
    select x ->> 'id' as jogador_id,
           case k.key when 'mvp_s' then 'mvp' when 'art_s' then 'art' when 'gar_s' then 'gar' else k.key end as scout,
           count(*)::int as n
      from public.partidas p
     cross join lateral jsonb_each(coalesce(p.resumo -> 'premios', '{}'::jsonb)) k
     cross join lateral jsonb_array_elements(case when jsonb_typeof(k.value) = 'array' then k.value else '[]'::jsonb end) x
     where p.id = p_partida and k.key in ('mvp_s', 'art_s', 'gar_s', 'totw')
     group by 1, 2
  ), contagens as (
    select t.jogador_id, c.scout, c.n
      from tot t
      join por_time pt on pt.time = t.time
     cross join topo
     cross join lateral (values ('gol', t.gol), ('assist', t.assist),
                                ('time_top', case when topo.gols > 0 and pt.gols = topo.gols then 1 else 0 end)) c(scout, n)
    union all
    select pr.jogador_id, pr.scout, pr.n from premios pr where exists (select 1 from tot t where t.jogador_id = pr.jogador_id)
  )
  select t.jogador_id,
         coalesce(jsonb_object_agg(c.scout, c.n) filter (where c.n > 0), '{}'::jsonb),
         coalesce(sum(c.n * s.pontos) filter (where c.n > 0), 0)
    from tot t
    left join contagens c on c.jogador_id = t.jogador_id
    left join public.cartola_scouts s on s.scout = c.scout
   group by t.jogador_id;
$$;

-- 4. Pontuação de um time numa rodada. p_pontos = {jogador_id: pontos}; quem não está no mapa não jogou.
--    1) A reserva (se jogou) entra no lugar de um titular ausente com preco_pago >= o dela: o de maior preço
--       (empate: o capitão primeiro). 2) Se entrou no lugar do capitão, herda a braçadeira; capitão ausente sem
--       substituto = ninguém tem x1,5. 3) Se não entrou assim, vira reserva de luxo: entra no lugar do titular
--       não capitão de menor pontuação entre os que jogaram, se tiver mais pontos brutos que ele.
--    4) Total = soma dos efetivos, com o capitão efetivo x1,5.
create or replace function public.cartola_apurar_time(p_rodada bigint, p_time bigint, p_pontos jsonb)
returns jsonb language plpgsql stable security definer set search_path = ''
as $$
declare
  v_pontos jsonb := coalesce(p_pontos, '{}'::jsonb);
  v_res text;               -- reserva escalada
  v_res_preco numeric;
  v_cap text;               -- capitão escalado
  v_sub text;               -- titular que sai para a reserva entrar
  v_cap_efetivo text;       -- quem recebe o x1,5
  v_det jsonb;
  v_total numeric;
begin
  select e.jogador_id, e.preco_pago into v_res, v_res_preco
    from public.cartola_escalacoes e
   where e.rodada_id = p_rodada and e.time_id = p_time and e.papel = 'reserva'
   limit 1;
  select e.jogador_id into v_cap
    from public.cartola_escalacoes e
   where e.rodada_id = p_rodada and e.time_id = p_time and e.papel = 'titular' and e.capitao
   limit 1;

  if v_res is not null and v_pontos ? v_res then
    -- 1) titular ausente que a reserva pode cobrir (preço dela <= o dele)
    select e.jogador_id into v_sub
      from public.cartola_escalacoes e
     where e.rodada_id = p_rodada and e.time_id = p_time and e.papel = 'titular'
       and not (v_pontos ? e.jogador_id) and e.preco_pago >= v_res_preco
     order by e.preco_pago desc, e.capitao desc, e.jogador_id
     limit 1;
    -- 3) reserva de luxo: supera o titular não capitão de menor pontuação (entre os que jogaram)
    if v_sub is null then
      select e.jogador_id into v_sub
        from public.cartola_escalacoes e
       where e.rodada_id = p_rodada and e.time_id = p_time and e.papel = 'titular' and not e.capitao
         and v_pontos ? e.jogador_id
         and (v_pontos ->> e.jogador_id)::numeric < (v_pontos ->> v_res)::numeric
       order by (v_pontos ->> e.jogador_id)::numeric, e.preco_pago, e.jogador_id
       limit 1;
    end if;
  end if;

  -- 2) braçadeira
  v_cap_efetivo := case when v_cap is not null and v_pontos ? v_cap then v_cap
                        when v_sub is not null and v_sub = v_cap then v_res end;

  with d as (
    select e.jogador_id, e.papel,
           coalesce((v_pontos ->> e.jogador_id)::numeric, 0) as pontos,
           e.capitao or coalesce(e.jogador_id = v_cap_efetivo, false) as capitao,
           case when e.papel = 'titular' then v_pontos ? e.jogador_id and e.jogador_id is distinct from v_sub
                else v_sub is not null end as efetivo,
           e.papel = 'reserva' and v_sub is not null as entrou
      from public.cartola_escalacoes e
     where e.rodada_id = p_rodada and e.time_id = p_time
  )
  select coalesce(round(sum(case when d.efetivo then d.pontos * (case when d.jogador_id = v_cap_efetivo then 1.5 else 1 end) else 0 end), 2), 0),
         coalesce(jsonb_agg(jsonb_build_object('jogador_id', d.jogador_id, 'pontos', d.pontos, 'capitao', d.capitao,
                                               'efetivo', d.efetivo, 'entrou', d.entrou)
                            order by d.papel = 'reserva', d.capitao desc, d.jogador_id), '[]'::jsonb)
    into v_total, v_det
    from d;

  return jsonb_build_object('pontos', v_total, 'detalhes', v_det);
end;
$$;

-- 5. Valorização de quem jogou: k × (pontos − r × preço), limitada a ±variacao_max e sem deixar o preço
--    abaixo de preco_min. Duas casas.
create or replace function public.cartola_variacao(p_preco numeric, p_pontos numeric)
returns numeric language sql stable security definer set search_path = ''
as $$
  select greatest(least(round(c.k * (p_pontos - c.r * p_preco), 2), c.vmax), -c.vmax, c.pmin - p_preco)
    from (select max(valor) filter (where chave = 'k') as k,
                 max(valor) filter (where chave = 'r') as r,
                 max(valor) filter (where chave = 'variacao_max') as vmax,
                 max(valor) filter (where chave = 'preco_min') as pmin
            from public.cartola_config) c;
$$;

-- 6. Preços iniciais (rodada_numero = 0) da temporada p_temporada a partir dos números da temporada p_base.
--    Média estimada por fut = (8×gols + 5×assist + 5×mvp_s + 3×art_s + 3×gar_s + 2×totw) / partidas.
--    Menos de 3 partidas = preco_estreante. Os demais: percentil da média, interpolado geometricamente entre
--    preco_ini_min e preco_ini_max (a mediana fica perto de C$ 10). Idempotente: não mexe em preço já gravado.
create or replace function public.cartola_gerar_precos_iniciais(p_temporada text, p_base text)
returns int language plpgsql volatile security definer set search_path = ''
as $$
declare
  n int;
begin
  with cfg as (
    select max(valor) filter (where chave = 'preco_estreante') as estreante,
           max(valor) filter (where chave = 'preco_ini_min') as pmin,
           max(valor) filter (where chave = 'preco_ini_max') as pmax
      from public.cartola_config
  ), base as (
    select et.jogador_id, et.partidas,
           (8 * et.gols + 5 * et.assist + 5 * coalesce(h.mvp, 0) + 3 * coalesce(h.art, 0)
            + 3 * coalesce(h.gar, 0) + 2 * coalesce(h.totw, 0))::numeric / nullif(et.partidas, 0) as media
      from public.estatisticas_temporada et
      left join lateral (
        select sum(ht.quantidade) filter (where ht.tipo_id = 'mvp_s') as mvp,
               sum(ht.quantidade) filter (where ht.tipo_id = 'art_s') as art,
               sum(ht.quantidade) filter (where ht.tipo_id = 'gar_s') as gar,
               sum(ht.quantidade) filter (where ht.tipo_id = 'totw') as totw
          from public.honrarias_temporada ht
         where ht.temporada_id = et.temporada_id and ht.jogador_id = et.jogador_id
      ) h on true
     where et.temporada_id = p_base
  ), rk as (
    select b.jogador_id, percent_rank() over (order by b.media) as pr from base b where b.partidas >= 3
  )
  insert into public.cartola_precos (temporada_id, jogador_id, rodada_numero, preco, variacao)
  select p_temporada, b.jogador_id, 0,
         case when b.partidas < 3 then cfg.estreante
              else round(cfg.pmin * power(cfg.pmax / cfg.pmin, rk.pr::numeric), 2) end,
         0
    from base b
   cross join cfg
    left join rk on rk.jogador_id = b.jogador_id
  on conflict (temporada_id, jogador_id, rodada_numero) do nothing;
  get diagnostics n = row_count;
  return n;
end;
$$;

-- 7. Funções internas: ninguém da API executa (nem a cartola_preco_atual da migração base)
revoke execute on function public.cartola_preco_atual(text, text) from public, anon, authenticated;
revoke execute on function public.cartola_pontos_partida(bigint) from public, anon, authenticated;
revoke execute on function public.cartola_apurar_time(bigint, bigint, jsonb) from public, anon, authenticated;
revoke execute on function public.cartola_variacao(numeric, numeric) from public, anon, authenticated;
revoke execute on function public.cartola_gerar_precos_iniciais(text, text) from public, anon, authenticated;
