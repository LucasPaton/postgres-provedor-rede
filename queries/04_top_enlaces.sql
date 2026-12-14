-- Os 3 enlaces mais carregados por dia (pico de 5 min / capacidade),
-- a partir da view materializada mv_trafego_diario.
SELECT dia, posicao, enlace, capacidade_mbps, pico_mbps, utilizacao_pct, variacao_pp
FROM top_enlaces('2026-11-01', '2026-11-03', 3);
