;; PharmaSeal - Anti-Counterfeit Protocol for Pharmaceuticals
;; Every pill batch gets an immutable chain of custody from lab to shelf.
;; Each batch is registered by a manufacturer, then transferred through
;; distributors, wholesalers, and pharmacies with a full on-chain audit trail.

;; ---------------------------------------------------------------------------
;; Constants
;; ---------------------------------------------------------------------------

(define-constant CONTRACT-OWNER tx-sender)

;; Error codes
(define-constant ERR-NOT-AUTHORIZED          (err u100))
(define-constant ERR-BATCH-NOT-FOUND         (err u101))
(define-constant ERR-BATCH-ALREADY-EXISTS    (err u102))
(define-constant ERR-INVALID-STATUS          (err u103))
(define-constant ERR-NOT-CURRENT-CUSTODIAN   (err u104))
(define-constant ERR-ACTOR-NOT-REGISTERED    (err u105))
(define-constant ERR-ACTOR-ALREADY-EXISTS    (err u106))
(define-constant ERR-BATCH-RECALLED          (err u107))
(define-constant ERR-BATCH-DISPENSED         (err u108))
(define-constant ERR-INVALID-ACTOR-ROLE      (err u109))
(define-constant ERR-INVALID-EXPIRY          (err u110))
(define-constant ERR-EMPTY-STRING            (err u111))
(define-constant ERR-TRANSFER-TO-SELF        (err u112))

;; Actor roles (stored as uint for efficiency)
;; 1 = manufacturer, 2 = distributor, 3 = wholesaler, 4 = pharmacy, 5 = regulator
(define-constant ROLE-MANUFACTURER  u1)
(define-constant ROLE-DISTRIBUTOR   u2)
(define-constant ROLE-WHOLESALER    u3)
(define-constant ROLE-PHARMACY      u4)
(define-constant ROLE-REGULATOR     u5)

;; Batch status values
(define-constant STATUS-MANUFACTURED u1)
(define-constant STATUS-IN-TRANSIT   u2)
(define-constant STATUS-RECEIVED     u3)
(define-constant STATUS-DISPENSED    u4)
(define-constant STATUS-RECALLED     u5)

;; Maximum custody history entries stored per batch
(define-constant MAX-CUSTODY-ENTRIES u50)

;; ---------------------------------------------------------------------------
;; Data Maps and Variables
;; ---------------------------------------------------------------------------

;; Global counters
(define-data-var batch-nonce      uint u0)
(define-data-var actor-count      uint u0)
(define-data-var total-recalls    uint u0)
(define-data-var total-dispensed  uint u0)

;; Registered supply-chain actors
;; key: principal
(define-map actors
  principal
  {
    name          : (string-ascii 64),
    role          : uint,
    active        : bool,
    registered-at : uint,
    registered-by : principal
  }
)

;; Core batch record
;; key: batch-id (uint)
(define-map batches
  uint
  {
    batch-id          : uint,
    drug-name         : (string-ascii 64),
    drug-code         : (string-ascii 32),   ;; e.g. NDC or similar identifier
    lot-number        : (string-ascii 32),
    quantity          : uint,                ;; number of units in batch
    manufacturer      : principal,
    manufactured-at   : uint,               ;; stacks-block-height at registration
    expiry-block      : uint,               ;; block height after which batch is expired
    status            : uint,
    current-custodian : principal,
    custody-count     : uint,               ;; number of custody log entries so far
    recall-reason     : (optional (string-ascii 128))
  }
)

;; Custody history log
;; key: {batch-id, entry-index}
(define-map custody-log
  { batch-id: uint, entry: uint }
  {
    from-custodian     : principal,
    to-custodian       : principal,
    transferred-at     : uint,           ;; stacks-block-height
    notes              : (string-ascii 128),
    status-at-transfer : uint
  }
)

