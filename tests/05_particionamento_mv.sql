-- Particionamento por mês e view materializada com REFRESH CONCURRENTLY.
BEGIN;

INSERT INTO metricas_interface VALUES ((SELECT min(id) FROM enlaces), '2026-12-05 10:00', 1000, 100, 2, 0)
RETURNING tableoid::regclass AS particao \gset
SELECT teste.ok(:'particao' = 'metricas_interface_2026_12', 'amostra de dezembro cai na partição de dezembro');

INSERT INTO metricas_interface VALUES ((SELECT min(id) FROM enlaces), '2030-01-01 00:00', 0, 0, 1, 0)
RETURNING tableoid::regclass AS particao \gset
SELECT teste.ok(:'particao' = 'metricas_interface_default', 'amostra sem partição própria cai na DEFAULT');

DO $$
DECLARE
  v_plano text := '';
  v_linha text;
BEGIN
  FOR v_linha IN EXECUTE
    $q$EXPLAIN SELECT count(*) FROM metricas_interface
       WHERE coletado_em >= '2026-11-03' AND coletado_em < '2026-11-04'$q$
  LOOP
    v_plano := v_plano || v_linha || E'\n';
  END LOOP;
  PERFORM teste.ok(strpos(v_plano, 'metricas_interface_2026_11') > 0
                   AND strpos(v_plano, 'metricas_interface_2026_10') = 0
                   AND strpos(v_plano, 'metricas_interface_default') = 0,
                   'consulta de um dia lê só a partição do mês (partition pruning)');
END $$;

-- a amostra de 05/12 inserida acima ainda não está na view
SELECT teste.ok(NOT EXISTS (SELECT 1 FROM mv_trafego_diario WHERE dia = '2026-12-05'),
  'view materializada não muda sozinha');
REFRESH MATERIALIZED VIEW CONCURRENTLY mv_trafego_diario;
SELECT teste.ok((SELECT amostras FROM mv_trafego_diario WHERE dia = '2026-12-05') = 1,
  'REFRESH CONCURRENTLY incorpora a amostra nova');

SELECT teste.ok(
  (SELECT sum(bytes_download) FROM mv_trafego_diario WHERE dia = '2026-11-03')
  = (SELECT sum(bytes_download) FROM metricas_interface
      WHERE coletado_em >= '2026-11-03' AND coletado_em < '2026-11-04'),
  'agregado diário bate com a tabela bruta');
SELECT teste.ok((SELECT bool_and(amostras = 288) FROM mv_trafego_diario WHERE dia = '2026-11-03'),
  '288 amostras por enlace por dia (uma a cada 5 min)');

ROLLBACK;
