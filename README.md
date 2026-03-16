# WardMesh

WardMesh is a Clarity smart contract deployed on the Stacks blockchain that quantifies community-moderator effectiveness through three measurable dimensions: response cadence, enforcement consistency, and appeal outcomes. Each moderator receives continuously updated scores across these dimensions, which are combined into a single composite effectiveness score recorded transparently on-chain.

---

## Table of Contents

- [Overview](#overview)
- [Features](#features)
- [Scoring Model](#scoring-model)
- [Architecture](#architecture)
- [Contract Functions](#contract-functions)
  - [Community Management](#community-management)
  - [Moderator Registration](#moderator-registration)
  - [Incident Management](#incident-management)
  - [Appeal System](#appeal-system)
  - [Peer Review](#peer-review)
  - [Score Refresh](#score-refresh)
  - [Read-Only Queries](#read-only-queries)
- [Error Reference](#error-reference)
- [Status Codes](#status-codes)
- [Installation](#installation)
- [Deployment](#deployment)
- [Usage Walkthrough](#usage-walkthrough)

---

## Overview

Online communities depend on moderators to enforce rules fairly and promptly. WardMesh brings accountability to that process by recording moderation events on-chain and deriving objective performance metrics from them. Communities register on the contract, moderators are onboarded by a community admin, incidents are reported and tracked through a defined lifecycle, and enforcement decisions can be appealed. Every action updates the moderator's scores automatically.

---

## Features

- **Multi-community support** - Independent communities each governed by their own admin principal.
- **Moderator lifecycle management** - Self-registration followed by admin activation or deactivation.
- **Incident tracking** - Full lifecycle from open report through assignment, response, resolution, and closure.
- **Response cadence scoring** - Measures how quickly moderators act on assigned incidents, benchmarked against block-height thresholds.
- **Appeal system** - Any non-moderator principal can file one appeal per incident; the community admin adjudicates with upheld, denied, or partial outcomes.
- **Enforcement consistency scoring** - Penalises high appeal rates while rewarding decisions that survive review.
- **Peer review** - Admins can submit numeric consistency ratings on resolved or closed incidents.
- **Composite effectiveness score** - Weighted aggregate of all three dimensions, recalculated on-chain after every relevant event.
- **Public score refresh** - Anyone may trigger a recalculation of any moderator's scores at any time.
- **Fully on-chain** - All state, scoring logic, and history live in contract storage; no off-chain oracle is required.

---

## Scoring Model

### Dimensions

| Dimension | Weight | Description |
|---|---|---|
| Cadence | 35% | Speed of first response after assignment |
| Consistency | 35% | Enforcement quality, penalised by appeal rate |
| Appeal | 30% | Outcome of appeals filed against the moderator |

### Composite Formula

```
composite = (cadence_score * 35 + consistency_score * 35 + appeal_score * 30) / 100
```

All scores are integers in the range 0 to 100.

### Cadence Score

Response time is measured in Stacks blocks from assignment to first response (approximately 10 minutes per block).

| Average Response Time | Score Range |
|---|---|
| <= 12 blocks (~2 hours) | 100 |
| 13 - 72 blocks (~2 to 12 hours) | 60 to 99 (linear) |
| 73 - 144 blocks (~12 hours to 1 day) | 20 to 59 (linear) |
| > 144 blocks (> 1 day) | 0 to 19 (linear decay) |

### Appeal Score

Derived from the outcomes of all appeals filed against a moderator.

- No appeals on record: score defaults to 100 (benefit of the doubt).
- Denied appeals (enforcement confirmed) contribute 2 points each toward the numerator.
- Partial reversals contribute 1 point each.
- Upheld appeals (enforcement overturned) contribute 0 points.

```
appeal_score = min(100, (denied * 2 + partial) * 100 / (total_appeals * 2))
```

### Consistency Score

Blends the appeal score with an appeal-rate penalty.

```
appeal_rate_pct = (actions_reviewed * 100) / total_actions_taken
penalty         = appeal_rate_pct / 2
base            = max(0, appeal_score - penalty)
consistency     = (base + appeal_score) / 2
```

---

## Architecture

```
communities
  |-- community-by-admin  (index: admin principal -> community-id)
  |-- moderators
  |     |-- moderator-by-principal  (index: principal + community-id -> moderator-id)
  |     |-- community-moderators    (roster membership)
  |-- incidents
  |     |-- incident-appeal         (index: incident-id -> appeal-id)
  |-- appeals
  |-- peer-reviews
```

Auto-incrementing counters (`next-community-id`, `next-moderator-id`, `next-incident-id`, `next-appeal-id`) serve as primary keys. Scores are stored directly on the moderator record and refreshed in place after every scoring event.

---

## Contract Functions

### Community Management

#### `register-community`

```clarity
(register-community (name (string-ascii 64)))
```

Registers a new community. The transaction sender becomes the community admin. Each principal may administer at most one community. Returns the new `community-id` on success.

| Parameter | Type | Description |
|---|---|---|
| name | string-ascii 64 | Display name of the community (must be non-empty) |

---

#### `transfer-community-admin`

```clarity
(transfer-community-admin (community-id uint) (new-admin principal))
```

Transfers the admin role of a community to a different principal. Only the current admin may call this. The new admin must not be the caller.

| Parameter | Type | Description |
|---|---|---|
| community-id | uint | ID of the community |
| new-admin | principal | Principal to receive admin privileges |

---

### Moderator Registration

#### `register-moderator`

```clarity
(register-moderator (community-id uint) (alias (string-ascii 32)))
```

Self-registers the transaction sender as a moderator candidate for a community. The moderator is created in an inactive state and cannot act until activated by the admin. Returns the new `moderator-id`.

| Parameter | Type | Description |
|---|---|---|
| community-id | uint | Community to join |
| alias | string-ascii 32 | Display name for the moderator (must be non-empty) |

---

#### `activate-moderator`

```clarity
(activate-moderator (community-id uint) (moderator-id uint))
```

Activates a registered but inactive moderator. Only the community admin may call this. Increments the community's total moderator count.

| Parameter | Type | Description |
|---|---|---|
| community-id | uint | Community the moderator belongs to |
| moderator-id | uint | ID of the moderator to activate |

---

#### `deactivate-moderator`

```clarity
(deactivate-moderator (community-id uint) (moderator-id uint))
```

Deactivates an active moderator, preventing them from responding to or resolving incidents. Only the community admin may call this.

| Parameter | Type | Description |
|---|---|---|
| community-id | uint | Community the moderator belongs to |
| moderator-id | uint | ID of the moderator to deactivate |

---

### Incident Management

#### `report-incident`

```clarity
(report-incident (community-id uint) (severity uint) (description (string-ascii 256)))
```

Reports a new moderation incident in a community. Any principal may call this. The incident is created with status `OPEN` (u1). Returns the new `incident-id`.

| Parameter | Type | Description |
|---|---|---|
| community-id | uint | Community where the incident occurred |
| severity | uint | Severity level: 1 LOW, 2 MEDIUM, 3 HIGH, 4 CRITICAL |
| description | string-ascii 256 | Description of the incident (must be non-empty) |

---

#### `assign-incident`

```clarity
(assign-incident (incident-id uint) (moderator-id uint))
```

Assigns an open incident to an active moderator. Only the community admin may call this. Records the assignment block height, which is used as the start time for cadence measurement.

| Parameter | Type | Description |
|---|---|---|
| incident-id | uint | ID of the incident to assign |
| moderator-id | uint | ID of the active moderator to assign |

---

#### `respond-to-incident`

```clarity
(respond-to-incident (incident-id uint) (action-taken (string-ascii 64)))
```

Logs the assigned moderator's first response to an incident. Calculates the response time in blocks from assignment and accumulates it into the moderator's cadence data. Triggers a score refresh. Advances incident status to `RESPONDED` (u2).

| Parameter | Type | Description |
|---|---|---|
| incident-id | uint | ID of the incident to respond to |
| action-taken | string-ascii 64 | Description of the enforcement action taken (must be non-empty) |

---

#### `resolve-incident`

```clarity
(resolve-incident (incident-id uint) (resolution-notes (string-ascii 256)))
```

Marks an incident as resolved by the assigned moderator. The incident must be in `OPEN` or `RESPONDED` status. Advances status to `RESOLVED` (u3).

| Parameter | Type | Description |
|---|---|---|
| incident-id | uint | ID of the incident to resolve |
| resolution-notes | string-ascii 256 | Summary of how the incident was resolved |

---

#### `close-incident`

```clarity
(close-incident (incident-id uint))
```

Closes a resolved incident, making its record immutable. Only the community admin may call this. The incident must be in `RESOLVED` status. Advances status to `CLOSED` (u4).

| Parameter | Type | Description |
|---|---|---|
| incident-id | uint | ID of the resolved incident to close |

---

### Appeal System

#### `file-appeal`

```clarity
(file-appeal (incident-id uint) (reason (string-ascii 256)))
```

Files an appeal against a moderator's enforcement decision on a specific incident. Only one appeal may exist per incident. The appellant cannot be the moderator whose decision is being appealed. The incident must have at least been responded to. Increments the moderator's total appeal and reviewed-action counters. Returns the new `appeal-id`.

| Parameter | Type | Description |
|---|---|---|
| incident-id | uint | ID of the incident being appealed |
| reason | string-ascii 256 | Grounds for the appeal (must be non-empty) |

---

#### `adjudicate-appeal`

```clarity
(adjudicate-appeal (appeal-id uint) (outcome uint) (outcome-notes (string-ascii 256)))
```

Adjudicates a pending appeal. Only the community admin may call this. Updates the target moderator's appeal outcome counters and triggers a full score refresh.

| Parameter | Type | Description |
|---|---|---|
| appeal-id | uint | ID of the pending appeal |
| outcome | uint | 2 UPHELD (overturned), 3 DENIED (confirmed), 4 PARTIAL |
| outcome-notes | string-ascii 256 | Explanation of the adjudication decision |

---

### Peer Review

#### `submit-peer-review`

```clarity
(submit-peer-review (incident-id uint) (consistency-rating uint) (notes (string-ascii 128)))
```

Allows a community admin to submit a numeric consistency rating for a resolved or closed incident. Ratings are stored per incident and reviewer but do not directly modify moderator scores in the current model; they serve as an on-chain audit record.

| Parameter | Type | Description |
|---|---|---|
| incident-id | uint | ID of the resolved or closed incident |
| consistency-rating | uint | Integer from 1 (poor) to 10 (excellent) |
| notes | string-ascii 128 | Optional qualitative notes |

---

### Score Refresh

#### `refresh-scores`

```clarity
(refresh-scores (moderator-id uint))
```

Publicly callable function that recomputes and persists cadence, appeal, consistency, and composite scores for any moderator using their current on-chain data. Useful for ensuring scores are current after bulk data changes.

| Parameter | Type | Description |
|---|---|---|
| moderator-id | uint | ID of the moderator whose scores should be refreshed |

---

### Read-Only Queries

#### `get-community`

```clarity
(get-community (community-id uint))
```

Returns the full community record including name, admin, creation block, active status, total incidents, and total moderators. Returns `none` if not found.

---

#### `get-community-by-admin`

```clarity
(get-community-by-admin (admin principal))
```

Returns the community ID associated with a given admin principal. Returns `none` if the principal does not administer any community.

---

#### `get-moderator`

```clarity
(get-moderator (moderator-id uint))
```

Returns the complete moderator record including all counters, raw score components, and the most recently computed scores.

---

#### `get-moderator-id`

```clarity
(get-moderator-id (who principal) (community-id uint))
```

Looks up the moderator ID for a given principal within a specific community.

---

#### `get-incident`

```clarity
(get-incident (incident-id uint))
```

Returns the full incident record including reporter, severity, status, assignment details, response timing, and resolution notes.

---

#### `get-appeal`

```clarity
(get-appeal (appeal-id uint))
```

Returns the full appeal record including appellant, target moderator, filing block, reason, status, reviewer, and outcome notes.

---

#### `get-incident-appeal`

```clarity
(get-incident-appeal (incident-id uint))
```

Returns the appeal ID associated with a specific incident, or `none` if no appeal has been filed.

---

#### `get-peer-review`

```clarity
(get-peer-review (incident-id uint) (reviewer principal))
```

Returns a peer review record for a specific incident and reviewer principal.

---

#### `get-effectiveness-scores`

```clarity
(get-effectiveness-scores (moderator-id uint))
```

Returns a summary tuple containing the moderator alias, all four scores, the last score update block height, incident counts, and appeal outcome counts. This is the primary read function for dashboards and leaderboards.

---

#### `get-avg-response-blocks`

```clarity
(get-avg-response-blocks (moderator-id uint))
```

Returns the moderator's average response time in blocks as an integer. Returns `some u0` if no responses have been recorded.

---

#### `get-community-moderator-entry`

```clarity
(get-community-moderator-entry (community-id uint) (moderator-id uint))
```

Returns the community roster membership entry for a moderator, including join block and active status.

---

#### `get-community-count`

```clarity
(get-community-count)
```

Returns the total number of communities registered on the contract.

---

#### `get-moderator-count`

```clarity
(get-moderator-count)
```

Returns the total number of moderators registered across all communities.

---

#### `get-incident-count`

```clarity
(get-incident-count)
```

Returns the total number of incidents reported across all communities.

---

#### `get-appeal-count`

```clarity
(get-appeal-count)
```

Returns the total number of appeals filed across all communities.

---

## Error Reference

| Code | Constant | Meaning |
|---|---|---|
| u100 | ERR-NOT-OWNER | Caller is not the contract owner |
| u101 | ERR-NOT-MODERATOR | Caller is not a moderator or is inactive |
| u102 | ERR-NOT-AUTHORIZED | Caller is not the entity required for this action |
| u103 | ERR-MODERATOR-EXISTS | Principal is already registered as a moderator in this community |
| u104 | ERR-MODERATOR-NOT-FOUND | No moderator found for the given ID |
| u105 | ERR-INCIDENT-NOT-FOUND | No incident found for the given ID |
| u106 | ERR-APPEAL-NOT-FOUND | No appeal found for the given ID |
| u107 | ERR-APPEAL-ALREADY-EXISTS | An appeal has already been filed for this incident |
| u108 | ERR-INVALID-STATUS | The entity is not in the required status for this operation |
| u109 | ERR-INVALID-SCORE | Peer review rating is outside the allowed range (1-10) |
| u110 | ERR-INCIDENT-CLOSED | Incident is already closed or resolved and cannot be modified |
| u111 | ERR-ALREADY-RESPONDED | A response has already been recorded for this incident |
| u112 | ERR-APPEAL-CLOSED | Appeal has already been adjudicated |
| u113 | ERR-SELF-APPEAL | A moderator cannot file an appeal against their own decision |
| u114 | ERR-INVALID-PARAM | A required parameter is missing, empty, or out of range |
| u115 | ERR-COMMUNITY-NOT-FOUND | No community found for the given ID |
| u116 | ERR-COMMUNITY-EXISTS | Caller has already registered a community |
| u117 | ERR-NOT-COMMUNITY-ADMIN | Caller is not the admin of the relevant community |
| u118 | ERR-MOD-NOT-IN-COMMUNITY | Moderator does not belong to the specified community |

---

## Status Codes

### Incident Status

| Value | Constant | Description |
|---|---|---|
| u1 | STATUS-OPEN | Incident reported, not yet assigned or responded to |
| u2 | STATUS-RESPONDED | Moderator has logged a first response and action |
| u3 | STATUS-RESOLVED | Moderator has marked the incident resolved |
| u4 | STATUS-CLOSED | Admin has closed the incident; record is immutable |

### Appeal Status

| Value | Constant | Description |
|---|---|---|
| u1 | APPEAL-PENDING | Appeal filed, awaiting admin adjudication |
| u2 | APPEAL-UPHELD | Enforcement action overturned in full |
| u3 | APPEAL-DENIED | Enforcement action confirmed |
| u4 | APPEAL-PARTIAL | Enforcement action partially overturned |

### Severity Levels

| Value | Constant | Description |
|---|---|---|
| u1 | SEVERITY-LOW | Minor rule violation |
| u2 | SEVERITY-MEDIUM | Moderate violation |
| u3 | SEVERITY-HIGH | Serious violation |
| u4 | SEVERITY-CRITICAL | Critical violation requiring immediate action |

---

## Installation

### Prerequisites

- [Clarinet](https://github.com/hirosystems/clarinet) v2.0 or later
- [Node.js](https://nodejs.org/) v18 or later (optional, for front-end integration)
- [Stacks CLI](https://docs.stacks.co/docs/cli) (optional, for mainnet/testnet deployment)

### Install Clarinet

**macOS via Homebrew:**

```bash
brew install clarinet
```

**Linux / Windows (via prebuilt binary):**

Download the latest release from the [Clarinet releases page](https://github.com/hirosystems/clarinet/releases) and place the binary on your `PATH`.

**Verify installation:**

```bash
clarinet --version
```

### Clone and Set Up the Project

```bash
git clone https://github.com/your-org/wardmesh.git
cd wardmesh
```

If starting from scratch, initialise a Clarinet project and place the contract file:

```bash
clarinet new wardmesh
cd wardmesh
cp /path/to/ward-mesh.clar contracts/ward-mesh.clar
```

Register the contract in `Clarinet.toml`:

```toml
[contracts.ward-mesh]
path = "contracts/ward-mesh.clar"
clarity_version = 3
epoch = "3.0"
```

### Check the Contract

```bash
clarinet check
```

A clean output with no errors or warnings confirms the contract is syntactically valid.

---

## Deployment

### Local Development (Clarinet Console)

Launch an interactive REPL with the contract deployed to a local simulated chain:

```bash
clarinet console
```

From the console you can call functions directly:

```clarity
(contract-call? .ward-mesh register-community "my-community")
```

### Running Tests

Place test files in the `tests/` directory using the Clarinet testing framework (Deno/Vitest). Run all tests with:

```bash
clarinet test
```

### Devnet Deployment

Start a local Devnet (Docker required):

```bash
clarinet devnet start
```

The contract is deployed automatically to Devnet using the accounts defined in `settings/Devnet.toml`. Interact via the Clarinet console pointed at Devnet or through a local Stacks API node.

### Testnet Deployment

1. Obtain testnet STX from the [Stacks testnet faucet](https://explorer.hiro.so/sandbox/faucet?chain=testnet).

2. Configure your deployer account in `settings/Testnet.toml`:

```toml
[accounts.deployer]
mnemonic = "your twelve or twenty four word mnemonic phrase here"
```

3. Deploy using the Stacks CLI:

```bash
stx deploy_contract \
  --contract_name ward-mesh \
  --source contracts/ward-mesh.clar \
  --fee 10000 \
  --nonce <your-nonce> \
  --testnet \
  --private_key <your-private-key>
```

Or use the Clarinet deployment plan feature:

```bash
clarinet deployments generate --testnet
clarinet deployments apply --testnet
```

### Mainnet Deployment

1. Fund your deployer wallet with sufficient STX to cover the contract deployment fee.

2. Generate and review the mainnet deployment plan:

```bash
clarinet deployments generate --mainnet
```

3. Review the generated plan in `deployments/default.mainnet-plan.yaml`, then apply:

```bash
clarinet deployments apply --mainnet
```

Confirm the transaction on the [Stacks Explorer](https://explorer.hiro.so/) before proceeding.

---

## Usage Walkthrough

The following sequence demonstrates a complete moderation lifecycle.

### 1. Register a Community

```clarity
;; Admin principal registers the community
(contract-call? .ward-mesh register-community "MyDAO")
;; Returns (ok u1) — community-id is 1
```

### 2. Register and Activate a Moderator

```clarity
;; Moderator principal self-registers
(contract-call? .ward-mesh register-moderator u1 "mod-alice")
;; Returns (ok u1) — moderator-id is 1

;; Admin principal activates the moderator
(contract-call? .ward-mesh activate-moderator u1 u1)
;; Returns (ok true)
```

### 3. Report and Assign an Incident

```clarity
;; Any principal reports an incident
(contract-call? .ward-mesh report-incident u1 u3 "Spam campaign in #general")
;; Returns (ok u1) — incident-id is 1

;; Admin assigns the incident to the moderator
(contract-call? .ward-mesh assign-incident u1 u1)
;; Returns (ok true)
```

### 4. Moderator Responds and Resolves

```clarity
;; Moderator responds with the action taken
(contract-call? .ward-mesh respond-to-incident u1 "Issued 24-hour mute")
;; Returns (ok true) — cadence score updated

;; Moderator resolves the incident
(contract-call? .ward-mesh resolve-incident u1 "User acknowledged the rules")
;; Returns (ok true)
```

### 5. Admin Closes the Incident

```clarity
(contract-call? .ward-mesh close-incident u1)
;; Returns (ok true)
```

### 6. File and Adjudicate an Appeal

```clarity
;; Affected user files an appeal
(contract-call? .ward-mesh file-appeal u1 "The mute was disproportionate")
;; Returns (ok u1) — appeal-id is 1

;; Admin adjudicates the appeal as denied (enforcement confirmed)
(contract-call? .ward-mesh adjudicate-appeal u1 u3 "Action was consistent with rule 4.2")
;; Returns (ok true) — moderator appeal and consistency scores updated
```

### 7. Read Effectiveness Scores

```clarity
(contract-call? .ward-mesh get-effectiveness-scores u1)
;; Returns (some { moderator-id: u1, alias: "mod-alice",
;;                 cadence-score: u95, consistency-score: u97,
;;                 appeal-score: u100, composite-score: u97, ... })
```