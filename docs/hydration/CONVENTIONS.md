# Hydration documentation conventions

| Field | Value |
| --- | --- |
| Type | Guide |
| Status | Accepted |
| Audience | Anyone writing or reviewing Hydration documentation |
| Related | [Inventory](../hydration.md), [overview and glossary](overview.md), [repository agent guidance](../../AGENTS.md#hydration-documentation) |

These rules apply to every document under `docs/hydration/`. The
[inventory](../hydration.md) stays outside this folder and lists every
document here.

## Layout

Documents are grouped by area. An area matches a part of the code where one
exists, such as `bridge/src/ntt/` for `bridge/`.

| Folder | Contents |
| --- | --- |
| `overview.md` | What HydrationX is, the glossary and the reading order |
| `architecture.md` | The compact reference for the whole L2 |
| `environments.md` | Which environment to use, and how to start and verify it, including the localnet |
| `architecture/` | Deep dives: one transaction, proving and settlement, cross-chain calls, lookup-only entries, the repository |
| `bridge/` | ETH and ERC-20 custody between Ethereum and the L2, and the circuit breaker |
| `messaging/` | Hydration → L2 messages and L2 → Wormhole publishing |
| `governance/` | The L1 executor, runtime upgrades and OpenGov |
| `accounts/` | Ethereum accounts controlled from the L2 |
| `operations/` | Narrow runbooks: genesis, test-network deployments |

Records stay in the repository-wide folders: audits in `docs/audits/`, and
proposals in `docs/proposals/` where they already live. Link them from the
area's guide.

File names are lowercase and hyphenated. Inside an area folder, do not repeat
the folder name: `bridge/spec.md`, not `bridge/bridge-spec.md`.

## Document types

Every document has exactly one type.

| Type | Holds | Does not hold |
| --- | --- | --- |
| Guide | How and why something works, walkthroughs, alternatives considered | Normative rules; restated specification text |
| Specification | Normative rules (**MUST**, **SHOULD**) in numbered sections that can be cited as §6 | Rationale beyond one sentence |
| Runbook | Prerequisites, ordered commands, expected results, recovery limits and verification status | Design discussion |
| Record | A dated proposal or validation note for one revision | Current behaviour; it is not rewritten later |

## Header

Every document starts with its title and this table. Leave out a row that does
not apply, except Type and Status.

```markdown
# Bridge specification

| Field | Value |
| --- | --- |
| Type | Specification |
| Status | Draft; not deployed |
| Audience | Contract and keeper developers |
| Code | `bridge/src/ntt/` |
| Verified at | `114b0c76` plus working tree; forge tests only |
| Related | [Design](design.md), [circuit breaker](circuit-breaker.md) |
```

Status is one of **Draft**, **Accepted**, **Implemented** or **Deprecated**,
optionally followed by a short qualifier. A draft `MUST` does not establish an
accepted requirement. *Verified at* names the revision and the kind of evidence:
static review, unit tests, process tests or a live run.

## One fact, one home

- A specification owns its rules. A guide explains them and links the section
  instead of restating it.
- The [inventory](../hydration.md) owns feature status. Other documents link
  it rather than keeping their own status tables.
- A detail that two documents need lives in one of them; the other links it.
- The overview's reading order only orders and introduces the other documents.

## Style

- Titles in sentence case. No emoji.
- Use the terms in the [glossary](overview.md#glossary). In particular,
  *Hydration* is the parachain and *HydrationX* is the EEZ L2.
- Diagrams go in fenced `text` blocks, at most 100 columns wide.
- Keep a guide under about 500 lines; split it by topic when it grows past that.
- Links are relative. Refer to code by repository path, and pin links into
  other repositories to a commit.
- Number sections only in specifications.

## Checks

Before committing a documentation change:

- run `git diff --check`;
- resolve every edited relative link and anchor;
- update the [inventory](../hydration.md) when adding, moving or removing a
  document.
