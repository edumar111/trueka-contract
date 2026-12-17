# Coverage report

Contract: tag `v1.0.2-audit-candidate`. Compiler solc 0.8.24 with `via_ir`; coverage is measured with `--ir-minimum` (without it, `forge coverage` instrumentation hits *stack too deep*).

```bash
forge coverage --ir-minimum --no-match-coverage '(test|script|mocks)' --report summary
```

| File | Lines | Statements | Branches | Functions |
|---|---|---|---|---|
| `src/TruekaRouter.sol` | 100% (35/35) | 100% (28/28) | 100% (2/2) | 100% (9/9) |
| `src/base/EmergencyGuardian.sol` | 100% (45/45) | 100% (49/49) | 100% (10/10) | 100% (11/11) |
| `src/base/PaymentRequests.sol` | 100% (31/31) | 100% (43/43) | 100% (10/10) | 100% (8/8) |
| `src/base/SwapSettlement.sol` | 100% (46/46) | 100% (63/63) | 100% (16/16) | 100% (7/7) |
| `src/libraries/UniswapV3Path.sol` | 100% (7/7) | 100% (14/14) | 100% (2/2) | 100% (1/1) |
| **Total** | **100% (164/164)** | **100% (197/197)** | **100% (40/40)** | **100% (36/36)** |

`TruekaErrors.sol` and the interfaces contain no executable code.

The result is the same with and without the fork tests (`--no-match-contract Fork`): all the logic is covered by the offline tests. CI checks this on every push and fails if any metric drops below 100%.

Coverage says that every line is executed; [mutation testing](mutation-testing.md) additionally measures whether the tests **detect** an error in those lines (99.6%).
