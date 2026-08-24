# Explicação do arquivo `code/src/main.rs`

Este documento explica, em detalhe, o que acontece durante a execução do binário principal do serviço
(função `main`). O objetivo é deixar claro o fluxo de inicialização, os componentes envolvidos e o
porquê de cada etapa.

Arquivo comentado: [code/src/main.rs](../code/src/main.rs).

## Visão geral

A `main` faz o boot do serviço gRPC de blockchain. Em linhas gerais, ela:

- Inicializa o sistema de logs/telemetria (`tracing`) com suporte a `RUST_LOG`.
- Carrega as configurações a partir de um arquivo JSON (`config.json`).
- Garante o diretório de dados, abre o RocksDB e instancia o repositório.
- Constrói o serviço de aplicação e reidrata os grafos já persistidos.
- Sobe o servidor gRPC escutando no endereço configurado.

Tudo isso é assíncrono e roda sobre o runtime do Tokio.

> **Rode sempre a partir da raiz do repositório.** Tanto `config.json` quanto o diretório
> `./data/blockchain` são caminhos **relativos ao diretório de trabalho**. Rodar `cargo` de dentro de
> `code/` faz o processo criar um segundo `config.json` e um segundo banco RocksDB, sem nenhum aviso.

## Código comentado (passo a passo)

### 1) Imports e alias

```rust
use std::sync::Arc;
use blockchain_grpc::{BlockchainServiceImpl, Settings};
use blockchain_grpc::infrastructure::persistence::{BlockchainRepositoryImpl, RocksDbAdapter};
```

- `Arc` é um ponteiro de contagem de referências thread-safe. Usamos para compartilhar instâncias
  (repositório/serviço) entre as tasks assíncronas do servidor gRPC sem copiar estado.
- `blockchain_grpc` é o **target de biblioteca** (com underscore), enquanto o pacote e o binário se
  chamam `blockchain-grpc` (com hífen). Essa diferença importa na hora de filtrar logs com
  `RUST_LOG`.
- `BlockchainServiceImpl` e `Settings` são reexportados em [code/src/lib.rs](../code/src/lib.rs),
  o que encurta os caminhos de import aqui.

### 2) Runtime assíncrono

```rust
#[tokio::main]
async fn main() -> Result<(), Box<dyn std::error::Error>> {
```

- `#[tokio::main]` cria o runtime do Tokio e transforma `main` em uma função `async`. Todo o servidor
  gRPC e o I/O assíncrono dependem desse runtime.
- O retorno é `Result<(), Box<dyn Error>>` — é a convenção de erro usada em todo o projeto, apesar de
  `thiserror` e `anyhow` estarem na lista de dependências (`anyhow` só é usado pelo exemplo).

### 3) Inicialização de logs (tracing)

```rust
tracing_subscriber::fmt()
    .with_env_filter(
        tracing_subscriber::EnvFilter::try_from_default_env()
            .unwrap_or_else(|_| tracing_subscriber::EnvFilter::new("info")),
    )
    .init();
```

- Configura o subscriber do `tracing` (logs estruturados).
- Se `RUST_LOG` estiver definida, ela dita o nível de log; caso contrário, usa `info`.
- Exemplos úteis: `RUST_LOG=debug`, `RUST_LOG=blockchain_grpc=trace,tokio=info`.

### 4) Mensagem de boot

```rust
tracing::info!("🔗 Starting Blockchain gRPC Service");
```

- Sinaliza o início do processo, facilitando o troubleshooting. As mensagens de log do projeto usam
  prefixos com emoji por convenção.

### 5) Carregar configurações

```rust
let settings = Settings::load("config.json")?;
tracing::info!("⚙️  Configuration loaded");
```

- Lê `config.json` **no diretório de trabalho atual** e materializa a struct `Settings`
  ([code/src/config/settings.rs](../code/src/config/settings.rs)).
- **Importante:** se o arquivo não existir, isso **não** é um erro. `Settings::load` cai nos valores
  de `Settings::default()` (host `0.0.0.0`, porta `50051`, dificuldade `2`, `max_block_size` de 1 MB,
  `data_dir` em `./data/blockchain`) e **grava** o arquivo em disco. O `?` só propaga erro se o
  arquivo existir e o JSON estiver malformado, ou se a gravação do padrão falhar.
