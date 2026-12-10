-- Cartola do CCDM: ciclo da rodada ligado ao fut, escalação, robôs e mito.
-- Rodada = partida. Um trigger em partidas acompanha o fluxo do fut (agendada → aberta → encerrada | cancelada)
-- e abre/fecha/encerra/cancela a rodada. O trigger NUNCA derruba o fut: qualquer erro do Cartola é
-- registrado em cartola_erros e a partida segue normalmente.
-- Só salvar_escalacao é da API (authenticated, e ela mesma exige is_cartola_beta()); o resto é interno.

-- 1. Mito: a melhor escalação de 5 entre os que jogaram, com custo <= p_orcamento, maximizando
--    soma + 0,5 × maior (o maior é o capitão). Força bruta: C(20,5) = 15 504 combinações.
--    p_pontos = {jogador_id: pontos} (quem jogou); p_precos = {jogador_id: preço antes da rodada}.
--    Menos de 5 jogadores (ou nenhuma combinação dentro do orçamento) = null.
create or replace function public.cartola_calcular_mito(p_pontos jsonb, p_precos jsonb, p_orcamento numeric)
returns jsonb language sql stable security definer set search_path = ''
as $$
  with c as (
    select e.key as j, e.value::numeric as p, (p_precos ->> e.key)::numeric as c
      from jsonb_each_text(coalesce(p_pontos, '{}'::jsonb)) e
  ), melhor as (
    select array[a.j, b.j, d.j, f.j, g.j] as js,
           array[a.p, b.p, d.p, f.p, g.p] as ps,
           array[a.c, b.c, d.c, f.c, g.c] as cs,
           a.p + b.p + d.p + f.p + g.p + 0.5 * greatest(a.p, b.p, d.p, f.p, g.p) as pontos,
           a.c + b.c + d.c + f.c + g.c as custo
      from c a
      join c b on b.j > a.j
      join c d on d.j > b.j and a.c + b.c + d.c <= p_orcamento
      join c f on f.j > d.j and a.c + b.c + d.c + f.c <= p_orcamento
      join c g on g.j > f.j and a.c + b.c + d.c + f.c + g.c <= p_orcamento
     order by 4 desc, 5, 1
     limit 1
  )
  select jsonb_build_object(
           'jogadores', (select jsonb_agg(x.j order by x.p desc, x.c desc, x.j) from unnest(m.js, m.ps, m.cs) x(j, p, c)),
           'capitao', (select x.j from unnest(m.js, m.ps, m.cs) x(j, p, c) order by x.p desc, x.c desc, x.j limit 1),
           'pontos', m.pontos,
           'custo', m.custo)
    from melhor m;
$$;

-- 2. Robôs: cada um escala 5 titulares + 1 reserva entre os sorteados do fut, sem passar do patrimônio.
--    Guloso pela ordem de preferência da estratégia, só aceitando um jogador se ainda der para completar os 6
--    com os mais baratos que sobram. Reserva = o mais barato dos 6 (assim ela pode cobrir qualquer titular
--    ausente); capitão = o mais caro. Se não couberem 6 sorteados, o robô não mexe na escalação que já tem
--    (a herdada da rodada anterior, igual ao time do beta que não mexeu) e não grava nada novo.
--    Média (garimpeiro): pontos médios nas rodadas encerradas da temporada; sem rodada, a estimativa
--    (8 × gols + 5 × assist) / partidas da temporada; sem nada, 0.
create or replace function public.cartola_escalar_robos(p_rodada bigint)
returns void language plpgsql volatile security definer set search_path = ''
as $$
declare
  v_temp text;
  v_partida bigint;
  v_numero int;
  v_ids text[];       -- candidatos (sorteados) em ordem crescente de preço
  v_prc numeric[];
  v_tms int[];
  v_med numeric[];
  v_mito text[];
  t record;
  c record;
  v_esc text[];
  v_gasto numeric;
  v_resto numeric;
  v_falta int;
