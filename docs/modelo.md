# Modelo de dados

[← voltar ao README](../README.md)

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
