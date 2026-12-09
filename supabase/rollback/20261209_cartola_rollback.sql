-- Rollback do Cartola do CCDM. NÃO EXECUTAR sem pedido do João: apaga todos os dados do Cartola.
-- O arquivo cresce a cada tarefa (funções das migrações seguintes entram no topo, antes das tabelas).

-- Migração cartola_base
drop function if exists public.cartola_preco_atual(text, text);
drop table if exists public.cartola_erros;
drop table if exists public.cartola_resultados;
drop table if exists public.cartola_pontuacoes;
drop table if exists public.cartola_escalacoes;
drop table if exists public.cartola_precos;
drop table if exists public.cartola_times;
drop table if exists public.cartola_rodadas;
drop table if exists public.cartola_scouts;
drop table if exists public.cartola_config;
drop function if exists public.is_cartola_beta();
drop table if exists public.cartola_beta;