begin
  select r.temporada_id, r.partida_id, r.numero into v_temp, v_partida, v_numero
    from public.cartola_rodadas r where r.id = p_rodada;
  if not found then
    raise exception 'A rodada % não existe', p_rodada using errcode = '22023';
  end if;

  select array_agg(x.j order by x.p, x.j), array_agg(x.p order by x.p, x.j),
         array_agg(x.t order by x.p, x.j), array_agg(x.m order by x.p, x.j)
    into v_ids, v_prc, v_tms, v_med
    from (
      select pj.jogador_id as j, pj.time::int as t, public.cartola_preco_atual(v_temp, pj.jogador_id) as p,
             coalesce(
               (select avg(po.pontos) from public.cartola_pontuacoes po
                  join public.cartola_rodadas r on r.id = po.rodada_id
                 where r.temporada_id = v_temp and r.status = 'encerrada' and po.jogador_id = pj.jogador_id),
               (select (8 * et.gols + 5 * et.assist)::numeric / nullif(et.partidas, 0) from public.estatisticas_temporada et
                 where et.temporada_id = v_temp and et.jogador_id = pj.jogador_id),
               0) as m
        from public.partida_jogadores pj
       where pj.partida_id = v_partida
    ) x;
  if v_ids is null then
    return;  -- ninguém sorteado ainda (ex.: fut criado direto como aberta): os robôs ficam com a escalação herdada
  end if;

  -- mito da rodada encerrada mais recente da temporada (para o "Copia o Mito")
  select array(select jsonb_array_elements_text(r.mito -> 'jogadores')) into v_mito
    from public.cartola_rodadas r
   where r.temporada_id = v_temp and r.numero < v_numero and r.status = 'encerrada' and r.mito is not null
   order by r.numero desc
   limit 1;
  v_mito := coalesce(v_mito, '{}');

  for t in select ct.id, ct.robo, ct.patrimonio from public.cartola_times ct
            where ct.temporada_id = v_temp and ct.robo is not null order by ct.id loop
    v_esc := '{}';
    v_gasto := 0;
    for c in
      select u.j, u.p from unnest(v_ids, v_prc, v_tms, v_med) u(j, p, tm, m)
       order by case when t.robo = 'mito' and u.j = any(v_mito) then 0 else 1 end,
                case when t.robo = 'fiel' and u.tm = 1 then 0 else 1 end,
                case when t.robo = 'feeling' then random() else 0 end,
                case when t.robo in ('craques', 'fiel') then -u.p else 0 end,
                case when t.robo in ('garimpeiro', 'mito') then -(u.m / nullif(u.p, 0)) else 0 end,
                u.p, u.j
    loop
      exit when cardinality(v_esc) = 6;
      v_falta := 6 - cardinality(v_esc) - 1;
      select coalesce(sum(s.p), 0) into v_resto
        from (select u.p from unnest(v_ids, v_prc) u(j, p)
               where u.j <> all(v_esc) and u.j <> c.j order by u.p limit v_falta) s;
      if v_gasto + c.p + v_resto <= t.patrimonio then
        v_esc := v_esc || c.j;
        v_gasto := v_gasto + c.p;
      end if;
    end loop;

    if cardinality(v_esc) = 6 then
      delete from public.cartola_escalacoes e where e.rodada_id = p_rodada and e.time_id = t.id;
      insert into public.cartola_escalacoes (rodada_id, time_id, jogador_id, papel, capitao, preco_pago)
      select p_rodada, t.id, s.j, case when s.barato = 1 then 'reserva' else 'titular' end, s.caro = 1, s.p
        from (select u.j, u.p,
                     row_number() over (order by u.p, u.j desc) as barato,
                     row_number() over (order by u.p desc, u.j) as caro
                from unnest(v_ids, v_prc) u(j, p)
               where u.j = any(v_esc)) s;
    end if;
  end loop;
end;
$$;

