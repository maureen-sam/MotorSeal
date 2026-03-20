;; MotorSeal - Automotive Parts Authentication and Recall Coordination
;; Tracks components from factory floor to repair shop
;; Built on the Stacks blockchain using Clarity

;; ============================================================
;; CONSTANTS
;; ============================================================

(define-constant CONTRACT-OWNER tx-sender)

;; Error codes
(define-constant ERR-NOT-AUTHORIZED         (err u100))
(define-constant ERR-PART-NOT-FOUND         (err u101))
(define-constant ERR-PART-ALREADY-EXISTS    (err u102))
(define-constant ERR-INVALID-STATUS         (err u103))
(define-constant ERR-NOT-REGISTERED         (err u104))
(define-constant ERR-ALREADY-REGISTERED     (err u105))
(define-constant ERR-RECALL-NOT-FOUND       (err u106))
(define-constant ERR-RECALL-ALREADY-EXISTS  (err u107))
(define-constant ERR-PART-RECALLED          (err u108))
(define-constant ERR-INVALID-ROLE           (err u109))
(define-constant ERR-TRANSFER-NOT-ALLOWED   (err u110))
(define-constant ERR-INVALID-INPUT          (err u111))
(define-constant ERR-RECALL-CLOSED          (err u112))

;; Part lifecycle statuses
(define-constant STATUS-MANUFACTURED u1)
(define-constant STATUS-IN-TRANSIT   u2)
(define-constant STATUS-AT-WAREHOUSE u3)
(define-constant STATUS-AT-DEALER    u4)
(define-constant STATUS-INSTALLED    u5)
(define-constant STATUS-RECALLED     u6)
(define-constant STATUS-REPLACED     u7)
(define-constant STATUS-RETIRED      u8)

;; Actor roles
(define-constant ROLE-MANUFACTURER u1)
(define-constant ROLE-DISTRIBUTOR  u2)
(define-constant ROLE-DEALER       u3)
(define-constant ROLE-REPAIR-SHOP  u4)
(define-constant ROLE-INSPECTOR    u5)

;; Recall severity levels
(define-constant SEVERITY-LOW      u1)
(define-constant SEVERITY-MEDIUM   u2)
(define-constant SEVERITY-HIGH     u3)
(define-constant SEVERITY-CRITICAL u4)

;; ============================================================
;; DATA MAPS AND VARS
;; ============================================================

;; Global counters
(define-data-var next-part-id    uint u1)
(define-data-var next-recall-id  uint u1)
(define-data-var total-parts     uint u0)
(define-data-var total-recalls   uint u0)

;; Registered actors in the supply chain
(define-map actors
  { address: principal }
  {
    role:           uint,
    name:           (string-ascii 64),
    license-id:     (string-ascii 32),
    is-active:      bool,
    registered-at:  uint
  }
)

;; Core part records
(define-map parts
  { part-id: uint }
  {
    serial-number:    (string-ascii 64),
    part-number:      (string-ascii 32),
    part-type:        (string-ascii 64),
    manufacturer:     principal,
    current-owner:    principal,
    current-status:   uint,
    vehicle-vin:      (optional (string-ascii 17)),
    batch-id:         (string-ascii 32),
    manufactured-at:  uint,
    last-updated-at:  uint,
    is-recalled:      bool,
    recall-id:        (optional uint)
  }
)

;; Index serial number -> part-id for quick lookup
(define-map serial-to-part-id
  { serial-number: (string-ascii 64) }
  { part-id: uint }
)

;; Custody / provenance chain - each transfer appended as a new entry
(define-map custody-chain
  { part-id: uint, entry-index: uint }
  {
    from-owner:     principal,
    to-owner:       principal,
    status-after:   uint,
    location:       (string-ascii 128),
    notes:          (string-ascii 256),
    transferred-at: uint
  }
)

;; Number of custody entries per part
(define-map custody-chain-length
  { part-id: uint }
  { length: uint }
)

;; Recall records
(define-map recalls
  { recall-id: uint }
  {
    initiated-by:   principal,
    part-number:    (string-ascii 32),
    batch-id:       (optional (string-ascii 32)),
    severity:       uint,
    reason:         (string-ascii 256),
    remedy:         (string-ascii 256),
    is-open:        bool,
    affected-count: uint,
    resolved-count: uint,
    issued-at:      uint,
    closed-at:      (optional uint)
  }
)

