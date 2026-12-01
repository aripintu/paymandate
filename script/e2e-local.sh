#!/usr/bin/env bash
# PayMandate — run the full demo flow end-to-end, locally only.
#
# Mode selection:
#   - If the Aevum testnet RPC answers with chain ID 44005, the flow runs
#     against a local FORK of Aevum using the REAL tUSD8 contract
#     (balances via the `deal` cheatcode — no real transactions, no keys).
#     The fork is served through a local `anvil` proxy: pointing
#     `forge test --fork-url` straight at rpc-test.qday.info fails in this
#     environment (TLS "peer closed connection" on forge's batch RPC
#     requests), while anvil's fetcher handles the same RPC fine.
#   - Otherwise it falls back to a plain local chain with MockUSD8.
#
# Usage:  ./script/e2e-local.sh
set -euo pipefail
cd "$(dirname "$0")/.."

export PATH="$PATH:$HOME/workspace/tools/foundry/bin"
export TMPDIR="${TMPDIR:-$HOME/workspace/tools/tmp}"
mkdir -p "$TMPDIR"

RPC_URL="https://rpc-test.qday.info"
FORK_PORT="${FORK_PORT:-8547}"
FORK_URL="http://127.0.0.1:${FORK_PORT}"

CHAIN_ID=""
if command -v cast >/dev/null 2>&1; then
  CHAIN_ID=$(cast chain-id --rpc-url "$RPC_URL" 2>/dev/null || true)
fi

if [ "$CHAIN_ID" = "44005" ]; then
  echo "==> Aevum RPC reachable (chain 44005). Starting local anvil fork proxy..."
  anvil --fork-url "$RPC_URL" --chain-id 44005 --port "$FORK_PORT" --silent &
  ANVIL_PID=$!
  trap 'kill "$ANVIL_PID" 2>/dev/null || true' EXIT
  for _ in $(seq 1 30); do
    if [ "$(cast chain-id --rpc-url "$FORK_URL" 2>/dev/null || true)" = "44005" ]; then break; fi
    sleep 1
  done
  echo "==> Running demo flow on the fork with real tUSD8..."
  forge test --match-contract E2EForkDemoTest --fork-url "$FORK_URL" -vv
  echo "==> MODE: fork (real tUSD8, local fork only — nothing broadcast)"
else
  echo "==> Aevum RPC not reachable (got chain id: '${CHAIN_ID:-none}'). Falling back to local MockUSD8..."
  forge test --match-contract E2ELocalDemoTest -vv
  echo "==> MODE: anvil/local (MockUSD8)"
fi
