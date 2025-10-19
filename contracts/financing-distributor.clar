;; Financing Distributor Contract
;; Provides working capital advances based on verified deliverables

;; Constants
(define-constant CONTRACT-OWNER tx-sender)
(define-constant ERR-NOT-AUTHORIZED (err u300))
(define-constant ERR-LOAN-NOT-FOUND (err u301))
(define-constant ERR-INSUFFICIENT-FUNDS (err u302))
(define-constant ERR-INVALID-AMOUNT (err u303))
(define-constant ERR-LOAN-ALREADY-EXISTS (err u304))
(define-constant ERR-PAYMENT-OVERDUE (err u305))
(define-constant ERR-COLLATERAL-INSUFFICIENT (err u306))
(define-constant ERR-CREDIT-LIMIT-EXCEEDED (err u307))

;; Loan Status Types
(define-constant LOAN-PENDING u1)
(define-constant LOAN-APPROVED u2)
(define-constant LOAN-DISBURSED u3)
(define-constant LOAN-REPAID u4)
(define-constant LOAN-DEFAULTED u5)

;; Data Variables
(define-data-var loan-counter uint u0)
(define-data-var total-pool-funds uint u0)
(define-data-var default-rate uint u300) ;; 3.00% default buffer
(define-data-var max-ltv-ratio uint u8000) ;; 80% loan-to-value

;; Data Maps
(define-map loan-applications
  uint
  {
    supplier: principal,
    order-id: uint,
    requested-amount: uint,
    approved-amount: uint,
    interest-rate: uint,
    collateral-value: uint,
    loan-term: uint,
    status: uint,
    application-date: uint,
    approval-date: (optional uint),
    disbursement-date: (optional uint),
    due-date: uint,
    repayment-date: (optional uint),
    approver: (optional principal)
  }
)

(define-map loan-payments
  { loan-id: uint, payment-id: uint }
  {
    amount: uint,
    payment-date: uint,
    payment-type: uint, ;; 1=principal, 2=interest, 3=fee
    remaining-balance: uint
  }
)

(define-map collateral-assets
  { supplier: principal, asset-id: uint }
  {
    asset-type: (string-ascii 50),
    asset-value: uint,
    verification-date: uint,
    verifier: principal,
    is-pledged: bool,
    pledge-date: (optional uint),
    loan-id: (optional uint)
  }
)

(define-map supplier-financing
  principal
  {
    total-borrowed: uint,
    total-repaid: uint,
    current-outstanding: uint,
    number-of-loans: uint,
    last-loan-date: uint,
    credit-utilization: uint,
    payment-history-score: uint
  }
)

(define-map authorized-lenders
  principal
  bool
)

(define-map pool-contributions
  principal
  uint
)

;; Private Functions
(define-private (is-authorized-lender (lender principal))
  (default-to false (map-get? authorized-lenders lender))
)

(define-private (calculate-interest (principal-amount uint) (rate uint) (term uint))
  (/ (* (* principal-amount rate) term) (* u10000 u365))
)

(define-private (calculate-ltv-ratio (loan-amount uint) (collateral-value uint))
  (if (> collateral-value u0)
    (/ (* loan-amount u10000) collateral-value)
    u10000
  )
)

(define-private (is-within-credit-limit (supplier principal) (requested-amount uint))
  (match (map-get? supplier-financing supplier)
    financing-data
      (let (
        (current-outstanding (get current-outstanding financing-data))
        ;; Assume credit limit is 10x of successfully repaid amount
        (credit-limit (* (get total-repaid financing-data) u10))
      )
        (<= (+ current-outstanding requested-amount) credit-limit)
      )
    true ;; New supplier, allow first loan
  )
)