;; Track which parts are linked to a recall
(define-map recall-parts
  { recall-id: uint, part-id: uint }
  { resolved: bool, resolved-at: (optional uint) }
)

;; Track inspector certifications per part
(define-map part-certifications
  { part-id: uint, cert-index: uint }
  {
    inspector:    principal,
    passed:       bool,
    notes:        (string-ascii 256),
    certified-at: uint
  }
)

(define-map part-cert-count
  { part-id: uint }
  { count: uint }
)

;; ============================================================
;; PRIVATE HELPERS
;; ============================================================

(define-private (is-contract-owner)
  (is-eq tx-sender CONTRACT-OWNER)
)

(define-private (get-actor-role (address principal))
  (match (map-get? actors { address: address })
    actor (some (get role actor))
    none
  )
)

(define-private (actor-has-role (address principal) (role uint))
  (match (map-get? actors { address: address })
    actor (and (is-eq (get role actor) role) (get is-active actor))
    false
  )
)

(define-private (actor-is-active (address principal))
  (match (map-get? actors { address: address })
    actor (get is-active actor)
    false
  )
)

(define-private (is-valid-status (status uint))
  (and (>= status STATUS-MANUFACTURED) (<= status STATUS-RETIRED))
)

(define-private (is-valid-role (role uint))
  (and (>= role ROLE-MANUFACTURER) (<= role ROLE-REPAIR-SHOP))
)

(define-private (is-valid-severity (severity uint))
  (and (>= severity SEVERITY-LOW) (<= severity SEVERITY-CRITICAL))
)

;; Append a custody record
(define-private (append-custody-entry
    (part-id uint)
    (from-owner principal)
    (to-owner principal)
    (status-after uint)
    (location (string-ascii 128))
    (notes (string-ascii 256)))
  (let (
    (current-length (default-to u0
      (get length (map-get? custody-chain-length { part-id: part-id }))))
  )
    (map-set custody-chain
      { part-id: part-id, entry-index: current-length }
      {
        from-owner:     from-owner,
        to-owner:       to-owner,
        status-after:   status-after,
        location:       location,
        notes:          notes,
        transferred-at: stacks-block-height
      }
    )
    (map-set custody-chain-length
      { part-id: part-id }
      { length: (+ current-length u1) }
    )
    true
  )
)

;; ============================================================
;; ACTOR MANAGEMENT
;; ============================================================

;; Register a new supply-chain actor
(define-public (register-actor
    (address principal)
    (role uint)
    (name (string-ascii 64))
    (license-id (string-ascii 32)))
  (begin
    (asserts! (is-contract-owner) ERR-NOT-AUTHORIZED)
    (asserts! (is-valid-role role) ERR-INVALID-ROLE)
    (asserts! (> (len name) u0) ERR-INVALID-INPUT)
    (asserts! (> (len license-id) u0) ERR-INVALID-INPUT)
    (asserts! (is-none (map-get? actors { address: address })) ERR-ALREADY-REGISTERED)
    (map-set actors
      { address: address }
      {
        role:          role,
        name:          name,
        license-id:    license-id,
        is-active:     true,
        registered-at: stacks-block-height
      }
    )
    (ok true)
  )
)

;; Deactivate an actor (does not delete history)
(define-public (deactivate-actor (address principal))
  (let (
    (actor (unwrap! (map-get? actors { address: address }) ERR-NOT-REGISTERED))
  )
    (asserts! (is-contract-owner) ERR-NOT-AUTHORIZED)
    (map-set actors
      { address: address }
      (merge actor { is-active: false })
    )
    (ok true)
  )
)

;; Reactivate a previously deactivated actor
(define-public (reactivate-actor (address principal))
  (let (
    (actor (unwrap! (map-get? actors { address: address }) ERR-NOT-REGISTERED))
  )
    (asserts! (is-contract-owner) ERR-NOT-AUTHORIZED)
    (map-set actors
      { address: address }
      (merge actor { is-active: true })
    )
    (ok true)
  )
)

