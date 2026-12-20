use std::sync::Arc;

use ledger_grpc::{LedgerServiceImpl, Settings};
use ledger_grpc::infrastructure::persistence::{LedgerRepositoryImpl, RocksDbAdapter};

#[tokio::main]
async fn main() -> Result<(), Box<dyn std::error::Error>> {
    // Initialize tracing
    tracing_subscriber::fmt()
        .with_env_filter(
            tracing_subscriber::EnvFilter::try_from_default_env()
                .unwrap_or_else(|_| tracing_subscriber::EnvFilter::new("info")),
        )
        .init();

    tracing::info!("🔗 Starting Ledger gRPC Service");

    // Load settings
    let settings = Settings::load("config.json")?;
    tracing::info!("⚙️  Configuration loaded");

    // Initialize storage
    std::fs::create_dir_all(&settings.storage.data_dir)?;
    let db = Arc::new(RocksDbAdapter::new(&settings.storage.data_dir)?);
    tracing::info!("💾 Storage initialized at {}", settings.storage.data_dir);

    // Initialize repository
    let repository = Arc::new(LedgerRepositoryImpl::new(db));

    // Initialize service
    let service = Arc::new(LedgerServiceImpl::new(repository));
    service.initialize().await?;

    tracing::info!("✅ Service initialized successfully");

    // Start gRPC server
    let addr = settings.server_address();
    ledger_grpc::start_grpc_server(service, addr).await?;

    Ok(())
}
