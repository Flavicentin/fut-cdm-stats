# Cartola do CCDM — design (beta fechado)

Data: 2026-12-09 · Autor do pedido: João Pedro Noleto (admin)

## Intenção

Um fantasy game no estilo do app **Cartola FC**, em que os atletas são os jogadores do
fut do CCDM. Cada fut é uma rodada: o cartoleiro escala amigos antes do fut, acompanha as
parciais enquanto os gols são lançados e, quando o fut é encerrado, ganha pontos e vê os
preços subirem ou caírem. Deve ser "bem bem legal": visual caprichado e com cara de app,
fiel às mecânicas do Cartola.

Nesta fase é um **beta fechado**: só o João (jpnoleto1@gmail.com) vê e joga. Abrir para
outras pessoas é um passo futuro e deve se resumir a acrescentar e-mails.

## Objetivos

- Loop completo do Cartola, ligado ao fluxo real dos futs: mercado aberto → escalação →
  mercado fechado → parciais ao vivo → pontuação → valorização → mercado reabre.
- Pontuação **só com o que já é registrado hoje** (decisão do João: "opção A"). Nada muda
  no trabalho do admin no dia do fut.
- Primeira rodada de verdade: o fut **agendado para 12/12/2026** (já tem 16 jogadores sorteados).
- Acesso restrito no banco (RLS) e não só escondido na interface.

## Não-objetivos (por enquanto)

- Scouts novos (desarme, defesa, gol contra, cartões). Ficam para uma "opção B" futura.
- Posições e formações, técnico, mata-mata, pontos corridos, planos pagos.
- Ligas múltiplas e convites entre usuários (só uma liga, a do beta).
- Link no site público. A página não aparece para quem não é beta.

## Anti-objetivos

- Quebrar ou atrasar o fluxo atual de partidas (sorteio, ao vivo, encerrar).
- Dados do Cartola vazando para anon/outros admins enquanto for beta.
- Usar marca, logo ou identidade visual da Globo/Cartola. As mecânicas são inspiradas, mas o visual
  segue a identidade do Fut CDM (o nome "Cartola do CCDM" é interno do grupo).

## Restrições encontradas no projeto

- Site estático em vanilla JS sem build (Vercel, root `site/`), supabase-js v2 via CDN (só no
  admin), ECharts disponível, tokens CSS em `site/css/style.css` (Bebas Neue + Inter, verde
  `#12a150`/`#3be27f`, tema claro/escuro).
- Admin autentica pelo Supabase Auth; `is_admin()` usa `profiles.papel`. A sessão fica no
  localStorage da mesma origem, então `cartola.html` reaproveita o login do admin.
- Partida: `agendada → aberta → encerrada | cancelada`. RPCs `iniciar_partida`,
  `encerrar_partida`, `cancelar_partida`. Times em `partida_jogadores` (time 1–4), lances em
  `partida_eventos` (só `gol`/`assist`), `resumo` jsonb e honrarias do fut (`mvp_s`, `totw`,
  `art_s`, `gar_s`, `top3g_s`, `top3a_s`) gravadas ao encerrar.
- **Um fut tem 4 times e só existe o total de gols de cada time no fut inteiro.** Não há resultado
  jogo a jogo nem gols sofridos, portanto **não dá para pontuar vitória/saldo**. O substituto é o
  "time que mais marcou no fut".
- Histórico por fut: 6 futs encerrados (17/10 a 05/12/2026, média de 19 jogadores). Histórico da
  temporada (mar–dez): `estatisticas_temporada` (partidas, gols, assist) e `honrarias_temporada`.
- Convenções: português em tudo, migrações `YYYYMMDD_descricao.sql`, RLS com revoke explícito
  de anon, funções `SECURITY DEFINER` com `set search_path = ''`, testes SQL em `supabase/testes/`
  com dados fantasmas e script de limpeza, rollback em `supabase/rollback/`.

## Abordagens consideradas

1. **Página própria `site/cartola.html` + regras no banco (escolhida).** Tabelas `cartola_*`,
   pontuação e valorização calculadas no Postgres ao encerrar o fut. É real e persistente, e abrir
   para a galera depois é só cadastrar e-mails.
2. Aba escondida no `admin.html`. Reaproveita a tela de login, mas mistura uma ferramenta de
   trabalho com um jogo, e abrir para quem não é admin obrigaria a mudar tudo de lugar.
3. Protótipo só no navegador (localStorage). É o mais rápido, mas não persiste, não se liga ao
   fut real e seria jogado fora.

O João deixou o "como" comigo ("faça algo bem legal"). A escolha da 1 é minha.

## Regras do jogo (decididas)

### Rodada = fut
- Cada `partida` vira uma rodada (`cartola_rodadas`, 1:1 com `partidas.id`, numeradas em sequência).
- **Mercado aberto** enquanto a partida está `agendada` (os times já foram sorteados). Só os
  jogadores sorteados para aquele fut aparecem no mercado, com status **Provável ✓** e o número do time.
