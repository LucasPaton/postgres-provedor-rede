-- 002: cadastro (revendas, clientes, planos, contratos) e topologia física.

CREATE TABLE revendas (
  id    bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  nome  text NOT NULL UNIQUE,
  -- papel do PostgreSQL usado pela revenda; base do Row Level Security (006)
  papel name NOT NULL UNIQUE
);

CREATE TABLE clientes (
  id         bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  nome       text NOT NULL CHECK (btrim(nome) <> ''),
  documento  documento NOT NULL UNIQUE,
  -- NULL = cliente direto do provedor; preenchido = cliente de uma revenda
  revenda_id bigint REFERENCES revendas ON DELETE RESTRICT,
  criado_em  timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX clientes_revenda_idx ON clientes (revenda_id);

CREATE TABLE planos (
  id            bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  nome          text NOT NULL UNIQUE,
  download_mbps velocidade_mbps NOT NULL,
  upload_mbps   velocidade_mbps NOT NULL,
  preco_mensal  numeric(10,2) NOT NULL CHECK (preco_mensal > 0),
  CHECK (upload_mbps <= download_mbps)
);

CREATE TABLE equipamentos (
  id       bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  tipo     tipo_equipamento NOT NULL,
  hostname text NOT NULL UNIQUE CHECK (hostname ~ '^[a-z0-9-]+$'),
  ip       inet NOT NULL UNIQUE,
  mac      macaddr UNIQUE,
  -- alvo da FK composta de contratos: garante que o contrato aponta para uma CPE
  UNIQUE (id, tipo)
);

-- Grafo dirigido da topologia: origem = lado do núcleo, destino = lado do cliente.
CREATE TABLE enlaces (
  id              bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  -- enlace sem uma das pontas não faz sentido: some junto com o equipamento
  origem_id       bigint NOT NULL REFERENCES equipamentos ON DELETE CASCADE,
  destino_id      bigint NOT NULL REFERENCES equipamentos ON DELETE CASCADE,
  capacidade_mbps velocidade_mbps NOT NULL,
  CHECK (origem_id <> destino_id),
  UNIQUE (origem_id, destino_id)
);
-- a CTE recursiva percorre enlaces por origem_id; o UNIQUE acima já cobre
CREATE INDEX enlaces_destino_idx ON enlaces (destino_id);

CREATE TABLE contratos (
  id         bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  cliente_id bigint NOT NULL REFERENCES clientes ON DELETE RESTRICT,
  plano_id   bigint NOT NULL REFERENCES planos ON DELETE RESTRICT,
  cpe_id     bigint NOT NULL,
  -- coluna fixa em 'cpe' só para a FK composta abaixo: CHECK não enxerga outra
  -- tabela, mas a FK (cpe_id, cpe_tipo) -> equipamentos (id, tipo) enxerga.
  cpe_tipo   tipo_equipamento NOT NULL DEFAULT 'cpe' CHECK (cpe_tipo = 'cpe'),
  status     status_contrato NOT NULL DEFAULT 'ativo',
  vigencia   tstzrange NOT NULL DEFAULT tstzrange(now(), NULL),
  FOREIGN KEY (cpe_id, cpe_tipo) REFERENCES equipamentos (id, tipo) ON DELETE RESTRICT,
  CHECK (NOT isempty(vigencia) AND NOT lower_inf(vigencia)),
  -- encerrado <=> vigência com fim definido
  CHECK ((status = 'encerrado') = (NOT upper_inf(vigencia))),
  -- uma CPE não pode estar em dois contratos com vigências sobrepostas
  EXCLUDE USING gist (cpe_id WITH =, vigencia WITH &&)
);
CREATE INDEX contratos_cliente_idx ON contratos (cliente_id);
CREATE INDEX contratos_plano_idx   ON contratos (plano_id);
