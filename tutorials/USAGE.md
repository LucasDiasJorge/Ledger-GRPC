# USAGE: chamando o serviço via gRPC

Este documento é a referência prática de todas as RPCs expostas pelo serviço, com exemplos prontos
para `grpcurl`.

O servidor roda gRPC em `0.0.0.0:50051`. Suba-o a partir da **raiz do repositório**:

```bash
cargo run --release --bin blockchain-grpc
```

> **Não existe mais proxy HTTP/REST neste repositório.** Versões antigas desta documentação
> descreviam um binário `http_proxy` (Axum) que convertia JSON/HTTP em gRPC, permitindo usar cURL e
> Postman. Esse binário foi removido — o arquivo `code/src/bin/http_proxy.rs` não existe, embora
> [code/Cargo.toml](../code/Cargo.toml) ainda declare um `[[bin]]` apontando para ele (é por isso que
> `cargo build` sem `--bin` falha). Para consumir o serviço hoje, use gRPC: `grpcurl`, o cliente de
> exemplo, ou um cliente gerado a partir do `.proto` na sua linguagem preferida.
>
> Se você precisa de REST/Postman, as opções são gerar um gateway (grpc-gateway/Envoy) ou escrever um
> cliente HTTP próprio — nada disso está incluído no projeto.

---

## 1) Preparando o `grpcurl`

Instalação:

```bash
# Ubuntu/Debian/WSL
sudo apt update
sudo apt install -y grpcurl

# Qualquer sistema com Go
go install github.com/fullstorydev/grpcurl/cmd/grpcurl@latest
```

### Reflection não está habilitada

O servidor **não** registra o serviço de reflection do gRPC, então `grpcurl -plaintext
localhost:50051 list` retorna erro. Aponte o `grpcurl` diretamente para o arquivo `.proto`:

```bash
# Listar os serviços descritos no .proto
grpcurl -plaintext -import-path code/proto -proto blockchain.proto \
  localhost:50051 list

# Listar os métodos do serviço
grpcurl -plaintext -import-path code/proto -proto blockchain.proto \
  localhost:50051 list blockchain.BlockchainService

# Descrever uma mensagem
grpcurl -plaintext -import-path code/proto -proto blockchain.proto \
  localhost:50051 describe blockchain.AddBlockRequest
```

Nas chamadas de RPC abaixo os flags `-import-path`/`-proto` são opcionais (o `grpcurl` consegue
serializar a requisição a partir do JSON), mas incluí-los dá mensagens de erro melhores quando o
payload está errado.

Todos os comandos assumem que você está na raiz do repositório, já que `code/proto` é um caminho
relativo.

---

## 2) Referência das RPCs

O contrato completo está em [code/proto/blockchain.proto](../code/proto/blockchain.proto).

| RPC | O que faz | Fonte dos dados |
| --- | --- | --- |
| `CreateGraph` | Cria um grafo novo com bloco gênesis | cache + repositório |
| `ListGraphs` | Lista todos os grafos | cache em memória |
| `GetGraphInfo` | Metadados e validade de um grafo | cache em memória |
| `AddBlock` | Minera e persiste um bloco | cache + repositório |
| `GetBlock` | Busca um bloco por hash | repositório (RocksDB) |
| `GetLatestBlock` | Último bloco de um grafo | repositório (RocksDB) |
| `GetBlockRange` | Blocos por faixa de altura | repositório (RocksDB) |
| `VerifyGraph` | Valida a integridade de um grafo | cache em memória |
| `CrossValidateGraphs` | Valida todos os grafos de uma vez | cache em memória |

**Atenção à coluna "fonte dos dados".** O serviço mantém duas fontes de verdade: um cache em memória
(`HashMap<String, BlockchainGraph>`) e o repositório RocksDB. O cache só é preenchido por
`initialize()`, no startup, e por `CreateGraph`. Um grafo que existe em disco mas não está no cache
responde `Graph not found` nas RPCs que leem do cache — reinicie o servidor para reidratá-lo.

### Convenções de resposta

Falhas de domínio **não** viram erro gRPC. Os handlers retornam `Ok` com `success: false` e uma
`message` explicando o problema. Um status de erro gRPC só aparece em falhas de transporte.

---

### 2.1 `CreateGraph`

Cria um grafo, minera e persiste o bloco gênesis.

```bash
grpcurl -plaintext -d '{
  "graph_id": "transactions",
  "graph_type": 0,
  "description": "Financial transactions"
}' localhost:50051 blockchain.BlockchainService/CreateGraph
```

Valores de `graph_type` (enum `GraphType`):

| Valor | Nome | Uso pretendido |
| --- | --- | --- |
| `0` | `TRANSACTION` | Transações financeiras |
| `1` | `IDENTITY` | Identidade e autenticação |
| `2` | `ASSET` | Posse e transferência de ativos |
| `3` | `AUDIT` | Logs de auditoria e compliance |
| `4` | `CUSTOM` | Dados específicos da aplicação |

