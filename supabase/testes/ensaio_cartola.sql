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

  if public.cartola_preco_atual('2026', 'fantasma-x') <> 5 then raise exception 'FALHOU: preco_estreante'; end if;
  r := r || '{"preco_estreante":"ok"}';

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

  -- FIM DAS ASSERTIVAS (acrescente os blocos novos acima desta linha)
  execute 'reset role';
  raise exception 'ENSAIO OK: %', r;
end $ensaio$;