(define-private (update-supplier-financing 
  (supplier principal) 
  (loan-amount uint) 
  (is-repayment bool)
)
  (let (
    (current-data (default-to {
      total-borrowed: u0,
      total-repaid: u0,
      current-outstanding: u0,
      number-of-loans: u0,
      last-loan-date: u0,
      credit-utilization: u0,
      payment-history-score: u750
    } (map-get? supplier-financing supplier)))
  )
    (if is-repayment
      (map-set supplier-financing supplier (merge current-data {
        total-repaid: (+ (get total-repaid current-data) loan-amount),
        current-outstanding: (- (get current-outstanding current-data) loan-amount),
        credit-utilization: (if (> (get total-repaid current-data) u0)
                              (/ (* (- (get current-outstanding current-data) loan-amount) u10000)
                                 (* (get total-repaid current-data) u10))
                              u0)
      }))
      (map-set supplier-financing supplier (merge current-data {
        total-borrowed: (+ (get total-borrowed current-data) loan-amount),
        current-outstanding: (+ (get current-outstanding current-data) loan-amount),
        number-of-loans: (+ (get number-of-loans current-data) u1),
        last-loan-date: burn-block-height,
        credit-utilization: (/ (* (+ (get current-outstanding current-data) loan-amount) u10000)
                              (* (get total-repaid current-data) u10))
      }))
    )
    true
  )
)

;; Public Functions

;; Apply for financing
(define-public (apply-for-financing
  (order-id uint)
  (requested-amount uint)
  (collateral-value uint)
  (loan-term uint)
)
  (let (
    (loan-id (+ (var-get loan-counter) u1))
    (ltv-ratio (calculate-ltv-ratio requested-amount collateral-value))
  )
    (asserts! (> requested-amount u0) ERR-INVALID-AMOUNT)
    (asserts! (> loan-term u0) ERR-INVALID-AMOUNT)
    (asserts! (<= ltv-ratio (var-get max-ltv-ratio)) ERR-COLLATERAL-INSUFFICIENT)
    (asserts! (is-within-credit-limit tx-sender requested-amount) ERR-CREDIT-LIMIT-EXCEEDED)
    
    (map-set loan-applications loan-id {
      supplier: tx-sender,
      order-id: order-id,
      requested-amount: requested-amount,
      approved-amount: u0,
      interest-rate: u0,
      collateral-value: collateral-value,
      loan-term: loan-term,
      status: LOAN-PENDING,
      application-date: burn-block-height,
      approval-date: none,
      disbursement-date: none,
      due-date: (+ burn-block-height loan-term),
      repayment-date: none,
      approver: none
    })
    
    (var-set loan-counter loan-id)
    (ok loan-id)
  )
)

;; Approve loan application
(define-public (approve-loan (loan-id uint) (approved-amount uint) (interest-rate uint))
  (let (
    (loan-data (unwrap! (map-get? loan-applications loan-id) ERR-LOAN-NOT-FOUND))
  )
    (asserts! (is-authorized-lender tx-sender) ERR-NOT-AUTHORIZED)
    (asserts! (is-eq (get status loan-data) LOAN-PENDING) ERR-NOT-AUTHORIZED)
    (asserts! (<= approved-amount (get requested-amount loan-data)) ERR-INVALID-AMOUNT)
    (asserts! (<= approved-amount (var-get total-pool-funds)) ERR-INSUFFICIENT-FUNDS)
    
    (map-set loan-applications loan-id (merge loan-data {
      approved-amount: approved-amount,
      interest-rate: interest-rate,
      status: LOAN-APPROVED,
      approval-date: (some burn-block-height),
      approver: (some tx-sender)
    }))
    
    (ok true)
  )
)

;; Disburse approved loan
(define-public (disburse-loan (loan-id uint))
  (let (
    (loan-data (unwrap! (map-get? loan-applications loan-id) ERR-LOAN-NOT-FOUND))
    (approved-amount (get approved-amount loan-data))
  )
    (asserts! (is-authorized-lender tx-sender) ERR-NOT-AUTHORIZED)
    (asserts! (is-eq (get status loan-data) LOAN-APPROVED) ERR-NOT-AUTHORIZED)
    (asserts! (<= approved-amount (var-get total-pool-funds)) ERR-INSUFFICIENT-FUNDS)
    
    ;; Transfer funds to supplier
    (try! (stx-transfer? approved-amount (as-contract tx-sender) (get supplier loan-data)))
    
    ;; Update loan status
    (map-set loan-applications loan-id (merge loan-data {
      status: LOAN-DISBURSED,
      disbursement-date: (some burn-block-height)
    }))
    
    ;; Update pool funds
    (var-set total-pool-funds (- (var-get total-pool-funds) approved-amount))
    
    ;; Update supplier financing record
    (update-supplier-financing (get supplier loan-data) approved-amount false)
    
    (ok true)
  )
)

