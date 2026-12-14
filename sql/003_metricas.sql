-- 003: métricas de interface particionadas por mês + agregado diário.

-- Uma linha por enlace a cada coleta (5 min). Bytes são o delta do intervalo,
-- não o contador acumulado da interface.
CREATE TABLE metricas_interface (
  -- RESTRICT: apagar um enlace não pode levar o histórico junto sem querer
  enlace_id      bigint NOT NULL REFERENCES enlaces ON DELETE RESTRICT,
  coletado_em    timestamptz NOT NULL,
  bytes_download bigint NOT NULL CHECK (bytes_download >= 0),
  bytes_upload   bigint NOT NULL CHECK (bytes_upload >= 0),
  latencia_ms    numeric(7,2) NOT NULL CHECK (latencia_ms >= 0),
  perda_pct      numeric(5,2) NOT NULL CHECK (perda_pct BETWEEN 0 AND 100),
  -- a PK de tabela particionada precisa conter a chave de partição;
  -- de quebra impede o coletor de gravar a mesma amostra duas vezes
  PRIMARY KEY (enlace_id, coletado_em)
) PARTITION BY RANGE (coletado_em);

-- BRIN guarda só o mínimo/máximo de coletado_em por faixa de páginas.
-- Funciona porque a coleta é gravada em ordem cronológica (correlação ~1).
-- pages_per_range = 32: faixas menores que o padrão (128) = menos páginas
-- lidas à toa em consultas de 1 hora, ao custo de um índice um pouco maior.
CREATE INDEX metricas_coletado_brin ON metricas_interface
  USING brin (coletado_em) WITH (pages_per_range = 32);

CREATE FUNCTION criar_particao_mensal(p_mes date) RETURNS text
LANGUAGE plpgsql AS $$
DECLARE
  v_inicio date := date_trunc('month', p_mes);
  v_nome   text := format('metricas_interface_%s', to_char(v_inicio, 'YYYY_MM'));
BEGIN
  EXECUTE format(
    'CREATE TABLE IF NOT EXISTS %I PARTITION OF metricas_interface FOR VALUES FROM (%L) TO (%L)',
    v_nome, v_inicio, (v_inicio + interval '1 month')::date);
  RETURN v_nome;
END $$;

SELECT criar_particao_mensal(m::date)
FROM generate_series(date '2026-09-01', date '2027-01-01', interval '1 month') AS m;

-- Rede de segurança: coleta fora das partições existentes não é perdida.
CREATE TABLE metricas_interface_default PARTITION OF metricas_interface DEFAULT;

-- Agregado diário por enlace. Nasce vazio: o primeiro REFRESH precisa ser o
-- comum; a partir daí dá para usar REFRESH ... CONCURRENTLY.
CREATE MATERIALIZED VIEW mv_trafego_diario AS
SELECT enlace_id,
       (coletado_em AT TIME ZONE 'America/Sao_Paulo')::date AS dia,
       sum(bytes_download)                       AS bytes_download,
       sum(bytes_upload)                         AS bytes_upload,
       max(greatest(bytes_download, bytes_upload)) AS pico_bytes_amostra,
       round(avg(latencia_ms), 2)                AS latencia_media_ms,
       max(perda_pct)                            AS perda_max_pct,
       count(*)                                  AS amostras
FROM metricas_interface
GROUP BY 1, 2
WITH NO DATA;

-- REFRESH CONCURRENTLY exige um índice único sem predicado e sem expressão.
CREATE UNIQUE INDEX mv_trafego_diario_pk ON mv_trafego_diario (enlace_id, dia);