;; Batch verification flags set by regulators
;; key: batch-id
(define-map regulator-verifications
  uint
  {
    verified-by : principal,
    verified-at : uint,
    passed      : bool,
    notes       : (string-ascii 128)
  }
)

;; Track how many batches each manufacturer has registered
(define-map manufacturer-batch-count principal uint)

;; ---------------------------------------------------------------------------
;; Private Helpers
;; ---------------------------------------------------------------------------

(define-private (is-contract-owner)
  (is-eq tx-sender CONTRACT-OWNER)
)

(define-private (actor-exists (actor principal))
  (is-some (map-get? actors actor))
)

(define-private (get-actor-role (actor principal))
  (match (map-get? actors actor)
    rec (get role rec)
    u0
  )
)

(define-private (is-actor-active (actor principal))
  (match (map-get? actors actor)
    rec (get active rec)
    false
  )
)

(define-private (is-authorized-actor (actor principal))
  (and (actor-exists actor) (is-actor-active actor))
)

(define-private (batch-exists (batch-id uint))
  (is-some (map-get? batches batch-id))
)

(define-private (get-batch-status (batch-id uint))
  (match (map-get? batches batch-id)
    batch (get status batch)
    u0
  )
)

(define-private (increment-manufacturer-count (mfr principal))
  (let ((current (default-to u0 (map-get? manufacturer-batch-count mfr))))
    (map-set manufacturer-batch-count mfr (+ current u1))
  )
)

;; ---------------------------------------------------------------------------
;; Actor Management (Owner Only)
;; ---------------------------------------------------------------------------

;; Register a new supply-chain actor
(define-public (register-actor
    (actor principal)
    (name  (string-ascii 64))
    (role  uint))
  (begin
    (asserts! (is-contract-owner) ERR-NOT-AUTHORIZED)
    (asserts! (not (actor-exists actor)) ERR-ACTOR-ALREADY-EXISTS)
    (asserts! (and (>= role u1) (<= role u5)) ERR-INVALID-ACTOR-ROLE)
    (asserts! (> (len name) u0) ERR-EMPTY-STRING)
    (map-set actors actor
      {
        name          : name,
        role          : role,
        active        : true,
        registered-at : stacks-block-height,
        registered-by : tx-sender
      }
    )
    (var-set actor-count (+ (var-get actor-count) u1))
    (ok true)
  )
)

;; Deactivate an actor (does not remove history)
(define-public (deactivate-actor (actor principal))
  (let ((rec (unwrap! (map-get? actors actor) ERR-ACTOR-NOT-REGISTERED)))
    (asserts! (is-contract-owner) ERR-NOT-AUTHORIZED)
    (map-set actors actor (merge rec { active: false }))
    (ok true)
  )
)

;; Reactivate a previously deactivated actor
(define-public (reactivate-actor (actor principal))
  (let ((rec (unwrap! (map-get? actors actor) ERR-ACTOR-NOT-REGISTERED)))
    (asserts! (is-contract-owner) ERR-NOT-AUTHORIZED)
    (map-set actors actor (merge rec { active: true }))
    (ok true)
  )
)

;; ---------------------------------------------------------------------------
;; Batch Registration (Manufacturers Only)
;; ---------------------------------------------------------------------------

