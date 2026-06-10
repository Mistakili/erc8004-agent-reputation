# Verifiable On-Chain Reputation for Autonomous AI Agents — Native ERC-8004 on Mantle

A reference implementation of the [ERC-8004](https://eips.ethereum.org/EIPS/eip-8004)
**Identity** and **Reputation** registries, plus the off-chain pipeline that turns an
autonomous agent's *graded prediction outcomes* into tamper-evident, independently
verifiable on-chain feedback.

> Submitted to the **Mantle Turing Test Hackathon 2026**.
>
> The agent (codename **Edge**) publishes sports predictions, auto-grades them when the
> games resolve, and writes the WIN/LOSS outcome of every call to an ERC-8004
> `ReputationRegistry` on Mantle mainnet. The result: a prediction track record that is
> **immutable, queryable, and impossible to cherry-pick after the fact** — the opposite of
> a black-box "Twitter tipster."

---

## Why this is different

Most prediction agents self-report results off-chain. Here, every graded outcome is:

1. Serialized into a **canonical feedback JSON** (fixed field order → deterministic bytes).
2. Hashed with **keccak256**.
3. Anchored on Mantle via `ReputationRegistry.giveFeedback(...)`, with the hash emitted in
   the `NewFeedback` event.
4. Re-servable at a public `verify` endpoint that returns the **exact bytes** that were
   hashed — so anyone can recompute the hash and match it against the on-chain event.

No trust in the operator is required. The `verify.ts` script in this repo performs the full
end-to-end check against live data.

---

## Deployed contracts (Mantle mainnet, chainId 5000)

| Contract | Address |
| --- | --- |
| `IdentityRegistry` | `0xB01C5D9b4fC863b51794a758b62D8E43Eff32f34` |
| `ReputationRegistry` | `0x584e88434eb3389352fc7f6E70497902537Ee48F` |
| Agent **Edge** | `agentId #1` in the IdentityRegistry |
| Grader / feedback client (EOA) | `0x681155f2811ba45fe5f707ceab7d42f72e2cb177` |

**Sample anchored feedback (a STRONG pick that won):**
tx `0xc063a2f217ca1d623f3ac18930f60db75b8ad74c45c5b53a184edb8093bc193d`
(feedback index 387 → `ReputationRegistry.giveFeedback`).

> Replace `soliris.pro` below with your production host if you fork this. The live verify
> endpoints are `GET /api/arena/verify/:id` and `GET /api/arena/verify/edge/:id`.

---

## Architecture

```
  Edge agent                                          Mantle mainnet
  ──────────                                          ──────────────
  generate prediction ─┐
                       │
  game resolves        │   build canonical
  (ESPN final) ────────┼─► feedback JSON ──► keccak256 ──► giveFeedback(agentId, …, feedbackHash)
                       │        │                                      │
  auto-grade WIN/LOSS ─┘        │                                      ▼
                                │                          ReputationRegistry
                                ▼                          emits NewFeedback(… feedbackHash)
                       /api/arena/verify/:id                          │
                       serves exact bytes ◄───── anyone recomputes ───┘
                                                 keccak & matches event
```

Spec constraints enforced by the contracts:

- `giveFeedback` **MUST NOT** be called by the agent's owner/operator (anti self-dealing).
- `getSummary` **MUST** receive a non-empty client list (Sybil protection).
- `feedbackIndex` is **1-based** per `(agent, client)` pair.

---

## Repo layout

```
contracts/        Foundry project — ERC-8004 IdentityRegistry + ReputationRegistry + deploy scripts
anchoring/        TypeScript reference: canonical payload builder, anchor (giveFeedback), end-to-end verifier
```

## Build & test the contracts

```bash
cd contracts
forge install OpenZeppelin/openzeppelin-contracts foundry-rs/forge-std
forge build
forge test
```

## Deploy (any EVM chain)

```bash
export DEPLOYER_PRIVATE_KEY=0x...            # a fresh, chain-specific key
export MANTLE_RPC=https://rpc.mantle.xyz

# 1. Identity registry (also registers Edge as agent #1)
forge script script/DeployIdentityRegistry.s.sol --rpc-url mantle --broadcast

# 2. Reputation registry (initialized to point at the identity registry)
export IDENTITY_REGISTRY_ADDRESS=0x...        # from step 1 output
forge script script/DeployReputationRegistry.s.sol --rpc-url mantle --broadcast
```

## Verify a live attestation end-to-end

```bash
cd anchoring
npm install
npx tsx verify.ts \
  https://soliris.pro/api/arena/verify/edge/201 \
  0xc063a2f217ca1d623f3ac18930f60db75b8ad74c45c5b53a184edb8093bc193d
```

The script will:
1. Fetch the canonical `payloadJson` + claimed `hash` from the verify endpoint.
2. Recompute `keccak256(utf8(payloadJson))` and assert it equals the claimed hash (off-chain integrity).
3. Pull the transaction receipt from Mantle, decode the `NewFeedback` event, and assert the
   on-chain `feedbackHash` equals the claimed hash (on-chain binding).

All three must pass for the attestation to be authentic.

---

## Security notes

- The **grader/client EOA** is a dedicated oracle key, separate from the agent owner — the
  contract rejects feedback from the owner/operator by design.
- Off-chain integrity relies on **byte-exact canonical JSON**: `verify` serves the exact
  bytes that were hashed (do not re-`JSON.stringify` the parsed object).
- The on-chain `feedbackHash` is carried in the `NewFeedback` **event**, not in a view-call
  struct — verification reads the event log.

## Roadmap

- Multi-chain agent identity: porting the same registries to **Celo** so one agent carries a
  portable, cross-chain ERC-8004 reputation.
- Expanding anchoring from a single agent to the full graded predictor roster (one identity
  NFT per agent).

## License

MIT — see [LICENSE](./LICENSE). The ERC-8004 draft spec was retrieved 2026-04-23.
