-- Abre uma ocorrência (função PL/pgSQL de sql/004) e mostra o resultado.
-- Roda em transação desfeita no final para não alterar os dados.
BEGIN;

SELECT abrir_ocorrencia((SELECT id FROM equipamentos WHERE hostname = 'sw-norte-1'),
                        'Rompimento de fibra entre pop-norte e sw-norte-1') AS ocorrencia_id \gset

SELECT id, status, equipamentos_afetados, clientes_afetados, descricao
FROM ocorrencias WHERE id = :ocorrencia_id;

SELECT c.nome AS cliente, oc.profundidade, oc.caminho
FROM ocorrencia_contratos oc
JOIN contratos ct ON ct.id = oc.contrato_id
JOIN clientes c   ON c.id = ct.cliente_id
WHERE oc.ocorrencia_id = :ocorrencia_id
ORDER BY c.nome
LIMIT 5;

ROLLBACK;
