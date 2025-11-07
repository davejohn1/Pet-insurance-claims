;; title: pet-claims-processor
;; version: 1.0.0
;; summary: Pet insurance claims processing platform
;; description: Process insurance claims, verify veterinary records, calculate reimbursements, track claim status, and coordinate payments

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u300))
(define-constant err-not-found (err u301))
(define-constant err-unauthorized (err u302))
(define-constant err-invalid-status (err u303))
(define-constant err-policy-inactive (err u304))
(define-constant err-claim-limit-exceeded (err u305))
(define-constant err-invalid-amount (err u306))
(define-constant err-duplicate-claim (err u307))
(define-constant err-insufficient-coverage (err u308))
(define-constant err-vet-not-authorized (err u309))

;; Data Variables
(define-data-var policy-id-nonce uint u0)
(define-data-var claim-id-nonce uint u0)
(define-data-var vet-record-id-nonce uint u0)
(define-data-var payment-id-nonce uint u0)

;; Data Maps
(define-map policies
  { policy-id: uint }
  {
    owner: principal,
    pet-name: (string-ascii 50),
    pet-breed: (string-ascii 50),
    pet-age: uint,
    deductible: uint,
    coverage-percent: uint,
    annual-limit: uint,
    annual-used: uint,
    status: (string-ascii 20),
    premium: uint,
    created-at: uint,
    expires-at: uint
  }
)

(define-map claims
  { claim-id: uint }
  {
    policy-id: uint,
    submitter: principal,
    treatment-description: (string-ascii 200),
    treatment-date: uint,
    treatment-cost: uint,
    vet-clinic: (string-ascii 100),
    claim-amount: uint,
    reimbursement-amount: uint,
    status: (string-ascii 20),
    submitted-at: uint,
    reviewed-at: (optional uint),
    paid-at: (optional uint)
  }
)

(define-map veterinary-records
  { record-id: uint }
  {
    claim-id: uint,
    vet-clinic: principal,
    diagnosis: (string-ascii 150),
    treatment-details: (string-ascii 200),
    procedure-code: (string-ascii 20),
    verified-cost: uint,
    submitted-at: uint,
    verified: bool
  }
)

(define-map payments
  { payment-id: uint }
  {
    claim-id: uint,
    recipient: principal,
    amount: uint,
    status: (string-ascii 20),
    processed-at: uint
  }
)

(define-map authorized-vets
  { vet-clinic: principal }
  { 
    authorized: bool,
    clinic-name: (string-ascii 100),
    license-number: (string-ascii 50)
  }
)

(define-map claim-adjusters
  { adjuster: principal }
  { authorized: bool }
)

;; Private Functions
(define-private (is-policy-active (policy-id uint))
  (match (map-get? policies { policy-id: policy-id })
    policy (and 
      (is-eq (get status policy) "active")
      (> (get expires-at policy) block-height)
    )
    false
  )
)

(define-private (is-policy-owner (policy-id uint) (caller principal))
  (match (map-get? policies { policy-id: policy-id })
    policy (is-eq (get owner policy) caller)
    false
  )
)

(define-private (is-authorized-vet (vet principal))
  (default-to false (get authorized (map-get? authorized-vets { vet-clinic: vet })))
)

(define-private (is-claim-adjuster (caller principal))
  (default-to false (get authorized (map-get? claim-adjusters { adjuster: caller })))
)

(define-private (calculate-reimbursement (treatment-cost uint) (deductible uint) (coverage-percent uint))
  (let
    (
      (amount-after-deductible (if (> treatment-cost deductible) (- treatment-cost deductible) u0))
      (reimbursement (/ (* amount-after-deductible coverage-percent) u100))
    )
    reimbursement
  )
)

(define-private (update-annual-usage (policy-id uint) (amount uint))
  (match (map-get? policies { policy-id: policy-id })
    policy (map-set policies { policy-id: policy-id }
      (merge policy { annual-used: (+ (get annual-used policy) amount) })
    )
    false
  )
)

;; Public Functions