-- 3. Abrir a rodada de uma partida (idempotente por partida_id). Próximo numero da temporada.
--    Primeira rodada da temporada: preços iniciais a partir da temporada anterior com estatísticas (ordem do id,
--    que é o ano), ou da própria temporada se não houver anterior. Garante os 5 robôs da temporada.
--    Herança: cada time recebe a escalação da rodada mais recente da temporada em que escalou (pula rodada
--    cancelada, que não tem escalação), com preco_pago = preço atual.
create or replace function public.cartola_abrir_rodada(p_partida bigint)
returns bigint language plpgsql volatile security definer set search_path = ''
as $$
declare
  v_rod bigint;
  v_temp text;
  v_num int;
  v_base text;
  v_orc numeric;
begin
  select r.id into v_rod from public.cartola_rodadas r where r.partida_id = p_partida;
  if found then
    return v_rod;
  end if;
  select p.temporada_id into v_temp from public.partidas p where p.id = p_partida;
  if v_temp is null then
    raise exception 'A partida % não existe', p_partida using errcode = '22023';
  end if;

  -- uma rodada por vez em cada temporada (numero sequencial)
  perform pg_advisory_xact_lock(hashtext('cartola_rodada:' || v_temp));
  select r.id into v_rod from public.cartola_rodadas r where r.partida_id = p_partida;
  if found then
    return v_rod;
  end if;

  select coalesce(max(r.numero), 0) + 1 into v_num from public.cartola_rodadas r where r.temporada_id = v_temp;
  if v_num = 1 then
    select max(et.temporada_id) into v_base
      from public.estatisticas_temporada et
     where et.temporada_id < v_temp and et.partidas > 0;
    perform public.cartola_gerar_precos_iniciais(v_temp, coalesce(v_base, v_temp));
  end if;

  select c.valor into v_orc from public.cartola_config c where c.chave = 'orcamento_inicial';
  insert into public.cartola_times (temporada_id, nome, robo, patrimonio)
  select v_temp, rb.nome, rb.robo, v_orc
    from (values ('craques', 'Só Craques FC'), ('garimpeiro', 'Garimpeiro EC'), ('fiel', 'Fiéis do Time 1'),
                 ('feeling', 'No Feeling SC'), ('mito', 'Copia o Mito')) rb(robo, nome)
   where not exists (select 1 from public.cartola_times t where t.temporada_id = v_temp and t.robo = rb.robo);

  insert into public.cartola_rodadas (temporada_id, partida_id, numero)
  values (v_temp, p_partida, v_num)
  returning id into v_rod;

  insert into public.cartola_escalacoes (rodada_id, time_id, jogador_id, papel, capitao, preco_pago)
  select v_rod, e.time_id, e.jogador_id, e.papel, e.capitao, public.cartola_preco_atual(v_temp, e.jogador_id)
    from public.cartola_escalacoes e
    join (select distinct on (e2.time_id) e2.time_id, e2.rodada_id
            from public.cartola_escalacoes e2
            join public.cartola_rodadas r2 on r2.id = e2.rodada_id
           where r2.temporada_id = v_temp and r2.id <> v_rod
           order by e2.time_id, r2.numero desc) u on u.time_id = e.time_id and u.rodada_id = e.rodada_id;

  return v_rod;
end;
$$;

-- 4. Fechar o mercado (o fut começou): os robôs escalam. Só age se a rodada estava aberta.
create or replace function public.cartola_fechar_rodada(p_rodada bigint)
returns void language plpgsql volatile security definer set search_path = ''
as $$
begin
  update public.cartola_rodadas set status = 'fechada' where id = p_rodada and status = 'aberta';
  if found then
    perform public.cartola_escalar_robos(p_rodada);
  end if;
end;
$$;

-- 5. Encerrar a rodada (o fut acabou). Pontuação oficial, resultados, valorização, patrimônio e mito.
--    Usa os preços de ANTES da rodada para a variação, o patrimônio e o custo do mito.
--    Patrimônio = antes + soma das variações dos 6 escalados que jogaram (quem não jogou não varia).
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