;; ============================================================
;; PART REGISTRATION
;; ============================================================

;; Register a new automotive part (manufacturers only)
(define-public (register-part
    (serial-number (string-ascii 64))
    (part-number (string-ascii 32))
    (part-type (string-ascii 64))
    (batch-id (string-ascii 32)))
  (let (
    (part-id (var-get next-part-id))
  )
    (asserts! (actor-has-role tx-sender ROLE-MANUFACTURER) ERR-NOT-AUTHORIZED)
    (asserts! (> (len serial-number) u0) ERR-INVALID-INPUT)
    (asserts! (> (len part-number) u0) ERR-INVALID-INPUT)
    (asserts! (> (len part-type) u0) ERR-INVALID-INPUT)
    (asserts! (> (len batch-id) u0) ERR-INVALID-INPUT)
    (asserts! (is-none (map-get? serial-to-part-id { serial-number: serial-number }))
              ERR-PART-ALREADY-EXISTS)
    (map-set parts
      { part-id: part-id }
      {
        serial-number:   serial-number,
        part-number:     part-number,
        part-type:       part-type,
        manufacturer:    tx-sender,
        current-owner:   tx-sender,
        current-status:  STATUS-MANUFACTURED,
        vehicle-vin:     none,
        batch-id:        batch-id,
        manufactured-at: stacks-block-height,
        last-updated-at: stacks-block-height,
        is-recalled:     false,
        recall-id:       none
      }
    )
    (map-set serial-to-part-id { serial-number: serial-number } { part-id: part-id })
    (map-set custody-chain-length { part-id: part-id } { length: u0 })
    (map-set part-cert-count { part-id: part-id } { count: u0 })
    ;; Record the genesis custody entry
    (append-custody-entry
      part-id
      tx-sender
      tx-sender
      STATUS-MANUFACTURED
      "Factory floor"
      "Part manufactured and registered")
    (var-set next-part-id (+ part-id u1))
    (var-set total-parts (+ (var-get total-parts) u1))
    (ok part-id)
  )
)

;; ============================================================
;; PART TRANSFER / CUSTODY HANDOFF
;; ============================================================

;; Transfer a part to a new owner with a status update
(define-public (transfer-part
    (part-id uint)
    (new-owner principal)
    (new-status uint)
    (location (string-ascii 128))
    (notes (string-ascii 256)))
  (let (
    (part (unwrap! (map-get? parts { part-id: part-id }) ERR-PART-NOT-FOUND))
  )
    ;; Caller must be the current owner
    (asserts! (is-eq tx-sender (get current-owner part)) ERR-NOT-AUTHORIZED)
    ;; New owner must be a registered active actor
    (asserts! (actor-is-active new-owner) ERR-NOT-REGISTERED)
    ;; Cannot transfer a recalled part (must resolve recall first)
    (asserts! (not (get is-recalled part)) ERR-PART-RECALLED)
    ;; New status must be valid
    (asserts! (is-valid-status new-status) ERR-INVALID-STATUS)
    ;; Status must move forward (no going backward in lifecycle)
    (asserts! (> new-status (get current-status part)) ERR-INVALID-STATUS)
    ;; Cannot set to recalled via transfer
    (asserts! (not (is-eq new-status STATUS-RECALLED)) ERR-INVALID-STATUS)
    (map-set parts
      { part-id: part-id }
      (merge part {
        current-owner:   new-owner,
        current-status:  new-status,
        last-updated-at: stacks-block-height
      })
    )
    (append-custody-entry part-id tx-sender new-owner new-status location notes)
    (ok true)
  )
)

