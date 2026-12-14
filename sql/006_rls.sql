-- 006: Row Level Security para revendas.
-- Cada revenda conecta com o próprio papel e só enxerga os próprios clientes
-- e contratos. O dono das tabelas e superusuários ignoram RLS (por isso a
-- aplicação nunca deve conectar como dono).

DO $$
DECLARE
  v_papel text;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'revenda') THEN
    CREATE ROLE revenda NOLOGIN;
  END IF;
  -- papéis são globais no cluster: criados aqui só se ainda não existirem
  FOREACH v_papel IN ARRAY ARRAY['revenda_netvale', 'revenda_fibrasul'] LOOP
    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = v_papel) THEN
      EXECUTE format('CREATE ROLE %I NOLOGIN IN ROLE revenda', v_papel);
    END IF;
  END LOOP;
END $$;

GRANT SELECT ON revendas, planos TO revenda;
GRANT SELECT, INSERT ON clientes TO revenda;
GRANT SELECT ON contratos TO revenda;

-- Revenda do papel atual. Função comum (SECURITY INVOKER): current_user aqui
-- é o papel da sessão; com SECURITY DEFINER seria o dono da função.
CREATE FUNCTION revenda_atual() RETURNS bigint
LANGUAGE sql STABLE AS $$
  SELECT id FROM revendas WHERE papel = current_user
$$;

ALTER TABLE clientes  ENABLE ROW LEVEL SECURITY;
ALTER TABLE contratos ENABLE ROW LEVEL SECURITY;

-- Sem WITH CHECK explícito, o USING vale também para INSERT/UPDATE:
-- a revenda não consegue cadastrar cliente em nome de outra.
CREATE POLICY revenda_ve_seus_clientes ON clientes
  TO revenda
  USING (revenda_id = revenda_atual());

-- A subconsulta em clientes já passa pelo RLS de clientes.
CREATE POLICY revenda_ve_seus_contratos ON contratos
  TO revenda
  USING (EXISTS (SELECT 1 FROM clientes c WHERE c.id = contratos.cliente_id));