- **Mercado fechado** quando a partida vira `aberta` (`iniciar_partida`). A escalação trava.
- **Parciais ao vivo** enquanto `aberta`: as pontuações sobem a cada lance em `partida_eventos`.
- **Encerrar** (`encerrar_partida`) gera a pontuação oficial, a valorização e o fechamento da rodada.
- **Cancelar** anula a rodada: a escalação é desfeita e o patrimônio volta ao que era.
- **Fut criado direto como `aberta`** ("Começar agora", sem passar por `agendada`): a rodada nasce já
  fechada, valendo a escalação herdada da rodada anterior (só pontua quem foi sorteado), e os robôs escalam na
  hora. Para isso também existe um trigger `after insert on partidas`, não só o de update. *(Decisão minha.)*
- **Prazo do mercado:** `partidas` não tem hora, só data. A tela não inventa um horário: mostra "Mercado
  fecha quando o fut começar · sáb 12/12" e a contagem regressiva vai só até o dia. *(Decisão minha.)*
- Se um jogador escalado for removido do sorteio depois da escalação, ele pontua 0 (e entra a reserva, veja abaixo).

### Temporadas
- **O Cartola zera a cada temporada** (o João mandou seguir com a recomendação). Rodadas, times, preços e
  resultados levam `temporada_id`. Na primeira rodada de uma temporada nova, o patrimônio volta a C$ 100 e os preços
  são recalculados com os números da temporada anterior. Dezembro de 2026 é a pré-temporada de teste do beta.

### Escalação
- **5 titulares + 1 reserva de luxo**, sem posições. Um deles é o **capitão (x1,5)**, inclusive em
  pontuação negativa, mesmo que hoje não exista ponto negativo.
- **Reserva de luxo:** se pontuar mais que o titular de menor pontuação, troca de lugar com ele
  (mecânica do Cartola 2025). Se um titular não jogou, a reserva entra no lugar dele, desde que o preço
  dela seja ≤ ao do titular.
- **Capitão × reserva** *(decisão minha, seguindo o Cartola)*: se o capitão não jogou, a braçadeira passa para
  a reserva que entra no lugar dele. A troca da reserva de luxo compara os pontos brutos (sem o x1,5) e nunca tira
  o capitão: compara com o titular de menor pontuação entre os que não são capitão e que jogaram (assim a regra
  do preço ≤ não é contornada: um titular ausente mais barato que a reserva continua zerado).
- O orçamento é o **patrimônio** (saldo + valor do elenco). Começa com **C$ 100** e a escalação não pode custar mais
  que o patrimônio.
- A escalação continua de uma rodada para a outra. Jogadores que não foram sorteados no novo fut aparecem
  como **Nulo ✗** e precisam ser trocados.
- O cartoleiro pode escalar a si mesmo (resenha garantida).

### Pontuação (opção A)

| Scout | Pontos |
|---|---|
| Gol | +8 |
| Assistência | +5 |
| MVP do fut (`mvp_s`) | +5 |
| Artilheiro do fut (`art_s`) | +3 |
| Garçom do fut (`gar_s`) | +3 |
| Seleção do fut (`totw`) | +2 |
| Jogador do time que mais marcou no fut (empate: todos os empatados) | +3 |

Os valores ficam numa tabela de configuração (`cartola_scouts`), para poder ajustar sem migração.
As parciais ao vivo mostram só gol, assistência e "time liderando"; as honrarias entram ao encerrar.

### Preços e valorização
- **Preço inicial** (antes da rodada 1): vem da média de pontos por fut na temporada 2026, estimada com
  `estatisticas_temporada` (gols/assist/partidas) mais as honrarias de fut da temporada, convertida para a
  faixa **C$ 3 a C$ 33** pelo percentil da média, com interpolação geométrica (`3 × 11^percentil`), para que a
  mediana do elenco fique perto de C$ 10 e as 6 escalações mais caras somem cerca de C$ 160. Quem tem menos de
  3 jogos (ou estreia) fica em C$ 5. A faixa fica em `cartola_config` (`preco_ini_min`, `preco_ini_max`).
- **Valorização após cada rodada** (só para quem jogou): segue a regra prática do Cartola de "mínimo para
  valorizar". `variação = k × (pontos − MPV)`, com `MPV = r × preço`, limitada a ±C$ 3 por rodada e com
  preço mínimo C$ 2. Calibrado com os 6 futs encerrados de 2026: **k = 0,1** e **r = 1,6**. Na simulação,
  a mediana do elenco ficou em C$ 9,96, as 6 mais caras somaram C$ 157,88, em média 51% valorizaram por fut
  (de 29% a 69%, porque há futs de placar baixo e futs de placar alto) e a variação típica ficou entre
  C$ 0,67 e C$ 1,03.
- Quem não jogou não varia. O card mostra preço, variação ▲▼ da última rodada, média, jogos e MPV.

