#!/usr/bin/env bash
# Aplica as migrações, gera os dados, roda os testes, as consultas de exemplo
# e o benchmark. Conexão pelas variáveis padrão do libpq (PGHOST, PGUSER...).
# Saídas em saida/.
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p saida/consultas

psql_() { psql -X -q -v ON_ERROR_STOP=1 "$@"; }

echo "== Migrações"
for f in sql/*.sql; do
  echo "-> $f"
  psql_ -f "$f" >/dev/null   # um psql por arquivo: cada um abre sessão nova
done

echo "== Dados sintéticos (dias=${DIAS:-31})"
inicio=$(date +%s)
psql_ -v dias="${DIAS:-31}" -f seed/gerar_dados.sql | tee saida/seed.txt
echo "seed em $(( $(date +%s) - inicio ))s" | tee -a saida/seed.txt

echo "== Testes"
for f in tests/*.sql; do
  echo "-> $f"
  psql_ -f "$f" >/dev/null   # os resultados vêm nas NOTICEs (stderr)
done 2>&1 | tee saida/testes.txt
echo "$(grep -c '^psql:.*NOTICE:  ok - ' saida/testes.txt) verificações ok" | tee -a saida/testes.txt

echo "== Consultas de exemplo"
for f in queries/*.sql; do
  echo "-> $f"
  psql_ -f "$f" > "saida/consultas/$(basename "$f" .sql).txt"
done

echo "== Benchmark EXPLAIN"
psql_ -f bench/explain_brin.sql | tee saida/explain_brin.txt