;; Link an installed part to a vehicle VIN (dealers or repair shops)
(define-public (link-to-vehicle
    (part-id uint)
    (vin (string-ascii 17)))
  (let (
    (part        (unwrap! (map-get? parts { part-id: part-id }) ERR-PART-NOT-FOUND))
    (caller-role (unwrap! (get-actor-role tx-sender) ERR-NOT-AUTHORIZED))
  )
    (asserts! (is-eq tx-sender (get current-owner part)) ERR-NOT-AUTHORIZED)
    (asserts!
      (or (is-eq caller-role ROLE-DEALER) (is-eq caller-role ROLE-REPAIR-SHOP))
      ERR-NOT-AUTHORIZED)
    (asserts! (not (get is-recalled part)) ERR-PART-RECALLED)
    (asserts! (is-eq (len vin) u17) ERR-INVALID-INPUT)
    (map-set parts
      { part-id: part-id }
      (merge part {
        vehicle-vin:     (some vin),
        current-status:  STATUS-INSTALLED,
        last-updated-at: stacks-block-height
      })
    )
    (append-custody-entry
      part-id
      tx-sender
      tx-sender
      STATUS-INSTALLED
      vin
      "Installed in vehicle")
    (ok true)
  )
)

;; ============================================================
;; RECALL MANAGEMENT
;; ============================================================

;; Issue a new recall (manufacturers or contract owner)
(define-public (issue-recall
    (part-number (string-ascii 32))
    (batch-id (optional (string-ascii 32)))
    (severity uint)
    (reason (string-ascii 256))
    (remedy (string-ascii 256)))
  (let (
    (recall-id (var-get next-recall-id))
  )
    (asserts!
      (or (is-contract-owner) (actor-has-role tx-sender ROLE-MANUFACTURER))
      ERR-NOT-AUTHORIZED)
    (asserts! (is-valid-severity severity) ERR-INVALID-INPUT)
    (asserts! (> (len part-number) u0) ERR-INVALID-INPUT)
    (asserts! (> (len reason) u0) ERR-INVALID-INPUT)
    (asserts! (> (len remedy) u0) ERR-INVALID-INPUT)
    (map-set recalls
      { recall-id: recall-id }
      {
        initiated-by:   tx-sender,
        part-number:    part-number,
        batch-id:       batch-id,
        severity:       severity,
        reason:         reason,
        remedy:         remedy,
        is-open:        true,
        affected-count: u0,
        resolved-count: u0,
        issued-at:      stacks-block-height,
        closed-at:      none
      }
    )
    (var-set next-recall-id (+ recall-id u1))
    (var-set total-recalls (+ (var-get total-recalls) u1))
    (ok recall-id)
  )
)

;; Flag a specific part as affected by a recall
(define-public (flag-part-recalled
    (part-id uint)
    (recall-id uint))
  (let (
    (part   (unwrap! (map-get? parts { part-id: part-id }) ERR-PART-NOT-FOUND))
    (recall (unwrap! (map-get? recalls { recall-id: recall-id }) ERR-RECALL-NOT-FOUND))
  )
    (asserts!
      (or (is-contract-owner) (actor-has-role tx-sender ROLE-MANUFACTURER))
      ERR-NOT-AUTHORIZED)
    (asserts! (get is-open recall) ERR-RECALL-CLOSED)
    ;; Part number must match the recall
    (asserts! (is-eq (get part-number part) (get part-number recall)) ERR-INVALID-INPUT)
    ;; Part must not already be recalled
    (asserts! (not (get is-recalled part)) ERR-PART-RECALLED)
    ;; Mark part as recalled
    (map-set parts
      { part-id: part-id }
      (merge part {
        is-recalled:     true,
        recall-id:       (some recall-id),
        current-status:  STATUS-RECALLED,
        last-updated-at: stacks-block-height
      })
    )
    ;; Register part in recall index
    (map-set recall-parts
      { recall-id: recall-id, part-id: part-id }
      { resolved: false, resolved-at: none }
    )
    ;; Increment affected count
    (map-set recalls
      { recall-id: recall-id }
      (merge recall { affected-count: (+ (get affected-count recall) u1) })
    )
    (append-custody-entry
      part-id
      (get current-owner part)
      (get current-owner part)
      STATUS-RECALLED
      "Recall flagged"
      "Part flagged under recall")
    (ok true)
  )
)

