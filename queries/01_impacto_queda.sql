-- Caiu a olt-03: quais equipamentos e clientes ficam sem serviço?
-- equipamentos_a_jusante() é a CTE recursiva de sql/004.

-- 1) equipamentos afetados, com profundidade e caminho
SELECT e.hostname, e.tipo, j.profundidade, j.caminho
FROM equipamentos_a_jusante((SELECT id FROM equipamentos WHERE hostname = 'olt-03')) j
JOIN equipamentos e ON e.id = j.equipamento_id
ORDER BY j.profundidade, e.hostname
LIMIT 10;

-- 2) clientes afetados por revenda (quem precisa ser avisado)
SELECT coalesce(r.nome, 'direto') AS revenda, count(*) AS clientes_afetados
FROM equipamentos_a_jusante((SELECT id FROM equipamentos WHERE hostname = 'sw-centro-2')) j
JOIN contratos ct ON ct.cpe_id = j.equipamento_id AND ct.status = 'ativo' AND ct.vigencia @> now()
JOIN clientes c   ON c.id = ct.cliente_id
LEFT JOIN revendas r ON r.id = c.revenda_id
GROUP BY r.nome
ORDER BY clientes_afetados DESC;