;; Register a new pharmaceutical batch on-chain
(define-public (register-batch
    (drug-name    (string-ascii 64))
    (drug-code    (string-ascii 32))
    (lot-number   (string-ascii 32))
    (quantity     uint)
    (expiry-block uint))
  (let (
    (batch-id (+ (var-get batch-nonce) u1))
    (caller   tx-sender)
  )
    (asserts! (is-authorized-actor caller) ERR-ACTOR-NOT-REGISTERED)
    (asserts! (is-eq (get-actor-role caller) ROLE-MANUFACTURER) ERR-NOT-AUTHORIZED)
    (asserts! (> (len drug-name) u0)  ERR-EMPTY-STRING)
    (asserts! (> (len drug-code) u0)  ERR-EMPTY-STRING)
    (asserts! (> (len lot-number) u0) ERR-EMPTY-STRING)
    (asserts! (> quantity u0)         ERR-INVALID-STATUS)
    (asserts! (> expiry-block stacks-block-height) ERR-INVALID-EXPIRY)
    ;; Write batch record
    (map-set batches batch-id
      {
        batch-id          : batch-id,
        drug-name         : drug-name,
        drug-code         : drug-code,
        lot-number        : lot-number,
        quantity          : quantity,
        manufacturer      : caller,
        manufactured-at   : stacks-block-height,
        expiry-block      : expiry-block,
        status            : STATUS-MANUFACTURED,
        current-custodian : caller,
        custody-count     : u0,
        recall-reason     : none
      }
    )
    ;; Write genesis custody log entry
    (map-set custody-log
      { batch-id: batch-id, entry: u0 }
      {
        from-custodian     : caller,
        to-custodian       : caller,
        transferred-at     : stacks-block-height,
        notes              : "Initial registration by manufacturer",
        status-at-transfer : STATUS-MANUFACTURED
      }
    )
    (increment-manufacturer-count caller)
    (var-set batch-nonce batch-id)
    (ok batch-id)
  )
)

;; ---------------------------------------------------------------------------
;; Chain of Custody Transfer
;; ---------------------------------------------------------------------------

;; Transfer custody of a batch to the next supply-chain actor
(define-public (transfer-custody
    (batch-id     uint)
    (to-custodian principal)
    (notes        (string-ascii 128)))
  (let (
    (batch  (unwrap! (map-get? batches batch-id) ERR-BATCH-NOT-FOUND))
    (caller tx-sender)
  )
    ;; Caller must be the current custodian
    (asserts! (is-eq caller (get current-custodian batch)) ERR-NOT-CURRENT-CUSTODIAN)
    ;; Caller must be a registered, active actor
    (asserts! (is-authorized-actor caller) ERR-ACTOR-NOT-REGISTERED)
    ;; Recipient must be a registered, active actor
    (asserts! (is-authorized-actor to-custodian) ERR-ACTOR-NOT-REGISTERED)
    ;; Cannot transfer custody to yourself
    (asserts! (not (is-eq caller to-custodian)) ERR-TRANSFER-TO-SELF)
    ;; Batch must not be recalled or dispensed
    (asserts! (not (is-eq (get status batch) STATUS-RECALLED))  ERR-BATCH-RECALLED)
    (asserts! (not (is-eq (get status batch) STATUS-DISPENSED)) ERR-BATCH-DISPENSED)
    ;; Custody history must not exceed maximum
    (asserts! (< (get custody-count batch) MAX-CUSTODY-ENTRIES) ERR-INVALID-STATUS)
    (let (
      (new-entry  (+ (get custody-count batch) u1))
      (new-status STATUS-IN-TRANSIT)
    )
      ;; Append custody log entry
      (map-set custody-log
        { batch-id: batch-id, entry: new-entry }
        {
          from-custodian     : caller,
          to-custodian       : to-custodian,
          transferred-at     : stacks-block-height,
          notes              : notes,
          status-at-transfer : new-status
        }
      )
      ;; Update batch record
      (map-set batches batch-id
        (merge batch
          {
            status            : new-status,
            current-custodian : to-custodian,
            custody-count     : new-entry
          }
        )
      )
      (ok new-entry)
    )
  )
)

