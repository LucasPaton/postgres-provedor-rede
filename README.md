# postgres-provedor-rede

Banco PostgreSQL 16 de um provedor de internet fictício: cadastro, topologia da rede em grafo e métricas de interface, com testes em SQL rodando no GitHub Actions.

[![CI](https://github.com/LucasPaton/postgres-provedor-rede/actions/workflows/ci.yml/badge.svg)](https://github.com/LucasPaton/postgres-provedor-rede/actions/workflows/ci.yml)
![PostgreSQL 16](https://img.shields.io/badge/PostgreSQL-16-336791?logo=postgresql&logoColor=white)
![PL/pgSQL](https://img.shields.io/badge/PL%2FpgSQL-SQL%20puro-informational)
[![Licença MIT](https://img.shields.io/badge/licen%C3%A7a-MIT-green)](LICENSE)

**[Último run do CI](https://github.com/LucasPaton/postgres-provedor-rede/actions/workflows/ci.yml)** · a saída completa (testes, consultas e EXPLAIN) fica no artifact `saida-ci` de cada run.

## Sobre

Trabalho com operação de rede num provedor, e as perguntas do dia a dia viram consultas: "caiu esta OLT, quem ficou sem internet?", "quanto este cliente consumiu no percentil 95?", "qual enlace está no limite?". Este projeto responde essas perguntas só com PostgreSQL, sobre um banco com 4,7 milhões de amostras de tráfego gerado por `generate_series`. Cada recurso usado tem um teste que prova que ele funciona, e o ganho do índice é medido no CI, não estimado.

## Funcionalidades

- Schema normalizado com constraints que o banco garante sozinho: `CHECK`, domínios, enums, `UNIQUE`, FKs com `ON DELETE` pensado caso a caso e `EXCLUDE` com `tstzrange`.
- Tabela de métricas **particionada por mês** (`PARTITION BY RANGE`) com índice **BRIN** em `coletado_em`.
- **CTE recursiva** que, dado um equipamento que caiu, lista tudo a jusante com profundidade e caminho, resistindo a anel e caminho redundante.
- Função **PL/pgSQL** `abrir_ocorrencia` que registra a falha e já grava os contratos afetados.
- **Window functions**: cobrança por percentil 95 com `rank()`, top N enlaces por dia com `dense_rank()` e `lag()`, média móvel e z-score de latência com janela `RANGE` por intervalo.
- **View materializada** de agregados diários com `REFRESH ... CONCURRENTLY`.
- **Trigger de auditoria** genérico em JSONB: quem, quando, antes, depois e quais campos mudaram.
- **Row Level Security**: o papel de cada revenda só enxerga os próprios clientes e contratos.
- 57 verificações em SQL puro e benchmark `EXPLAIN (ANALYZE, BUFFERS)` antes/depois do índice, rodando a cada push.

## Modelo de dados

```mermaid
erDiagram
    revendas ||--o{ clientes : "atende"
    clientes ||--o{ contratos : "assina"
    planos ||--o{ contratos : "define"
    equipamentos ||--o{ contratos : "CPE do contrato"
    equipamentos ||--o{ enlaces : "origem"
    equipamentos ||--o{ enlaces : "destino"
    enlaces ||--o{ metricas_interface : "coleta a cada 5 min"
    equipamentos ||--o{ ocorrencias : "falha em"
    ocorrencias ||--o{ ocorrencia_contratos : "afeta"
    contratos ||--o{ ocorrencia_contratos : "afetado por"

    revendas {
        bigint id PK
        text nome UK
        name papel UK
    }
    clientes {
        bigint id PK
        text nome
        documento documento UK
        bigint revenda_id FK
    }
    planos {
        bigint id PK
        text nome UK
        velocidade_mbps download_mbps
        velocidade_mbps upload_mbps
        numeric preco_mensal
    }
    contratos {
        bigint id PK
        bigint cliente_id FK
        bigint plano_id FK
        bigint cpe_id FK
        tipo_equipamento cpe_tipo FK
        status_contrato status
        tstzrange vigencia
    }
    equipamentos {
        bigint id PK
        tipo_equipamento tipo
        text hostname UK
        inet ip UK
        macaddr mac UK
    }
    enlaces {
        bigint id PK
        bigint origem_id FK
        bigint destino_id FK
        velocidade_mbps capacidade_mbps
    }
    metricas_interface {
        bigint enlace_id PK
        timestamptz coletado_em PK
        bigint bytes_download
        bigint bytes_upload
        numeric latencia_ms
        numeric perda_pct
    }
    ocorrencias {
        bigint id PK
        bigint equipamento_id FK
        status_ocorrencia status
        int equipamentos_afetados
        int clientes_afetados
    }
    ocorrencia_contratos {
        bigint ocorrencia_id PK
        bigint contrato_id PK
        int profundidade
        text caminho
    }
```

A tabela `auditoria` não aparece no diagrama porque é genérica (guarda o nome da tabela e o `id` do registro, sem FK). A view materializada `mv_trafego_diario` agrega `metricas_interface` por enlace e dia.

## Topologia de exemplo

O gerador monta esta rede. Os enlaces são um grafo dirigido do núcleo para o cliente.

```mermaid
flowchart TD
    PC["pop-centro"] --> PN["pop-norte"]
    PC --> SC1["sw-centro-1"]
    PC --> SC2["sw-centro-2"]
    PN --> SN1["sw-norte-1"]
    PN --> SN2["sw-norte-2"]
    SC1 --> O1["olt-01"] & O2["olt-02"]
    SC2 --> O3["olt-03 - FibraSul"] & O4["olt-04 - FibraSul"]
    SN1 --> O5["olt-05"] & O6["olt-06"]
    SN2 --> O7["olt-07 - NetVale"] & O8["olt-08 - NetVale"]
    O1 --> C1["cpe-0001 ... cpe-0064"]
    O8 --> C8["cpe-0449 ... cpe-0512"]
```

| Objeto | Quantidade |
|---|---|
| Equipamentos | 526 (2 POPs, 4 switches, 8 OLTs, 512 CPEs) |
| Enlaces | 525 |
| Clientes / contratos | 576 / 576 (512 vigentes, 64 encerrados) |
| Amostras em `metricas_interface` | 4.687.200 (31 dias, 1 a cada 5 min por enlace) |
| Linhas em `mv_trafego_diario` | 16.275 |

## Recursos do PostgreSQL, um por um

### Constraints que o banco garante

Um contrato tem que apontar para uma CPE, não para uma OLT. `CHECK` não enxerga outra tabela, então a regra vira uma FK composta contra `UNIQUE (id, tipo)` em `equipamentos`. E a mesma CPE não pode estar em dois contratos ao mesmo tempo:

```sql
cpe_tipo tipo_equipamento NOT NULL DEFAULT 'cpe' CHECK (cpe_tipo = 'cpe'),
vigencia tstzrange NOT NULL DEFAULT tstzrange(now(), NULL),
FOREIGN KEY (cpe_id, cpe_tipo) REFERENCES equipamentos (id, tipo) ON DELETE RESTRICT,
CHECK ((status = 'encerrado') = (NOT upper_inf(vigencia))),
EXCLUDE USING gist (cpe_id WITH =, vigencia WITH &&)
```

O `EXCLUDE` precisa da extensão `btree_gist` para combinar `=` (bigint) com `&&` (intervalo) no mesmo índice GiST. Vigências `[)` permitem que um contrato termine exatamente onde o próximo começa. Os `ON DELETE` seguem o significado de cada relação: enlace some com o equipamento (`CASCADE`), mas cliente com contrato e enlace com histórico de métricas não podem ser apagados (`RESTRICT`).

### Particionamento por mês e BRIN

```sql
CREATE TABLE metricas_interface (... PRIMARY KEY (enlace_id, coletado_em))
  PARTITION BY RANGE (coletado_em);
CREATE INDEX metricas_coletado_brin ON metricas_interface
  USING brin (coletado_em) WITH (pages_per_range = 32);
```

As partições mensais são criadas por `criar_particao_mensal(date)`, e uma partição `DEFAULT` segura amostras fora do intervalo. Consultas por período leem só a partição do mês (o teste confere no `EXPLAIN` que outubro e a `DEFAULT` ficam de fora). O BRIN guarda só mínimo e máximo de `coletado_em` por faixa de 32 páginas: funciona porque a coleta chega em ordem cronológica, e o gerador grava os dados nessa ordem.

### Benchmark: EXPLAIN antes e depois do BRIN

Consulta: tráfego de todos os 525 enlaces entre 20:00 e 21:00 de 03/11 (6.300 de 2,1 milhões de linhas da partição de novembro). Sem paralelismo, cada consulta rodada duas vezes e valendo a segunda. Números do [run 49204884643](https://github.com/LucasPaton/postgres-provedor-rede/actions/runs/49204884643), tirados do log (`bench/explain_brin.sql`):

| | Sem índice | Com BRIN |
|---|---|---|
| Plano | `Seq Scan` + `Sort` + `GroupAggregate` | `Bitmap Index Scan` + `Bitmap Heap Scan` + `HashAggregate` |
| Linhas descartadas | 2.110.500 (`Rows Removed by Filter`) | 4.450 (`Rows Removed by Index Recheck`) |
| Buffers | 19.781 (15.423 hit + 4.358 read) | 105 (hit) |
| Execution Time | 79,954 ms | 1,396 ms |

Cerca de 57 vezes mais rápido lendo 188 vezes menos páginas. O BRIN é "lossy" (`Heap Blocks: lossy=101`): marca faixas de páginas, não linhas, por isso o recheck descarta 4.450 linhas vizinhas. Em troca, o tamanho:

| Objeto (soma das partições) | Tamanho |
|---|---|
| Tabela | 342 MB |
| B-tree equivalente em `coletado_em` | 31 MB |
| BRIN com `pages_per_range = 32` | 176 kB |

### CTE recursiva: quem cai junto

```sql
WITH RECURSIVE jusante (equipamento_id, profundidade, trilha) AS (
  SELECT p_raiz, 0, ARRAY[p_raiz]
  UNION ALL
  SELECT e.destino_id, j.profundidade + 1, j.trilha || e.destino_id
  FROM jusante j
  JOIN enlaces e ON e.origem_id = j.equipamento_id
  WHERE e.destino_id <> ALL (j.trilha)   -- não revisita: protege contra anel
)
SELECT DISTINCT ON (j.equipamento_id) ...  -- caminho redundante: fica o mais curto
ORDER BY j.equipamento_id, j.profundidade
```

A `trilha` carrega os ids visitados; no final ela vira texto com os hostnames (`pop-centro > pop-norte > sw-norte-2 > olt-08 > cpe-0512`). Os testes criam um anel (`pop-norte -> pop-centro`) e um segundo pai para uma OLT e conferem que a função termina e não duplica equipamentos. Saída real de `queries/02_abrir_ocorrencia.sql` para um rompimento no `sw-norte-1`:

```text
 equipamentos_afetados | clientes_afetados
-----------------------+-------------------
                   130 |               126
   cliente    | profundidade |            caminho
--------------+--------------+--------------------------------
 Cliente 0257 |            2 | sw-norte-1 > olt-05 > cpe-0257
```

### PL/pgSQL: abrir ocorrência

`abrir_ocorrencia(equipamento, descricao)` valida o equipamento, cria a ocorrência, grava em `ocorrencia_contratos` cada contrato **ativo e vigente agora** a jusante (suspensos e encerrados ficam fora) e devolve o id. A regra "uma ocorrência aberta por equipamento" é um índice único parcial, e a função só traduz o erro:

```sql
CREATE UNIQUE INDEX ocorrencias_uma_aberta_idx ON ocorrencias (equipamento_id)
  WHERE status = 'aberta';
...
EXCEPTION WHEN unique_violation THEN
  RAISE EXCEPTION 'já existe ocorrência aberta para o equipamento %', p_equipamento
    USING ERRCODE = 'unique_violation';
```

### Window functions

**Percentil 95** (`consumo_p95`): o padrão de cobrança de trânsito ordena as amostras de 5 min do período, descarta os 5% mais altos e cobra pelo maior valor restante, separado para download e upload. A amostra é atribuída a quem tinha a CPE contratada naquele instante (`ct.vigencia @> m.coletado_em`):

```sql
greatest(percentile_disc(0.95) WITHIN GROUP (ORDER BY a.down_mbps),
         percentile_disc(0.95) WITHIN GROUP (ORDER BY a.up_mbps)) AS p95,
...
rank() OVER (ORDER BY pc.p95 DESC)
```

O gerador injeta uma rajada de 1 hora no limite do plano na Cliente 0007. Na saída real (`queries/03_consumo_p95.sql`) o pico chega a 490 Mbps num plano de 500, mas o p95 fica em 314,3 Mbps: a rajada some nos 5% descartados. Um teste recalcula o p95 de outro cliente com `row_number()` e `ceil(0.95 * n)` e confere que bate com `percentile_disc`.

**Top N enlaces por dia** (`top_enlaces`): `dense_rank() OVER (PARTITION BY dia ORDER BY utilizacao DESC)` sobre a view materializada, com `lag()` calculado antes do filtro de datas para o primeiro dia do período também ter variação.

**Média móvel e z-score** (`latencia_com_anomalias`): janela por intervalo de tempo, não por número de linhas, então uma coleta perdida não distorce a janela:

```sql
WINDOW w AS (ORDER BY m.coletado_em
             RANGE BETWEEN INTERVAL '2 hours' PRECEDING AND CURRENT ROW
             EXCLUDE CURRENT ROW)
```

`EXCLUDE CURRENT ROW` tira a amostra avaliada da própria média e do próprio desvio. Saída real para o pico injetado na `cpe-0042` (`queries/05_anomalias_latencia.sql`):

```text
      coletado_em       | latencia_ms | media_movel_ms | z_score | anomalia
------------------------+-------------+----------------+---------+----------
 2026-11-03 19:55:00-03 |        4.04 |           3.83 |    0.45 | f
 2026-11-03 20:00:00-03 |      111.42 |           3.86 |  235.75 | t
 2026-11-03 20:05:00-03 |      109.63 |           8.37 |    4.61 | t
 2026-11-03 20:10:00-03 |      100.64 |          12.76 |    2.92 | f
```

A partir de 20:10 o próprio pico já está na janela, o desvio sobe e o z-score cai abaixo de 3. É uma limitação conhecida do z-score em janela móvel (ver Limitações).

### View materializada com REFRESH CONCURRENTLY

```sql
CREATE MATERIALIZED VIEW mv_trafego_diario AS
SELECT enlace_id, (coletado_em AT TIME ZONE 'America/Sao_Paulo')::date AS dia,
       sum(bytes_download) ..., max(greatest(bytes_download, bytes_upload)) AS pico_bytes_amostra, ...
FROM metricas_interface GROUP BY 1, 2
WITH NO DATA;
CREATE UNIQUE INDEX mv_trafego_diario_pk ON mv_trafego_diario (enlace_id, dia);
```

`REFRESH ... CONCURRENTLY` não bloqueia leituras durante a atualização, mas exige um índice único sem predicado e uma view já populada: por isso o gerador faz o primeiro `REFRESH` comum. O fuso fica explícito na expressão do dia para o agregado não depender da configuração da sessão.

### Auditoria genérica em JSONB

Uma função de trigger serve para qualquer tabela com coluna `id`. Grava o usuário da aplicação (`SET app.usuario`) ou, na falta dele, o papel do banco, e calcula quais campos mudaram comparando os dois JSONB:

```sql
coalesce(nullif(current_setting('app.usuario', true), ''), current_user),
...
ARRAY(SELECT n.key FROM jsonb_each(v_depois) n
       WHERE n.value IS DISTINCT FROM v_antes -> n.key ORDER BY n.key)
```

### Row Level Security por revenda

Cada revenda conecta com um papel próprio (`revenda_netvale`, `revenda_fibrasul`, membros do grupo `revenda`):

```sql
CREATE FUNCTION revenda_atual() RETURNS bigint LANGUAGE sql STABLE AS $$
  SELECT id FROM revendas WHERE papel = current_user $$;
CREATE POLICY revenda_ve_seus_clientes ON clientes TO revenda
  USING (revenda_id = revenda_atual());
CREATE POLICY revenda_ve_seus_contratos ON contratos TO revenda
  USING (EXISTS (SELECT 1 FROM clientes c WHERE c.id = contratos.cliente_id));
```

A função é `SECURITY INVOKER` de propósito: com `SECURITY DEFINER`, `current_user` seria o dono da função e a política deixaria de funcionar. Sem `WITH CHECK` explícito, o `USING` também vale para `INSERT`, então a revenda não cadastra cliente em nome de outra (o teste espera o SQLSTATE `42501`). A política de contratos reaproveita a de clientes, porque a subconsulta já passa pelo RLS.

## Como funciona o CI

```mermaid
flowchart LR
    A["push"] --> B["service postgres:16"]
    B --> C["sql/001..007 migrações"]
    C --> D["seed: 4,7 mi amostras"]
    D --> E["tests/*.sql 57 verificações"]
    E --> F["queries/*.sql"]
    F --> G["bench EXPLAIN BRIN"]
    G --> H["artifact saida-ci e resumo do job"]
```

`run_tests.sh` roda tudo com `psql -v ON_ERROR_STOP=1`: qualquer erro de SQL ou verificação falha o job. Cada migração roda em sessão própria (a 001 muda o fuso do banco, que só vale para sessões novas). O job inteiro leva cerca de 1 min 30 s, sendo uns 48 s de geração de dados.

## Stack

| Camada | Tecnologia |
|---|---|
| Banco | PostgreSQL 16 + extensão `btree_gist` |
| Lógica no banco | SQL e PL/pgSQL |
| Testes | SQL puro (`teste.ok` e `teste.espera_erro`, em `tests/00_utilitarios.sql`) |
| CI | GitHub Actions com service container `postgres:16` |
| Local (opcional) | Docker Compose |

## Como rodar

Com Docker (Linux, macOS ou Windows):

```bash
git clone https://github.com/LucasPaton/postgres-provedor-rede.git
cd postgres-provedor-rede
docker compose up -d
docker compose exec db bash /repo/run_tests.sh
```

Contra um PostgreSQL 16 já existente, num banco vazio, usando as variáveis do libpq:

```bash
export PGHOST=localhost PGUSER=postgres PGPASSWORD=postgres PGDATABASE=provedor
bash run_tests.sh            # DIAS=10 bash run_tests.sh gera menos dados
```

As saídas ficam em `saida/`. Os papéis `revenda*` são globais no cluster; a migração só os cria se ainda não existirem. Os testes de análise dependem dos eventos injetados entre 03/11 e 10/11, então precisam do padrão de 31 dias.

## Testes

Cada arquivo em `tests/` roda dentro de `BEGIN ... ROLLBACK`, então os dados ficam intactos. São 57 verificações, por exemplo:

```text
NOTICE:  ok - dois contratos com vigência sobreposta na mesma CPE (EXCLUDE) (23P01 conflicting key value violates exclusion constraint "contratos_cpe_id_vigencia_excl")
NOTICE:  ok - anel na topologia não causa recursão infinita
NOTICE:  ok - revenda cadastrando cliente em nome de outra revenda (42501 new row violates row-level security policy for table "clientes")
NOTICE:  ok - consulta de um dia lê só a partição do mês (partition pruning)
NOTICE:  ok - percentile_disc(0.95) confere com o cálculo manual (271.7 Mbps)
```

Os erros esperados são conferidos pelo SQLSTATE, não pela mensagem.

## Estrutura do projeto

```text
sql/                 migrações numeradas (001 tipos ... 007 análises)
seed/gerar_dados.sql gerador de dados sintéticos com generate_series
tests/               verificações em SQL puro
queries/             consultas de exemplo comentadas
bench/               EXPLAIN (ANALYZE, BUFFERS) antes e depois do BRIN
run_tests.sh         roda tudo na ordem e grava saida/
.github/workflows/   CI
docker-compose.yml   banco local opcional
```

## Decisões técnicas

- **BRIN em vez de B-tree em `coletado_em`**: 176 kB contra 31 MB para o mesmo dado, e custo de manutenção quase nulo na inserção. Custo: depende da ordem física; dados gravados fora de ordem (coletor reenviando atraso) degradam o índice e exigem `brin_summarize_new_values` ou reorganização.
- **Particionar por mês em vez de uma tabela única**: descartar um mês antigo vira `DROP`/`DETACH` de partição em vez de um `DELETE` gigante, e a consulta por período lê só o mês. Custo: a PK precisa incluir `coletado_em`, e alguém precisa criar as partições futuras (aqui a função `criar_particao_mensal`; em produção, um agendamento ou `pg_partman`).
- **FK composta em vez de trigger para "contrato aponta para CPE"**: a regra fica declarativa e aparece no catálogo. Custo: uma coluna `cpe_tipo` constante em cada contrato.
- **FK das métricas para enlaces mesmo com 4,7 milhões de linhas**: protege o histórico (`RESTRICT`). Custo: cada inserção faz uma checagem de integridade, o que pesa na carga em massa; num coletor de alto volume eu mediria antes de manter.
- **Lógica analítica em funções SQL em vez de consultas soltas**: dá para testar e reaproveitar num painel. Custo: mudar a regra exige migração.

## Limitações

- O impacto de queda considera **qualquer** caminho a jusante como afetado. Com redundância real (um equipamento com dois pais), ele continuaria no ar pelo outro caminho; tratar isso exigiria calcular alcançabilidade a partir dos POPs sem o nó que caiu.
- O tráfego sintético não é consistente entre camadas: a soma das CPEs de uma OLT não bate com o enlace da OLT. Cada enlace tem um fator de carga fixo e uma curva diária própria.
- O z-score em janela móvel detecta o início de uma anomalia, mas se dilui quando ela dura: no exemplo, só as duas primeiras amostras do pico passam de 3. Alternativas seriam mediana e MAD, ou uma linha de base de dias anteriores no mesmo horário.
- O domínio `documento` valida só o formato (11 ou 14 dígitos), não o dígito verificador de CPF/CNPJ.
- As métricas usam intervalo fixo de 5 min (o 300 está nas fórmulas de Mbps). Coletas com intervalo variável precisariam guardar a duração da amostra.
- No benchmark, a partição de novembro (155 MB) é maior que o `shared_buffers` padrão do container (128 MB), então parte das páginas do `Seq Scan` vem do cache do sistema operacional (`read=4358`). Os tempos são do runner do GitHub e variam entre execuções; a contagem de buffers é a medida mais estável.

## Autor

Lucas Paton — [LinkedIn](https://www.linkedin.com/in/lucas-paton-120620268) · [GitHub](https://github.com/LucasPaton)

## Licença

[MIT](LICENSE)