-- 6. Cancelar: a rodada é anulada e as escalações dela somem. O patrimônio não muda (nada foi aplicado).
create or replace function public.cartola_cancelar_rodada(p_rodada bigint)
returns void language plpgsql volatile security definer set search_path = ''
as $$
begin
  update public.cartola_rodadas set status = 'cancelada' where id = p_rodada and status in ('aberta', 'fechada');
  if found then
    delete from public.cartola_escalacoes where rodada_id = p_rodada;
  end if;
end;
$$;

-- 7. Trigger em partidas. Tudo dentro de begin/exception: se o Cartola falhar, só o trabalho do Cartola
--    volta (subtransação), o erro vai para cartola_erros e o fut segue.
create or replace function public.cartola_ao_mudar_partida()
returns trigger language plpgsql volatile security definer set search_path = ''
as $$
declare
  v_etapa text := 'inicio';
  v_rod bigint;
begin
  begin
    if tg_op = 'INSERT' then
      if new.status in ('agendada', 'aberta') then
        v_etapa := 'abrir';
        v_rod := public.cartola_abrir_rodada(new.id);
        if new.status = 'aberta' then
          v_etapa := 'fechar';
          perform public.cartola_fechar_rodada(v_rod);
        end if;
      end if;
    elsif new.status is distinct from old.status then
      select r.id into v_rod from public.cartola_rodadas r where r.partida_id = new.id;
      if new.status in ('aberta', 'encerrada') then
        if v_rod is null then
          v_etapa := 'abrir';
          v_rod := public.cartola_abrir_rodada(new.id);
        end if;
        v_etapa := 'fechar';
        perform public.cartola_fechar_rodada(v_rod);
        if new.status = 'encerrada' then
          v_etapa := 'encerrar';
          perform public.cartola_encerrar_rodada(v_rod);
        end if;
      elsif new.status = 'cancelada' and v_rod is not null then
        v_etapa := 'cancelar';
        perform public.cartola_cancelar_rodada(v_rod);
      end if;
    end if;
  exception when others then
    begin
      insert into public.cartola_erros (partida_id, etapa, mensagem) values (new.id, v_etapa, sqlerrm);
    exception when others then
      null;  -- nem o registro do erro pode derrubar o fut
    end;
  end;
  return null;
end;
$$;

create trigger cartola_acompanha_partida
  after insert or update of status on public.partidas
  for each row execute function public.cartola_ao_mudar_partida();

-- 8. Escalação do beta: 5 titulares + 1 reserva + capitão, na rodada aberta mais recente.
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
   where r.status = 'aberta'
   order by r.id desc
   limit 1
   for update;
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

-- 9. Permissões: só salvar_escalacao é da API
revoke execute on function public.cartola_calcular_mito(jsonb, jsonb, numeric) from public, anon, authenticated;
revoke execute on function public.cartola_escalar_robos(bigint) from public, anon, authenticated;
revoke execute on function public.cartola_abrir_rodada(bigint) from public, anon, authenticated;
revoke execute on function public.cartola_fechar_rodada(bigint) from public, anon, authenticated;
revoke execute on function public.cartola_encerrar_rodada(bigint) from public, anon, authenticated;
revoke execute on function public.cartola_cancelar_rodada(bigint) from public, anon, authenticated;
revoke execute on function public.cartola_ao_mudar_partida() from public, anon, authenticated;
revoke execute on function public.salvar_escalacao(text[], text, text, text) from public, anon;
grant execute on function public.salvar_escalacao(text[], text, text, text) to authenticated;

-- 10. Preparação: abre a rodada do fut agendado (12/12). Na 1ª rodada de 2026 isso gera os preços iniciais
--     (base = 2026, a primeira temporada) e cria os 5 robôs.
select public.cartola_abrir_rodada(p.id) from public.partidas p where p.status = 'agendada' order by p.data, p.id;
