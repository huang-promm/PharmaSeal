# PharmaSeal

Anti-counterfeit protocol for pharmaceuticals built on the Stacks blockchain. Every pharmaceutical batch receives an immutable, on-chain chain of custody from the manufacturing lab to the dispensing pharmacy. Regulators, manufacturers, distributors, wholesalers, and pharmacies all participate in a permissioned audit trail that cannot be altered or erased.

---

## Table of Contents

- [Overview](#overview)
- [How It Works](#how-it-works)
- [Actor Roles](#actor-roles)
- [Batch Lifecycle](#batch-lifecycle)
- [Contract Reference](#contract-reference)
  - [Public Functions](#public-functions)
  - [Read-Only Functions](#read-only-functions)
  - [Error Codes](#error-codes)
- [Data Structures](#data-structures)
- [Installation](#installation)
- [Running Tests](#running-tests)
- [Deployment](#deployment)
- [Security Considerations](#security-considerations)

---

## Overview

Counterfeit pharmaceuticals cause hundreds of thousands of deaths annually. PharmaSeal addresses this by anchoring every batch of medication to the Stacks blockchain at the moment of manufacture. Each subsequent transfer of that batch — from factory to distributor, wholesaler to pharmacy — is recorded as an immutable custody log entry. Any party can verify the full provenance of a batch in seconds, and regulators can flag or recall batches directly on-chain.

---

## How It Works

1. The contract deployer (owner) registers trusted supply-chain actors and assigns each a role.
2. A registered manufacturer calls `register-batch` to create a new on-chain batch record with drug metadata, lot number, quantity, and an expiry block height.
3. The manufacturer transfers custody to a distributor via `transfer-custody`. The distributor confirms receipt via `confirm-receipt`.
4. This transfer-and-confirm pattern repeats through the supply chain until the batch reaches a pharmacy.
5. The pharmacy calls `dispense-batch` to mark the batch as dispensed to end consumers.
6. At any point, the original manufacturer or a regulator can call `recall-batch` to permanently flag the batch.
7. Regulators can independently call `verify-batch` to record a pass or fail inspection result.
8. Any external party — a patient, a pharmacist, a compliance tool — can call `authenticate-batch` to retrieve a complete authenticity summary without any transaction.

---

## Actor Roles

| Role ID | Name | Permissions |
|---------|------|-------------|
| 1 | Manufacturer | Register batches, transfer custody, issue recalls |
| 2 | Distributor | Transfer and receive custody |
| 3 | Wholesaler | Transfer and receive custody |
| 4 | Pharmacy | Transfer, receive custody, dispense batches |
| 5 | Regulator | Verify batches, issue recalls on any batch |

Actors are registered exclusively by the contract owner. An actor must be both registered and active to participate in any write operation.

---

## Batch Lifecycle

```
MANUFACTURED -> IN-TRANSIT -> RECEIVED -> IN-TRANSIT -> RECEIVED -> DISPENSED
                                                              |
                                                          RECALLED (at any stage)
```

| Status ID | Name | Description |
|-----------|------|-------------|
| 1 | MANUFACTURED | Batch has been registered by the manufacturer |
| 2 | IN-TRANSIT | Custody has been transferred to the next actor |
| 3 | RECEIVED | New custodian has confirmed receipt |
| 4 | DISPENSED | Pharmacy has dispensed to end consumers |
| 5 | RECALLED | Batch is under active recall |

---

## Contract Reference

### Public Functions

---

#### `register-actor`

Registers a new supply-chain participant. Only callable by the contract owner.

| Parameter | Type | Description |
|-----------|------|-------------|
| `actor` | `principal` | Stacks address of the actor to register |
| `name` | `string-ascii 64` | Human-readable name of the organization |
| `role` | `uint` | Role identifier (1–5, see Actor Roles table) |

Returns `(ok true)` on success.

---

#### `deactivate-actor`

Deactivates a registered actor, preventing them from performing any further supply-chain actions. Does not delete historical records. Only callable by the contract owner.

| Parameter | Type | Description |
|-----------|------|-------------|
| `actor` | `principal` | Address of the actor to deactivate |

Returns `(ok true)` on success.

---

#### `reactivate-actor`

Re-enables a previously deactivated actor. Only callable by the contract owner.

| Parameter | Type | Description |
|-----------|------|-------------|
| `actor` | `principal` | Address of the actor to reactivate |

Returns `(ok true)` on success.

---

#### `register-batch`

Creates a new pharmaceutical batch on-chain. Only callable by a registered, active manufacturer.

| Parameter | Type | Description |
|-----------|------|-------------|
| `drug-name` | `string-ascii 64` | Common or brand name of the drug |
| `drug-code` | `string-ascii 32` | Regulatory identifier such as NDC or EAN |
| `lot-number` | `string-ascii 32` | Manufacturer lot or batch number |
| `quantity` | `uint` | Number of units in the batch |
| `expiry-block` | `uint` | Stacks block height after which the batch is considered expired |

Returns `(ok batch-id)` where `batch-id` is the auto-incremented unique identifier for the batch. A genesis custody log entry is written automatically at registration.

---

#### `transfer-custody`

Transfers custody of a batch from the current custodian to the next supply-chain actor. Sets the batch status to `IN-TRANSIT`. Only callable by the current custodian.

| Parameter | Type | Description |
|-----------|------|-------------|
| `batch-id` | `uint` | Identifier of the batch to transfer |
| `to-custodian` | `principal` | Address of the receiving actor |
| `notes` | `string-ascii 128` | Free-text transfer notes recorded in the custody log |

Returns `(ok new-entry-index)`. The batch must not be recalled or dispensed, and the recipient must be a registered, active actor.

---

#### `confirm-receipt`

Called by the current custodian to acknowledge physical receipt of a batch. Sets the batch status from `IN-TRANSIT` to `RECEIVED`. Only callable by the current custodian when the batch status is `IN-TRANSIT`.

| Parameter | Type | Description |
|-----------|------|-------------|
| `batch-id` | `uint` | Identifier of the batch to confirm |
| `notes` | `string-ascii 128` | Free-text receipt notes recorded in the custody log |

Returns `(ok new-entry-index)`.

---

#### `dispense-batch`

Marks a batch as dispensed to end consumers. Only callable by a registered, active pharmacy that is the current custodian.

| Parameter | Type | Description |
|-----------|------|-------------|
| `batch-id` | `uint` | Identifier of the batch to dispense |
| `notes` | `string-ascii 128` | Dispensing notes recorded in the custody log |

Returns `(ok new-entry-index)`. Increments the global `total-dispensed` counter.

---

#### `recall-batch`

Issues a recall for a batch, permanently setting its status to `RECALLED`. Callable by the original manufacturer of the batch or any registered, active regulator.

| Parameter | Type | Description |
|-----------|------|-------------|
| `batch-id` | `uint` | Identifier of the batch to recall |
| `reason` | `string-ascii 128` | Mandatory recall reason stored in both the custody log and the batch record |

Returns `(ok batch-id)`. Increments the global `total-recalls` counter.

---

#### `verify-batch`

Records an official regulatory inspection result for a batch. Only callable by a registered, active regulator. Multiple calls will overwrite the previous verification for the same batch.

| Parameter | Type | Description |
|-----------|------|-------------|
| `batch-id` | `uint` | Identifier of the batch to verify |
| `passed` | `bool` | `true` if the batch passed inspection, `false` if it failed |
| `notes` | `string-ascii 128` | Inspector notes |

Returns `(ok true)`.

---

### Read-Only Functions

---

#### `get-batch`

Returns the full batch record or `none` if the batch does not exist.

| Parameter | Type | Description |
|-----------|------|-------------|
| `batch-id` | `uint` | Batch identifier |

---

#### `get-custody-entry`

Returns a single custody log entry by batch ID and entry index.

| Parameter | Type | Description |
|-----------|------|-------------|
| `batch-id` | `uint` | Batch identifier |
| `entry` | `uint` | Zero-based entry index |

---

#### `get-actor`

Returns the full actor record for a given principal or `none`.

| Parameter | Type | Description |
|-----------|------|-------------|
| `actor` | `principal` | Stacks address of the actor |

---

#### `get-verification`

Returns the most recent regulator verification for a batch or `none`.

| Parameter | Type | Description |
|-----------|------|-------------|
| `batch-id` | `uint` | Batch identifier |

---

#### `is-recalled`

Returns `true` if the batch status is `RECALLED`, `false` otherwise.

| Parameter | Type | Description |
|-----------|------|-------------|
| `batch-id` | `uint` | Batch identifier |

---

#### `is-expired`

Returns `true` if the current Stacks block height is greater than or equal to the batch's `expiry-block`.

| Parameter | Type | Description |
|-----------|------|-------------|
| `batch-id` | `uint` | Batch identifier |

---

#### `get-current-custodian`

Returns `(some principal)` of the current custodian or `none` if the batch does not exist.

| Parameter | Type | Description |
|-----------|------|-------------|
| `batch-id` | `uint` | Batch identifier |

---

#### `get-custody-count`

Returns `(some uint)` representing the total number of custody log entries for a batch.

| Parameter | Type | Description |
|-----------|------|-------------|
| `batch-id` | `uint` | Batch identifier |

---

#### `get-manufacturer-batch-count`

Returns the total number of batches registered by a specific manufacturer.

| Parameter | Type | Description |
|-----------|------|-------------|
| `mfr` | `principal` | Manufacturer principal |

---

#### `get-protocol-stats`

Returns a map of global protocol statistics.

```
{
  total-batches:   uint,
  total-actors:    uint,
  total-recalls:   uint,
  total-dispensed: uint
}
```

No parameters.

---

#### `get-latest-batch-id`

Returns the most recently issued batch ID as a `uint`. Returns `u0` if no batches have been registered.

No parameters.

---

#### `check-actor-role`

Returns `true` if the given principal is a registered, active actor with the specified role.

| Parameter | Type | Description |
|-----------|------|-------------|
| `actor` | `principal` | Address to check |
| `expected-role` | `uint` | Role ID to match against |

---

#### `authenticate-batch`

Returns `(some {...})` containing a composite authenticity summary, or `none` if the batch does not exist. This is the primary function for downstream verification tools and end-user applications.

| Parameter | Type | Description |
|-----------|------|-------------|
| `batch-id` | `uint` | Batch identifier |

Response fields:

| Field | Type | Description |
|-------|------|-------------|
| `batch-id` | `uint` | Batch identifier |
| `drug-name` | `string-ascii 64` | Drug name |
| `drug-code` | `string-ascii 32` | Regulatory drug code |
| `lot-number` | `string-ascii 32` | Lot number |
| `manufacturer` | `principal` | Registering manufacturer |
| `status` | `uint` | Current status code |
| `is-recalled` | `bool` | Whether the batch is under recall |
| `is-expired` | `bool` | Whether the batch has passed its expiry block |
| `custody-hops` | `uint` | Number of custody events recorded |
| `verified` | `bool` | Whether a regulator verification exists |

---

### Error Codes

| Code | Constant | Cause |
|------|----------|-------|
| u100 | ERR-NOT-AUTHORIZED | Caller does not have permission for this operation |
| u101 | ERR-BATCH-NOT-FOUND | No batch exists for the given ID |
| u102 | ERR-BATCH-ALREADY-EXISTS | A batch with this ID already exists |
| u103 | ERR-INVALID-STATUS | Operation not permitted given the current batch status |
| u104 | ERR-NOT-CURRENT-CUSTODIAN | Caller is not the batch's current custodian |
| u105 | ERR-ACTOR-NOT-REGISTERED | Principal is not a registered or active actor |
| u106 | ERR-ACTOR-ALREADY-EXISTS | An actor record already exists for this principal |
| u107 | ERR-BATCH-RECALLED | Operation cannot be performed on a recalled batch |
| u108 | ERR-BATCH-DISPENSED | Operation cannot be performed on a dispensed batch |
| u109 | ERR-INVALID-ACTOR-ROLE | Role value is not in the range 1–5 |
| u110 | ERR-INVALID-EXPIRY | Expiry block must be greater than the current block height |
| u111 | ERR-EMPTY-STRING | A required string parameter was empty |
| u112 | ERR-TRANSFER-TO-SELF | Custody cannot be transferred to the current custodian |

---

## Data Structures

### `actors` map

Keyed by `principal`.

| Field | Type | Description |
|-------|------|-------------|
| `name` | `string-ascii 64` | Organization name |
| `role` | `uint` | Role ID (1–5) |
| `active` | `bool` | Whether the actor is currently active |
| `registered-at` | `uint` | Block height at registration |
| `registered-by` | `principal` | Contract owner who registered this actor |

### `batches` map

Keyed by `uint` (batch ID).

| Field | Type | Description |
|-------|------|-------------|
| `batch-id` | `uint` | Auto-incremented unique identifier |
| `drug-name` | `string-ascii 64` | Drug name |
| `drug-code` | `string-ascii 32` | Regulatory code |
| `lot-number` | `string-ascii 32` | Lot or batch number |
| `quantity` | `uint` | Number of units |
| `manufacturer` | `principal` | Registering manufacturer |
| `manufactured-at` | `uint` | Block height at registration |
| `expiry-block` | `uint` | Block height at expiry |
| `status` | `uint` | Current status code |
| `current-custodian` | `principal` | Current holder of the batch |
| `custody-count` | `uint` | Total custody log entries |
| `recall-reason` | `(optional string-ascii 128)` | Recall reason if recalled |

### `custody-log` map

Keyed by `{ batch-id: uint, entry: uint }`.

| Field | Type | Description |
|-------|------|-------------|
| `from-custodian` | `principal` | Sender of the transfer |
| `to-custodian` | `principal` | Receiver of the transfer |
| `transferred-at` | `uint` | Block height at transfer |
| `notes` | `string-ascii 128` | Transfer or event notes |
| `status-at-transfer` | `uint` | Batch status at the time of this entry |

Maximum of 50 custody log entries per batch (`MAX-CUSTODY-ENTRIES = u50`).

### `regulator-verifications` map

Keyed by `uint` (batch ID). Stores only the most recent verification per batch.

| Field | Type | Description |
|-------|------|-------------|
| `verified-by` | `principal` | Regulator who performed the verification |
| `verified-at` | `uint` | Block height at verification |
| `passed` | `bool` | Inspection result |
| `notes` | `string-ascii 128` | Inspector notes |

---

## Installation

### Prerequisites

- [Clarinet](https://github.com/hirosystems/clarinet) v2.0 or later
- [Node.js](https://nodejs.org/) v18 or later (for test scripts, optional)
- Git

### Install Clarinet

On macOS via Homebrew:

```
brew install clarinet
```

On Linux or Windows via the installer script, follow the instructions at https://github.com/hirosystems/clarinet.

Verify the installation:

```
clarinet --version
```

### Clone the Repository

```
git clone https://github.com/your-org/pharmaseal.git
cd pharmaseal
```

### Project Structure

```
pharmaseal/
  contracts/
    pharmaseal.clar
  tests/
    pharmaseal_test.ts
  Clarinet.toml
  settings/
    Devnet.toml
    Testnet.toml
    Mainnet.toml
```

### Validate the Contract

```
clarinet check
```

This performs static analysis and type checking on all contracts in the project without deploying anything.

---

## Running Tests

Clarinet ships with an integrated test runner backed by Deno.

Run the full test suite:

```
clarinet test
```

Run a specific test file:

```
clarinet test tests/pharmaseal_test.ts
```

Open the interactive REPL to experiment with contract calls manually:

```
clarinet console
```

Inside the REPL you can simulate the full lifecycle:

```clarity
;; Register a manufacturer
(contract-call? .pharmaseal register-actor 'ST1PQHQKV0RJXZFY1DGX8MNSNYVE3VGZJSRTPGZGM "Acme Pharma" u1)

;; Register a pharmacy
(contract-call? .pharmaseal register-actor 'ST2CY5V39NHDPWSXMW9QDT3HC3GD6Q6XX4CFRK9AG "City Pharmacy" u4)

;; Register a batch (call as manufacturer)
(contract-call? .pharmaseal register-batch "Amoxicillin 500mg" "NDC-0093-4154" "LOT-2026-001" u10000 u200000)

;; Authenticate a batch
(contract-call? .pharmaseal authenticate-batch u1)
```

---

## Deployment

### Deploy to Devnet (Local)

Devnet spins up a local Stacks blockchain with pre-funded accounts for testing.

Start devnet:

```
clarinet integrate
```

This command reads `settings/Devnet.toml`, starts a local Bitcoin node, a local Stacks node, and the Stacks API. Contracts are deployed automatically according to `Clarinet.toml`.

### Deploy to Testnet

1. Ensure you have a funded Stacks testnet wallet. You can obtain testnet STX from the Stacks testnet faucet at https://explorer.hiro.so/sandbox/faucet?chain=testnet.

2. Add your deployer account to `settings/Testnet.toml`:

```toml
[accounts.deployer]
mnemonic = "your twenty four word mnemonic phrase goes here ..."
```

3. Deploy:

```
clarinet deployments apply --manifest deployments/default.devnet-plan.yaml --testnet
```

Or generate a deployment plan and apply it:

```
clarinet deployments generate --testnet
clarinet deployments apply --testnet
```

4. Note the deployed contract address from the output. It will follow the pattern `ST.../pharmaseal`.

### Deploy to Mainnet

Mainnet deployment follows the same process as testnet. Use a funded mainnet wallet and substitute `--mainnet` for `--testnet` in the commands above.

```
clarinet deployments generate --mainnet
clarinet deployments apply --mainnet
```

Verify the deployment on the Stacks Explorer at https://explorer.hiro.so.

### Post-Deployment Setup

After the contract is deployed, the deploying address is automatically set as `CONTRACT-OWNER`. The owner must register at least one manufacturer before any batches can be recorded:

```
clarinet deployments apply --mainnet
```

Then call `register-actor` for each supply-chain participant, assigning the appropriate role. This can be done via the Stacks Explorer sandbox, the Hiro Wallet, or any client library such as `@stacks/transactions`.

Example using the Stacks CLI:

```
stx call_contract_func <contract-address> pharmaseal register-actor \
  <actor-principal> '"Acme Pharma"' 1 \
  --privateKey <deployer-private-key> \
  --testnet
```

---

## Security Considerations

- **Owner key custody.** The `CONTRACT-OWNER` constant is set at deploy time to `tx-sender` and cannot be changed. The deploying private key must be stored securely. Loss of this key means no new actors can ever be registered or deactivated.
- **Custody log cap.** Each batch supports a maximum of 50 custody log entries. Supply chains with unusually long routing paths should account for this limit when designing workflows.
- **Expiry is block-height-based.** Stacks block times average roughly 10 minutes but can vary. Map expected calendar dates to block heights with appropriate safety margins.
- **Verification is not append-only.** Calling `verify-batch` a second time overwrites the previous verification. If a full audit of verification history is required, that logic must be added or tracked off-chain.
- **No access control on read-only functions.** All batch, custody, and actor data is publicly readable on-chain. Do not store personally identifiable information in any field.
- **Recall does not freeze custody transfers that are in-flight.** A recall sets the status to `RECALLED` and prevents future transfers, but the current custodian address at the time of recall is preserved in the batch record. Off-chain processes should monitor the `is-recalled` flag to handle physical logistics.