- É esse comportamento que faz uma execução a partir de `code/` criar silenciosamente um
  `code/config.json` novo em vez de reclamar.
- Nem todos os campos são consumidos: `blockchain.default_difficulty` e `blockchain.max_block_size`
  são lidos para dentro da struct, mas **nada no código os usa** hoje. A dificuldade do PoW está
  fixada em `2` dentro de `handle_create_graph`.

### 6) Preparar armazenamento (RocksDB)

```rust
std::fs::create_dir_all(&settings.storage.data_dir)?;
let db = Arc::new(RocksDbAdapter::new(&settings.storage.data_dir)?);
tracing::info!("💾 Storage initialized at {}", settings.storage.data_dir);
```

- Garante que o diretório de dados exista (`create_dir_all` é idempotente).
- Abre o `RocksDbAdapter`
  ([rocksdb_adapter.rs](../code/src/infrastructure/persistence/rocksdb_adapter.rs)), que encapsula as
  operações cruas de `put`/`get`/prefix-scan.
- Envolve o adaptador em `Arc` para compartilhamento seguro entre múltiplas tasks.
- O RocksDB abre o diretório com **lock exclusivo**: uma segunda instância do servidor apontando para
  o mesmo `data_dir` falha aqui.

### 7) Repositório de blockchain

```rust
let repository = Arc::new(BlockchainRepositoryImpl::new(db));
```

- Cria o repositório ([repository.rs](../code/src/infrastructure/persistence/repository.rs)) que
  traduz domínio → chaves RocksDB e serializa com `bincode`.
- O esquema de chaves é:

```text
block:{graph_id}:{height:020}   → bincode Block
block_hash:{graph_id}:{hash}    → height (u64 LE)
latest:{graph_id}               → height (u64 LE)
graph:{graph_id}                → bincode BlockchainGraph (sem a cadeia)
graph_list                      → bincode Vec<String>
```

- Note o `graph:{graph_id}`: o campo `chain` de `BlockchainGraph` é `#[serde(skip)]`, então os
  metadados persistidos **nunca** contêm blocos. Os blocos são gravados individualmente e remontados
  depois — é exatamente o que a etapa seguinte faz.

### 8) Serviço de aplicação e reidratação

```rust
let service = Arc::new(BlockchainServiceImpl::new(repository));
service.initialize().await?;
tracing::info!("✅ Service initialized successfully");
```

- `BlockchainServiceImpl`
  ([blockchain_service.rs](../code/src/application/services/blockchain_service.rs)) é onde vive todo
  o tratamento de requisição. Ele guarda o `Arc<dyn BlockchainRepository>` e um cache em memória:
  `Arc<RwLock<HashMap<String, BlockchainGraph>>>`.
- `initialize()` **não** cria grafos padrão. Ela reconstrói o cache a partir do disco:
  1. `repository.list_graphs()` traz os metadados de todos os grafos.
  2. Para cada grafo, busca o último bloco (`get_latest_block`) para descobrir a altura máxima.
  3. Lê a faixa `0..=latest.height` com `get_blocks_range` e chama `graph.load_blocks(blocks)`,
     recolocando a cadeia dentro do `BlockchainGraph`.
  4. Insere o grafo no `HashMap` do cache.
- Esse passo é a razão de o servidor só aceitar conexões depois: sem ele, o cache estaria vazio.

> **Por que isso importa em runtime.** O serviço tem **duas fontes de verdade**. `ListGraphs`,
> `GetGraphInfo`, `VerifyGraph`, `CrossValidateGraphs` e `AddBlock` leem o **cache em memória**;
> `GetBlock`, `GetLatestBlock` e `GetBlockRange` vão ao **repositório**. O cache só é preenchido aqui,
> no `initialize()`, e por `handle_create_graph`. Um grafo que está em disco mas não no cache
> responde `Graph not found` — o conserto é reiniciar o servidor.