;; Repay loan
(define-public (repay-loan (loan-id uint) (payment-amount uint))
  (let (
    (loan-data (unwrap! (map-get? loan-applications loan-id) ERR-LOAN-NOT-FOUND))
    (supplier (get supplier loan-data))
  )
    (asserts! (is-eq tx-sender supplier) ERR-NOT-AUTHORIZED)
    (asserts! (is-eq (get status loan-data) LOAN-DISBURSED) ERR-NOT-AUTHORIZED)
    (asserts! (> payment-amount u0) ERR-INVALID-AMOUNT)
    
    ;; Calculate total due (principal + interest)
    (let (
      (principal (get approved-amount loan-data))
      (interest (calculate-interest principal (get interest-rate loan-data) (get loan-term loan-data)))
      (total-due (+ principal interest))
    )
      (asserts! (>= payment-amount total-due) ERR-INVALID-AMOUNT)
      
      ;; Transfer repayment
      (try! (stx-transfer? payment-amount tx-sender (as-contract tx-sender)))
      
      ;; Update loan status
      (map-set loan-applications loan-id (merge loan-data {
        status: LOAN-REPAID,
        repayment-date: (some burn-block-height)
      }))
      
      ;; Update pool funds
      (var-set total-pool-funds (+ (var-get total-pool-funds) payment-amount))
      
      ;; Update supplier financing record
      (update-supplier-financing supplier principal true)
      
      (ok true)
    )
  )
)

;; Add funds to lending pool
(define-public (add-pool-funds (amount uint))
  (begin
    (asserts! (> amount u0) ERR-INVALID-AMOUNT)
    
    ;; Transfer funds to contract
    (try! (stx-transfer? amount tx-sender (as-contract tx-sender)))
    
    ;; Update pool funds
    (var-set total-pool-funds (+ (var-get total-pool-funds) amount))
    
    ;; Track contribution
    (map-set pool-contributions tx-sender 
      (+ amount (default-to u0 (map-get? pool-contributions tx-sender))))
    
    (ok true)
  )
)

;; Add authorized lender
(define-public (add-lender (lender principal))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    (map-set authorized-lenders lender true)
    (ok true)
  )
)

;; Remove authorized lender
(define-public (remove-lender (lender principal))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    (map-delete authorized-lenders lender)
    (ok true)
  )
)

;; Update max LTV ratio
(define-public (update-max-ltv (new-ratio uint))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    (asserts! (<= new-ratio u9000) ERR-INVALID-AMOUNT) ;; Max 90%
    (var-set max-ltv-ratio new-ratio)
    (ok true)
  )
)

;; Read-only Functions

;; Get loan application
(define-read-only (get-loan (loan-id uint))
  (map-get? loan-applications loan-id)
)

;; Get supplier financing info
(define-read-only (get-supplier-financing (supplier principal))
  (map-get? supplier-financing supplier)
)

;; Get total pool funds
(define-read-only (get-pool-funds)
  (var-get total-pool-funds)
)

;; Check if lender is authorized
(define-read-only (is-lender-authorized (lender principal))
  (is-authorized-lender lender)
)

;; Get loan payment
(define-read-only (get-loan-payment (loan-id uint) (payment-id uint))
  (map-get? loan-payments { loan-id: loan-id, payment-id: payment-id })
)

;; Get collateral asset
(define-read-only (get-collateral (supplier principal) (asset-id uint))
  (map-get? collateral-assets { supplier: supplier, asset-id: asset-id })
)

;; Calculate loan payment amount
(define-read-only (calculate-payment-amount (loan-id uint))
  (match (map-get? loan-applications loan-id)
    loan-data
      (let (
        (principal (get approved-amount loan-data))
        (rate (get interest-rate loan-data))
        (term (get loan-term loan-data))
        (interest (calculate-interest principal rate term))
      )
        (some (+ principal interest))
      )
    none
  )
)

;; Get current loan counter
(define-read-only (get-loan-counter)
  (var-get loan-counter)
)

;; Get max LTV ratio
(define-read-only (get-max-ltv)
  (var-get max-ltv-ratio)
)

;; title: financing-distributor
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

