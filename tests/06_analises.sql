-- Window functions: percentil 95, ranking de enlaces, média móvel e z-score.
BEGIN;

-- Anomalia de latência injetada pelo seed na cpe-0042, 03/11 às 20:00
SELECT e.id AS enlace42 FROM enlaces e JOIN equipamentos d ON d.id = e.destino_id
WHERE d.hostname = 'cpe-0042' \gset
CREATE TEMP TABLE lat AS
SELECT * FROM latencia_com_anomalias(:enlace42, '2026-11-03 18:00', '2026-11-03 23:00');

SELECT teste.ok((SELECT count(*) FROM lat) = 60, '5 horas = 60 amostras de 5 min');
SELECT teste.ok((SELECT min(coletado_em) FROM lat WHERE anomalia) = '2026-11-03 20:00',
  'primeira anomalia detectada exatamente às 20:00');
SELECT teste.ok(NOT EXISTS (SELECT 1 FROM lat WHERE anomalia AND coletado_em >= '2026-11-03 20:30'),
  'nenhum falso positivo depois que a latência normaliza');
SELECT teste.ok((SELECT media_movel_ms < 10 FROM lat WHERE coletado_em = '2026-11-03 20:00'),
  'média móvel no início do pico ainda reflete o normal (janela exclui a amostra atual)');

-- Percentil 95
CREATE TEMP TABLE p95 AS SELECT * FROM consumo_p95('2026-11-01', '2026-11-15');

SELECT teste.ok((SELECT count(*) FROM p95) = (SELECT count(*) FROM contratos WHERE status <> 'encerrado'),
  'um resultado por contrato com tráfego no período');
SELECT teste.ok(
  (SELECT pico_mbps >= 0.97 * plano_mbps AND p95_mbps < 0.9 * pico_mbps FROM p95 WHERE cliente = 'Cliente 0007'),
  'rajada de 1 h aparece no pico mas não no percentil 95');
SELECT teste.ok((SELECT p95_mbps FROM p95 WHERE posicao = 1 LIMIT 1) = (SELECT max(p95_mbps) FROM p95),
  'rank() coloca o maior p95 em primeiro');

-- conferência independente do percentil (download) com row_number()
WITH a AS (
  SELECT m.bytes_download * 8 / 300.0 / 1e6 AS mbps,
         row_number() OVER (ORDER BY m.bytes_download) AS rn,
         count(*) OVER () AS n
  FROM metricas_interface m
  JOIN enlaces e ON e.id = m.enlace_id
  JOIN equipamentos d ON d.id = e.destino_id
  WHERE d.hostname = 'cpe-0001' AND m.coletado_em >= '2026-11-01' AND m.coletado_em < '2026-11-15'
)
SELECT round(mbps, 1) AS p95_manual FROM a WHERE rn = ceil(0.95 * n) \gset
SELECT teste.ok((SELECT p95_mbps FROM p95 WHERE cliente = 'Cliente 0001') = :p95_manual,
  format('percentile_disc(0.95) confere com o cálculo manual (%s Mbps)', :p95_manual));

-- Top N enlaces por dia
CREATE TEMP TABLE top AS SELECT * FROM top_enlaces('2026-11-01', '2026-11-07', 3);
SELECT teste.ok((SELECT count(DISTINCT dia) FROM top) = 7 AND (SELECT max(posicao) FROM top) <= 3,
  'top 3 para cada um dos 7 dias');
SELECT teste.ok((
  SELECT bool_and(t.utilizacao_pct = m.maximo)
  FROM top t
  JOIN (SELECT d.dia, round(max(100 * d.pico_bytes_amostra * 8 / 300.0 / 1e6 / e.capacidade_mbps), 1) AS maximo
          FROM mv_trafego_diario d JOIN enlaces e ON e.id = d.enlace_id
         GROUP BY d.dia) m ON m.dia = t.dia
  WHERE t.posicao = 1),
  'posição 1 de cada dia é o enlace de maior utilização');

ROLLBACK;
