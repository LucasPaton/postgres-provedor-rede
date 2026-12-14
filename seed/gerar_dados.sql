-- Gerador de dados sintéticos (só generate_series e random(), sem arquivo externo).
-- Uso: psql -v dias=31 -f seed/gerar_dados.sql
--
-- Topologia: 2 POPs > 4 switches > 8 OLTs > 512 CPEs (64 por OLT).
-- Métricas a cada 5 min por enlace, a partir de 15/10/2026.

\if :{?dias}
\else
  \set dias 31
\endif
SELECT set_config('seed.dias', :'dias', false);
SELECT setseed(0.42);
SET app.usuario = 'seed';

INSERT INTO revendas (nome, papel) VALUES
  ('NetVale Telecom', 'revenda_netvale'),
  ('FibraSul',        'revenda_fibrasul');

INSERT INTO planos (nome, download_mbps, upload_mbps, preco_mensal) VALUES
  ('Fibra 300',    300, 150,  99.90),
  ('Fibra 500',    500, 250, 119.90),
  ('Fibra 1 Giga', 1000, 500, 159.90);

-- Equipamentos -------------------------------------------------------------
INSERT INTO equipamentos (tipo, hostname, ip) VALUES
  ('pop'::tipo_equipamento, 'pop-centro', '10.0.0.1'::inet),
  ('pop'::tipo_equipamento, 'pop-norte',  '10.0.0.2'::inet);

INSERT INTO equipamentos (tipo, hostname, ip)
SELECT 'switch'::tipo_equipamento, format('sw-%s-%s', p.nome, n), format('10.0.%s.%s', p.ordem, n)::inet
FROM unnest(ARRAY['centro', 'norte']) WITH ORDINALITY AS p(nome, ordem)
CROSS JOIN generate_series(1, 2) AS n;

INSERT INTO equipamentos (tipo, hostname, ip)
SELECT 'olt'::tipo_equipamento, format('olt-%s', lpad(i::text, 2, '0')), format('10.1.0.%s', i)::inet
FROM generate_series(1, 8) AS i;

-- CPEs em faixa CGNAT (100.64.0.0/10), MAC localmente administrado (02:...)
INSERT INTO equipamentos (tipo, hostname, ip, mac)
SELECT 'cpe'::tipo_equipamento,
       format('cpe-%s', lpad(i::text, 4, '0')),
       '100.64.0.0'::inet + i,
       ('02' || lpad(to_hex(i), 10, '0'))::macaddr
FROM generate_series(1, 512) AS i;

-- Enlaces (origem = núcleo, destino = cliente) ----------------------------
INSERT INTO enlaces (origem_id, destino_id, capacidade_mbps)
SELECT o.id, d.id, v.cap
FROM (VALUES
  ('pop-centro', 'pop-norte',   40000),
  ('pop-centro', 'sw-centro-1', 10000),
  ('pop-centro', 'sw-centro-2', 10000),
  ('pop-norte',  'sw-norte-1',  10000),
  ('pop-norte',  'sw-norte-2',  10000)
) AS v(origem, destino, cap)
JOIN equipamentos o ON o.hostname = v.origem
JOIN equipamentos d ON d.hostname = v.destino;

-- 2 OLTs por switch: olt-01/02 > sw-centro-1, olt-03/04 > sw-centro-2, ...
INSERT INTO enlaces (origem_id, destino_id, capacidade_mbps)
SELECT o.id, d.id, 10000
FROM generate_series(1, 8) AS i
JOIN equipamentos o ON o.hostname = (ARRAY['sw-centro-1', 'sw-centro-2', 'sw-norte-1', 'sw-norte-2'])[(i + 1) / 2]
JOIN equipamentos d ON d.hostname = format('olt-%s', lpad(i::text, 2, '0'));

-- 64 CPEs por OLT, porta GPON de 1 Gbps
INSERT INTO enlaces (origem_id, destino_id, capacidade_mbps)
SELECT o.id, d.id, 1000
FROM generate_series(1, 512) AS i
JOIN equipamentos o ON o.hostname = format('olt-%s', lpad(((i - 1) / 64 + 1)::text, 2, '0'))
JOIN equipamentos d ON d.hostname = format('cpe-%s', lpad(i::text, 4, '0'));

-- Clientes e contratos -----------------------------------------------------
-- Clientes 1..512 = contratos atuais na CPE de mesmo número.
-- OLTs 03/04 atendem a FibraSul, OLTs 07/08 a NetVale, o resto é direto.
-- Clientes 513..576 = ex-clientes que usaram as CPEs 1..64 antes.
INSERT INTO clientes (nome, documento, revenda_id)
SELECT format('Cliente %s', lpad(i::text, 4, '0')),
       lpad(i::text, 11, '0'),
       CASE WHEN i <= 512 THEN
         CASE (i - 1) / 64 + 1
           WHEN 3 THEN fs.id WHEN 4 THEN fs.id
           WHEN 7 THEN nv.id WHEN 8 THEN nv.id
         END
       END
FROM generate_series(1, 576) AS i
CROSS JOIN (SELECT id FROM revendas WHERE papel = 'revenda_fibrasul') AS fs
CROSS JOIN (SELECT id FROM revendas WHERE papel = 'revenda_netvale')  AS nv;

INSERT INTO contratos (cliente_id, plano_id, cpe_id, status, vigencia)
SELECT c.id, p.id, e.id,
       CASE WHEN i % 50 = 0 THEN 'suspenso' ELSE 'ativo' END::status_contrato,
       tstzrange('2025-06-01', NULL)
