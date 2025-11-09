;; Drug Authentication System
;; A blockchain-based system for tracking pharmaceutical products through the supply chain
;; Provides unique digital identities, chain of custody tracking, and counterfeit detection

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-found (err u101))
(define-constant err-already-exists (err u102))
(define-constant err-unauthorized (err u103))
(define-constant err-invalid-status (err u104))
(define-constant err-batch-sealed (err u105))

;; Status codes for drugs in supply chain
(define-constant status-manufactured u1)
(define-constant status-distributed u2)
(define-constant status-at-pharmacy u3)
(define-constant status-dispensed u4)
(define-constant status-flagged u5)

;; Data Variables
(define-data-var batch-counter uint u0)
(define-data-var transfer-counter uint u0)

;; Data Maps
;; Store batch information
(define-map drug-batches
  { batch-id: uint }
  {
    manufacturer: principal,
    drug-name: (string-ascii 100),
    manufacturing-date: uint,
    expiry-date: uint,
    quantity: uint,
    nfc-hash: (buff 32),
    qr-code-hash: (buff 32),
    status: uint,
    current-holder: principal,
    is-sealed: bool,
    certification-id: (string-ascii 100)
  }
)

;; Store transfer history
(define-map transfer-history
  { transfer-id: uint }
  {
    batch-id: uint,
    from: principal,
    to: principal,
    timestamp: uint,
    status-change: uint,
    location: (string-ascii 100),
    verified: bool
  }
)

;; Map batch to its transfer IDs
(define-map batch-transfers
  { batch-id: uint }
  { transfer-ids: (list 50 uint) }
)

;; Authorized entities in supply chain
(define-map authorized-entities
  { entity: principal }
  { 
    entity-type: (string-ascii 50),
    authorized: bool,
    registration-date: uint
  }
)

;; Suspicious patterns tracking
(define-map suspicious-activity
  { batch-id: uint }
  {
    flagged: bool,
    flag-reason: (string-ascii 200),
    flagged-by: principal,
    flagged-at: uint
  }
)

;; Public Functions

;; Register a new drug batch
(define-public (register-batch 
    (drug-name (string-ascii 100))
    (manufacturing-date uint)
    (expiry-date uint)
    (quantity uint)
    (nfc-hash (buff 32))
    (qr-code-hash (buff 32))
    (certification-id (string-ascii 100)))
  (let
    (
      (batch-id (+ (var-get batch-counter) u1))
      (entity-info (unwrap! (map-get? authorized-entities { entity: tx-sender }) err-unauthorized))
    )
    (asserts! (get authorized entity-info) err-unauthorized)
    (asserts! (> expiry-date manufacturing-date) err-invalid-status)
    
    (map-set drug-batches
      { batch-id: batch-id }
      {
        manufacturer: tx-sender,
        drug-name: drug-name,
        manufacturing-date: manufacturing-date,
        expiry-date: expiry-date,
        quantity: quantity,
        nfc-hash: nfc-hash,
        qr-code-hash: qr-code-hash,
        status: status-manufactured,
        current-holder: tx-sender,
        is-sealed: true,
        certification-id: certification-id
      }
    )
    
    (map-set batch-transfers
      { batch-id: batch-id }
      { transfer-ids: (list) }
    )
    
    (var-set batch-counter batch-id)
    (ok batch-id)
  )
)

;; Transfer batch to another entity
(define-public (transfer-batch
    (batch-id uint)
    (to principal)
    (new-status uint)
    (location (string-ascii 100)))
  (let
    (
      (batch (unwrap! (map-get? drug-batches { batch-id: batch-id }) err-not-found))
      (transfer-id (+ (var-get transfer-counter) u1))
      (current-transfers (default-to { transfer-ids: (list) } (map-get? batch-transfers { batch-id: batch-id })))
      (to-entity (unwrap! (map-get? authorized-entities { entity: to }) err-unauthorized))
    )
    (asserts! (is-eq tx-sender (get current-holder batch)) err-unauthorized)
    (asserts! (get is-sealed batch) err-batch-sealed)
    (asserts! (get authorized to-entity) err-unauthorized)
    (asserts! (or (is-eq new-status status-distributed)
                  (is-eq new-status status-at-pharmacy)
                  (is-eq new-status status-dispensed)) err-invalid-status)
    
    ;; Record transfer
    (map-set transfer-history
      { transfer-id: transfer-id }
      {
        batch-id: batch-id,
        from: tx-sender,
        to: to,
        timestamp: stacks-block-height,
        status-change: new-status,
        location: location,
        verified: true
      }
    )
    
    ;; Update batch transfers list
    (map-set batch-transfers
      { batch-id: batch-id }
      { transfer-ids: (unwrap! (as-max-len? (append (get transfer-ids current-transfers) transfer-id) u50) err-invalid-status) }
    )
    
    ;; Update batch holder and status
    (map-set drug-batches
      { batch-id: batch-id }
      (merge batch {
        current-holder: to,
        status: new-status
      })
    )
    
    (var-set transfer-counter transfer-id)
    (ok transfer-id)
  )
)