;; Create a new policy
(define-public (create-policy (pet-name (string-ascii 50)) (pet-breed (string-ascii 50)) (pet-age uint) (deductible uint) (coverage-percent uint) (annual-limit uint) (premium uint))
  (let
    (
      (new-policy-id (+ (var-get policy-id-nonce) u1))
    )
    (asserts! (<= coverage-percent u100) err-invalid-amount)
    (map-set policies
      { policy-id: new-policy-id }
      {
        owner: tx-sender,
        pet-name: pet-name,
        pet-breed: pet-breed,
        pet-age: pet-age,
        deductible: deductible,
        coverage-percent: coverage-percent,
        annual-limit: annual-limit,
        annual-used: u0,
        status: "active",
        premium: premium,
        created-at: block-height,
        expires-at: (+ block-height u52560)
      }
    )
    (var-set policy-id-nonce new-policy-id)
    (ok new-policy-id)
  )
)

;; Submit a claim
(define-public (submit-claim (policy-id uint) (treatment-description (string-ascii 200)) (treatment-date uint) (treatment-cost uint) (vet-clinic (string-ascii 100)))
  (let
    (
      (new-claim-id (+ (var-get claim-id-nonce) u1))
      (policy (unwrap! (map-get? policies { policy-id: policy-id }) err-not-found))
    )
    (asserts! (is-policy-owner policy-id tx-sender) err-unauthorized)
    (asserts! (is-policy-active policy-id) err-policy-inactive)
    (asserts! (> treatment-cost u0) err-invalid-amount)
    
    (let
      (
        (reimbursement (calculate-reimbursement treatment-cost (get deductible policy) (get coverage-percent policy)))
      )
      (asserts! (<= (+ (get annual-used policy) reimbursement) (get annual-limit policy)) err-claim-limit-exceeded)
      
      (map-set claims
        { claim-id: new-claim-id }
        {
          policy-id: policy-id,
          submitter: tx-sender,
          treatment-description: treatment-description,
          treatment-date: treatment-date,
          treatment-cost: treatment-cost,
          vet-clinic: vet-clinic,
          claim-amount: treatment-cost,
          reimbursement-amount: reimbursement,
          status: "submitted",
          submitted-at: block-height,
          reviewed-at: none,
          paid-at: none
        }
      )
      (var-set claim-id-nonce new-claim-id)
      (ok new-claim-id)
    )
  )
)

;; Submit veterinary record verification
(define-public (submit-vet-record (claim-id uint) (diagnosis (string-ascii 150)) (treatment-details (string-ascii 200)) (procedure-code (string-ascii 20)) (verified-cost uint))
  (let
    (
      (new-record-id (+ (var-get vet-record-id-nonce) u1))
      (claim (unwrap! (map-get? claims { claim-id: claim-id }) err-not-found))
    )
    (asserts! (is-authorized-vet tx-sender) err-vet-not-authorized)
    (asserts! (is-eq (get status claim) "submitted") err-invalid-status)
    
    (map-set veterinary-records
      { record-id: new-record-id }
      {
        claim-id: claim-id,
        vet-clinic: tx-sender,
        diagnosis: diagnosis,
        treatment-details: treatment-details,
        procedure-code: procedure-code,
        verified-cost: verified-cost,
        submitted-at: block-height,
        verified: true
      }
    )
    (map-set claims
      { claim-id: claim-id }
      (merge claim { status: "under-review" })
    )
    (var-set vet-record-id-nonce new-record-id)
    (ok new-record-id)
  )
)

;; Approve a claim
(define-public (approve-claim (claim-id uint) (approved-amount uint))
  (let
    (
      (claim (unwrap! (map-get? claims { claim-id: claim-id }) err-not-found))
      (policy (unwrap! (map-get? policies { policy-id: (get policy-id claim) }) err-not-found))
    )
    (asserts! (is-claim-adjuster tx-sender) err-unauthorized)
    (asserts! (or (is-eq (get status claim) "submitted") (is-eq (get status claim) "under-review")) err-invalid-status)
    (asserts! (<= approved-amount (get reimbursement-amount claim)) err-invalid-amount)
    (asserts! (<= (+ (get annual-used policy) approved-amount) (get annual-limit policy)) err-claim-limit-exceeded)
    
    (map-set claims
      { claim-id: claim-id }
      (merge claim {
        status: "approved",
        reimbursement-amount: approved-amount,
        reviewed-at: (some block-height)
      })
    )
    (update-annual-usage (get policy-id claim) approved-amount)
    (ok true)
  )
)