FROM generate_series(1, 512) AS i
JOIN clientes c     ON c.documento = lpad(i::text, 11, '0')
JOIN equipamentos e ON e.hostname = format('cpe-%s', lpad(i::text, 4, '0'))
JOIN planos p       ON p.nome = (ARRAY['Fibra 300', 'Fibra 500', 'Fibra 1 Giga'])[1 + i % 3];

-- vigência '[)' : termina exatamente onde o contrato atual começa, sem sobrepor
INSERT INTO contratos (cliente_id, plano_id, cpe_id, status, vigencia)
SELECT c.id, p.id, e.id, 'encerrado'::status_contrato, tstzrange('2024-01-01', '2025-06-01')
FROM generate_series(1, 64) AS i
JOIN clientes c     ON c.documento = lpad((512 + i)::text, 11, '0')
JOIN equipamentos e ON e.hostname = format('cpe-%s', lpad(i::text, 4, '0'))
JOIN planos p       ON p.nome = 'Fibra 300';

-- Métricas -----------------------------------------------------------------
-- Perfil de cada enlace: velocidade de referência (plano do cliente na CPE,
-- capacidade nos demais), fator de carga fixo por enlace e latência base por camada.
CREATE TEMP TABLE perfil AS
SELECT e.id AS enlace_id,
       d.hostname,
       e.capacidade_mbps::numeric AS capacidade,
       coalesce(p.download_mbps, e.capacidade_mbps)::numeric AS referencia,
       -- contrato suspenso: CPE praticamente sem tráfego
       CASE WHEN c.status = 'suspenso' THEN 0.01
            ELSE 0.15 + 0.5 * ((e.id * 7919) % 100) / 100.0 END AS carga,
       CASE d.tipo WHEN 'cpe' THEN 3 WHEN 'olt' THEN 2 WHEN 'switch' THEN 1 ELSE 0.5 END AS latencia_base
FROM enlaces e
JOIN equipamentos d ON d.id = e.destino_id
LEFT JOIN contratos c ON c.cpe_id = d.id AND c.status <> 'encerrado'
LEFT JOIN planos p    ON p.id = c.plano_id;

-- Um dia por vez, gravado em ordem de coleta (como chegaria do coletor):
-- é essa ordem física que torna o índice BRIN eficiente.
DO $$
DECLARE
  v_dia date;
BEGIN
  FOR v_dia IN
    SELECT d::date FROM generate_series(date '2026-10-15',
                                        date '2026-10-15' + current_setting('seed.dias')::int - 1,
                                        interval '1 day') AS d
  LOOP
    INSERT INTO metricas_interface
      (enlace_id, coletado_em, bytes_download, bytes_upload, latencia_ms, perda_pct)
    SELECT p.enlace_id, t.ts,
           (x.mbps * 1e6 / 8 * 300)::bigint,
           (x.mbps * 0.25 * 1e6 / 8 * 300)::bigint,
           round((p.latencia_base + random() * 1.5)::numeric, 2),
           CASE WHEN random() < 0.01 THEN round((random() * 2)::numeric, 2) ELSE 0 END
    FROM generate_series(v_dia::timestamptz,
                         v_dia::timestamptz + interval '1 day' - interval '5 minutes',
                         interval '5 minutes') AS t(ts)
    CROSS JOIN perfil p
    -- curva diária com pico às 21h e ruído de +-30%
    CROSS JOIN LATERAL (
      SELECT least(p.capacidade,
                   p.referencia * p.carga
                   * (0.25 + 0.75 * (0.5 + 0.5 * cos(2 * pi() *
                       (extract(hour FROM t.ts) + extract(minute FROM t.ts) / 60 - 21) / 24)))
                   * (0.7 + 0.6 * random())) AS mbps
    ) AS x
    ORDER BY t.ts, p.enlace_id;
  END LOOP;
END $$;

-- Eventos conhecidos, usados pelos testes:
-- 1) pico de latência na CPE 0042 em 03/11 das 20:00 às 20:25
UPDATE metricas_interface m
   SET latencia_ms = round((90 + random() * 30)::numeric, 2)
  FROM perfil p
 WHERE p.enlace_id = m.enlace_id AND p.hostname = 'cpe-0042'
   AND m.coletado_em >= '2026-11-03 20:00' AND m.coletado_em < '2026-11-03 20:30';

-- 2) rajada de 1 h no limite do plano na CPE 0007 em 10/11 (madrugada):
--    aparece no pico, mas não deve mexer no percentil 95
UPDATE metricas_interface m
   SET bytes_download = (p.referencia * 0.98 * 1e6 / 8 * 300)::bigint
  FROM perfil p
 WHERE p.enlace_id = m.enlace_id AND p.hostname = 'cpe-0007'
   AND m.coletado_em >= '2026-11-10 02:00' AND m.coletado_em < '2026-11-10 03:00';

REFRESH MATERIALIZED VIEW mv_trafego_diario;
VACUUM ANALYZE;

SELECT 'equipamentos' AS tabela, count(*) AS linhas FROM equipamentos
UNION ALL SELECT 'enlaces', count(*) FROM enlaces
UNION ALL SELECT 'clientes', count(*) FROM clientes
UNION ALL SELECT 'contratos', count(*) FROM contratos
UNION ALL SELECT 'metricas_interface', count(*) FROM metricas_interface
UNION ALL SELECT 'mv_trafego_diario', count(*) FROM mv_trafego_diario;

SELECT tableoid::regclass AS particao, count(*) AS linhas,
       pg_size_pretty(pg_relation_size(tableoid)) AS tamanho
FROM metricas_interface
GROUP BY tableoid
ORDER BY 1;
