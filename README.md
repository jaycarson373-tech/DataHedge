# Data Hedge

**Verifiable alternative-data signals for perp markets — published, scored, and settled on-chain.**

Alt-data products for perp traders live or die on one claim: *"trust our backtest."* The signals, the
track record, and the "fees fund more data" flywheel all sit on a private server you can't audit.
Data Hedge moves that trust layer on-chain, so the edge is one you can **verify**:

- **Append-only, tamper-evident.** Every reading is a new entry folded into a chained commit hash
  (`headHash`). The latest-per-publisher pointer updates, but history is never silently rewritten —
  any tampering is detectable from the event stream.
- **Live Alt Score oracle.** Each market's fresh signals aggregate into a composite score in
  `[-100, 100]`, readable on-chain by any other contract (`ISignalOracle`) — vaults, lending markets,
  structured products. The data layer becomes composable infrastructure, not a walled API.
- **Provable track record.** `settle` records a market's realized return and scores every live
  signal's *direction* against it. Each publisher's hit rate accrues on-chain and nobody can
  cherry-pick a backtest.
- **Accuracy-weighted.** The composite score weights each publisher by their realized hit rate:
  50% ≈ neutral, 100% ≈ 2×, 0% ≈ ignored. Persistently-wrong publishers fade; good ones compound.
- **Auditable flywheel.** The token's creator fees flow into `DataTreasury`, which funds *one thing* —
  data aggregation. Every inflow and outflow is logged, outflows can only reach pre-approved
  data-ops recipients, and the cumulative amount ever spent on data is public.

## The signal pipeline

```
  11 alt sources            on-chain, per market                    consumers
  (wallets, Korean      ┌──────────────────────────┐          ┌──────────────────┐
   premiums, new        │  publish(market, score,   │          │ vaults / lending │
   listings, CT logs,   │          dataHash)        │  altScore│ structured prods │
   GitHub, Wikipedia, ──▶│  → append-only + headHash │─────────▶│ (ISignalOracle)  │
   prediction mkts…)    │  → accuracy-weighted score │          └──────────────────┘
                        │  settle(market, return)   │
                        │  → on-chain hit rate      │
                        └──────────────────────────┘
          token creator fees ─▶ DataTreasury ─▶ data ops (logged, gated)  ↺ more data
```

## Contracts

| Path | Contents |
| --- | --- |
| `src/SignalOracle.sol` | Alt-data engine: append-only publication, chained-hash log, staleness, accuracy-weighted composite Alt Score, on-chain settlement/track record |
| `src/DataTreasury.sol` | Flywheel treasury: logged fee inflows, governance-gated outflows to approved data-ops (native + ERC-20) |
| `src/interfaces/ISignalOracle.sol` | Read interface (`altScore`, `hasLiveSignal`) for composability |
| `test/DataHedge.t.sol` | Foundry test suite |
| `script/Deploy.s.sol` | Deploy script for Elysium |

## How a signal flows

1. Governance authorizes a publisher: `setPublisher(addr, true)`.
2. The off-chain collector reads a source (e.g. Upbit vs Hyperliquid premium), derives a score in
   `[-100, 100]`, and calls `publish(marketId, score, keccak256(rawRows))`.
3. Anyone reads the live, accuracy-weighted consensus: `altScore(marketId)`.
4. After the period, governance calls `settle(marketId, realizedReturnBps)`; each publisher's
   on-chain hit rate updates and re-weights all future scores.

`marketId` is an opaque `bytes32` — e.g. `keccak256("BTC-PERP")` — so any venue's markets map in.

## Build & test

```bash
forge install foundry-rs/forge-std
forge build --sizes
forge test -vvv
```

CI (`.github/workflows/test.yml`) runs the full build + test suite on every push.

## Deploy to Elysium (chainId 99901)

```bash
export PRIVATE_KEY=0x...          # becomes governance
# optional: export SIGNAL_TTL=3600
forge script script/Deploy.s.sol --rpc-url elysium --broadcast --private-key $PRIVATE_KEY
```

## Companion off-chain collector

The contracts are the trust/consumption layer. A companion keeper service does the ingestion — polls
the alt-data sources, derives per-market scores, calls `publish`, and later `settle` with realized
returns — exactly the part that should be *swappable and auditable* rather than a black box. This repo
is the on-chain spec it writes against; the collector is a separate service.

## Security notes

- Only authorized publishers can `publish`; only governance can `settle` or move treasury funds.
- Treasury outflows are restricted to pre-approved data-ops recipients and fully logged.
- Scores are bounded to `[-100, 100]`; a zero score is treated as "no directional bet" and never
  affects a publisher's track record.
- `altScore` iterates a market's publisher set; governance curates publishers, bounding that set.

## License

MIT
