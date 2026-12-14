-- 004: impacto de queda na topologia (CTE recursiva) e abertura de ocorrência.

-- Todos os equipamentos a jusante de p_raiz (inclusive ele, profundidade 0),
-- com o caminho mais curto desde a raiz.
CREATE FUNCTION equipamentos_a_jusante(p_raiz bigint)
RETURNS TABLE (equipamento_id bigint, profundidade int, caminho text)
LANGUAGE sql STABLE AS $$
  WITH RECURSIVE jusante (equipamento_id, profundidade, trilha) AS (
    SELECT p_raiz, 0, ARRAY[p_raiz]
    UNION ALL
    SELECT e.destino_id, j.profundidade + 1, j.trilha || e.destino_id
    FROM jusante j
    JOIN enlaces e ON e.origem_id = j.equipamento_id
    -- proteção contra ciclo (anel na topologia): não revisita quem já está na trilha
    WHERE e.destino_id <> ALL (j.trilha)
  )
  -- com caminhos redundantes um equipamento aparece mais de uma vez:
  -- fica só o caminho mais curto
  SELECT DISTINCT ON (j.equipamento_id)
         j.equipamento_id,
         j.profundidade,
         (SELECT string_agg(eq.hostname, ' > ' ORDER BY t.ordem)
            FROM unnest(j.trilha) WITH ORDINALITY AS t(id, ordem)
            JOIN equipamentos eq ON eq.id = t.id)
  FROM jusante j
  ORDER BY j.equipamento_id, j.profundidade
$$;

CREATE TABLE ocorrencias (
  id                    bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  equipamento_id        bigint NOT NULL REFERENCES equipamentos ON DELETE RESTRICT,
  descricao             text NOT NULL CHECK (btrim(descricao) <> ''),
  status                status_ocorrencia NOT NULL DEFAULT 'aberta',
  aberta_em             timestamptz NOT NULL DEFAULT now(),
  fechada_em            timestamptz,
  equipamentos_afetados int NOT NULL DEFAULT 0 CHECK (equipamentos_afetados >= 0),
  clientes_afetados     int NOT NULL DEFAULT 0 CHECK (clientes_afetados >= 0),
  CHECK ((status = 'fechada') = (fechada_em IS NOT NULL)),
  CHECK (fechada_em >= aberta_em)
);
-- no máximo uma ocorrência aberta por equipamento (índice único parcial)
CREATE UNIQUE INDEX ocorrencias_uma_aberta_idx ON ocorrencias (equipamento_id)
  WHERE status = 'aberta';

CREATE TABLE ocorrencia_contratos (
  ocorrencia_id bigint NOT NULL REFERENCES ocorrencias ON DELETE CASCADE,
  contrato_id   bigint NOT NULL REFERENCES contratos ON DELETE RESTRICT,
  profundidade  int NOT NULL,
  caminho       text NOT NULL,
  PRIMARY KEY (ocorrencia_id, contrato_id)
);

-- Abre a ocorrência e já grava os contratos ativos afetados, com o caminho
-- da falha até a CPE de cada um. Retorna o id da ocorrência.
CREATE FUNCTION abrir_ocorrencia(p_equipamento bigint, p_descricao text)
RETURNS bigint
LANGUAGE plpgsql AS $$
DECLARE
  v_id       bigint;
  v_clientes int;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM equipamentos WHERE id = p_equipamento) THEN
    RAISE EXCEPTION 'equipamento % não existe', p_equipamento
      USING ERRCODE = 'foreign_key_violation';
  END IF;

  INSERT INTO ocorrencias (equipamento_id, descricao)
  VALUES (p_equipamento, p_descricao)
  RETURNING id INTO v_id;

  INSERT INTO ocorrencia_contratos (ocorrencia_id, contrato_id, profundidade, caminho)
  SELECT v_id, ct.id, j.profundidade, j.caminho
  FROM equipamentos_a_jusante(p_equipamento) j
  JOIN contratos ct ON ct.cpe_id = j.equipamento_id
  WHERE ct.status = 'ativo'
    AND ct.vigencia @> now();
  GET DIAGNOSTICS v_clientes = ROW_COUNT;

  -- segunda travessia é barata (centenas de nós) e mantém a função simples
  UPDATE ocorrencias
     SET equipamentos_afetados = (SELECT count(*) - 1 FROM equipamentos_a_jusante(p_equipamento)),
         clientes_afetados     = v_clientes
   WHERE id = v_id;

  RETURN v_id;
EXCEPTION
  WHEN unique_violation THEN
    RAISE EXCEPTION 'já existe ocorrência aberta para o equipamento %', p_equipamento
      USING ERRCODE = 'unique_violation';
END $$;