Qualquer valor fora de `0..=3` cai em `CUSTOM` (`GraphType::from_i32`).

A dificuldade do Proof-of-Work é **fixa em `2`** no código (`handle_create_graph`); o campo
`blockchain.default_difficulty` do [config.json](../config.json) não é lido. A dificuldade fica
gravada no grafo e é usada na validação, então grafos antigos preservam a dificuldade com que foram
criados.

Criar um `graph_id` que já existe retorna `success: false` com `Graph '<id>' already exists`.

---

### 2.2 `ListGraphs`

```bash
grpcurl -plaintext -d '{}' localhost:50051 blockchain.BlockchainService/ListGraphs
```

Retorna `graph_id`, `graph_type`, `total_blocks` e `description` de cada grafo do cache.

---

### 2.3 `GetGraphInfo`

```bash
grpcurl -plaintext -d '{"graph_id":"transactions"}' \
  localhost:50051 blockchain.BlockchainService/GetGraphInfo
```

Além dos metadados, devolve `latest_hash`, `created_at` e `is_valid` — este último roda a validação
da cadeia inteira no momento da chamada.

---

### 2.4 `AddBlock`

Minera um bloco (PoW) e o persiste. É a chamada mais cara: em build debug pode demorar bastante.

```bash
grpcurl -plaintext -d '{
  "graph_id": "transactions",
  "data": "{\"from\":\"Alice\",\"to\":\"Bob\",\"amount\":100}",
  "cross_references": []
}' localhost:50051 blockchain.BlockchainService/AddBlock
```

- `data` é uma **string** no protocolo. Para enviar JSON como payload, mande-o escapado (como acima).
- `cross_references` é uma lista de hashes de blocos de **outros** grafos. Veja a seção 3.
- `previous_hash`, `timestamp`, `nonce` e `height` são preenchidos pelo servidor — não os envie.

A resposta traz o bloco já minerado, incluindo o `hash` final. Guarde esse hash se quiser
referenciá-lo depois.

---

### 2.5 `GetBlock`

Busca por hash, lendo direto do RocksDB.

```bash
grpcurl -plaintext -d '{
  "graph_id": "transactions",
  "hash": "00a1b2c3..."
}' localhost:50051 blockchain.BlockchainService/GetBlock
```

---

### 2.6 `GetLatestBlock`

```bash
grpcurl -plaintext -d '{"graph_id":"transactions"}' \
  localhost:50051 blockchain.BlockchainService/GetLatestBlock
```

---

### 2.7 `GetBlockRange`

Faixa de alturas, inclusiva nas duas pontas. O bloco gênesis é a altura `0`.

```bash
grpcurl -plaintext -d '{
  "graph_id": "transactions",
  "start_height": 0,
  "end_height": 5
}' localhost:50051 blockchain.BlockchainService/GetBlockRange
```

---

### 2.8 `VerifyGraph`

Revalida a cadeia de um grafo. Para cada bloco a partir do índice 1, `BlockchainGraph::is_valid`
confere quatro coisas:

1. o hash do bloco bate com o recálculo (`Block::is_valid`);
2. `previous_hash` aponta para o hash do bloco anterior;
3. o hash satisfaz a dificuldade do grafo;
4. `height` é exatamente `anterior + 1`.

```bash
grpcurl -plaintext -d '{"graph_id":"transactions"}' \
  localhost:50051 blockchain.BlockchainService/VerifyGraph
```

Retorna `is_valid` (booleano) e uma `message`.

> **Atenção:** o campo `errors` existe no `.proto`, mas o handler sempre devolve uma lista **vazia** —
> `errors: vec![]`, tanto no caso válido quanto no inválido. Não dá para descobrir *qual* bloco
> quebrou por essa RPC; só se a cadeia está íntegra ou não. Preencher esse campo é uma boa primeira
> contribuição ao projeto.
>
> Note também que o bloco gênesis (índice 0) não é verificado: o laço começa em 1.

---

### 2.9 `CrossValidateGraphs`

Valida todos os grafos do cache de uma vez, em duas passadas:

1. `is_valid()` em cada grafo (as mesmas quatro checagens de `VerifyGraph`);
2. `validate_cross_references()` em cada grafo — para cada `cross_reference` não vazia, procura o
   hash na cadeia de **algum outro** grafo do cache. Se não achar, a validação falha.

```bash
grpcurl -plaintext -d '{}' localhost:50051 blockchain.BlockchainService/CrossValidateGraphs
```

Retorna `all_valid` e um mapa `graph_statuses` de `graph_id` → booleano.

> **Sutileza importante:** `graph_statuses` reflete **apenas a primeira passada** (a integridade da
> cadeia). As falhas de cross-reference derrubam o `all_valid` global, mas não aparecem no mapa por
> grafo. Ou seja: é possível receber `all_valid: false` com todos os grafos marcados `true` — isso
> significa que alguma cross-reference está apontando para um hash inexistente.

