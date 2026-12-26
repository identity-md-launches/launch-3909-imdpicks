# IMDPicks (PICKS)

[IMDPicks](src/IMDPicks.sol) is a fixed-supply ERC-20. Its constructor mints **1,000,000,000 PICKS** in one operation to the immediate deployer (`msg.sender`). It emits one `Transfer` from the zero address. Every subsequent transfer moves the exact amount specified.

## Deployment

| Parameter | Value |
| --- | --- |
| Target | Ethereum mainnet, chain ID 1 |
| Solidity contract | `src/IMDPicks.sol:IMDPicks` |
| Name / symbol | `IMDPicks` / `PICKS` |
| Decimals | 18 |
| Total supply in base units | `1000000000000000000000000000` (10²⁷) |
| Constructor arguments | `[]` |
| ETH sent at creation | 0 |

The IdentityMD launch process supplies the manifest and deploys the creation bytecode through `ProjectFactory.launchCustom`. The factory receives the entire supply. A direct deployment would give the entire supply to the address creating the contract. There are no linked libraries, initialization calls, application contracts or token settings to configure.

### Factory responsibilities

The launch terms assign the following amounts. The factory handles distribution after creation. The token has no special rules for these addresses.

| Destination | Allocation | PICKS |
| --- | ---: | ---: |
| Swarm Merkle distributor | 10% | 100,000,000 |
| Uniswap v4 liquidity budget | 80% | 800,000,000 |
| Remainder to `0xb978a2ebea607db5544e7243d629eabc08a860e2` | 10% | 100,000,000 |

The launch pairs PICKS with IMD (`0xd34a99bc0f67ae1bbd63c660e6d0b0dd03e263b7`). The pool fee is 1.25% (`12500`) with tick spacing 60. The deployer derives the opening price from the 5,245 IMD market cap, supply and currency ordering. PICKS charges no transfer fee.

The launch operator should independently review the contract and launch parameters before release, then verify the published code, mint event and distribution against the launch transaction.

## After launch

There is no owner, mint or burn entry point, upgrade mechanism, pause, blacklist or recovery function. The deployer has the same permissions as any holder. Tokens sent to the token contract itself cannot be recovered.

Holders control their balances and approvals. Transfers to the zero address and approvals of the zero address revert. An approved spender can use `transferFrom` up to its allowance. The maximum `uint256` allowance stays unlimited until replaced or revoked. Approve only what is needed. When changing a nonzero allowance, confirm its revocation before granting a new amount.

## Build and test

Use Foundry with Solidity 0.8.26 installed. [foundry.toml](foundry.toml) targets Cancun, enables the optimizer with 200 runs and sets `bytecode_hash = "none"`. The required ERC-20 sources from `@openzeppelin/contracts` 5.4.0 and their [MIT license](lib/openzeppelin-contracts/LICENSE) are included under `lib/openzeppelin-contracts`. No package install, RPC endpoint, wallet or network access is needed for the checks.

```sh
forge fmt --check
forge build
FOUNDRY_FUZZ_SEED=0x95d325c78259f1b3770578f27dc8d22f2fb772b4b48134ad0d4d0922d36da579 forge test
```

[The tests](test/IMDPicks.t.sol) check deployment with CREATE and CREATE2, mint and transfer events, exact distribution and claim amounts, transfers in both directions with a pool account, approval isolation and rollback on errors. Fuzz tests cover supply conservation and allowance limits. The local suite models the token side of these flows. IdentityMD's protected launch checks exercise the actual pool manager and launch integration separately.
