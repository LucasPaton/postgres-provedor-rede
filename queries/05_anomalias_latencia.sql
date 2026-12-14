-- Média móvel de 2 h e z-score da latência da cpe-0042 na noite de 03/11.
SELECT coletado_em, latencia_ms, media_movel_ms, z_score, anomalia
FROM latencia_com_anomalias(
  (SELECT e.id FROM enlaces e JOIN equipamentos d ON d.id = e.destino_id WHERE d.hostname = 'cpe-0042'),
  '2026-11-03 19:40', '2026-11-03 20:45')
ORDER BY coletado_em;