;; Mark a recalled part as remedied / replaced
(define-public (resolve-recall-for-part
    (part-id uint)
    (recall-id uint)
    (notes (string-ascii 256)))
  (let (
    (part        (unwrap! (map-get? parts { part-id: part-id }) ERR-PART-NOT-FOUND))
    (recall      (unwrap! (map-get? recalls { recall-id: recall-id }) ERR-RECALL-NOT-FOUND))
    (recall-part (unwrap! (map-get? recall-parts { recall-id: recall-id, part-id: part-id })
                          ERR-RECALL-NOT-FOUND))
    (caller-role (unwrap! (get-actor-role tx-sender) ERR-NOT-AUTHORIZED))
  )
    ;; Dealers and repair shops perform the physical remedy
    (asserts!
      (or (is-eq caller-role ROLE-DEALER)
          (is-eq caller-role ROLE-REPAIR-SHOP)
          (is-contract-owner))
      ERR-NOT-AUTHORIZED)
    (asserts! (get is-open recall) ERR-RECALL-CLOSED)
    (asserts! (get is-recalled part) ERR-INVALID-STATUS)
    (asserts! (not (get resolved recall-part)) ERR-INVALID-STATUS)
    ;; Update the part status to replaced
    (map-set parts
      { part-id: part-id }
      (merge part {
        is-recalled:     false,
        current-status:  STATUS-REPLACED,
        last-updated-at: stacks-block-height
      })
    )
    ;; Mark recall-part entry as resolved
    (map-set recall-parts
      { recall-id: recall-id, part-id: part-id }
      { resolved: true, resolved-at: (some stacks-block-height) }
    )
    ;; Increment resolved count on recall
    (map-set recalls
      { recall-id: recall-id }
      (merge recall { resolved-count: (+ (get resolved-count recall) u1) })
    )
    (append-custody-entry
      part-id
      tx-sender
      tx-sender
      STATUS-REPLACED
      "Recall remedy performed"
      notes)
    (ok true)
  )
)

;; Close a recall once all affected parts are resolved
(define-public (close-recall (recall-id uint))
  (let (
    (recall (unwrap! (map-get? recalls { recall-id: recall-id }) ERR-RECALL-NOT-FOUND))
  )
    (asserts!
      (or (is-contract-owner) (actor-has-role tx-sender ROLE-MANUFACTURER))
      ERR-NOT-AUTHORIZED)
    (asserts! (get is-open recall) ERR-RECALL-CLOSED)
    (map-set recalls
      { recall-id: recall-id }
      (merge recall {
        is-open:   false,
        closed-at: (some stacks-block-height)
      })
    )
    (ok true)
  )
)

;; ============================================================
;; INSPECTION / CERTIFICATION
;; ============================================================

;; Inspectors certify part quality at any stage
(define-public (certify-part
    (part-id uint)
    (passed bool)
    (notes (string-ascii 256)))
  (let (
    (part       (unwrap! (map-get? parts { part-id: part-id }) ERR-PART-NOT-FOUND))
    (cert-count (default-to u0 (get count (map-get? part-cert-count { part-id: part-id }))))
  )
    (asserts! (actor-has-role tx-sender ROLE-INSPECTOR) ERR-NOT-AUTHORIZED)
    (map-set part-certifications
      { part-id: part-id, cert-index: cert-count }
      {
        inspector:    tx-sender,
        passed:       passed,
        notes:        notes,
        certified-at: stacks-block-height
      }
    )
    (map-set part-cert-count
      { part-id: part-id }
      { count: (+ cert-count u1) }
    )
    (ok cert-count)
  )
)

;; ============================================================
;; RETIRE A PART
;; ============================================================

;; Permanently retire a part from service (owner only)
(define-public (retire-part
    (part-id uint)
    (notes (string-ascii 256)))
  (let (
    (part (unwrap! (map-get? parts { part-id: part-id }) ERR-PART-NOT-FOUND))
  )
    (asserts! (is-eq tx-sender (get current-owner part)) ERR-NOT-AUTHORIZED)
    (asserts! (not (get is-recalled part)) ERR-PART-RECALLED)
    (asserts! (not (is-eq (get current-status part) STATUS-RETIRED)) ERR-INVALID-STATUS)
    (map-set parts
      { part-id: part-id }
      (merge part {
        current-status:  STATUS-RETIRED,
        last-updated-at: stacks-block-height
      })
    )
    (append-custody-entry
      part-id
      tx-sender
      tx-sender
      STATUS-RETIRED
      "End of service"
      notes)
    (ok true)
  )
)

;; ============================================================
;; READ-ONLY FUNCTIONS
;; ============================================================

