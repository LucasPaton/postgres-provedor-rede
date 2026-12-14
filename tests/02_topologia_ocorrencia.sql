-- CTE recursiva (impacto a jusante) e função abrir_ocorrencia.
BEGIN;

SELECT id AS olt01     FROM equipamentos WHERE hostname = 'olt-01'     \gset
SELECT id AS popcentro FROM equipamentos WHERE hostname = 'pop-centro' \gset
SELECT id AS popnorte  FROM equipamentos WHERE hostname = 'pop-norte'  \gset

CREATE TEMP TABLE j_olt AS SELECT * FROM equipamentos_a_jusante(:olt01);
SELECT teste.ok((SELECT count(*) FROM j_olt) = 65, 'queda da olt-01 atinge ela mesma + 64 CPEs');
SELECT teste.ok((SELECT max(profundidade) FROM j_olt) = 1, 'CPEs ficam a 1 salto da OLT');

CREATE TEMP TABLE j_pop AS
SELECT j.*, e.hostname FROM equipamentos_a_jusante(:popcentro) j
JOIN equipamentos e ON e.id = j.equipamento_id;
SELECT teste.ok((SELECT count(*) FROM j_pop) = (SELECT count(*) FROM equipamentos),
  'queda do pop-centro atinge a rede inteira (inclui o pop-norte)');
SELECT teste.ok(
  (SELECT caminho FROM j_pop WHERE hostname = 'cpe-0512') = 'pop-centro > pop-norte > sw-norte-2 > olt-08 > cpe-0512'
  AND (SELECT profundidade FROM j_pop WHERE hostname = 'cpe-0512') = 4,
  'caminho e profundidade até a cpe-0512');

-- Anel: enlace de volta pop-norte -> pop-centro
INSERT INTO enlaces (origem_id, destino_id, capacidade_mbps) VALUES (:popnorte, :popcentro, 40000);
SELECT teste.ok((SELECT count(*) FROM equipamentos_a_jusante(:popcentro)) = (SELECT count(*) FROM equipamentos),
  'anel na topologia não causa recursão infinita');
SELECT teste.ok(
  (SELECT j.caminho FROM equipamentos_a_jusante(:popnorte) j
     JOIN equipamentos e ON e.id = j.equipamento_id WHERE e.hostname = 'cpe-0001')
  = 'pop-norte > pop-centro > sw-centro-1 > olt-01 > cpe-0001',
  'com o anel, o pop-norte passa a alcançar o lado centro');

-- Caminho redundante: olt-03 ganha um segundo pai (sw-centro-1)
INSERT INTO enlaces (origem_id, destino_id, capacidade_mbps)
SELECT o.id, d.id, 10000 FROM equipamentos o, equipamentos d
WHERE o.hostname = 'sw-centro-1' AND d.hostname = 'olt-03';
SELECT teste.ok(
  (SELECT count(*) = count(DISTINCT equipamento_id) FROM equipamentos_a_jusante(:popcentro)),
  'equipamento com dois caminhos aparece uma vez só (o mais curto)');

-- abrir_ocorrencia
SELECT abrir_ocorrencia(:olt01, 'Queda de energia no armário da olt-01') AS oc \gset
SELECT count(*) AS esperado
FROM contratos ct
JOIN enlaces e ON e.destino_id = ct.cpe_id
WHERE e.origem_id = :olt01 AND ct.status = 'ativo' AND ct.vigencia @> now() \gset

SELECT teste.ok((SELECT clientes_afetados FROM ocorrencias WHERE id = :oc) = :esperado AND :esperado > 0,
  format('ocorrência conta %s contratos ativos afetados (suspensos e encerrados ficam fora)', :esperado));
SELECT teste.ok((SELECT equipamentos_afetados FROM ocorrencias WHERE id = :oc) = 64,
  'ocorrência conta 64 equipamentos a jusante');
SELECT teste.ok((SELECT count(*) FROM ocorrencia_contratos WHERE ocorrencia_id = :oc) = :esperado
  AND (SELECT bool_and(caminho LIKE 'olt-01 > cpe-%') FROM ocorrencia_contratos WHERE ocorrencia_id = :oc),
  'cada contrato afetado foi gravado com o caminho da falha');

SELECT teste.espera_erro('segunda ocorrência aberta para o mesmo equipamento', '23505',
  format('SELECT abrir_ocorrencia(%s, %L)', :olt01, 'duplicada'));
SELECT teste.espera_erro('ocorrência para equipamento inexistente', '23503',
  $q$SELECT abrir_ocorrencia(-1, 'x')$q$);

ROLLBACK;