---

## 3) Fluxo completo com cross-references

O ponto central do projeto: um bloco em um grafo pode ancorar hashes de blocos de outros grafos.

```bash
# 1. Criar dois grafos
grpcurl -plaintext -d '{"graph_id":"transactions","graph_type":0,"description":"Transações"}' \
  localhost:50051 blockchain.BlockchainService/CreateGraph

grpcurl -plaintext -d '{"graph_id":"identity","graph_type":1,"description":"Identidades"}' \
  localhost:50051 blockchain.BlockchainService/CreateGraph

# 2. Adicionar um bloco em transactions e anotar o hash retornado
grpcurl -plaintext -d '{
  "graph_id": "transactions",
  "data": "{\"from\":\"Alice\",\"to\":\"Bob\",\"amount\":100}"
}' localhost:50051 blockchain.BlockchainService/AddBlock

# 3. Referenciar esse hash a partir do grafo de identidade
grpcurl -plaintext -d '{
  "graph_id": "identity",
  "data": "{\"user\":\"Alice\",\"verified\":true}",
  "cross_references": ["<hash_do_passo_2>"]
}' localhost:50051 blockchain.BlockchainService/AddBlock

# 4. Validar tudo
grpcurl -plaintext -d '{}' localhost:50051 blockchain.BlockchainService/CrossValidateGraphs
```

As `cross_references` entram no cálculo do hash do bloco, então alterar uma delas depois quebra a
cadeia — é exatamente esse o mecanismo de amarração entre grafos.

O script [scripts/test_grpc.sh](../scripts/test_grpc.sh) executa um roteiro parecido cobrindo todas
as RPCs.

---

## 4) Cliente de exemplo em Rust

Com o servidor rodando, em outro terminal:

```bash
cargo run --example client_example
```

O código está em [code/examples/client_example.rs](../code/examples/client_example.rs) e é o melhor
ponto de partida para escrever um cliente próprio: ele cria grafos, adiciona blocos com e sem
cross-references, verifica integridade e roda a validação cruzada.

---

## 5) Brief da implementação

- Rust com **Tonic (gRPC)**, **RocksDB** para persistência e arquitetura **multi-graph**.
- Cada grafo é uma blockchain independente com propósito próprio (Transaction, Identity, Asset,
  Audit, Custom).
- Blocos usam **SHA-256** sobre `previous_hash + timestamp + data + nonce + height + graph_id +
  cross_references`, com **Proof-of-Work** por zeros à esquerda.
- Camadas estritamente unidirecionais: `infrastructure` → `application` → `domain`.
- Padrões: **Repository** (persistência), **Strategy** (validação), **Adapter** (RocksDB), e
  mapeamento domínio ↔ protobuf na camada de aplicação.

### Arquivos-chave

| Caminho | Papel |
| --- | --- |
| [code/proto/blockchain.proto](../code/proto/blockchain.proto) | Contrato gRPC (fonte da verdade) |
| [code/src/domain/](../code/src/domain/) | `Block`, `BlockchainGraph`, traits — lógica pura, sem I/O |
| [code/src/application/services/blockchain_service.rs](../code/src/application/services/blockchain_service.rs) | Todos os `handle_*`; é aqui que a lógica de requisição vive |
| [code/src/infrastructure/grpc/server.rs](../code/src/infrastructure/grpc/server.rs) | Impl do trait tonic — só delega para os `handle_*` |
| [code/src/infrastructure/persistence/](../code/src/infrastructure/persistence/) | Repositório + adapter RocksDB |
| [code/src/main.rs](../code/src/main.rs) | Boot do processo (veja [EXPLICACAO_MAIN.md](EXPLICACAO_MAIN.md)) |

Os `use_cases` em [code/src/application/use_cases/](../code/src/application/use_cases/)
(`AddBlockUseCase`, `VerifyGraphsUseCase`) **não estão ligados a nenhuma RPC** — o caminho gRPC passa
direto por eles. Mexer neles não muda nada em runtime.

---

## 6) Dicas

- Use `--release`. A mineração é CPU-bound e domina o tempo de resposta do `AddBlock`.
- Logs: `RUST_LOG=blockchain_grpc=debug` (no PowerShell, `$env:RUST_LOG="blockchain_grpc=debug"`).
  Note o **underscore** — é o nome do target de biblioteca, não do pacote.
- Sempre rode da raiz do repositório. De dentro de `code/`, o servidor cria um `config.json` e um
  banco RocksDB separados.
- Sem TLS e sem autenticação: não exponha a porta 50051 diretamente na internet.
- Para debugar o conteúdo do banco, use `GetBlockRange` em vez de abrir o RocksDB por fora — o
  servidor mantém o banco aberto com lock exclusivo.