;; Deny a claim
(define-public (deny-claim (claim-id uint) (reason (string-ascii 200)))
  (let
    (
      (claim (unwrap! (map-get? claims { claim-id: claim-id }) err-not-found))
    )
    (asserts! (is-claim-adjuster tx-sender) err-unauthorized)
    (asserts! (or (is-eq (get status claim) "submitted") (is-eq (get status claim) "under-review")) err-invalid-status)
    
    (map-set claims
      { claim-id: claim-id }
      (merge claim {
        status: "denied",
        reviewed-at: (some block-height)
      })
    )
    (ok true)
  )
)

;; Process payment for approved claim
(define-public (process-payment (claim-id uint))
  (let
    (
      (new-payment-id (+ (var-get payment-id-nonce) u1))
      (claim (unwrap! (map-get? claims { claim-id: claim-id }) err-not-found))
    )
    (asserts! (or (is-claim-adjuster tx-sender) (is-eq tx-sender contract-owner)) err-unauthorized)
    (asserts! (is-eq (get status claim) "approved") err-invalid-status)
    
    (map-set payments
      { payment-id: new-payment-id }
      {
        claim-id: claim-id,
        recipient: (get submitter claim),
        amount: (get reimbursement-amount claim),
        status: "completed",
        processed-at: block-height
      }
    )
    (map-set claims
      { claim-id: claim-id }
      (merge claim {
        status: "paid",
        paid-at: (some block-height)
      })
    )
    (var-set payment-id-nonce new-payment-id)
    (ok new-payment-id)
  )
)

;; Update policy status
(define-public (update-policy-status (policy-id uint) (new-status (string-ascii 20)))
  (let
    (
      (policy (unwrap! (map-get? policies { policy-id: policy-id }) err-not-found))
    )
    (asserts! (or (is-policy-owner policy-id tx-sender) (is-eq tx-sender contract-owner)) err-unauthorized)
    
    (map-set policies
      { policy-id: policy-id }
      (merge policy { status: new-status })
    )
    (ok true)
  )
)

;; Authorize veterinary clinic
(define-public (authorize-vet-clinic (vet-clinic principal) (clinic-name (string-ascii 100)) (license-number (string-ascii 50)))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (map-set authorized-vets
      { vet-clinic: vet-clinic }
      {
        authorized: true,
        clinic-name: clinic-name,
        license-number: license-number
      }
    )
    (ok true)
  )
)

;; Authorize claim adjuster
(define-public (authorize-adjuster (adjuster principal))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (map-set claim-adjusters
      { adjuster: adjuster }
      { authorized: true }
    )
    (ok true)
  )
)

;; Revoke vet authorization
(define-public (revoke-vet (vet-clinic principal))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (map-delete authorized-vets { vet-clinic: vet-clinic })
    (ok true)
  )
)

;; Read-Only Functions

;; Get policy details
(define-read-only (get-policy (policy-id uint))
  (map-get? policies { policy-id: policy-id })
)

;; Get claim details
(define-read-only (get-claim (claim-id uint))
  (map-get? claims { claim-id: claim-id })
)

;; Get veterinary record
(define-read-only (get-vet-record (record-id uint))
  (map-get? veterinary-records { record-id: record-id })
)

;; Get payment details
(define-read-only (get-payment (payment-id uint))
  (map-get? payments { payment-id: payment-id })
)

;; Check if vet is authorized
(define-read-only (is-vet-authorized (vet-clinic principal))
  (is-authorized-vet vet-clinic)
)

;; Check policy active status
(define-read-only (check-policy-active (policy-id uint))
  (ok (is-policy-active policy-id))
)

;; Get policy remaining coverage
(define-read-only (get-remaining-coverage (policy-id uint))
  (match (map-get? policies { policy-id: policy-id })
    policy (ok (- (get annual-limit policy) (get annual-used policy)))
    err-not-found
  )
)

;; Calculate potential reimbursement
(define-read-only (calculate-potential-reimbursement (policy-id uint) (treatment-cost uint))
  (match (map-get? policies { policy-id: policy-id })
    policy (ok (calculate-reimbursement treatment-cost (get deductible policy) (get coverage-percent policy)))
    err-not-found
  )
)

;; Get claim status
(define-read-only (get-claim-status (claim-id uint))
  (match (map-get? claims { claim-id: claim-id })
    claim (ok (get status claim))
    err-not-found
  )
)

