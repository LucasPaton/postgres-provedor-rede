-- Cobrança por percentil 95 na primeira quinzena de novembro.
-- A Cliente 0007 teve uma rajada de 1 h no limite do plano: o pico é alto,
-- mas o p95 ignora os 5% de amostras mais altas.
SELECT posicao, cliente, plano, p95_mbps, pico_mbps, uso_p95_pct
FROM consumo_p95('2026-11-01', '2026-11-15')
WHERE posicao <= 5 OR cliente = 'Cliente 0007'
ORDER BY posicao;