Um detalhe de higiene: `initialize()` ainda tem um `println!` solto ("Loading N graphs from
storage...") no meio de um código que, no resto, usa `tracing`.

### 9) Subir o servidor gRPC

```rust
let addr = settings.server_address();
blockchain_grpc::start_grpc_server(service, addr).await?;
```

- `server_address()` monta `"{host}:{port}"` a partir das configurações (por padrão,
  `0.0.0.0:50051`).
- `start_grpc_server` ([server.rs](../code/src/infrastructure/grpc/server.rs)) registra a
  implementação do trait tonic e começa a aceitar conexões. Cada método lá é uma delegação de uma
  linha para o `handle_*` correspondente no serviço.
- A chamada é assíncrona e normalmente só retorna se o servidor encerrar (erro ou shutdown).
- Não há TLS nem autenticação configurados, e a reflection do gRPC não está habilitada.

### 10) Tratamento de erros

Com a assinatura retornando `Result` e o operador `?` ao longo do fluxo, qualquer falha interrompe a
inicialização e propaga uma mensagem de erro. Note que essa convenção vale para o **boot**: dentro
dos handlers gRPC, falhas de domínio retornam `Ok(Response)` com `success: false`, não `Err(Status)`.

## Por que usar `Arc`?

- O servidor gRPC (Tonic) atende múltiplas requisições em paralelo. Para compartilhar o mesmo
  serviço/repositório sem copiar estado, usamos `Arc`.
- `Arc` garante contagem de referências thread-safe; quando o último clone é descartado, o recurso é
  liberado.
- O estado **mutável** compartilhado (o cache de grafos) fica atrás de um `tokio::sync::RwLock`
  dentro do `Arc`. Regra de ouro neste código: **nunca segure o lock do cache através de um
  `await`** — já houve um deadlock exatamente por isso
  ([docs/BUG_FIX_GRAPH_CREATION.md](../docs/BUG_FIX_GRAPH_CREATION.md)).

## Variáveis de ambiente úteis

- `RUST_LOG`: controla o nível e a filtragem de logs. Ex.: `RUST_LOG=info`,
  `RUST_LOG=blockchain_grpc=debug`, `RUST_LOG=blockchain_grpc=trace,tokio=info`.

## Execução (exemplo)

Sempre a partir da raiz do repositório:

```bash
# Compilar
cargo build --release --bin blockchain-grpc

# Executar
cargo run --release --bin blockchain-grpc
```

> O `--bin blockchain-grpc` não é opcional. [code/Cargo.toml](../code/Cargo.toml) ainda declara um
> `[[bin]] http_proxy` apontando para `src/bin/http_proxy.rs`, arquivo que não existe mais no
> repositório — sem o `--bin`, o cargo aborta com um erro de resolução de target.

Logs mais verbosos:

```bash
# Linux/macOS/WSL
RUST_LOG=debug cargo run --release --bin blockchain-grpc
```

```powershell
# Windows PowerShell
$env:RUST_LOG = "debug"
cargo run --release --bin blockchain-grpc
```

Use `--release` para qualquer coisa que envolva adicionar blocos: a mineração é Proof-of-Work e roda
no caminho da requisição, então um build debug parece travado.

## Resumo do fluxo

1. Configura logs (com suporte a `RUST_LOG`).
2. Carrega `config.json` em `Settings` — ou cria o arquivo com os padrões, se ele não existir.
3. Garante o diretório de dados e abre o RocksDB.
4. Instancia o repositório e o serviço da aplicação.
5. `initialize()` reidrata o cache em memória, remontando a cadeia de cada grafo a partir do disco.
6. Sobe o servidor gRPC no endereço configurado.

Esse pipeline segue princípios de Clean Architecture: a `main` apenas compõe e conecta as camadas
(config → infraestrutura → repositório → aplicação → interface gRPC), mantendo as responsabilidades
separadas e testáveis. A direção das dependências é estrita: `infrastructure` → `application` →
`domain`.

## Para ir além

- [QUICKSTART.md](QUICKSTART.md) — instalação, build e troubleshooting
- [USAGE.md](USAGE.md) — referência de todas as RPCs com `grpcurl`
- [docs/ARCHITECTURE.md](../docs/ARCHITECTURE.md) — desenho das camadas e esquema de dados
