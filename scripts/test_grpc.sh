# Scripts de exemplo para testar o serviço ledger

# Criar grafos
echo "Creating graphs..."

grpcurl -plaintext -d '{
  "graph_id": "transactions",
  "graph_type": 0,
  "description": "Transaction ledger"
}' localhost:50051 ledger.LedgerService/CreateGraph

grpcurl -plaintext -d '{
  "graph_id": "identity",
  "graph_type": 1,
  "description": "Identity ledger"
}' localhost:50051 ledger.LedgerService/CreateGraph

grpcurl -plaintext -d '{
  "graph_id": "assets",
  "graph_type": 2,
  "description": "Asset ledger"
}' localhost:50051 ledger.LedgerService/CreateGraph

# Listar grafos
echo "Listing graphs..."
grpcurl -plaintext -d '{}' localhost:50051 ledger.LedgerService/ListGraphs

# Adicionar blocos
echo "Adding blocks..."

grpcurl -plaintext -d '{
  "graph_id": "transactions",
  "data": "{\"from\":\"Alice\",\"to\":\"Bob\",\"amount\":100.0}"
}' localhost:50051 ledger.LedgerService/AddBlock

grpcurl -plaintext -d '{
  "graph_id": "transactions",
  "data": "{\"from\":\"Bob\",\"to\":\"Charlie\",\"amount\":50.0}"
}' localhost:50051 ledger.LedgerService/AddBlock

# Verificar grafo
echo "Verifying graph..."
grpcurl -plaintext -d '{
  "graph_id": "transactions"
}' localhost:50051 ledger.LedgerService/VerifyGraph

# Validação cruzada
echo "Cross-validating all graphs..."
grpcurl -plaintext -d '{}' localhost:50051 ledger.LedgerService/CrossValidateGraphs

# Informações do grafo
echo "Getting graph info..."
grpcurl -plaintext -d '{
  "graph_id": "transactions"
}' localhost:50051 ledger.LedgerService/GetGraphInfo
