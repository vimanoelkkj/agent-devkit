# Canonical DevKit consolidation

Base: 6e64161; selected changes from b8672b4 (local variant).
The original checkout and all three local changes remain untouched.

## Local changes reconciled

- R&P: retain every versioned instructions/rules/agents/configs/discovery section. The local removal of these sections is intentionally not propagated; preserve the added Graphify selection.
- Registry: retain Graphify pinned to 91f4d120b630ee35c79bf3c75ccd186870a808f9 with the existing data-only policy. Normalize JSON encoding without BOM.
- PowerShell: preserve the local compatibility intent; replace the substring workaround with the variant GetRelativePath helper, including its legacy PowerShell URI fallback.

## Isolation

Chopp instructions remain scoped to its profile. No Vitor or R&P instructions are replaced. Existing checkout-scoped locks remain independent; mutable state is not copied from either checkout. No consumer sync is performed. Vitor integration requires its own profile and is not part of this change.

Graphify: neither DevKit checkout has an existing graph; focused engine/profile/test analysis was used without generating a graph.

## Validation

- Windows PowerShell engine tests: 248 passed, 0 failed.
- Node engine/resources/checkout/cross-engine tests: 180 total, 147 passed, 31 failed, 2 existing skips. Of failures, 20 are EPERM while creating symlinks and 11 require unavailable pwsh (10 ENOENT plus one null spawn status). No assertions or skips were relaxed.
- New canonical profile regression tests: 3 passed, 0 failed.
- Full Node acceptance remains blocked until the affected suite runs with pwsh and symlink support. No consumer installation is authorized or performed.
- Original three working files verified byte-identical against preserved snapshots; Chopp variant remains clean.
