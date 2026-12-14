-- 001: extensões, fuso horário e tipos de domínio.

-- btree_gist permite misturar igualdade (=) e sobreposição de intervalo (&&)
-- numa mesma constraint EXCLUDE (ver contratos em 002).
CREATE EXTENSION IF NOT EXISTS btree_gist;

-- Provedor brasileiro: todas as sessões novas usam o horário de Brasília.
-- Afeta limites das partições mensais e literais de data no seed.
DO $$
BEGIN
  EXECUTE format('ALTER DATABASE %I SET timezone = %L', current_database(), 'America/Sao_Paulo');
END $$;

CREATE TYPE tipo_equipamento AS ENUM ('pop', 'switch', 'olt', 'cpe');
CREATE TYPE status_contrato  AS ENUM ('ativo', 'suspenso', 'encerrado');
CREATE TYPE status_ocorrencia AS ENUM ('aberta', 'fechada');

-- Velocidade em Mbps: inteiro positivo com teto realista (100 Gbps).
CREATE DOMAIN velocidade_mbps AS integer
  CHECK (VALUE BETWEEN 1 AND 100000);

-- CPF (11 dígitos) ou CNPJ (14 dígitos), só números.
-- O dígito verificador não é validado aqui (ver Limitações no README).
CREATE DOMAIN documento AS text
  CHECK (VALUE ~ '^([0-9]{11}|[0-9]{14})$');
