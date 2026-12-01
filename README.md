# PayMandate

**Scoped payment mandates for AI agents on QDay Aevum testnet** — an entry for
the QDay Aevum Builder Challenge #1 (DoraHacks).

> Status: contracts + unit tests (19/19), end-to-end demo flow verified on a
> local Aevum fork against the real tUSD8, and a static frontend are done.
> Testnet deployment addresses are filled in after the deploy step — see
> [Instructions for judges](#instructions-for-judges).

## The problem

AI agents are starting to pay for things — APIs, data, freelance services —
but the tooling forces a bad choice:

- **Give the agent a wallet key** and it has *unbounded* spending power: any
  amount, to anyone, forever, until the wallet is empty.
- **Use a typical demo checkout contract** and the opposite failure appears:
  the official Aevum starter kit documents that its example `Checkout` lets
  *anyone pay any order with any amount* — `pay(orderId, 1)` marks an order
  paid for 0.000001 tUSD8 and can front-run the real buyer.

Real payment systems solve this with mandates: a human authorises a narrow,
bounded, revocable scope, and payments execute only inside it. Blockchains
can enforce that scope on-chain — but a scoped-mandate primitive for agent
payments does not exist on Aevum yet. PayMandate builds it.

## The solution

PayMandate lets a human owner delegate a **narrow, revocable spending scope**
to an agent, settled in tUSD8 on Aevum testnet:

1. **Confirmation of Payee** — payees register a unique name → address binding
   in `PayeeRegistry` (ERC-8004-shaped, migration-ready for QDay's official
   registry when it opens). Payments can only ever go to a registered payee,
   and anyone can resolve a name to an address *before* paying.
2. **Binding invoices** — an invoice fixes payee + amount on-chain. It can be
   paid in full, exactly once — never partially, never twice, never to a
   different address.
3. **Scoped mandates** — the owner creates a mandate for one agent + one
   payee with a **per-transaction cap**, a **total cap**, and an **expiry**,
   then funds a per-mandate escrow in tUSD8.
4. **Agent payments inside the scope** — the agent pays invoices only when
   every check passes on-chain (active mandate, caller is the mandated
   agent, payee match, both caps, escrow sufficiency). Every payment emits
   `PaymentExecuted` for full on-chain auditability.
5. **Instant revocation** — the owner can revoke a mandate at any time and
   withdraw the remaining escrow (also after expiry).

Tracks: **Confirmation of Payee** (primary) · Native AI Assistants ·
Decentralized Payments.

## Architecture

```mermaid
flowchart LR
    subgraph Off-chain
        UI[Static frontend<br/>app/ — ethers.js + MetaMask]
        AGENT[AI agent<br/>holds only its own key]
    end
    subgraph Aevum testnet — chain 44005
        REG[PayeeRegistry<br/>name → address]
        MP[MandatePay<br/>invoices · mandates · escrow]
        TOK[(tUSD8<br/>ERC-20, 6 decimals)]
    end
    UI -->|register / resolve payee| REG
    UI -->|create invoice · mandate · fund · revoke| MP
    AGENT -->|agentPay mandateId, invoiceId| MP
    MP -->|isRegistered payee check| REG
    MP -->|transferFrom owner → escrow| TOK
    MP -->|transfer escrow → payee| TOK
```

Payment sequence:

```
Payee            Registry         Owner              MandatePay            Agent
  | registerPayee("acme-studio") -> |                   |                     |
  |                  |   createInvoice(payee, 120) ---> |                     |
  |                  |   createMandate(agent, payee,    |                     |
  |                  |     perTx 150, total 300, +7d) ->|                     |
  |                  |   approve + fundMandate(300) --->| escrow = 300        |
  |                  |                   |              | <- agentPay(m, inv) |
  | <- 120 tUSD8 ----|                   |   checks: agent? payee match?     |
  |                  |                   |   caps? escrow? invoice unpaid?   |
  |                  |                   |   -> PaymentExecuted event        |
```

Design notes:

- **Escrow, not allowances.** Funds sit in a per-mandate escrow inside
  `MandatePay`, so a mandate's blast radius is exactly its escrow balance —
  never the owner's wallet.
- **Checks-effects-interactions + ReentrancyGuard** on every value-moving
  function; token moves use OpenZeppelin `SafeERC20`.
- **No admin.** The registry is self-service: each address manages only its
  own name. `MandatePay` has no owner role at all — only per-mandate owners
  can act on their own mandates.

## Contracts

| Contract | Purpose |
|---|---|
| `src/PayeeRegistry.sol` | Unique name → address payee identity registry; each payee manages only its own name (register / rename / unregister, no admin). |
| `src/MandatePay.sol` | Binding invoices, scoped mandates, per-mandate escrow, agent/owner payments, instant revocation + escrow withdrawal. Token and registry addresses are constructor arguments — nothing is hardcoded. |

Key functions:

| Function | Who | What it enforces |
|---|---|---|
| `registerPayee(name)` | payee | Unique name → address binding (Confirmation of Payee) |
| `createInvoice(payee, amount, memo)` | anyone | Recipient must be registered; amount is binding |
| `createMandate(agent, payee, perTxCap, totalCap, expiry)` | owner | Scope definition; payee must be registered; `perTxCap ≤ totalCap` |
| `fundMandate(mandateId, amount)` | mandate owner | Pulls tUSD8 into that mandate's escrow only |
| `agentPay(mandateId, invoiceId)` | mandated agent only | All scope checks (see below), then pays from escrow |
| `ownerPay(mandateId, invoiceId)` | mandate owner | Same binding checks, owner executes directly |
| `revokeMandate(mandateId)` | mandate owner | Instant; agent can never pay again |
| `withdrawEscrow(mandateId)` | mandate owner | Only after revoke or expiry |

## Network (Aevum testnet)

| Item | Value |
|---|---|
| Network | QDay Aevum (testnet) |
| Chain ID | 44005 (`0xABE5`) |
| RPC | https://rpc-test.qday.info (HTTPS only — poll, no WebSocket) |
| Explorer | https://explorer-test.qday.info |
| Gas token | tQDAY (18 decimals) — faucets: https://faucet.qday.info or the QDay Discord `/faucet` |
| Token | tUSD8, `0x456569838f1d43009A91ebA4263147Afd7233483` (6 decimals) |
| EVM version | `shanghai` (Aevum has no Cancun opcodes — Cancun bytecode reverts) |

## How the starter-kit Checkout flaw is fixed

The official Aevum starter kit flags this weakness in its own example
`Checkout` contract: `pay(orderId, amount)` accepts **any amount from any
payer**, so `pay(orderId, 1)` settles an order for 0.000001 tUSD8 and can
front-run the real buyer; `isPaid` alone proves nothing.

PayMandate removes every part of that flaw:

| Starter-kit flaw | PayMandate fix |
|---|---|
| Any amount settles an order | The invoice amount is stored on-chain at creation; payment is always for exactly that amount — there is no amount parameter to manipulate |
| Anyone can pay | Only the mandate's designated agent (`agentPay`) or the mandate's owner (`ownerPay`) can execute a payment |
| Payment can go anywhere the contract is pointed | The invoice payee must equal the mandate's payee, and that payee must hold a registered name in `PayeeRegistry` |
| No bound on total damage | Per-transaction cap + total cap + per-mandate escrow: worst case is bounded by the funded escrow, and revocation cuts it off instantly |
| Double-settlement possible if state is misread | An invoice's `paid` flag is set before the transfer (CEI) and a second payment reverts with `InvoiceAlreadyPaid` |

## Safety controls → judging criteria

| Judging criterion | How PayMandate addresses it |
|---|---|
| Safety, trust & controls — least-privilege permissions | A mandate authorises exactly one agent, one payee, one token; nothing else is reachable |
| Safety — spend caps | Per-transaction cap and total cap enforced on-chain on every payment |
| Safety — session expiration | Every mandate can carry an expiry timestamp; expired mandates cannot pay or be funded |
| Safety — instant revocation | `revokeMandate` is immediate and permanent; escrow returns to the owner |
| Safety — auditability & transparency | `PaymentExecuted`, `MandateCreated/Funded/Revoked`, `InvoiceCreated` events; invoice records who paid (`paidBy`) and through which mandate |
| Confirmation of Payee | Name → address registry checked before an invoice or mandate can even be created |
| Technical quality | 19 unit tests + fork end-to-end test; SafeERC20, ReentrancyGuard, CEI ordering, custom errors |
| Demo clarity | The exact demo flow is scripted as a test (`test/E2EDemo.t.sol`) and reproducible with one command |
| Documentation | This README: architecture, contract/network tables, setup, demo steps, judge instructions |

## Setup

Requirements: [Foundry](https://getfoundry.sh) (forge/cast/anvil). No Node
or build step is needed for the frontend.

```shell
# 1. Build + unit tests (19 tests)
forge build
forge test

# 2. End-to-end demo flow (the exact pitch flow, as a test)
./script/e2e-local.sh
#    - If the Aevum RPC is reachable, this runs the flow on a local fork
#      against the REAL tUSD8 (via a local anvil fork proxy; balances use
#      the `deal` cheatcode — nothing is broadcast, no keys needed).
#    - Otherwise it runs the same flow locally with MockUSD8.

# 3. Frontend (static, no build step)
python3 -m http.server -d app 8080
# open http://localhost:8080  (MetaMask needs an http(s) origin)
```

### Deploy to Aevum testnet

Use a **dedicated testnet-only wallet** funded with tQDAY (gas) from a
faucet. Never deploy with a wallet that holds real funds.

```shell
export PRIVATE_KEY=<dedicated testnet-only key>
forge script script/Deploy.s.sol:Deploy \
  --rpc-url aevum_testnet \
  --broadcast \
  --legacy
```

`--legacy` matches how QDay's own faucet and the starter kit send
transactions on Aevum. The script deploys `PayeeRegistry`, then
`MandatePay` wired to the real tUSD8 address and the new registry, and logs
both addresses. Afterwards:

1. Put the addresses into `app/app.js` → `CONFIG.PAYEE_REGISTRY_ADDRESS` /
   `CONFIG.MANDATE_PAY_ADDRESS`.
2. Fill the contract table in [Instructions for judges](#instructions-for-judges).
3. Explorer verification can be attempted with
   `forge verify-contract --chain-id 44005 --verifier blockscout --verifier-url https://explorer-test.qday.info/api`
   (the starter kit reports verification as flaky on this explorer; the
   addresses + this exact source repository are the fallback proof).

## Demo flow

The 6-step flow shown in the demo video — also encoded as
`test/E2EDemo.t.sol` so it can be re-run, not just watched:

1. **Register payee** — the payee registers the name `acme-studio` in
   `PayeeRegistry`; the UI resolves the name back to the address
   (Confirmation of Payee).
2. **Create invoice** — a binding invoice of **120 tUSD8** to `acme-studio`.
3. **Create mandate** — the owner scopes an agent: that payee only,
   per-transaction cap **150 tUSD8**, total cap **300 tUSD8**, expiry
   **+7 days**.
4. **Fund escrow** — the owner approves and funds **300 tUSD8** into the
   mandate's escrow.
5. **Agent pays** — the agent calls `agentPay`; every scope check passes
   on-chain, the payee receives exactly **120 tUSD8**, and
   `PaymentExecuted` is emitted with a verifiable transaction hash.
6. **Revoke & recover** — the owner revokes the mandate and withdraws the
   remaining **180 tUSD8** escrow; the agent can no longer pay anything.

## Frontend (`app/`)

A plain static page — **no build step, no framework**. It talks to Aevum
testnet through ethers.js v6 (CDN) and MetaMask:

- **Connect Wallet** — adds/switches MetaMask to QDay Aevum (chain 44005)
  and shows tQDAY + tUSD8 balances.
- **Payee Registry** — register your payee name; resolve any name → address
  (Confirmation of Payee) before paying.
- **Invoices** — create a binding invoice; look one up by ID (payee, amount,
  memo, paid status / paid-by / mandate).
- **Mandates** — create a scoped mandate, fund its escrow (approve +
  `fundMandate` in one click), and look up full mandate state (spent,
  escrow, caps, expiry, revoked, active).
- **Agent Pay & controls** — `agentPay` / `ownerPay`, plus owner
  `revokeMandate` and `withdrawEscrow`. Every action prints its transaction
  hash with an explorer link, and a session transaction log is kept on-page.
- **Read-only mode** — all lookups run through the public RPC, no wallet
  required. All tUSD8 amounts use 6 decimals.

Contract addresses live in a single `CONFIG` object at the top of
`app/app.js`. While they are empty the page shows a "contracts not deployed
yet" notice and disables write actions; after deployment everything
enables.

## Instructions for judges

> Placeholders below are filled in immediately after the testnet deploy;
> the deploy is a single command (see [Deploy](#deploy-to-aevum-testnet)).

**Contracts on Aevum testnet (chain 44005):**

| Contract | Address |
|---|---|
| PayeeRegistry | 0x3C993f542Dbd98A92489ae986765DcDa14cD3461 |
| MandatePay | 0x80F9f080575703A6d80681ad194245B4dD76E265 |
| tUSD8 (QDay's token) | `0x456569838f1d43009A91ebA4263147Afd7233483` |

**Deployment transactions:** PayeeRegistry: 0x5820732e269c6336253bd4778a78630bc6d1cfa0a53d883cc7625ec854bb9d19, MandatePay: 0x0c00d7c21269b4becce2d796f9b013f4307c48f13602109c73a3110c86f79766

**Try it in 2 minutes (read-only, no wallet):**

1. Serve the frontend: `python3 -m http.server -d app 8080`, open
   http://localhost:8080.
2. In **Payee Registry**, resolve `acme-studio` → the demo payee address.
3. In **Invoices**, look up invoice #1: 120 tUSD8, paid, paid-by the agent.
4. In **Mandates**, look up mandate #1: caps 150 / 300, spent 120, escrow
   history, expiry. Every value links to
   https://explorer-test.qday.info for independent verification.

**Try it with a wallet (testnet funds only):**

1. Add Aevum to MetaMask (the page's Connect button does it for you) and
   claim tQDAY + tUSD8 from https://faucet.qday.info or the QDay Discord
   `/faucet`.
2. Register your own payee name, create an invoice to it, create + fund a
   mandate for any second address as agent, and pay from that address.
3. Negative tests worth trying: pay the same invoice twice (reverts),
   exceed the per-tx cap (reverts), pay after revoking (reverts).

**Reproduce the demo without any funds:**

```shell
forge test          # 19 unit tests
./script/e2e-local.sh   # full demo flow on an Aevum fork w/ real tUSD8
```

## Layout

```
src/     PayeeRegistry.sol, MandatePay.sol
test/    PayMandate.t.sol (19 unit tests, MockUSD8), E2EDemo.t.sol (demo flow: local + fork)
script/  Deploy.s.sol (testnet deploy), e2e-local.sh (one-command demo flow)
app/     static frontend (index.html, app.js, style.css) — no build step
```

## What's next (mainnet path)

- Migrate `PayeeRegistry` bindings to QDay's official ERC-8004 registry
  when it opens (the registry interface was shaped for this).
- Gasless agent payments via EIP-3009 signed authorisations (tUSD8 already
  supports them), so agents never need to hold gas.
- Recurring mandates (payroll-style schedules) and multi-payee mandates
  for agent marketplaces, keeping the same cap/expiry/revocation rails.

## Credits

Built with Foundry and OpenZeppelin Contracts (MIT). Concept informed by the
Aevum Starter Kit (MIT, © 2026 PQA Labs) — in particular, PayMandate's binding
invoice amounts fix the "anyone can pay any order with any amount" weakness
the kit documents in its example Checkout contract.
