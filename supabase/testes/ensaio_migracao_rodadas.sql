-- Ensaio da migração 20261209_cartola_rodadas.sql + ensaio_cartola.sql, num bloco só. NADA FICA GRAVADO.
-- O que faz: dentro de um único DO, (1) executa a migração inteira (funções, trigger em partidas, permissões
-- e a preparação que abre a rodada do fut agendado de 12/12), (2) guarda os números da preparação, (3) roda
-- o ensaio_cartola.sql completo (Tasks 1, 2 e 3) e (4) termina com raise exception, o que desfaz TUDO.
-- Rodar ANTES de aplicar a migração (o trigger ainda não pode existir).
-- Saída esperada (como erro, de propósito):
--   ENSAIO OK: {...todas as assertivas "ok"...} || MIGRAÇÃO: rodadas=[{... "st": "aberta", "partida": 9 ...}]
--   precos2026=<n> robos2026=[5 robôs com 100] erros=0
-- Se aparecer "FALHOU: <nome>" no começo, aquela assertiva quebrou (e também nada foi gravado).
-- Gerado a partir dos arquivos da migração e do ensaio; se um deles mudar, gere de novo.
do $mig$
declare
  v_res text;
  v_ensaio text;
begin
-- ===== (1) migração 20261209_cartola_rodadas.sql =====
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
perform public.cartola_abrir_rodada(p.id) from public.partidas p where p.status = 'agendada' order by p.data, p.id;

-- ===== (2) números da preparação =====
v_res := format('MIGRAÇÃO: rodadas=%s precos2026=%s robos2026=%s erros=%s',
  (select jsonb_agg(jsonb_build_object('id', id, 'partida', partida_id, 'num', numero, 'st', status, 't', temporada_id)) from public.cartola_rodadas),
  (select count(*) from public.cartola_precos where temporada_id = '2026' and rodada_numero = 0),
  (select jsonb_agg(nome || ': ' || patrimonio) from public.cartola_times where temporada_id = '2026' and robo is not null),
  (select count(*) from public.cartola_erros));

-- ===== (3) ensaio_cartola.sql (termina com raise 'ENSAIO OK', capturado aqui) =====
begin
  execute $e$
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

  -- FIM DAS ASSERTIVAS (acrescente os blocos novos acima desta linha)
  execute 'reset role';
  raise exception 'ENSAIO OK: %', r;
end $ensaio$
$e$;
exception when others then
  v_ensaio := sqlerrm;
end;

-- ===== (4) desfaz tudo =====
raise exception '% || %', coalesce(v_ensaio, 'ENSAIO NÃO TERMINOU'), v_res;
end $mig$;
