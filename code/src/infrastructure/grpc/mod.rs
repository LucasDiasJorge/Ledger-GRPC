// Re-export the generated protobuf code here so other crates can import
// `crate::infrastructure::grpc::ledger` directly.
// Re-export generated protobuf module at a stable path
// This allows imports like `crate::infrastructure::grpc::ledger` across the codebase
pub mod ledger {
    tonic::include_proto!("ledger");
}

pub mod server;
