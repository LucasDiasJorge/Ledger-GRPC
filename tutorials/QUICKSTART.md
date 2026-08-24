# Quick Start Guide

A multi-graph blockchain service written in Rust, exposed over gRPC (tonic) and persisted in
RocksDB. Several independent chains ("graphs") live in one process, each with its own genesis
block and Proof-of-Work chain, cross-referencing each other's block hashes.

> **Run every command from the repository root.** The workspace root holds `config.json` and the
> `./data/blockchain` RocksDB directory, and both are resolved relative to the working directory.
> Running cargo from `code/` silently creates a *second* config file and a *second* database.

---

## Installation

### Prerequisites

1. **Rust** (stable toolchain):

```bash
curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh
source $HOME/.cargo/env
```

On Windows, install via [rustup.rs](https://rustup.rs/) and use the **MSVC** toolchain.

2. **LLVM / libclang** — required on **every** platform, Windows included. The `rocksdb` crate pulls
   in `zstd-sys`, whose build script runs bindgen, and bindgen needs `libclang`. Without it the
   build dies with:

```text
thread 'main' panicked at bindgen: Unable to find libclang: "couldn't find any valid shared
libraries matching: ['clang.dll', 'libclang.dll'], set the `LIBCLANG_PATH` environment variable"
error: failed to run custom build command for `zstd-sys`
```

On Windows, install LLVM (`winget install LLVM.LLVM`, or the installer from
[releases.llvm.org](https://releases.llvm.org/)) and point cargo at it if it is not auto-detected:

```powershell
$env:LIBCLANG_PATH = "C:\Program Files\LLVM\bin"
```

Set it permanently with `setx LIBCLANG_PATH "C:\Program Files\LLVM\bin"` so new shells inherit it.
On Linux/WSL, the `clang` + `libclang-dev` packages in step 3 cover this.

3. **Protocol Buffers compiler** — `protoc` must be on `PATH`. [code/build.rs](../code/build.rs)
   regenerates the tonic client and server on every build, so the build fails without it.

```bash
# Ubuntu/Debian/WSL
sudo apt update
sudo apt install -y protobuf-compiler libprotobuf-dev build-essential clang libclang-dev \
  pkg-config zlib1g-dev libssl-dev curl

# Fedora
sudo dnf install protobuf-compiler protobuf-devel gcc clang clang-devel pkgconfig zlib-devel openssl-devel

# Arch Linux
sudo pacman -S protobuf clang pkgconf zlib openssl
```

```powershell
# Windows
winget install Google.Protobuf
```

If `protoc` is installed somewhere off `PATH`, point cargo at it directly with
`$env:PROTOC = "C:\path\to\protoc.exe"`. Without it the build fails with `Could not find protoc`.

The C toolchain and Clang/libclang are not optional on Linux/WSL: the `rocksdb` crate builds
`zstd-sys` through bindgen, and a missing `clang` or `stddef.h` breaks the build.
[scripts/setup.sh](../scripts/setup.sh) installs all of these automatically — but it is a bash
script, so on Windows install the prerequisites by hand.

4. **Clone the repository**:

```bash
git clone https://github.com/LucasDiasJorge/Blockchain-GRPC.git
cd Blockchain-GRPC
```

---

## Building

```bash
cargo build --bin blockchain-grpc            # debug build
cargo build --release --bin blockchain-grpc  # optimized build
```

### `cargo build` with no `--bin` fails

[code/Cargo.toml](../code/Cargo.toml) still declares a binary that was removed from the repo:

```toml
[[bin]]
name = "http_proxy"
path = "src/bin/http_proxy.rs"
```

That file does not exist, so a bare `cargo build` stops with:

```text
error: can't find bin `http_proxy` at path `...\code\src\bin\http_proxy.rs`
error: could not compile due to 1 previous target resolution error
```

Two ways around it:

- Always pass `--bin blockchain-grpc` (what this guide does), or
- Delete the stale `[[bin]]` block from [code/Cargo.toml](../code/Cargo.toml).

**This affects clippy too.** Both `cargo clippy` and `cargo clippy --all-targets` include binary
targets in resolution, so both hit the same error. Restrict the targets explicitly:

```bash
cargo clippy --lib --tests --bin blockchain-grpc -- -D warnings
```

That also means the `cargo clippy -- -D warnings` step inside
[scripts/build.sh](../scripts/build.sh) fails as the repository stands today.

`cargo test` gets past this — that block sets `test = false`, so the test targets resolve fine and
compilation starts normally.

### Build profiles

`[profile.*]` inside [code/Cargo.toml](../code/Cargo.toml) is **ignored** (cargo warns that profiles
only apply at the workspace root). The effective profiles come from
[.cargo/config.toml](../.cargo/config.toml):

- **dev** — `opt-level = 1` for your code, `opt-level = 3` for all dependencies, `codegen-units = 256`.
- **release** — `opt-level = 3`, LTO enabled, `codegen-units = 1`.

Mining is CPU-bound. A plain debug build can look hung while adding blocks — use `--release` for
anything performance-sensitive.

### Helper scripts

| Script | Shell | What it does |
| --- | --- | --- |
| [scripts/setup.sh](../scripts/setup.sh) | bash | Installs system deps, cargo tools, grpcurl; creates `data/`, `logs/`, `config.json` |
| [scripts/build.sh](../scripts/build.sh) | bash | clean → fmt → clippy → test → release build — **its clippy and build steps fail today**, see the caveat above |
| [scripts/fast-build.ps1](../scripts/fast-build.ps1) | PowerShell | Release build using `sccache` when installed |
| [scripts/run.ps1](../scripts/run.ps1) | PowerShell | Launches prebuilt binaries, logging into `logs/` — **also tries to start `http_proxy`**, so it fails; use `cargo run` instead |
| [scripts/test_grpc.sh](../scripts/test_grpc.sh) | bash | grpcurl smoke test over every RPC |

---

## Running the Server

```bash
cargo run --release --bin blockchain-grpc
```

The server listens on `0.0.0.0:50051`.

At startup it loads `config.json`, opens RocksDB at `./data/blockchain`, rehydrates every persisted
graph into an in-memory cache, and only then starts accepting connections. See
[EXPLICACAO_MAIN.md](EXPLICACAO_MAIN.md) for a line-by-line walkthrough of the boot sequence.

---

## Testing the API

### Using the Example Client

```bash
cargo run --example client_example
```

The server must already be running. The example
([code/examples/client_example.rs](../code/examples/client_example.rs)):

1. Creates several graphs (transactions, identity, assets)
2. Adds blocks with data
3. Adds blocks with cross-references
4. Verifies graph integrity
5. Runs cross-validation

### Using grpcurl

```bash
# Ubuntu/Debian
sudo apt install grpcurl

# Or via Go
go install github.com/fullstorydev/grpcurl/cmd/grpcurl@latest
```

Run the bundled smoke test:

```bash
chmod +x scripts/test_grpc.sh
./scripts/test_grpc.sh
```

Or drive it by hand:

```bash
# Create a graph
grpcurl -plaintext -d '{
  "graph_id": "my_graph",
  "graph_type": 0,
  "description": "My first blockchain"
}' localhost:50051 blockchain.BlockchainService/CreateGraph

# Add a block
grpcurl -plaintext -d '{
  "graph_id": "my_graph",
  "data": "Hello, Blockchain!"
}' localhost:50051 blockchain.BlockchainService/AddBlock

# Get graph info
grpcurl -plaintext -d '{
  "graph_id": "my_graph"
}' localhost:50051 blockchain.BlockchainService/GetGraphInfo
```

**Note:** server reflection is not enabled, so `grpcurl -plaintext localhost:50051 list` will not
work. Point grpcurl at the schema instead:

```bash
grpcurl -plaintext -import-path code/proto -proto blockchain.proto \
  localhost:50051 list blockchain.BlockchainService
```

See [USAGE.md](USAGE.md) for the full command reference for every RPC.

---

## Running Tests

```bash
cargo test                                   # unit + integration
cargo test -- --nocapture                    # with stdout
cargo test test_create_and_persist_graph     # a single test by name
cargo test --test test_graph_creation        # one integration test file
```

Unit tests are inline `#[cfg(test)]` modules next to the code they cover
([block.rs](../code/src/domain/block.rs), [graph.rs](../code/src/domain/graph.rs),
[transaction.rs](../code/src/domain/transaction.rs),
[rocksdb_adapter.rs](../code/src/infrastructure/persistence/rocksdb_adapter.rs),
[validation_service.rs](../code/src/application/services/validation_service.rs)).

Integration tests live in [code/tests/test_graph_creation.rs](../code/tests/test_graph_creation.rs)
and always use `tempfile::tempdir()` for the database, so there is nothing to clean up between runs.

---

## Configuration

[config.json](../config.json) at the repository root:

```json
{
  "server": {
    "host": "0.0.0.0",
    "port": 50051
  },
  "blockchain": {
    "default_difficulty": 2,
    "max_block_size": 1048576
  },
  "storage": {
    "data_dir": "./data/blockchain"
  }
}
```

| Key | Effect |
| --- | --- |
| `server.host` / `server.port` | Listen address of the gRPC server |
| `storage.data_dir` | Where RocksDB stores its files |
| `blockchain.default_difficulty` | **Currently unread.** Difficulty is hardcoded to `2` in `handle_create_graph` |
| `blockchain.max_block_size` | **Currently unread.** No block size limit is enforced |

If `config.json` is missing, the server does **not** fail — `Settings::load` falls back to the
defaults above and writes the file out. That is exactly why running cargo from `code/` produces a
stray second config: it creates `code/config.json` instead of reusing the root one.

Difficulty is stored per graph and used for validation, so changing the hardcoded `2` only affects
graphs created afterwards; existing graphs keep the difficulty they were created with.

---

## Development Workflow

```bash
# Auto-reload on changes
cargo install cargo-watch
cargo watch -x "run --bin blockchain-grpc"

# Formatting
cargo fmt
cargo fmt -- --check

# Linting (restrict targets — see the build caveat above)
cargo clippy --lib --tests --bin blockchain-grpc -- -D warnings
```

### Logging

Logging goes through `tracing`, filtered by `RUST_LOG` (defaults to `info`).

```bash
# Linux/macOS/WSL
RUST_LOG=debug cargo run --bin blockchain-grpc
RUST_LOG=blockchain_grpc=debug,tokio=info cargo run --bin blockchain-grpc
```

```powershell
# Windows PowerShell
$env:RUST_LOG = "blockchain_grpc=debug"
cargo run --bin blockchain-grpc
```

Note the crate filter is `blockchain_grpc` (underscore) — that is the library target name, even
though the package and binary are `blockchain-grpc` (hyphen).

---

## Common Operations

### Creating Different Graph Types

Graph type values come from the `GraphType` enum in
[code/proto/blockchain.proto](../code/proto/blockchain.proto):

| Value | Type | Intended use |
| --- | --- | --- |
| `0` | `TRANSACTION` | Financial transactions |
| `1` | `IDENTITY` | Identity and authentication data |
| `2` | `ASSET` | Asset ownership and transfers |
| `3` | `AUDIT` | Audit logs and compliance |
| `4` | `CUSTOM` | Application-specific data |

Any value outside `0..=3` is mapped to `CUSTOM` by `GraphType::from_i32`.

```bash
grpcurl -plaintext -d '{
  "graph_id": "transactions",
  "graph_type": 0,
  "description": "Financial transactions"
}' localhost:50051 blockchain.BlockchainService/CreateGraph

grpcurl -plaintext -d '{
  "graph_id": "identity",
  "graph_type": 1,
  "description": "User identities"
}' localhost:50051 blockchain.BlockchainService/CreateGraph

grpcurl -plaintext -d '{
  "graph_id": "assets",
  "graph_type": 2,
  "description": "Asset ownership"
}' localhost:50051 blockchain.BlockchainService/CreateGraph
```

### Adding Blocks with Cross-References

```bash
# Add a block to transactions, note the returned hash
grpcurl -plaintext -d '{
  "graph_id": "transactions",
  "data": "{\"from\":\"Alice\",\"to\":\"Bob\",\"amount\":100}"
}' localhost:50051 blockchain.BlockchainService/AddBlock

# Reference that hash from a block in another graph
grpcurl -plaintext -d '{
  "graph_id": "identity",
  "data": "{\"user\":\"Alice\",\"verified\":true}",
  "cross_references": ["<hash_from_previous_block>"]
}' localhost:50051 blockchain.BlockchainService/AddBlock
```

`data` is a plain string on the wire — send JSON payloads escaped, as above.

### Validating the Network

```bash
# Verify a single graph
grpcurl -plaintext -d '{"graph_id": "transactions"}' \
  localhost:50051 blockchain.BlockchainService/VerifyGraph

# Cross-validate all graphs
grpcurl -plaintext -d '{}' localhost:50051 blockchain.BlockchainService/CrossValidateGraphs
```

---

## Troubleshooting

### `error: can't find bin http_proxy`

You ran `cargo build` without `--bin`. See the build caveat above.

### `Unable to find libclang` / `failed to run custom build command for zstd-sys`

LLVM is not installed, or bindgen cannot locate it. This blocks **every** cargo command that
compiles the crate — `build`, `test`, `run`, `clippy` — because it comes from the `rocksdb`
dependency chain, not from this project's code.

```powershell
# Windows
winget install LLVM.LLVM
$env:LIBCLANG_PATH = "C:\Program Files\LLVM\bin"
```

```bash
# Ubuntu/Debian/WSL
sudo apt install -y clang libclang-dev
```

Verify with `clang --version` before retrying.

### `Graph not found` for a graph that exists on disk

`ListGraphs`, `GetGraphInfo`, `VerifyGraph`, `CrossValidateGraphs` and `AddBlock` read the service's
**in-memory cache**, while `GetBlock`, `GetLatestBlock` and `GetBlockRange` go to the **repository**.
The cache is populated only by `initialize()` at startup and by `CreateGraph`. If a graph was written
by another process — or by a run started from a different working directory — restart the server so
`initialize()` picks it up.

### Two databases / config files

You ran cargo from `code/` at some point. Check for a stray `code/config.json` and
`code/data/blockchain`, delete them, and re-run from the repository root.

### `Could not find protoc`

`build.rs` runs `tonic-build` on every build and needs the Protocol Buffers compiler. Install it
(see [Prerequisites](#prerequisites)) and confirm with `protoc --version`, or set `PROTOC` to the
binary's full path.

### Port already in use

```bash
# Linux/macOS
sudo lsof -ti:50051 | xargs kill -9
```

```powershell
# Windows PowerShell
Get-NetTCPConnection -LocalPort 50051 | Select-Object -ExpandProperty OwningProcess | Stop-Process -Force
```

Or change `server.port` in [config.json](../config.json).

### Build errors after changing the proto

```bash
cargo clean
cargo build --release --bin blockchain-grpc
```

`build.rs` regenerates the generated code on every build, but a stale `target/` after a toolchain
change can still confuse things.

### RocksDB looks corrupted

```bash
rm -rf data/blockchain/
cargo run --release --bin blockchain-grpc
```

This destroys all chains — the server will start with an empty database.

### Adding a block seems to hang

Mining is Proof-of-Work and runs on the request path. In a debug build it can take a long time.
Use `--release`.

---

## Next Steps

1. **[EXPLICACAO_MAIN.md](EXPLICACAO_MAIN.md)** — how the process boots, step by step (pt-BR)
2. **[USAGE.md](USAGE.md)** — full grpcurl reference for every RPC (pt-BR)
3. **[PROJECT_COMPLETE_GUIDE.md](PROJECT_COMPLETE_GUIDE.md)** — the concepts, from blockchain basics to the layered architecture
4. **[GUIA_DE_ESTUDOS_RUST_NO_PROJETO.md](GUIA_DE_ESTUDOS_RUST_NO_PROJETO.md)** — a Rust study track built on this codebase (pt-BR)
5. **[docs/ARCHITECTURE.md](../docs/ARCHITECTURE.md)** and **[docs/API.md](../docs/API.md)** — design and endpoint reference

---

## Changing the gRPC Contract

[code/proto/blockchain.proto](../code/proto/blockchain.proto) is the source of truth. After editing it:

1. Rebuild so `build.rs` regenerates the tonic client and server.
2. Update the trait impl in
   [code/src/infrastructure/grpc/server.rs](../code/src/infrastructure/grpc/server.rs) — every method
   there is a one-line delegation, keep it that way.
3. Implement the behavior in the matching `handle_*` in
   [code/src/application/services/blockchain_service.rs](../code/src/application/services/blockchain_service.rs).

If you touch the `GraphType` enum, keep `GraphType::from_i32`/`to_i32` in
[code/src/domain/graph.rs](../code/src/domain/graph.rs) aligned with the proto ordering.

Handlers return `Ok(Response)` with `success: false` for domain failures rather than `Err(Status)` —
match the existing convention.

---

## Performance Tips

1. **Always use release builds** for anything timed — mining dominates the cost.
2. **Raise difficulty deliberately.** Each extra leading zero multiplies mining time by roughly 16.
   Difficulty is hardcoded to `2` in `handle_create_graph` today.
3. **Keep graphs focused.** Every graph's full chain is held in memory after `initialize()`.
4. **Install sccache** (`cargo install sccache`) and use
   [scripts/fast-build.ps1](../scripts/fast-build.ps1) to cut rebuild times.
5. **Enable a faster linker** — [.cargo/config.toml](../.cargo/config.toml) has commented-out
   `lld`/`mold` settings.

---

## Security Checklist

- [ ] The server binds `0.0.0.0:50051` with **no authentication and no TLS** — do not expose it directly to the internet
- [ ] Add TLS via tonic's `ServerTlsConfig` before putting it on an untrusted network
- [ ] Add authentication (gRPC interceptors) — not implemented today
- [ ] Enforce a block size limit — `max_block_size` is currently unread, so oversized `data` is accepted
- [ ] Monitor disk usage of `data/blockchain`
- [ ] Back up the data directory regularly

---

Happy blockchain building! 🚀
