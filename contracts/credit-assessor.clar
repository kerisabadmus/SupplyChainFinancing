;; Credit Assessor Contract
;; Evaluates supplier creditworthiness based on transaction history

;; Constants
(define-constant CONTRACT-OWNER tx-sender)
(define-constant ERR-NOT-AUTHORIZED (err u200))
(define-constant ERR-SUPPLIER-NOT-FOUND (err u201))
(define-constant ERR-INVALID-SCORE (err u202))
(define-constant ERR-INVALID-AMOUNT (err u203))
(define-constant ERR-INSUFFICIENT-HISTORY (err u204))
(define-constant ERR-ASSESSMENT-EXISTS (err u205))

;; Credit Score Ranges
(define-constant MIN-CREDIT-SCORE u300)
(define-constant MAX-CREDIT-SCORE u850)
(define-constant EXCELLENT-THRESHOLD u750)
(define-constant GOOD-THRESHOLD u650)
(define-constant FAIR-THRESHOLD u550)

;; Data Variables
(define-data-var assessment-counter uint u0)
(define-data-var base-interest-rate uint u500) ;; 5.00% in basis points

;; Data Maps
(define-map supplier-profiles
  principal
  {
    business-name: (string-ascii 100),
    registration-date: uint,
    total-transactions: uint,
    successful-transactions: uint,
    total-volume: uint,
    average-payment-time: uint,
    last-assessment: uint,
    credit-score: uint,
    credit-limit: uint,
    risk-category: uint
  }
)

(define-map transaction-history
  { supplier: principal, transaction-id: uint }
  {
    amount: uint,
    payment-time: uint,
    completed-on-time: bool,
    transaction-date: uint,
    buyer: principal
  }
)

(define-map credit-assessments
  uint
  {
    supplier: principal,
    assessor: principal,
    credit-score: uint,
    credit-limit: uint,
    risk-category: uint,
    assessment-date: uint,
    factors: (string-ascii 500),
    recommended-rate: uint,
    valid-until: uint
  }
)

(define-map authorized-assessors
  principal
  bool
)

;; Risk Categories
(define-constant LOW-RISK u1)
(define-constant MEDIUM-RISK u2)
(define-constant HIGH-RISK u3)
(define-constant VERY-HIGH-RISK u4)

;; Private Functions
(define-private (is-authorized-assessor (assessor principal))
  (default-to false (map-get? authorized-assessors assessor))
)

(define-private (calculate-success-rate (supplier principal))
  (match (map-get? supplier-profiles supplier)
    profile-data 
      (let (
        (total (get total-transactions profile-data))
        (successful (get successful-transactions profile-data))
      )
        (if (> total u0)
          (* (/ successful total) u100)
          u0
        )
      )
    u0
  )
)

(define-private (calculate-credit-score (supplier principal))
  (match (map-get? supplier-profiles supplier)
    profile-data
      (let (
        (success-rate (calculate-success-rate supplier))
        (transaction-count (get total-transactions profile-data))
        (volume-score (if (< (/ (get total-volume profile-data) u10000) u100)
                        (/ (get total-volume profile-data) u10000)
                        u100))
        (payment-score (if (< (get average-payment-time profile-data) u30) u100 u50))
      )
        (+ MIN-CREDIT-SCORE
           (/ (* success-rate u200) u100)
           (/ (* transaction-count u100) u10)
           (/ (* volume-score u150) u100)
           (/ (* payment-score u100) u100)
        )
      )
    MIN-CREDIT-SCORE
  )
)

(define-private (determine-risk-category (credit-score uint))
  (if (>= credit-score EXCELLENT-THRESHOLD)
    LOW-RISK
    (if (>= credit-score GOOD-THRESHOLD)
      MEDIUM-RISK
      (if (>= credit-score FAIR-THRESHOLD)
        HIGH-RISK
        VERY-HIGH-RISK
      )
    )
  )
)

(define-private (calculate-credit-limit (supplier principal) (credit-score uint))
  (match (map-get? supplier-profiles supplier)
    profile-data
      (let (
        (volume (get total-volume profile-data))
        (multiplier (if (>= credit-score EXCELLENT-THRESHOLD)
                      u5
                      (if (>= credit-score GOOD-THRESHOLD)
                        u3
                        (if (>= credit-score FAIR-THRESHOLD)
                          u2
                          u1
                        )
                      )
                    ))
      )
        (* (/ volume u10) multiplier)
      )
    u0
  )
)

;; Public Functions

;; Register new supplier
(define-public (register-supplier 
  (supplier principal)
  (business-name (string-ascii 100))
)
  (begin
    (asserts! (is-none (map-get? supplier-profiles supplier)) ERR-ASSESSMENT-EXISTS)
    
    (map-set supplier-profiles supplier {
      business-name: business-name,
      registration-date: burn-block-height,
      total-transactions: u0,
      successful-transactions: u0,
      total-volume: u0,
      average-payment-time: u0,
      last-assessment: u0,
      credit-score: MIN-CREDIT-SCORE,
      credit-limit: u0,
      risk-category: VERY-HIGH-RISK
    })
    
    (ok true)
  )
)

