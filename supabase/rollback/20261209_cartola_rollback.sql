-- Rollback do Cartola do CCDM. NÃO EXECUTAR sem pedido do João: apaga todos os dados do Cartola.
-- O arquivo cresce a cada tarefa (funções das migrações seguintes entram no topo, antes das tabelas).

-- Migração cartola_leitura. Ela também trocou salvar_escalacao e cartola_encerrar_rodada (create or replace).
-- Para desfazer SÓ a leitura (mantendo o resto do Cartola): rode os drops abaixo e depois reaplique as versões
-- da migração cartola_rodadas, isto é, as seções 5 (cartola_encerrar_rodada) e 8 (salvar_escalacao) de
-- 20261209_cartola_rodadas.sql com as permissões da seção 9 (não a migração inteira: o create trigger falharia).
-- No rollback completo, as duas somem mais abaixo junto com o resto.
drop function if exists public.cartola_rodadas_lista();
drop function if exists public.cartola_atleta(text);
drop function if exists public.cartola_rodada(bigint);
drop function if exists public.cartola_parciais(bigint);
drop function if exists public.cartola_painel();
drop function if exists public.cartola_temporada_atual();
drop function if exists public.cartola_rodada_atual(text);

-- Migração cartola_rodadas (primeiro o trigger, para o fut voltar a rodar sem o Cartola)
drop trigger if exists cartola_acompanha_partida on public.partidas;
drop function if exists public.cartola_ao_mudar_partida();
drop function if exists public.salvar_escalacao(text[], text, text, text);
drop function if exists public.cartola_cancelar_rodada(bigint);
drop function if exists public.cartola_encerrar_rodada(bigint);
drop function if exists public.cartola_fechar_rodada(bigint);
drop function if exists public.cartola_abrir_rodada(bigint);
drop function if exists public.cartola_escalar_robos(bigint);
drop function if exists public.cartola_calcular_mito(jsonb, jsonb, numeric);

-- Migração cartola_apuracao (os ajustes de cartola_scouts/cartola_config somem com as tabelas abaixo)
drop function if exists public.cartola_gerar_precos_iniciais(text, text);
drop function if exists public.cartola_variacao(numeric, numeric);
drop function if exists public.cartola_apurar_time(bigint, bigint, jsonb);
drop function if exists public.cartola_pontos_partida(bigint);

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
