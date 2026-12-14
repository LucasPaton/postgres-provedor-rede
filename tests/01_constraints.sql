-- Constraints: CHECK, domínios, UNIQUE, FK (RESTRICT/CASCADE) e EXCLUDE.
BEGIN;

SELECT teste.espera_erro('plano com upload maior que download (CHECK)', '23514',
  $q$INSERT INTO planos (nome, download_mbps, upload_mbps, preco_mensal) VALUES ('X', 100, 200, 50)$q$);

SELECT teste.espera_erro('velocidade zero (domínio velocidade_mbps)', '23514',
  $q$INSERT INTO planos (nome, download_mbps, upload_mbps, preco_mensal) VALUES ('X', 0, 0, 50)$q$);

SELECT teste.espera_erro('documento com 3 dígitos (domínio documento)', '23514',
  $q$INSERT INTO clientes (nome, documento) VALUES ('X', '123')$q$);

SELECT teste.espera_erro('documento repetido (UNIQUE)', '23505',
  $q$INSERT INTO clientes (nome, documento) VALUES ('X', '00000000001')$q$);

SELECT teste.espera_erro('enlace de um equipamento para ele mesmo (CHECK)', '23514',
  $q$INSERT INTO enlaces (origem_id, destino_id, capacidade_mbps)
     SELECT id, id, 1000 FROM equipamentos WHERE hostname = 'olt-01'$q$);

SELECT teste.espera_erro('enlace duplicado (UNIQUE origem, destino)', '23505',
  $q$INSERT INTO enlaces (origem_id, destino_id, capacidade_mbps)
     SELECT origem_id, destino_id, 1000 FROM enlaces LIMIT 1$q$);

SELECT teste.espera_erro('dois contratos com vigência sobreposta na mesma CPE (EXCLUDE)', '23P01',
  $q$INSERT INTO contratos (cliente_id, plano_id, cpe_id, vigencia)
     SELECT (SELECT id FROM clientes WHERE documento = '00000000513'), plano_id, cpe_id,
            tstzrange('2026-01-01', NULL)
     FROM contratos WHERE status = 'ativo' LIMIT 1$q$);

SELECT teste.espera_erro('contrato apontando para uma OLT (FK composta id, tipo)', '23503',
  $q$INSERT INTO contratos (cliente_id, plano_id, cpe_id)
     SELECT (SELECT id FROM clientes WHERE documento = '00000000513'), (SELECT min(id) FROM planos), id
     FROM equipamentos WHERE hostname = 'olt-01'$q$);

SELECT teste.espera_erro('contrato encerrado sem data de fim (CHECK)', '23514',
  $q$UPDATE contratos SET status = 'encerrado'
     WHERE id = (SELECT min(id) FROM contratos WHERE status = 'ativo')$q$);

SELECT teste.espera_erro('perda de pacotes acima de 100% (CHECK)', '23514',
  $q$INSERT INTO metricas_interface VALUES ((SELECT min(id) FROM enlaces), '2026-11-20', 0, 0, 1, 150)$q$);

SELECT teste.espera_erro('amostra repetida do mesmo enlace e horário (PK)', '23505',
  $q$INSERT INTO metricas_interface
     SELECT * FROM metricas_interface WHERE coletado_em = '2026-11-03 20:00' LIMIT 1$q$);

SELECT teste.espera_erro('apagar cliente que tem contrato (ON DELETE RESTRICT)', '23503',
  $q$DELETE FROM clientes WHERE documento = '00000000001'$q$);

SELECT teste.espera_erro('apagar enlace com histórico de métricas (ON DELETE RESTRICT)', '23503',
  $q$DELETE FROM enlaces WHERE id = (SELECT min(id) FROM enlaces)$q$);

-- ON DELETE CASCADE: enlace sem métricas some junto com o equipamento
INSERT INTO equipamentos (tipo, hostname, ip) VALUES ('switch', 'sw-teste', '10.9.9.9');
INSERT INTO enlaces (origem_id, destino_id, capacidade_mbps)
SELECT o.id, d.id, 1000 FROM equipamentos o, equipamentos d
WHERE o.hostname = 'pop-centro' AND d.hostname = 'sw-teste';
SELECT count(*) AS enlaces_antes FROM enlaces \gset
DELETE FROM equipamentos WHERE hostname = 'sw-teste';
SELECT teste.ok((SELECT count(*) FROM enlaces) = :enlaces_antes - 1,
  'apagar equipamento remove os enlaces dele (ON DELETE CASCADE)');

ROLLBACK;
