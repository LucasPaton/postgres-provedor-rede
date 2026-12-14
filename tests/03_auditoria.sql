-- Trigger de auditoria genérica em contratos.
BEGIN;

SELECT set_config('app.usuario', 'tecnico.joao', true);

SELECT id AS contrato, plano_id AS plano_antigo FROM contratos WHERE status = 'ativo' ORDER BY id LIMIT 1 \gset
UPDATE contratos SET plano_id = (SELECT max(id) FROM planos WHERE id <> :plano_antigo) WHERE id = :contrato;

CREATE TEMP TABLE ultima AS
SELECT * FROM auditoria WHERE tabela = 'contratos' AND registro_id = :'contrato' ORDER BY id DESC LIMIT 1;

SELECT teste.ok((SELECT operacao FROM ultima) = 'UPDATE', 'UPDATE em contrato gera registro de auditoria');
SELECT teste.ok((SELECT usuario FROM ultima) = 'tecnico.joao', 'auditoria grava o usuário da aplicação (app.usuario)');
SELECT teste.ok((SELECT campos_alterados FROM ultima) = ARRAY['plano_id'], 'auditoria lista só os campos alterados');
SELECT teste.ok((SELECT (antes ->> 'plano_id')::bigint FROM ultima) = :plano_antigo
  AND (SELECT (depois ->> 'plano_id')::bigint FROM ultima) <> :plano_antigo,
  'auditoria guarda antes e depois em JSONB');

-- INSERT e DELETE numa CPE nova
INSERT INTO equipamentos (tipo, hostname, ip) VALUES ('cpe', 'cpe-teste', '100.127.0.1');
INSERT INTO contratos (cliente_id, plano_id, cpe_id)
SELECT (SELECT id FROM clientes WHERE documento = '00000000513'), (SELECT min(id) FROM planos), id
FROM equipamentos WHERE hostname = 'cpe-teste'
RETURNING id AS novo \gset
DELETE FROM contratos WHERE id = :novo;

SELECT teste.ok(
  (SELECT array_agg(operacao ORDER BY id) FROM auditoria WHERE tabela = 'contratos' AND registro_id = :'novo')
    = ARRAY['INSERT', 'DELETE']
  AND (SELECT antes IS NULL FROM auditoria WHERE registro_id = :'novo' AND operacao = 'INSERT')
  AND (SELECT depois IS NULL FROM auditoria WHERE registro_id = :'novo' AND operacao = 'DELETE'),
  'INSERT e DELETE também são auditados');

-- sem app.usuario, cai no papel do banco
SELECT set_config('app.usuario', '', true);
UPDATE contratos SET plano_id = :plano_antigo WHERE id = :contrato;
SELECT teste.ok(
  (SELECT usuario FROM auditoria WHERE registro_id = :'contrato' ORDER BY id DESC LIMIT 1) = current_user,
  'sem app.usuario, a auditoria usa o papel do banco');

ROLLBACK;
