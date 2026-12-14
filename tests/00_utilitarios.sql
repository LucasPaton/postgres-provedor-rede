-- Duas funções de apoio aos testes, em schema separado do modelo.
-- Cada arquivo de teste roda dentro de BEGIN ... ROLLBACK: os dados ficam intactos.

CREATE SCHEMA IF NOT EXISTS teste;
GRANT USAGE ON SCHEMA teste TO PUBLIC;  -- os testes de RLS chamam como papel de revenda

CREATE OR REPLACE FUNCTION teste.ok(p_condicao boolean, p_descricao text) RETURNS void
LANGUAGE plpgsql AS $$
BEGIN
  IF p_condicao IS NOT TRUE THEN
    RAISE EXCEPTION 'FALHOU - %', p_descricao;
  END IF;
  RAISE NOTICE 'ok - %', p_descricao;
END $$;

-- Executa p_sql e exige que falhe com o SQLSTATE informado.
CREATE OR REPLACE FUNCTION teste.espera_erro(p_descricao text, p_sqlstate text, p_sql text) RETURNS void
LANGUAGE plpgsql AS $$
BEGIN
  BEGIN
    EXECUTE p_sql;
  EXCEPTION WHEN OTHERS THEN
    IF SQLSTATE = p_sqlstate THEN
      RAISE NOTICE 'ok - % (% %)', p_descricao, SQLSTATE, SQLERRM;
      RETURN;
    END IF;
    RAISE EXCEPTION 'FALHOU - %: esperado SQLSTATE %, veio % (%)', p_descricao, p_sqlstate, SQLSTATE, SQLERRM;
  END;
  RAISE EXCEPTION 'FALHOU - %: o comando deveria falhar com SQLSTATE %', p_descricao, p_sqlstate;
END $$;