;; Record transaction
(define-public (record-transaction
  (supplier principal)
  (transaction-id uint)
  (amount uint)
  (payment-time uint)
  (completed-on-time bool)
  (buyer principal)
)
  (let (
    (profile-data (unwrap! (map-get? supplier-profiles supplier) ERR-SUPPLIER-NOT-FOUND))
    (new-total (+ (get total-transactions profile-data) u1))
    (new-successful (if completed-on-time 
                      (+ (get successful-transactions profile-data) u1)
                      (get successful-transactions profile-data)))
    (new-volume (+ (get total-volume profile-data) amount))
    (current-avg (get average-payment-time profile-data))
    (new-avg (/ (+ (* current-avg (get total-transactions profile-data)) payment-time) new-total))
  )
    (asserts! (> amount u0) ERR-INVALID-AMOUNT)
    
    (map-set transaction-history { supplier: supplier, transaction-id: transaction-id } {
      amount: amount,
      payment-time: payment-time,
      completed-on-time: completed-on-time,
      transaction-date: burn-block-height,
      buyer: buyer
    })
    
    (map-set supplier-profiles supplier (merge profile-data {
      total-transactions: new-total,
      successful-transactions: new-successful,
      total-volume: new-volume,
      average-payment-time: new-avg
    }))
    
    (ok true)
  )
)

;; Conduct credit assessment
(define-public (conduct-assessment (supplier principal) (factors (string-ascii 500)))
  (let (
    (profile-data (unwrap! (map-get? supplier-profiles supplier) ERR-SUPPLIER-NOT-FOUND))
    (assessment-id (+ (var-get assessment-counter) u1))
    (calculated-score (calculate-credit-score supplier))
    (risk-category (determine-risk-category calculated-score))
    (credit-limit (calculate-credit-limit supplier calculated-score))
    (recommended-rate (+ (var-get base-interest-rate)
                        (* risk-category u100))) ;; Add 1% per risk level
  )
    (asserts! (is-authorized-assessor tx-sender) ERR-NOT-AUTHORIZED)
    (asserts! (>= (get total-transactions profile-data) u3) ERR-INSUFFICIENT-HISTORY)
    
    (map-set credit-assessments assessment-id {
      supplier: supplier,
      assessor: tx-sender,
      credit-score: calculated-score,
      credit-limit: credit-limit,
      risk-category: risk-category,
      assessment-date: burn-block-height,
      factors: factors,
      recommended-rate: recommended-rate,
      valid-until: (+ burn-block-height u2160) ;; Valid for ~15 days
    })
    
    (map-set supplier-profiles supplier (merge profile-data {
      last-assessment: burn-block-height,
      credit-score: calculated-score,
      credit-limit: credit-limit,
      risk-category: risk-category
    }))
    
    (var-set assessment-counter assessment-id)
    (ok assessment-id)
  )
)

;; Update base interest rate (owner only)
(define-public (update-base-rate (new-rate uint))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    (asserts! (<= new-rate u2000) ERR-INVALID-AMOUNT) ;; Max 20%
    (var-set base-interest-rate new-rate)
    (ok true)
  )
)

;; Add authorized assessor
(define-public (add-assessor (assessor principal))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    (map-set authorized-assessors assessor true)
    (ok true)
  )
)

;; Remove authorized assessor
(define-public (remove-assessor (assessor principal))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    (map-delete authorized-assessors assessor)
    (ok true)
  )
)

;; Read-only Functions

;; Get supplier profile
(define-read-only (get-supplier-profile (supplier principal))
  (map-get? supplier-profiles supplier)
)

;; Get credit assessment
(define-read-only (get-assessment (assessment-id uint))
  (map-get? credit-assessments assessment-id)
)

;; Get transaction
(define-read-only (get-transaction (supplier principal) (transaction-id uint))
  (map-get? transaction-history { supplier: supplier, transaction-id: transaction-id })
)

;; Check if assessor is authorized
(define-read-only (is-assessor-authorized (assessor principal))
  (is-authorized-assessor assessor)
)

;; Get current base interest rate
(define-read-only (get-base-rate)
  (var-get base-interest-rate)
)

;; Get supplier credit score
(define-read-only (get-supplier-credit-score (supplier principal))
  (match (map-get? supplier-profiles supplier)
    profile-data (some (get credit-score profile-data))
    none
  )
)

;; Get supplier credit limit
(define-read-only (get-supplier-credit-limit (supplier principal))
  (match (map-get? supplier-profiles supplier)
    profile-data (some (get credit-limit profile-data))
    none
  )
)

;; Get supplier risk category
(define-read-only (get-supplier-risk-category (supplier principal))
  (match (map-get? supplier-profiles supplier)
    profile-data (some (get risk-category profile-data))
    none
  )
)

;; Calculate recommended interest rate for supplier
(define-read-only (get-recommended-rate (supplier principal))
  (match (map-get? supplier-profiles supplier)
    profile-data 
      (let (
        (risk (get risk-category profile-data))
        (base (var-get base-interest-rate))
      )
        (some (+ base (* risk u100)))
      )
    none
  )
)

;; title: credit-assessor
;; version:
;; summary:
;; description:

;; traits
;;

;; token definitions
;;

;; constants
;;

;; data vars
;;

;; data maps
;;

;; public functions
;;

;; read only functions
;;

;; private functions
;;

