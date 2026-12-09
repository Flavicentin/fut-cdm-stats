-- Cartola do CCDM: base do banco (beta fechado, configuração, scouts, tabelas e RLS).
-- Leitura só para quem está em cartola_beta; nenhuma escrita direta pela API (tudo via funções).

-- 1. Beta fechado
create table public.cartola_beta (
  email text primary key check (email = lower(btrim(email)) and email like '%@%')
);
comment on table public.cartola_beta is 'E-mails que podem ver o Cartola do CCDM (beta fechado).';
insert into public.cartola_beta (email) values ('jpnoleto1@gmail.com');

create or replace function public.is_cartola_beta()
returns boolean language sql stable security definer set search_path = ''
as $$
  select exists (select 1 from public.cartola_beta b where b.email = lower((select auth.jwt() ->> 'email')));
$$;

-- 2. Configuração e scouts
create table public.cartola_config (
  chave text primary key,
  valor numeric not null
);
insert into public.cartola_config (chave, valor) values
  ('orcamento_inicial', 100), ('preco_estreante', 5), ('preco_min', 2),
  ('variacao_max', 3), ('k', 0.1), ('r', 1.0);

create table public.cartola_scouts (
  scout  text primary key,
  nome   text not null,
  pontos numeric not null
);
insert into public.cartola_scouts (scout, nome, pontos) values
  ('gol', 'Gol', 8), ('assist', 'Assistência', 5), ('mvp_s', 'MVP', 5), ('art_s', 'Artilheiro', 3),
  ('gar_s', 'Garçom', 3), ('totw', 'Seleção da rodada', 2), ('time_top', 'Time com mais gols', 3);

-- 3. Rodadas, times e preços
create table public.cartola_rodadas (
  id           bigint generated always as identity primary key,
  temporada_id text not null references public.temporadas (id),
  partida_id   bigint not null unique references public.partidas (id) on delete cascade,
  numero       int not null,
  status       text not null default 'aberta' check (status in ('aberta', 'fechada', 'encerrada', 'cancelada')),
  mito         jsonb,
  criado_em    timestamptz not null default now(),
  unique (temporada_id, numero)
);

create table public.cartola_times (
  id           bigint generated always as identity primary key,
  temporada_id text not null references public.temporadas (id),
  dono         uuid references auth.users (id),
  nome         text not null,
  robo         text,
  patrimonio   numeric not null,
  unique (temporada_id, dono),
  check (dono is not null or robo is not null)
);

create table public.cartola_precos (
  temporada_id  text not null,
  jogador_id    text not null references public.jogadores (id),
  rodada_numero int not null,
  preco         numeric not null,
  variacao      numeric not null default 0,
  primary key (temporada_id, jogador_id, rodada_numero)
);
comment on column public.cartola_precos.rodada_numero is '0 = preço inicial da temporada.';

create table public.cartola_escalacoes (
  rodada_id   bigint not null references public.cartola_rodadas (id) on delete cascade,
  time_id     bigint not null references public.cartola_times (id) on delete cascade,
  jogador_id  text not null references public.jogadores (id),
  papel       text not null check (papel in ('titular', 'reserva')),
  capitao     boolean not null default false,
  preco_pago  numeric not null,
  primary key (rodada_id, time_id, jogador_id)
);

-- 4. Apuração
create table public.cartola_pontuacoes (
  rodada_id  bigint not null references public.cartola_rodadas (id) on delete cascade,
  jogador_id text not null,
  scouts     jsonb not null default '{}',
  pontos     numeric not null default 0,
  primary key (rodada_id, jogador_id)
);

create table public.cartola_resultados (
  rodada_id         bigint not null references public.cartola_rodadas (id) on delete cascade,
  time_id           bigint not null references public.cartola_times (id) on delete cascade,
  pontos            numeric not null default 0,
  detalhes          jsonb,
  patrimonio_antes  numeric,
  patrimonio_depois numeric,
  primary key (rodada_id, time_id)
);

create table public.cartola_erros (
  id         bigint generated always as identity primary key,
  partida_id bigint,
  etapa      text,
  mensagem   text,
  criado_em  timestamptz not null default now()
);

-- 5. Preço atual: último preço da temporada, ou o do estreante
create or replace function public.cartola_preco_atual(p_temporada text, p_jogador text)
returns numeric language sql stable security definer set search_path = ''
as $$
  select coalesce(
    (select p.preco from public.cartola_precos p
      where p.temporada_id = p_temporada and p.jogador_id = p_jogador
      order by p.rodada_numero desc limit 1),
    (select c.valor from public.cartola_config c where c.chave = 'preco_estreante'));
$$;

-- 6. RLS: leitura só para o beta; sem escrita pela API
do $rls$
declare
  t text;
begin
  foreach t in array array['cartola_config', 'cartola_scouts', 'cartola_rodadas', 'cartola_times', 'cartola_precos',
                           'cartola_escalacoes', 'cartola_pontuacoes', 'cartola_resultados', 'cartola_erros'] loop
    execute format('alter table public.%I enable row level security', t);
    execute format('create policy "beta le" on public.%I for select to authenticated using ((select public.is_cartola_beta()))', t);
    execute format('revoke all on public.%I from anon', t);
    execute format('revoke insert, update, delete, truncate, references, trigger on public.%I from authenticated', t);
  end loop;
end $rls$;

-- cartola_beta: sem policy e sem acesso direto (só is_cartola_beta() a lê)
alter table public.cartola_beta enable row level security;
revoke all on public.cartola_beta from anon, authenticated;

revoke execute on function public.is_cartola_beta() from public, anon;
grant execute on function public.is_cartola_beta() to authenticated;
revoke execute on function public.cartola_preco_atual(text, text) from public, anon;
grant execute on function public.cartola_preco_atual(text, text) to authenticated;
