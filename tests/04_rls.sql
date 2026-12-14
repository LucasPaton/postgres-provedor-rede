-- Row Level Security: a revenda só enxerga os próprios clientes e contratos.
BEGIN;

SELECT id AS netvale  FROM revendas WHERE papel = 'revenda_netvale'  \gset
SELECT id AS fibrasul FROM revendas WHERE papel = 'revenda_fibrasul' \gset
SELECT count(*) AS esperado_clientes FROM clientes WHERE revenda_id = :netvale \gset
SELECT count(*) AS esperado_contratos
FROM contratos ct JOIN clientes c ON c.id = ct.cliente_id WHERE c.revenda_id = :netvale \gset

SET LOCAL ROLE revenda_netvale;

SELECT teste.ok((SELECT count(*) FROM clientes) = :esperado_clientes AND :esperado_clientes > 0,
  format('revenda_netvale vê exatamente os %s clientes dela', :esperado_clientes));
SELECT teste.ok((SELECT bool_and(revenda_id = :netvale) FROM clientes),
  'nenhum cliente de outra revenda aparece');
SELECT teste.ok(NOT EXISTS (SELECT 1 FROM clientes WHERE documento = '00000000001'),
  'cliente direto do provedor fica invisível');
SELECT teste.ok((SELECT count(*) FROM contratos) = :esperado_contratos,
  'contratos visíveis = contratos dos próprios clientes');

INSERT INTO clientes (nome, documento, revenda_id) VALUES ('Cliente Novo NetVale', '88888888888', :netvale);
SELECT teste.ok(EXISTS (SELECT 1 FROM clientes WHERE documento = '88888888888'),
  'revenda cadastra cliente próprio');

SELECT teste.espera_erro('revenda cadastrando cliente em nome de outra revenda', '42501',
  format($q$INSERT INTO clientes (nome, documento, revenda_id) VALUES ('Intruso', '99999999999', %s)$q$, :fibrasul));
SELECT teste.espera_erro('revenda não lê a topologia (sem GRANT)', '42501',
  'SELECT 1 FROM equipamentos LIMIT 1');

RESET ROLE;
SELECT teste.ok((SELECT count(*) FROM clientes) > :esperado_clientes,
  'de volta ao papel dono, todos os clientes aparecem');

ROLLBACK;