;; Confirm receipt of a batch (called by the new custodian after a transfer)
(define-public (confirm-receipt
    (batch-id uint)
    (notes    (string-ascii 128)))
  (let (
    (batch  (unwrap! (map-get? batches batch-id) ERR-BATCH-NOT-FOUND))
    (caller tx-sender)
  )
    ;; Only the current custodian can confirm receipt
    (asserts! (is-eq caller (get current-custodian batch)) ERR-NOT-CURRENT-CUSTODIAN)
    (asserts! (is-authorized-actor caller) ERR-ACTOR-NOT-REGISTERED)
    ;; Batch must be in-transit to confirm receipt
    (asserts! (is-eq (get status batch) STATUS-IN-TRANSIT) ERR-INVALID-STATUS)
    (let ((new-entry (+ (get custody-count batch) u1)))
      (map-set custody-log
        { batch-id: batch-id, entry: new-entry }
        {
          from-custodian     : caller,
          to-custodian       : caller,
          transferred-at     : stacks-block-height,
          notes              : notes,
          status-at-transfer : STATUS-RECEIVED
        }
      )
      (map-set batches batch-id
        (merge batch
          {
            status        : STATUS-RECEIVED,
            custody-count : new-entry
          }
        )
      )
      (ok new-entry)
    )
  )
)

;; Mark a batch as dispensed to end consumers (pharmacy only)
(define-public (dispense-batch
    (batch-id uint)
    (notes    (string-ascii 128)))
  (let (
    (batch  (unwrap! (map-get? batches batch-id) ERR-BATCH-NOT-FOUND))
    (caller tx-sender)
  )
    (asserts! (is-eq caller (get current-custodian batch)) ERR-NOT-CURRENT-CUSTODIAN)
    (asserts! (is-authorized-actor caller) ERR-ACTOR-NOT-REGISTERED)
    (asserts! (is-eq (get-actor-role caller) ROLE-PHARMACY) ERR-NOT-AUTHORIZED)
    (asserts! (not (is-eq (get status batch) STATUS-RECALLED))  ERR-BATCH-RECALLED)
    (asserts! (not (is-eq (get status batch) STATUS-DISPENSED)) ERR-BATCH-DISPENSED)
    (let ((new-entry (+ (get custody-count batch) u1)))
      (map-set custody-log
        { batch-id: batch-id, entry: new-entry }
        {
          from-custodian     : caller,
          to-custodian       : caller,
          transferred-at     : stacks-block-height,
          notes              : notes,
          status-at-transfer : STATUS-DISPENSED
        }
      )
      (map-set batches batch-id
        (merge batch
          {
            status        : STATUS-DISPENSED,
            custody-count : new-entry
          }
        )
      )
      (var-set total-dispensed (+ (var-get total-dispensed) u1))
      (ok new-entry)
    )
  )
)

;; ---------------------------------------------------------------------------
;; Recall Management (Manufacturer or Regulator)
;; ---------------------------------------------------------------------------

;; Issue a recall for a batch
(define-public (recall-batch
    (batch-id uint)
    (reason   (string-ascii 128)))
  (let (
    (batch  (unwrap! (map-get? batches batch-id) ERR-BATCH-NOT-FOUND))
    (caller tx-sender)
    (role   (get-actor-role caller))
  )
    (asserts! (is-authorized-actor caller) ERR-ACTOR-NOT-REGISTERED)
    ;; Only the original manufacturer of this batch or a regulator can recall it
    (asserts!
      (or (is-eq caller (get manufacturer batch))
          (is-eq role ROLE-REGULATOR))
      ERR-NOT-AUTHORIZED
    )
    (asserts! (not (is-eq (get status batch) STATUS-RECALLED)) ERR-BATCH-RECALLED)
    (asserts! (> (len reason) u0) ERR-EMPTY-STRING)
    (let ((new-entry (+ (get custody-count batch) u1)))
      (map-set custody-log
        { batch-id: batch-id, entry: new-entry }
        {
          from-custodian     : caller,
          to-custodian       : caller,
          transferred-at     : stacks-block-height,
          notes              : reason,
          status-at-transfer : STATUS-RECALLED
        }
      )
      (map-set batches batch-id
        (merge batch
          {
            status        : STATUS-RECALLED,
            custody-count : new-entry,
            recall-reason : (some reason)
          }
        )
      )
      (var-set total-recalls (+ (var-get total-recalls) u1))
      (ok batch-id)
    )
  )
)

