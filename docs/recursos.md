# Recursos do PostgreSQL, um por um

[← voltar ao README](../README.md)

Cada recurso tem um teste em `tests/` que prova que ele funciona. Os números e saídas abaixo são do CI.

## Constraints que o banco garante

Um contrato tem que apontar para uma CPE, não para uma OLT. `CHECK` não enxerga outra tabela, então a regra vira uma FK composta contra `UNIQUE (id, tipo)` em `equipamentos`. E a mesma CPE não pode estar em dois contratos ao mesmo tempo:

```sql
cpe_tipo tipo_equipamento NOT NULL DEFAULT 'cpe' CHECK (cpe_tipo = 'cpe'),
vigencia tstzrange NOT NULL DEFAULT tstzrange(now(), NULL),
FOREIGN KEY (cpe_id, cpe_tipo) REFERENCES equipamentos (id, tipo) ON DELETE RESTRICT,
CHECK ((status = 'encerrado') = (NOT upper_inf(vigencia))),
EXCLUDE USING gist (cpe_id WITH =, vigencia WITH &&)
```

O `EXCLUDE` precisa da extensão `btree_gist` para combinar `=` (bigint) com `&&` (intervalo) no mesmo índice GiST. Vigências `[)` permitem que um contrato termine exatamente onde o próximo começa. Os `ON DELETE` seguem o significado de cada relação: enlace some com o equipamento (`CASCADE`), mas cliente com contrato e enlace com histórico de métricas não podem ser apagados (`RESTRICT`).

## Particionamento por mês e BRIN

```sql
CREATE TABLE metricas_interface (... PRIMARY KEY (enlace_id, coletado_em))
  PARTITION BY RANGE (coletado_em);
CREATE INDEX metricas_coletado_brin ON metricas_interface
  USING brin (coletado_em) WITH (pages_per_range = 32);
```

As partições mensais são criadas por `criar_particao_mensal(date)`, e uma partição `DEFAULT` segura amostras fora do intervalo. Consultas por período leem só a partição do mês (o teste confere no `EXPLAIN` que outubro e a `DEFAULT` ficam de fora). O BRIN guarda só mínimo e máximo de `coletado_em` por faixa de 32 páginas: funciona porque a coleta chega em ordem cronológica, e o gerador grava os dados nessa ordem.

## Benchmark: EXPLAIN antes e depois do BRIN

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

## CTE recursiva: quem cai junto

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

## PL/pgSQL: abrir ocorrência

`abrir_ocorrencia(equipamento, descricao)` valida o equipamento, cria a ocorrência, grava em `ocorrencia_contratos` cada contrato **ativo e vigente agora** a jusante (suspensos e encerrados ficam fora) e devolve o id. A regra "uma ocorrência aberta por equipamento" é um índice único parcial, e a função só traduz o erro:

```sql
CREATE UNIQUE INDEX ocorrencias_uma_aberta_idx ON ocorrencias (equipamento_id)
  WHERE status = 'aberta';
...
EXCEPTION WHEN unique_violation THEN
  RAISE EXCEPTION 'já existe ocorrência aberta para o equipamento %', p_equipamento
    USING ERRCODE = 'unique_violation';
```

## Window functions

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

## View materializada com REFRESH CONCURRENTLY

```sql
CREATE MATERIALIZED VIEW mv_trafego_diario AS
SELECT enlace_id, (coletado_em AT TIME ZONE 'America/Sao_Paulo')::date AS dia,
       sum(bytes_download) ..., max(greatest(bytes_download, bytes_upload)) AS pico_bytes_amostra, ...
FROM metricas_interface GROUP BY 1, 2
WITH NO DATA;
CREATE UNIQUE INDEX mv_trafego_diario_pk ON mv_trafego_diario (enlace_id, dia);
```

`REFRESH ... CONCURRENTLY` não bloqueia leituras durante a atualização, mas exige um índice único sem predicado e uma view já populada: por isso o gerador faz o primeiro `REFRESH` comum. O fuso fica explícito na expressão do dia para o agregado não depender da configuração da sessão.

## Auditoria genérica em JSONB

Uma função de trigger serve para qualquer tabela com coluna `id`. Grava o usuário da aplicação (`SET app.usuario`) ou, na falta dele, o papel do banco, e calcula quais campos mudaram comparando os dois JSONB:

```sql
coalesce(nullif(current_setting('app.usuario', true), ''), current_user),
...
ARRAY(SELECT n.key FROM jsonb_each(v_depois) n
       WHERE n.value IS DISTINCT FROM v_antes -> n.key ORDER BY n.key)
```

## Row Level Security por revenda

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