;; Get full part record
(define-read-only (get-part (part-id uint))
  (map-get? parts { part-id: part-id })
)

;; Look up part by serial number
(define-read-only (get-part-by-serial (serial-number (string-ascii 64)))
  (match (map-get? serial-to-part-id { serial-number: serial-number })
    result (map-get? parts { part-id: (get part-id result) })
    none
  )
)

;; Get part-id by serial number
(define-read-only (get-part-id-by-serial (serial-number (string-ascii 64)))
  (map-get? serial-to-part-id { serial-number: serial-number })
)

;; Get a single custody chain entry
(define-read-only (get-custody-entry (part-id uint) (entry-index uint))
  (map-get? custody-chain { part-id: part-id, entry-index: entry-index })
)

;; Get total number of custody entries for a part
(define-read-only (get-custody-chain-length (part-id uint))
  (default-to u0 (get length (map-get? custody-chain-length { part-id: part-id })))
)

;; Get full recall record
(define-read-only (get-recall (recall-id uint))
  (map-get? recalls { recall-id: recall-id })
)

;; Check if a specific part is linked to a recall
(define-read-only (get-recall-part-status (recall-id uint) (part-id uint))
  (map-get? recall-parts { recall-id: recall-id, part-id: part-id })
)

;; Get actor details
(define-read-only (get-actor (address principal))
  (map-get? actors { address: address })
)

;; Get a certification record
(define-read-only (get-certification (part-id uint) (cert-index uint))
  (map-get? part-certifications { part-id: part-id, cert-index: cert-index })
)

;; Get total certification count for a part
(define-read-only (get-certification-count (part-id uint))
  (default-to u0 (get count (map-get? part-cert-count { part-id: part-id })))
)

;; Check whether a part is under an active recall
(define-read-only (is-part-recalled (part-id uint))
  (match (map-get? parts { part-id: part-id })
    part (get is-recalled part)
    false
  )
)

;; Get the current lifecycle status of a part
(define-read-only (get-part-status (part-id uint))
  (match (map-get? parts { part-id: part-id })
    part (some (get current-status part))
    none
  )
)

;; Get the VIN linked to a part (if installed)
(define-read-only (get-part-vehicle (part-id uint))
  (match (map-get? parts { part-id: part-id })
    part (get vehicle-vin part)
    none
  )
)

;; Get global statistics
(define-read-only (get-stats)
  {
    total-parts:    (var-get total-parts),
    total-recalls:  (var-get total-recalls),
    next-part-id:   (var-get next-part-id),
    next-recall-id: (var-get next-recall-id)
  }
)

;; Decode a status uint into a human-readable label
(define-read-only (status-label (status uint))
  (if (is-eq status STATUS-MANUFACTURED) "manufactured"
  (if (is-eq status STATUS-IN-TRANSIT)   "in-transit"
  (if (is-eq status STATUS-AT-WAREHOUSE) "at-warehouse"
  (if (is-eq status STATUS-AT-DEALER)    "at-dealer"
  (if (is-eq status STATUS-INSTALLED)    "installed"
  (if (is-eq status STATUS-RECALLED)     "recalled"
  (if (is-eq status STATUS-REPLACED)     "replaced"
  (if (is-eq status STATUS-RETIRED)      "retired"
  "unknown"))))))))
)

;; Decode a severity uint into a human-readable label
(define-read-only (severity-label (severity uint))
  (if (is-eq severity SEVERITY-LOW)      "low"
  (if (is-eq severity SEVERITY-MEDIUM)   "medium"
  (if (is-eq severity SEVERITY-HIGH)     "high"
  (if (is-eq severity SEVERITY-CRITICAL) "critical"
  "unknown"))))
)

;; Decode a role uint into a human-readable label
(define-read-only (role-label (role uint))
  (if (is-eq role ROLE-MANUFACTURER) "manufacturer"
  (if (is-eq role ROLE-DISTRIBUTOR)  "distributor"
  (if (is-eq role ROLE-DEALER)       "dealer"
  (if (is-eq role ROLE-REPAIR-SHOP)  "repair-shop"
  (if (is-eq role ROLE-INSPECTOR)    "inspector"
  "unknown")))))
)