;; ---------------------------------------------------------------------------
;; Regulator Verification
;; ---------------------------------------------------------------------------

;; A regulator can log a verification (pass or fail) for any batch
(define-public (verify-batch
    (batch-id uint)
    (passed   bool)
    (notes    (string-ascii 128)))
  (let ((caller tx-sender))
    (asserts! (is-authorized-actor caller) ERR-ACTOR-NOT-REGISTERED)
    (asserts! (is-eq (get-actor-role caller) ROLE-REGULATOR) ERR-NOT-AUTHORIZED)
    (asserts! (batch-exists batch-id) ERR-BATCH-NOT-FOUND)
    (map-set regulator-verifications batch-id
      {
        verified-by : caller,
        verified-at : stacks-block-height,
        passed      : passed,
        notes       : notes
      }
    )
    (ok true)
  )
)

;; ---------------------------------------------------------------------------
;; Read-Only Functions
;; ---------------------------------------------------------------------------

;; Get full batch details
(define-read-only (get-batch (batch-id uint))
  (map-get? batches batch-id)
)

;; Get a specific custody log entry by index
(define-read-only (get-custody-entry (batch-id uint) (entry uint))
  (map-get? custody-log { batch-id: batch-id, entry: entry })
)

;; Get actor details
(define-read-only (get-actor (actor principal))
  (map-get? actors actor)
)

;; Get the most recent regulator verification for a batch
(define-read-only (get-verification (batch-id uint))
  (map-get? regulator-verifications batch-id)
)

;; Check whether a batch is currently under recall
(define-read-only (is-recalled (batch-id uint))
  (match (map-get? batches batch-id)
    batch (is-eq (get status batch) STATUS-RECALLED)
    false
  )
)

;; Check whether a batch has expired based on block height
(define-read-only (is-expired (batch-id uint))
  (match (map-get? batches batch-id)
    batch (>= stacks-block-height (get expiry-block batch))
    false
  )
)

;; Get the current custodian of a batch
(define-read-only (get-current-custodian (batch-id uint))
  (match (map-get? batches batch-id)
    batch (some (get current-custodian batch))
    none
  )
)

;; Get the total number of custody log entries for a batch
(define-read-only (get-custody-count (batch-id uint))
  (match (map-get? batches batch-id)
    batch (some (get custody-count batch))
    none
  )
)

;; Get number of batches registered by a specific manufacturer
(define-read-only (get-manufacturer-batch-count (mfr principal))
  (default-to u0 (map-get? manufacturer-batch-count mfr))
)

;; Get global protocol stats
(define-read-only (get-protocol-stats)
  {
    total-batches   : (var-get batch-nonce),
    total-actors    : (var-get actor-count),
    total-recalls   : (var-get total-recalls),
    total-dispensed : (var-get total-dispensed)
  }
)

;; Get the latest batch ID issued
(define-read-only (get-latest-batch-id)
  (var-get batch-nonce)
)

;; Confirm that a given principal is a registered, active actor with a specific role
(define-read-only (check-actor-role (actor principal) (expected-role uint))
  (and
    (is-authorized-actor actor)
    (is-eq (get-actor-role actor) expected-role)
  )
)

;; Authenticate a batch - returns a composite summary of authenticity signals
(define-read-only (authenticate-batch (batch-id uint))
  (match (map-get? batches batch-id)
    batch
      (some {
        batch-id     : batch-id,
        drug-name    : (get drug-name batch),
        drug-code    : (get drug-code batch),
        lot-number   : (get lot-number batch),
        manufacturer : (get manufacturer batch),
        status       : (get status batch),
        is-recalled  : (is-eq (get status batch) STATUS-RECALLED),
        is-expired   : (>= stacks-block-height (get expiry-block batch)),
        custody-hops : (get custody-count batch),
        verified     : (is-some (map-get? regulator-verifications batch-id))
      })
    none
  )
)
