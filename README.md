<p align="center"><img src="docs/banner.svg" width="100%" alt="postgres-provedor-rede: banco de um provedor com particionamento, CTE recursiva e RLS"></p>

<p align="center">
  <a href="https://github.com/LucasPaton/postgres-provedor-rede/actions/workflows/ci.yml"><img src="https://github.com/LucasPaton/postgres-provedor-rede/actions/workflows/ci.yml/badge.svg" alt="CI"></a>
  <img src="https://img.shields.io/badge/PostgreSQL%2016-0E1E33?style=flat-square&logo=postgresql&logoColor=7DB3E8" alt="PostgreSQL 16">
  <img src="https://img.shields.io/badge/PL%2FpgSQL%20e%20SQL%20puro-0E1E33?style=flat-square" alt="PL/pgSQL e SQL puro">
  <img src="https://img.shields.io/badge/4,7%20mi%20amostras-0E1E33?style=flat-square" alt="4,7 milhões de amostras">
  <a href="LICENSE"><img src="https://img.shields.io/badge/licen%C3%A7a%20MIT-0E1E33?style=flat-square" alt="Licença MIT"></a>
</p>

# Banco de dados de provedor (PostgreSQL 16)

**"Caiu esta OLT, quem ficou sem internet?" respondido com uma CTE recursiva, e o resto da operação também, só com PostgreSQL.**
Cadastro, topologia da rede em grafo e 4,7 milhões de amostras de tráfego de um provedor fictício, com 57 verificações
em SQL puro e o ganho do índice medido no GitHub Actions a cada push.

**[Modelo de dados](docs/modelo.md) · [Recursos um por um](docs/recursos.md) · [Como rodar](#como-rodar) · [Último run do CI](https://github.com/LucasPaton/postgres-provedor-rede/actions/workflows/ci.yml)**

![Topologia de exemplo: o rompimento no sw-norte-1 derruba olt-05, olt-06 e 128 CPEs](docs/topologia.svg)

## Visão geral

Trabalho com operação de rede num provedor, e as perguntas do dia a dia viram consultas: "caiu esta OLT, quem ficou sem internet?", "quanto este cliente consumiu no percentil 95?", "qual enlace está no limite?". Este projeto responde essas perguntas só com PostgreSQL, sobre um banco com 4,7 milhões de amostras de tráfego gerado por `generate_series`. Cada recurso usado tem um teste que prova que ele funciona, e o ganho do índice é medido no CI, não estimado.

O gerador monta a rede acima (os enlaces são um grafo dirigido do núcleo para o cliente):

| Objeto | Quantidade |
|---|---|
| Equipamentos | 526 (2 POPs, 4 switches, 8 OLTs, 512 CPEs) |
| Enlaces | 525 |
| Clientes / contratos | 576 / 576 (512 vigentes, 64 encerrados) |
| Amostras em `metricas_interface` | 4.687.200 (31 dias, 1 a cada 5 min por enlace) |
| Linhas em `mv_trafego_diario` | 16.275 |

## O que o projeto demonstra

- **Constraints que o banco garante sozinho**: domínios, enums, FK composta, `EXCLUDE` com `tstzrange` e `ON DELETE` pensado caso a caso.
- **Particionamento por mês e BRIN**: consulta de 1 hora cerca de 57 vezes mais rápida, com índice de 176 kB.
- **CTE recursiva e PL/pgSQL**: `abrir_ocorrencia` acha tudo a jusante de uma falha, resistindo a anel e caminho redundante.
- **Window functions**: cobrança por percentil 95, top N enlaces por dia e z-score de latência em janela por intervalo.
- **Auditoria e segurança**: trigger genérico em JSONB e Row Level Security por revenda.
- **View materializada** com `REFRESH ... CONCURRENTLY`.

Cada item, com o SQL e a saída real, está em **[docs/recursos.md](docs/recursos.md)**. O modelo completo (diagrama ER) está em **[docs/modelo.md](docs/modelo.md)**.

## Arquitetura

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

### Stack

| Camada | Tecnologia |
|---|---|
| Banco | PostgreSQL 16 + extensão `btree_gist` |
| Lógica no banco | SQL e PL/pgSQL |
| Testes | SQL puro (`teste.ok` e `teste.espera_erro`, em `tests/00_utilitarios.sql`) |
| CI | GitHub Actions com service container `postgres:16` |
| Local (opcional) | Docker Compose |

### Estrutura do projeto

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

## Testes e CI

Cada arquivo em `tests/` roda dentro de `BEGIN ... ROLLBACK`, então os dados ficam intactos. São 57 verificações, por exemplo:

```text
NOTICE:  ok - dois contratos com vigência sobreposta na mesma CPE (EXCLUDE) (23P01 conflicting key value violates exclusion constraint "contratos_cpe_id_vigencia_excl")
NOTICE:  ok - anel na topologia não causa recursão infinita
NOTICE:  ok - revenda cadastrando cliente em nome de outra revenda (42501 new row violates row-level security policy for table "clientes")
NOTICE:  ok - consulta de um dia lê só a partição do mês (partition pruning)
NOTICE:  ok - percentile_disc(0.95) confere com o cálculo manual (271.7 Mbps)
```

Os erros esperados são conferidos pelo SQLSTATE, não pela mensagem.

### Benchmark: EXPLAIN antes e depois do BRIN

![Benchmark: sem índice 79,954 ms e 19.781 buffers; com BRIN 1,396 ms e 105 buffers](docs/brin-benchmark.svg)

Números do [run 49204884643](https://github.com/LucasPaton/postgres-provedor-rede/actions/runs/49204884643) (`bench/explain_brin.sql`); planos e tamanhos em [docs/recursos.md](docs/recursos.md#benchmark-explain-antes-e-depois-do-brin).

## Decisões técnicas

- **BRIN em vez de B-tree em `coletado_em`**: 176 kB contra 31 MB para o mesmo dado, e custo de manutenção quase nulo na inserção. Custo: depende da ordem física; dados gravados fora de ordem (coletor reenviando atraso) degradam o índice e exigem `brin_summarize_new_values` ou reorganização.
- **Particionar por mês em vez de uma tabela única**: descartar um mês antigo vira `DROP`/`DETACH` de partição em vez de um `DELETE` gigante, e a consulta por período lê só o mês. Custo: a PK precisa incluir `coletado_em`, e alguém precisa criar as partições futuras (aqui a função `criar_particao_mensal`; em produção, um agendamento ou `pg_partman`).
- **FK composta em vez de trigger para "contrato aponta para CPE"**: a regra fica declarativa e aparece no catálogo. Custo: uma coluna `cpe_tipo` constante em cada contrato.
- **FK das métricas para enlaces mesmo com 4,7 milhões de linhas**: protege o histórico (`RESTRICT`). Custo: cada inserção faz uma checagem de integridade, o que pesa na carga em massa; num coletor de alto volume eu mediria antes de manter.
- **Lógica analítica em funções SQL em vez de consultas soltas**: dá para testar e reaproveitar num painel. Custo: mudar a regra exige migração.

## Limitações e próximos passos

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
