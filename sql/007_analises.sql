-- 007: consultas analíticas (percentil 95, ranking, média móvel e z-score).
-- Ficam como funções para serem testadas e reaproveitadas por um painel.

-- Cobrança por percentil 95: para cada cliente, ordena as amostras de 5 min
-- do período, descarta os 5% mais altos e cobra pelo maior valor restante.
-- Calculado separado para download e upload; vale o maior dos dois.
CREATE FUNCTION consumo_p95(p_inicio timestamptz, p_fim timestamptz)
RETURNS TABLE (
  cliente_id   bigint,
  cliente      text,
  plano        text,
  plano_mbps   int,
  p95_mbps     numeric,
  pico_mbps    numeric,
  uso_p95_pct  numeric,
  posicao      bigint
)
LANGUAGE sql STABLE AS $$
  WITH amostras AS (
    -- bytes do intervalo de 5 min (300 s) -> Mbps
    SELECT ct.cliente_id, ct.plano_id,
           m.bytes_download * 8 / 300.0 / 1e6 AS down_mbps,
           m.bytes_upload   * 8 / 300.0 / 1e6 AS up_mbps
    FROM metricas_interface m
    JOIN enlaces e    ON e.id = m.enlace_id
    -- a amostra pertence a quem tinha a CPE contratada naquele instante
    JOIN contratos ct ON ct.cpe_id = e.destino_id AND ct.vigencia @> m.coletado_em
    WHERE m.coletado_em >= p_inicio AND m.coletado_em < p_fim
  ),
  por_cliente AS (
    SELECT a.cliente_id, a.plano_id,
           greatest(percentile_disc(0.95) WITHIN GROUP (ORDER BY a.down_mbps),
                    percentile_disc(0.95) WITHIN GROUP (ORDER BY a.up_mbps)) AS p95,
           max(greatest(a.down_mbps, a.up_mbps)) AS pico
    FROM amostras a
    GROUP BY a.cliente_id, a.plano_id
  )
  SELECT pc.cliente_id, c.nome, p.nome, p.download_mbps::int,
         round(pc.p95, 1), round(pc.pico, 1),
         round(100 * pc.p95 / p.download_mbps, 1),
         rank() OVER (ORDER BY pc.p95 DESC)
  FROM por_cliente pc
  JOIN clientes c ON c.id = pc.cliente_id
  JOIN planos p   ON p.id = pc.plano_id
  ORDER BY pc.p95 DESC
$$;

-- Top N enlaces mais carregados por dia (pico de 5 min / capacidade),
-- com a variação em pontos percentuais em relação ao dia anterior.
CREATE FUNCTION top_enlaces(p_inicio date, p_fim date, p_n int DEFAULT 5)
RETURNS TABLE (
  dia             date,
  posicao         bigint,
  enlace          text,
  capacidade_mbps int,
  pico_mbps       numeric,
  utilizacao_pct  numeric,
  variacao_pp     numeric
)
LANGUAGE sql STABLE AS $$
  WITH uso AS (
    SELECT d.enlace_id, d.dia, e.capacidade_mbps,
           o.hostname || ' > ' || x.hostname AS enlace,
           d.pico_bytes_amostra * 8 / 300.0 / 1e6 AS pico_mbps,
           100 * d.pico_bytes_amostra * 8 / 300.0 / 1e6 / e.capacidade_mbps AS util
    FROM mv_trafego_diario d
    JOIN enlaces e      ON e.id = d.enlace_id
    JOIN equipamentos o ON o.id = e.origem_id
    JOIN equipamentos x ON x.id = e.destino_id
  ),
  ranqueado AS (
    SELECT u.*,
           dense_rank() OVER (PARTITION BY u.dia ORDER BY u.util DESC) AS posicao,
           -- lag antes do filtro de datas: o primeiro dia do período ainda
           -- enxerga o dia anterior
           u.util - lag(u.util) OVER (PARTITION BY u.enlace_id ORDER BY u.dia) AS variacao
    FROM uso u
  )
  SELECT r.dia, r.posicao, r.enlace, r.capacidade_mbps::int,
         round(r.pico_mbps, 1), round(r.util, 1), round(r.variacao, 1)
  FROM ranqueado r
  WHERE r.dia BETWEEN p_inicio AND p_fim
    AND r.posicao <= p_n
  ORDER BY r.dia, r.posicao
$$;

-- Média móvel de 2 horas e z-score da latência de um enlace.
-- A janela termina na amostra anterior (EXCLUDE CURRENT ROW): o ponto avaliado
-- não entra na própria média nem no próprio desvio padrão.
CREATE FUNCTION latencia_com_anomalias(
  p_enlace bigint, p_inicio timestamptz, p_fim timestamptz, p_z_min numeric DEFAULT 3)
RETURNS TABLE (
  coletado_em    timestamptz,
  latencia_ms    numeric,
  media_movel_ms numeric,
  z_score        numeric,
  anomalia       boolean
)
LANGUAGE sql STABLE AS $$
  SELECT s.coletado_em, s.latencia_ms, round(s.media, 2), round(s.z, 2),
         coalesce(s.z >= p_z_min, false)
  FROM (
    SELECT m.coletado_em, m.latencia_ms,
           avg(m.latencia_ms) OVER w AS media,
           (m.latencia_ms - avg(m.latencia_ms) OVER w)
             / nullif(stddev_samp(m.latencia_ms) OVER w, 0) AS z
    FROM metricas_interface m
    WHERE m.enlace_id = p_enlace
      -- 2 h antes do início para a janela já chegar cheia em p_inicio
      AND m.coletado_em >= p_inicio - interval '2 hours'
      AND m.coletado_em <  p_fim
    WINDOW w AS (ORDER BY m.coletado_em
                 RANGE BETWEEN INTERVAL '2 hours' PRECEDING AND CURRENT ROW
                 EXCLUDE CURRENT ROW)
  ) s
  WHERE s.coletado_em >= p_inicio
  ORDER BY s.coletado_em
$$;