;; Verify batch authenticity by scanning
(define-public (verify-batch
    (batch-id uint)
    (provided-hash (buff 32))
    (hash-type (string-ascii 10)))
  (let
    (
      (batch (unwrap! (map-get? drug-batches { batch-id: batch-id }) err-not-found))
    )
    (if (is-eq hash-type "nfc")
      (ok (is-eq provided-hash (get nfc-hash batch)))
      (if (is-eq hash-type "qr")
        (ok (is-eq provided-hash (get qr-code-hash batch)))
        (ok false)
      )
    )
  )
)

;; Flag suspicious activity
(define-public (flag-suspicious-batch
    (batch-id uint)
    (reason (string-ascii 200)))
  (let
    (
      (batch (unwrap! (map-get? drug-batches { batch-id: batch-id }) err-not-found))
      (entity-info (unwrap! (map-get? authorized-entities { entity: tx-sender }) err-unauthorized))
    )
    (asserts! (get authorized entity-info) err-unauthorized)
    
    (map-set suspicious-activity
      { batch-id: batch-id }
      {
        flagged: true,
        flag-reason: reason,
        flagged-by: tx-sender,
        flagged-at: stacks-block-height
      }
    )
    
    (map-set drug-batches
      { batch-id: batch-id }
      (merge batch { status: status-flagged })
    )
    
    (ok true)
  )
)

;; Register authorized entity (admin only)
(define-public (register-entity
    (entity principal)
    (entity-type (string-ascii 50)))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    
    (map-set authorized-entities
      { entity: entity }
      {
        entity-type: entity-type,
        authorized: true,
        registration-date: stacks-block-height
      }
    )
    
    (ok true)
  )
)

;; Revoke entity authorization
(define-public (revoke-entity (entity principal))
  (let
    (
      (entity-info (unwrap! (map-get? authorized-entities { entity: entity }) err-not-found))
    )
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    
    (map-set authorized-entities
      { entity: entity }
      (merge entity-info { authorized: false })
    )
    
    (ok true)
  )
)

;; Read-only Functions

;; Get batch information
(define-read-only (get-batch-info (batch-id uint))
  (map-get? drug-batches { batch-id: batch-id })
)

;; Get transfer information
(define-read-only (get-transfer-info (transfer-id uint))
  (map-get? transfer-history { transfer-id: transfer-id })
)

;; Get all transfers for a batch
(define-read-only (get-batch-transfer-history (batch-id uint))
  (map-get? batch-transfers { batch-id: batch-id })
)

;; Check if entity is authorized
(define-read-only (is-entity-authorized (entity principal))
  (match (map-get? authorized-entities { entity: entity })
    entity-data (ok (get authorized entity-data))
    (ok false)
  )
)

;; Get suspicious activity info
(define-read-only (get-suspicious-activity (batch-id uint))
  (map-get? suspicious-activity { batch-id: batch-id })
)

;; Get current batch counter
(define-read-only (get-total-batches)
  (ok (var-get batch-counter))
)

;; Get current transfer counter
(define-read-only (get-total-transfers)
  (ok (var-get transfer-counter))
)

;; Check if batch is expired
(define-read-only (is-batch-expired (batch-id uint))
  (match (map-get? drug-batches { batch-id: batch-id })
    batch (ok (> stacks-block-height (get expiry-date batch)))
    err-not-found
  )
)

