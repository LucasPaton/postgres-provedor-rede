-- 005: auditoria genérica em JSONB (quem, quando, antes/depois).

CREATE TABLE auditoria (
  id               bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  tabela           text NOT NULL,
  operacao         text NOT NULL CHECK (operacao IN ('INSERT', 'UPDATE', 'DELETE')),
  registro_id      text,
  -- usuário da aplicação (SET app.usuario) ou, na falta dele, o papel do banco
  usuario          text NOT NULL,
  em               timestamptz NOT NULL DEFAULT now(),
  antes            jsonb,
  depois           jsonb,
  campos_alterados text[]
);
CREATE INDEX auditoria_registro_idx ON auditoria (tabela, registro_id);

-- Serve para qualquer tabela com coluna "id": basta criar o trigger.
CREATE FUNCTION auditar() RETURNS trigger
LANGUAGE plpgsql AS $$
DECLARE
  v_antes  jsonb := CASE WHEN TG_OP <> 'INSERT' THEN to_jsonb(OLD) END;
  v_depois jsonb := CASE WHEN TG_OP <> 'DELETE' THEN to_jsonb(NEW) END;
BEGIN
  INSERT INTO auditoria (tabela, operacao, registro_id, usuario, antes, depois, campos_alterados)
  VALUES (
    TG_TABLE_NAME,
    TG_OP,
    coalesce(v_depois, v_antes) ->> 'id',
    coalesce(nullif(current_setting('app.usuario', true), ''), current_user),
    v_antes,
    v_depois,
    CASE WHEN TG_OP = 'UPDATE' THEN
      ARRAY(SELECT n.key
              FROM jsonb_each(v_depois) n
             WHERE n.value IS DISTINCT FROM v_antes -> n.key
             ORDER BY n.key)
    END
  );
  RETURN NULL;  -- trigger AFTER: o valor de retorno é ignorado
END $$;

CREATE TRIGGER contratos_auditoria
AFTER INSERT OR UPDATE OR DELETE ON contratos
FOR EACH ROW EXECUTE FUNCTION auditar();
