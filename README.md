# MotorSeal

Automotive parts authentication and recall coordination built on the Stacks blockchain using Clarity. MotorSeal tracks components across every stage of their lifecycle — from the factory floor through distribution, installation, and eventual retirement — while providing a tamper-proof record for recall issuance and resolution.

---

## Table of Contents

- [Overview](#overview)
- [Features](#features)
- [Architecture](#architecture)
  - [Actor Roles](#actor-roles)
  - [Part Lifecycle](#part-lifecycle)
  - [Recall Severity Levels](#recall-severity-levels)
- [Contract Functions](#contract-functions)
  - [Actor Management](#actor-management)
  - [Part Registration](#part-registration)
  - [Part Transfer and Custody](#part-transfer-and-custody)
  - [Recall Management](#recall-management)
  - [Inspection and Certification](#inspection-and-certification)
  - [Part Retirement](#part-retirement)
  - [Read-Only Functions](#read-only-functions)
- [Error Codes](#error-codes)
- [Installation](#installation)
- [Deployment](#deployment)
- [Usage Examples](#usage-examples)
- [Security Considerations](#security-considerations)
- [License](#license)

---

## Overview

MotorSeal solves a longstanding problem in the automotive industry: the absence of a single, immutable source of truth for part provenance and recall status. Counterfeit parts, incomplete recall campaigns, and opaque supply chains create safety risks and liability exposure for every stakeholder in the chain.

By recording every custody handoff and recall event on-chain, MotorSeal gives manufacturers, distributors, dealers, repair shops, and inspectors a shared, verifiable ledger. A repair technician scanning a part serial number can instantly confirm whether the component is genuine, whether it is under an active recall, which vehicle it was previously installed in, and how many quality certifications it has received.

---

## Features

- **End-to-end part provenance** — immutable custody chain from manufacture through installation and retirement
- **Serial number indexing** — look up any part record instantly by its manufacturer serial number
- **Role-based access control** — five distinct actor roles with per-function permission enforcement
- **Structured recall lifecycle** — issue, flag individual parts, resolve per-part, and formally close recalls
- **Recall severity tiers** — four-level severity classification (low, medium, high, critical)
- **Vehicle VIN linking** — associate an installed part with the specific vehicle it was fitted to
- **Inspector certifications** — append multiple quality certifications to any part at any lifecycle stage
- **Status progression enforcement** — lifecycle status can only advance forward; rollbacks are rejected
- **Recall transfer guard** — recalled parts cannot be transferred until the recall is resolved
- **Human-readable label decoders** — on-chain functions translate status, severity, and role integers to strings
- **Global statistics** — single read-only call returns total parts, total recalls, and next-ID counters

---

## Architecture

### Actor Roles

All participants must be registered by the contract owner before they can interact with parts or recalls. Each actor carries exactly one role.

| Role constant | Value | Permitted actions |
|---|---|---|
| `ROLE-MANUFACTURER` | 1 | Register parts, issue recalls, flag parts under recall, close recalls |
| `ROLE-DISTRIBUTOR` | 2 | Transfer parts through the supply chain |
| `ROLE-DEALER` | 3 | Transfer parts, link parts to vehicles, resolve recalls |
| `ROLE-REPAIR-SHOP` | 4 | Transfer parts, link parts to vehicles, resolve recalls |
| `ROLE-INSPECTOR` | 5 | Certify part quality at any lifecycle stage |

The contract deployer (`CONTRACT-OWNER`) retains superuser privileges: registering and deactivating actors, issuing and closing recalls, flagging and resolving recalled parts, and retiring parts on behalf of any owner.

### Part Lifecycle

Status values are monotonically increasing integers. A transfer may only advance the status; it may never decrease it. The `STATUS-RECALLED` state is set exclusively through `flag-part-recalled` and never through a normal transfer.

```
MANUFACTURED (1) -> IN-TRANSIT (2) -> AT-WAREHOUSE (3) -> AT-DEALER (4) -> INSTALLED (5)
                                                                                  |
                                                                          RECALLED (6)
                                                                                  |
                                                                          REPLACED (7)

Any non-recalled status -> RETIRED (8)
```

### Recall Severity Levels

| Constant | Value | Meaning |
|---|---|---|
| `SEVERITY-LOW` | 1 | Minor defect, low safety impact |
| `SEVERITY-MEDIUM` | 2 | Moderate defect, potential safety concern |
| `SEVERITY-HIGH` | 3 | Significant defect, elevated safety risk |
| `SEVERITY-CRITICAL` | 4 | Immediate safety hazard, urgent action required |

---

## Contract Functions

### Actor Management

#### `register-actor`

```clarity
(register-actor (address principal) (role uint) (name (string-ascii 64)) (license-id (string-ascii 32)))
```

Registers a new supply-chain participant. Only the contract owner may call this function.

| Parameter | Type | Description |
|---|---|---|
| `address` | `principal` | Stacks address of the actor being registered |
| `role` | `uint` | Role integer (1-4); see Actor Roles table |
| `name` | `string-ascii 64` | Human-readable organisation name |
| `license-id` | `string-ascii 32` | Regulatory or business license identifier |

Returns `(ok true)` on success. Errors if the caller is not the contract owner, the role is out of range, any string parameter is empty, or the address is already registered.

---

#### `deactivate-actor`

```clarity
(deactivate-actor (address principal))
```

Sets an actor's `is-active` flag to `false`, preventing them from performing any role-gated actions. Historical records are preserved. Only the contract owner may call this function.

| Parameter | Type | Description |
|---|---|---|
| `address` | `principal` | Address of the actor to deactivate |

Returns `(ok true)` on success.

---

#### `reactivate-actor`

```clarity
(reactivate-actor (address principal))
```

Restores a previously deactivated actor to active status. Only the contract owner may call this function.

| Parameter | Type | Description |
|---|---|---|
| `address` | `principal` | Address of the actor to reactivate |

Returns `(ok true)` on success.

---

### Part Registration

#### `register-part`

```clarity
(register-part (serial-number (string-ascii 64)) (part-number (string-ascii 32)) (part-type (string-ascii 64)) (batch-id (string-ascii 32)))
```

Mints a new part record on-chain and records the genesis custody entry. Caller must be a registered, active manufacturer.

| Parameter | Type | Description |
|---|---|---|
| `serial-number` | `string-ascii 64` | Globally unique manufacturer serial number |
| `part-number` | `string-ascii 32` | Manufacturer part number (SKU/OEM reference) |
| `part-type` | `string-ascii 64` | Descriptive part category (e.g., "brake caliper") |
| `batch-id` | `string-ascii 32` | Production batch identifier for group recall targeting |

Returns `(ok part-id)` where `part-id` is the auto-incremented integer assigned to the new part. Errors if the serial number is already registered or any required string is empty.

---

### Part Transfer and Custody

#### `transfer-part`

```clarity
(transfer-part (part-id uint) (new-owner principal) (new-status uint) (location (string-ascii 128)) (notes (string-ascii 256)))
```

Transfers ownership of a part to a new registered actor and advances its lifecycle status. Appends an immutable entry to the custody chain. Caller must be the current owner of the part.

| Parameter | Type | Description |
|---|---|---|
| `part-id` | `uint` | Numeric part identifier returned by `register-part` |
| `new-owner` | `principal` | Address of the receiving actor (must be registered and active) |
| `new-status` | `uint` | New lifecycle status (must be greater than current status; cannot be `STATUS-RECALLED`) |
| `location` | `string-ascii 128` | Physical or logical location description at time of transfer |
| `notes` | `string-ascii 256` | Free-text transfer notes for audit purposes |

Returns `(ok true)` on success. Errors if the part is under active recall, if the new status does not advance the lifecycle, or if the new owner is not a registered active actor.

---

#### `link-to-vehicle`

```clarity
(link-to-vehicle (part-id uint) (vin (string-ascii 17)))
```

Associates a part with a specific vehicle using its 17-character VIN and sets the part status to `STATUS-INSTALLED`. Caller must be the current owner and must hold the dealer or repair-shop role.

| Parameter | Type | Description |
|---|---|---|
| `part-id` | `uint` | Numeric part identifier |
| `vin` | `string-ascii 17` | ISO 3779 Vehicle Identification Number (exactly 17 characters) |

Returns `(ok true)` on success. Errors if the VIN length is not exactly 17, the part is recalled, or the caller does not hold the correct role.

---

### Recall Management

#### `issue-recall`

```clarity
(issue-recall (part-number (string-ascii 32)) (batch-id (optional (string-ascii 32))) (severity uint) (reason (string-ascii 256)) (remedy (string-ascii 256)))
```

Creates a new open recall record targeting a part number and optional production batch. Callable by the contract owner or any registered manufacturer.

| Parameter | Type | Description |
|---|---|---|
| `part-number` | `string-ascii 32` | Part number affected by this recall |
| `batch-id` | `(optional (string-ascii 32))` | Optional batch ID to scope the recall to a specific production run; pass `none` for all batches |
| `severity` | `uint` | Severity level (1-4); see Recall Severity Levels table |
| `reason` | `string-ascii 256` | Description of the defect or safety concern |
| `remedy` | `string-ascii 256` | Instructions for resolving the issue |

Returns `(ok recall-id)` where `recall-id` is the auto-incremented integer for the new recall.

---

#### `flag-part-recalled`

```clarity
(flag-part-recalled (part-id uint) (recall-id uint))
```

Marks a specific part as affected by an open recall. Sets the part status to `STATUS-RECALLED`, prevents further transfers, and increments the recall's `affected-count`. Callable by the contract owner or a manufacturer.

| Parameter | Type | Description |
|---|---|---|
| `part-id` | `uint` | Numeric part identifier to flag |
| `recall-id` | `uint` | Recall under which the part is being flagged |

Returns `(ok true)` on success. Errors if the part number does not match the recall's part number, the part is already recalled, or the recall is closed.

---

#### `resolve-recall-for-part`

```clarity
(resolve-recall-for-part (part-id uint) (recall-id uint) (notes (string-ascii 256)))
```

Records that the recall remedy has been performed on a specific part. Sets the part status to `STATUS-REPLACED`, clears the recall flag, and increments the recall's `resolved-count`. Callable by dealers, repair shops, or the contract owner.

| Parameter | Type | Description |
|---|---|---|
| `part-id` | `uint` | Numeric part identifier being remedied |
| `recall-id` | `uint` | Recall being resolved for this part |
| `notes` | `string-ascii 256` | Description of the remedy action taken |

Returns `(ok true)` on success. Errors if the recall is closed, the part is not in a recalled state, or the part-recall link is already marked resolved.

---

#### `close-recall`

```clarity
(close-recall (recall-id uint))
```

Formally closes a recall campaign and records the closing block height. Callable by the contract owner or a manufacturer.

| Parameter | Type | Description |
|---|---|---|
| `recall-id` | `uint` | Numeric recall identifier to close |

Returns `(ok true)` on success. Errors if the recall is already closed.

---

### Inspection and Certification

#### `certify-part`

```clarity
(certify-part (part-id uint) (passed bool) (notes (string-ascii 256)))
```

Appends a quality certification record to a part. Multiple certifications can be recorded across the part's lifetime. Caller must be a registered, active inspector.

| Parameter | Type | Description |
|---|---|---|
| `part-id` | `uint` | Numeric part identifier to certify |
| `passed` | `bool` | `true` if the part passed inspection; `false` if it failed |
| `notes` | `string-ascii 256` | Inspection findings and observations |

Returns `(ok cert-index)` where `cert-index` is the zero-based index of the new certification record for subsequent retrieval.

---

### Part Retirement

#### `retire-part`

```clarity
(retire-part (part-id uint) (notes (string-ascii 256)))
```

Permanently retires a part from service. Sets the status to `STATUS-RETIRED` and appends a final custody entry. Caller must be the current owner of the part.

| Parameter | Type | Description |
|---|---|---|
| `part-id` | `uint` | Numeric part identifier to retire |
| `notes` | `string-ascii 256` | Reason for retirement or end-of-life notes |

Returns `(ok true)` on success. Errors if the part is under active recall or is already retired.

---

### Read-Only Functions

#### `get-part`

```clarity
(get-part (part-id uint))
```

Returns the full part record as an optional map, or `none` if the part ID does not exist.

---

#### `get-part-by-serial`

```clarity
(get-part-by-serial (serial-number (string-ascii 64)))
```

Looks up the full part record using the manufacturer serial number. Returns the part map or `none`.

---

#### `get-part-id-by-serial`

```clarity
(get-part-id-by-serial (serial-number (string-ascii 64)))
```

Returns `{ part-id: uint }` for the given serial number, or `none` if not found.

---

#### `get-custody-entry`

```clarity
(get-custody-entry (part-id uint) (entry-index uint))
```

Returns a single custody chain entry at the specified index, or `none`. Entries are zero-indexed.

---

#### `get-custody-chain-length`

```clarity
(get-custody-chain-length (part-id uint))
```

Returns the total number of custody entries recorded for the part as a `uint`. Includes the genesis entry created at registration.

---

#### `get-recall`

```clarity
(get-recall (recall-id uint))
```

Returns the full recall record including affected and resolved counts, severity, reason, remedy, and open/closed status.

---

#### `get-recall-part-status`

```clarity
(get-recall-part-status (recall-id uint) (part-id uint))
```

Returns `{ resolved: bool, resolved-at: (optional uint) }` for a specific part-recall linkage, or `none` if the part has not been flagged under that recall.

---

#### `get-actor`

```clarity
(get-actor (address principal))
```

Returns the actor record for the given address, or `none` if the address is not registered.

---

#### `get-certification`

```clarity
(get-certification (part-id uint) (cert-index uint))
```

Returns the certification record at the specified index for the given part.

---

#### `get-certification-count`

```clarity
(get-certification-count (part-id uint))
```

Returns the total number of certifications recorded for the part as a `uint`.

---

#### `is-part-recalled`

```clarity
(is-part-recalled (part-id uint))
```

Returns `true` if the part is currently under an active recall, `false` otherwise.

---

#### `get-part-status`

```clarity
(get-part-status (part-id uint))
```

Returns `(some uint)` representing the current lifecycle status, or `none` if the part does not exist.

---

#### `get-part-vehicle`

```clarity
(get-part-vehicle (part-id uint))
```

Returns `(some (string-ascii 17))` with the linked VIN if the part has been installed in a vehicle, otherwise `none`.

---

#### `get-stats`

```clarity
(get-stats)
```

Returns a map of global contract statistics:

```clarity
{
  total-parts:    uint,
  total-recalls:  uint,
  next-part-id:   uint,
  next-recall-id: uint
}
```

---

#### `status-label`

```clarity
(status-label (status uint))
```

Decodes a status integer to a human-readable string. Returns one of: `"manufactured"`, `"in-transit"`, `"at-warehouse"`, `"at-dealer"`, `"installed"`, `"recalled"`, `"replaced"`, `"retired"`, or `"unknown"`.

---

#### `severity-label`

```clarity
(severity-label (severity uint))
```

Decodes a severity integer to a human-readable string. Returns one of: `"low"`, `"medium"`, `"high"`, `"critical"`, or `"unknown"`.

---

#### `role-label`

```clarity
(role-label (role uint))
```

Decodes a role integer to a human-readable string. Returns one of: `"manufacturer"`, `"distributor"`, `"dealer"`, `"repair-shop"`, `"inspector"`, or `"unknown"`.

---

## Error Codes

| Constant | Code | Meaning |
|---|---|---|
| `ERR-NOT-AUTHORIZED` | u100 | Caller lacks permission for the requested action |
| `ERR-PART-NOT-FOUND` | u101 | No part exists with the given ID |
| `ERR-PART-ALREADY-EXISTS` | u102 | A part with this serial number is already registered |
| `ERR-INVALID-STATUS` | u103 | Requested status transition is not permitted |
| `ERR-NOT-REGISTERED` | u104 | Target address is not a registered actor |
| `ERR-ALREADY-REGISTERED` | u105 | Address is already registered as an actor |
| `ERR-RECALL-NOT-FOUND` | u106 | No recall exists with the given ID |
| `ERR-RECALL-ALREADY-EXISTS` | u107 | Reserved for duplicate recall detection |
| `ERR-PART-RECALLED` | u108 | Operation is not permitted while the part is under recall |
| `ERR-INVALID-ROLE` | u109 | Role integer is outside the valid range (1-5) |
| `ERR-TRANSFER-NOT-ALLOWED` | u110 | Transfer is blocked by current part or recall state |
| `ERR-INVALID-INPUT` | u111 | A required string parameter is empty or a value is out of range |
| `ERR-RECALL-CLOSED` | u112 | Operation requires an open recall but the recall is already closed |

---

## Installation

MotorSeal uses [Clarinet](https://github.com/hirosystems/clarinet), the Clarity development toolchain maintained by Hiro Systems.

**Prerequisites**

- [Rust toolchain](https://rustup.rs/) (stable)
- Clarinet v2 or later

**Install Clarinet**

```bash
# macOS via Homebrew
brew install clarinet

# Or via Cargo
cargo install clarinet
```

**Clone the repository and verify the installation**

```bash
git clone https://github.com/your-org/motorseal.git
cd motorseal
clarinet check
```

`clarinet check` parses and type-checks all Clarity contracts in the project. A successful run produces no errors.

**Run the test suite**

```bash
clarinet test
```

**Launch an interactive console**

```bash
clarinet console
```

The console loads the contract into a simulated chain environment, giving you a REPL to call functions directly.

---

## Deployment

### Local Devnet

Start a local Stacks devnet with the contract pre-deployed:

```bash
clarinet integrate
```

This command spins up a local Bitcoin node and Stacks node, deploys all contracts defined in `Clarinet.toml`, and streams block events to your terminal.

### Testnet Deployment

1. Fund a Stacks testnet wallet using the [Stacks testnet faucet](https://explorer.hiro.so/sandbox/faucet?chain=testnet).

2. Add the deployer account to `settings/Testnet.toml`:

```toml
[accounts.deployer]
mnemonic = "your twenty four word mnemonic phrase goes here"
```

3. Deploy with Clarinet:

```bash
clarinet deployments apply --testnet
```

4. Confirm the deployment by querying the contract on the [Hiro Explorer](https://explorer.hiro.so/?chain=testnet).

### Mainnet Deployment

1. Ensure the deployer wallet holds sufficient STX to cover transaction fees.

2. Generate a deployment plan:

```bash
clarinet deployments generate --mainnet
```

3. Review the generated plan in `deployments/` and apply it:

```bash
clarinet deployments apply --mainnet
```

After deployment, record the deployed contract address and update any off-chain services that reference it.

---

## Usage Examples

The following examples use the Clarinet console. The wallet aliases (`deployer`, `manufacturer-1`, etc.) map to addresses defined in `settings/Devnet.toml`.

**Register actors**

```clarity
;; Register a manufacturer
(contract-call? .motorseal register-actor 'ST1MANUFACTURER ROLE-MANUFACTURER "Apex Auto Parts Inc" "MFG-2024-001")

;; Register a dealer
(contract-call? .motorseal register-actor 'ST2DEALER ROLE-DEALER "Downtown Motors" "DLR-2024-042")

;; Register an inspector
(contract-call? .motorseal register-actor 'ST3INSPECTOR ROLE-INSPECTOR "SafeCheck Automotive" "INS-2024-007")
```

**Register and transfer a part**

```clarity
;; Manufacturer registers a brake caliper
(contract-call? .motorseal register-part "SN-BC-20240101-001" "BC-4501" "brake caliper" "BATCH-2024-Q1")

;; Manufacturer ships part to dealer (part-id 1)
(contract-call? .motorseal transfer-part u1 'ST2DEALER u4 "Downtown Motors, Chicago IL" "Shipped via standard freight")
```

**Issue and resolve a recall**

```clarity
;; Manufacturer issues a recall for all BC-4501 parts
(contract-call? .motorseal issue-recall "BC-4501" none u3 "Piston seal may fail under sustained high temperature" "Replace seal assembly using kit BC-4501-REMEDY")

;; Flag part-id 1 under recall-id 1
(contract-call? .motorseal flag-part-recalled u1 u1)

;; Dealer resolves the recall for part-id 1
(contract-call? .motorseal resolve-recall-for-part u1 u1 "Seal assembly replaced with remedy kit BC-4501-REMEDY")

;; Manufacturer closes the recall
(contract-call? .motorseal close-recall u1)
```

**Inspect and retire a part**

```clarity
;; Inspector certifies a part
(contract-call? .motorseal certify-part u1 true "Torque spec verified. No visible defects.")

;; Owner retires a part at end of vehicle life
(contract-call? .motorseal retire-part u1 "Vehicle scrapped. Part decommissioned.")
```

**Query part state**

```clarity
;; Get full part record
(contract-call? .motorseal get-part u1)

;; Get part by serial number
(contract-call? .motorseal get-part-by-serial "SN-BC-20240101-001")

;; Check recall status
(contract-call? .motorseal is-part-recalled u1)

;; Read custody history entry 0 (genesis)
(contract-call? .motorseal get-custody-entry u1 u0)

;; Get global stats
(contract-call? .motorseal get-stats)
```

---

## Security Considerations

**Contract owner key management** — The deploying wallet address is burned in as `CONTRACT-OWNER` at deploy time. This address controls actor registration and holds superuser recall privileges. Secure this key with a hardware wallet and consider a multisig arrangement for production deployments.

**Role assignment is irreversible per address** — An address can only be registered once. If a role was assigned incorrectly, deactivate the actor and register a new address with the correct role.

**Recalled parts cannot be transferred** — The contract enforces this at the Clarity level. No off-chain coordination is required to prevent recalled-part movement through the supply chain.

**Status is append-only** — Lifecycle status can only increase. There is no administrative override to roll back a status. Ensure off-chain systems reflect the correct current state before calling transfer functions.

**Serial number uniqueness** — The contract rejects duplicate serial numbers. Manufacturers must ensure their serial numbering scheme is globally unique before calling `register-part`.

**String length limits** — All string parameters have fixed maximum lengths. Off-chain clients must validate and truncate input before submitting transactions to avoid failed calls.

**No upgrade mechanism** — Clarity contracts are immutable once deployed. If a bug is discovered, a new contract must be deployed and a migration path coordinated. Thorough testing on devnet and testnet before mainnet deployment is strongly recommended.

---

## License

MIT License. See `LICENSE` for the full text.