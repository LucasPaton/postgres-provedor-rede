-- Benchmark: consulta de 1 hora de métricas de todos os enlaces,
-- antes e depois do índice BRIN em coletado_em.
-- Cada consulta roda duas vezes; vale a segunda (cache aquecido nos dois casos).

-- sem paralelismo, para os dois planos serem comparáveis
SET max_parallel_workers_per_gather = 0;

\set consulta 'SELECT enlace_id, sum(bytes_download) AS bytes FROM metricas_interface WHERE coletado_em >= ''2026-11-03 20:00'' AND coletado_em < ''2026-11-03 21:00'' GROUP BY enlace_id'

DROP INDEX IF EXISTS metricas_coletado_brin;
ANALYZE metricas_interface;

\echo '=== ANTES: sem índice em coletado_em ==='
EXPLAIN (ANALYZE, BUFFERS) :consulta;
EXPLAIN (ANALYZE, BUFFERS) :consulta;

CREATE INDEX metricas_coletado_brin ON metricas_interface
  USING brin (coletado_em) WITH (pages_per_range = 32);
ANALYZE metricas_interface;

\echo '=== DEPOIS: com BRIN (pages_per_range = 32) ==='
EXPLAIN (ANALYZE, BUFFERS) :consulta;
EXPLAIN (ANALYZE, BUFFERS) :consulta;

\echo '=== TAMANHO: BRIN x B-tree equivalente ==='
CREATE INDEX metricas_coletado_btree ON metricas_interface (coletado_em);
-- pg_partition_tree soma o índice/tabela de todas as partições
SELECT objeto, pg_size_pretty(sum(pg_relation_size(t.relid))) AS tamanho
FROM (VALUES ('brin (32 páginas/faixa)', 'metricas_coletado_brin'::regclass),
             ('btree',                   'metricas_coletado_btree'::regclass),
             ('tabela (heap)',           'metricas_interface'::regclass)) AS v(objeto, raiz)
CROSS JOIN LATERAL pg_partition_tree(v.raiz) AS t
GROUP BY objeto;
DROP INDEX metricas_coletado_btree;