### Liga do beta e rivais
- Como só o João joga no beta, a liga ganha **rivais robôs** (de 4 a 6 times fictícios com personalidade),
  que escalam sozinhos quando o mercado fecha, cada um com sua estratégia: "Só craques", "Garimpeiro"
  (mais baratos com maior média/preço), "Fiel ao Time 1", "No feeling" (aleatório dentro do orçamento),
  "Copia o mito" (escala o mito da rodada anterior). Isso dá vida ao ranking e serve de régua.
- Rankings: **rodada, mês, temporada e patrimônio**.
- Robôs são marcados como robôs e somem/ficam opcionais quando o beta abrir.

## Telas (`site/cartola.html`)

Mobile first, com cara de app (barra de abas inferior), mesmos tokens visuais do site, tema escuro como padrão.

1. **Início:** status do mercado (ABERTO, com contagem regressiva até a data/hora do fut / FECHADO / AO VIVO),
   patrimônio, pontos da última rodada, posição na liga, atalho "Escalar".
2. **Meu time:** campinho visto de cima com 5 camisas (foto do jogador, preço, "C" do capitão) e a reserva de luxo
   abaixo do campo; patrimônio, custo e saldo restante; botões para tornar capitão, vender e salvar.
3. **Mercado:** lista de cards dos sorteados com foto, nome, time sorteado, preço, ▲▼, média, último ponto, MPV e
   status. Filtros por time sorteado e ordenação (preço, média, mais escalados). Botão de comprar.
4. **Ao vivo:** parciais do meu time e dos rivais, atualizadas a cada ~10 s (polling) durante a partida `aberta`,
   com animação quando um jogador pontua.
5. **Rodada (pós-fut):** pontuação detalhada por scout, "**Mito da rodada**" (a melhor escalação possível dentro de
   C$ 100), destaques (mais escalados, maior valorização, quem mais pontuou) e um card compartilhável
   (reaproveitar `exportar.js` para gerar imagem).
6. **Liga:** tabela de classificação com as abas rodada, mês, temporada e patrimônio, e um gráfico (ECharts) da evolução de pontos.
7. **Atleta (modal):** histórico de pontos e preço por rodada (gráfico), scouts acumulados.

Sem sessão, ou com uma sessão que não é beta, a página mostra só "Acesso restrito" com um link para o login do admin.
Um link discreto para o Cartola aparece no cabeçalho do `admin.html` apenas quando `is_cartola_beta()` for verdadeiro.

## Dados (Supabase) — esboço

- `cartola_beta(email pk)` + `is_cartola_beta()` `SECURITY DEFINER` comparando com `auth.jwt()->>'email'`. Seed: jpnoleto1@gmail.com.
- `cartola_config` (orçamento inicial, k, r, limites) e `cartola_scouts` (scout → pontos).
- `cartola_precos(jogador_id, rodada_id, preco, variacao)`: histórico de preço; o preço atual é a última linha.
- `cartola_rodadas(id, partida_id unique, numero, status: aberta|fechada|encerrada|cancelada)`.
- `cartola_times(id, dono uuid null, nome, robo text null)`: o time do usuário ou de um robô.
- `cartola_escalacoes(time_id, rodada_id, jogador_id, papel: titular|reserva, capitao bool, preco_pago)`.
- `cartola_pontuacoes(rodada_id, jogador_id, scouts jsonb, pontos)` e `cartola_resultados(time_id, rodada_id, pontos, patrimonio)`.
- RLS: leitura e escrita só com `is_cartola_beta()` (robôs e pontuação são escritos por funções `SECURITY DEFINER`).
  A escrita da escalação passa por um RPC `salvar_escalacao` que valida o mercado aberto, os jogadores sorteados, o orçamento, 5+1 e um único capitão.
- Gatilhos: a mudança de status em `partidas` cria/fecha/encerra/cancela a rodada correspondente. **Não alterar as
  RPCs existentes**: usar um trigger `after update of status on partidas`, para o fluxo atual seguir intacto e,
  se o Cartola falhar, o fut não falhar (o trigger captura o erro e registra, sem abortar a transação do fut).
- Preparação: a migração calcula os preços iniciais e cria a rodada para o fut agendado de 12/12.

## Testes e segurança

- Testes SQL em `supabase/testes/` seguindo o padrão atual (partida fantasma, `DO` + `raise` para ensaiar, script de
  limpeza): escalação válida/inválida, fechamento de mercado, pontuação de um fut conhecido, reserva de luxo,
  capitão, cancelamento, valorização.
- Simulação dos 6 futs históricos para calibrar `k`/`r` e conferir se os números ficam "com cara de Cartola".
- Rollback em `supabase/rollback/`.
- Conferir que anon e um admin que não é beta não leem nada de `cartola_*` (rodar `get_advisors` de segurança depois de migrar).

## Deixado para o construtor

- Fórmula exata do preço inicial e os valores de `k`/`r` (dentro dos critérios acima).
- Nomes e estratégias finais dos robôs, e animações e microinterações.
- Divisão dos arquivos JS/CSS (`site/js/cartola.js`, `site/css/cartola.css`), mantendo o padrão IIFE + `'use strict'`.
- Intervalo de polling e detalhes do card compartilhável.
