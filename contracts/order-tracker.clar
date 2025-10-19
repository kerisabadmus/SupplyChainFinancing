;; Order Tracker Contract
;; Tracks purchase orders and delivery status throughout supply chain

;; Constants
(define-constant CONTRACT-OWNER tx-sender)
(define-constant ERR-NOT-AUTHORIZED (err u100))
(define-constant ERR-ORDER-NOT-FOUND (err u101))
(define-constant ERR-ORDER-ALREADY-EXISTS (err u102))
(define-constant ERR-INVALID-STATUS (err u103))
(define-constant ERR-INVALID-AMOUNT (err u104))
(define-constant ERR-DELIVERY-NOT-VERIFIED (err u105))

;; Data Variables
(define-data-var order-counter uint u0)

;; Order Status Types
(define-constant ORDER-CREATED u1)
(define-constant ORDER-CONFIRMED u2)
(define-constant ORDER-SHIPPED u3)
(define-constant ORDER-DELIVERED u4)
(define-constant ORDER-CANCELLED u5)

;; Data Maps
(define-map orders
  uint
  {
    supplier: principal,
    buyer: principal,
    order-value: uint,
    status: uint,
    created-at: uint,
    confirmed-at: (optional uint),
    shipped-at: (optional uint),
    delivered-at: (optional uint),
    description: (string-ascii 200),
    delivery-address: (string-ascii 300),
    expected-delivery: uint
  }
)

(define-map order-milestones
  uint
  {
    milestone-1: bool,
    milestone-2: bool,
    milestone-3: bool,
    milestone-1-verified-by: (optional principal),
    milestone-2-verified-by: (optional principal),
    milestone-3-verified-by: (optional principal)
  }
)

(define-map authorized-verifiers
  principal
  bool
)

;; Private Functions
(define-private (is-valid-status (status uint))
  (and (>= status u1) (<= status u5))
)

(define-private (is-authorized-verifier (verifier principal))
  (default-to false (map-get? authorized-verifiers verifier))
)

(define-private (is-order-owner (order-id uint) (user principal))
  (match (map-get? orders order-id)
    order-data (or 
      (is-eq (get supplier order-data) user)
      (is-eq (get buyer order-data) user)
    )
    false
  )
)

;; Public Functions

;; Create new purchase order
(define-public (create-order 
  (supplier principal) 
  (buyer principal) 
  (order-value uint)
  (description (string-ascii 200))
  (delivery-address (string-ascii 300))
  (expected-delivery uint)
)
  (let (
    (order-id (+ (var-get order-counter) u1))
    (current-time burn-block-height)
  )
    (asserts! (> order-value u0) ERR-INVALID-AMOUNT)
    (asserts! (> expected-delivery current-time) ERR-INVALID-STATUS)
    
    (map-set orders order-id {
      supplier: supplier,
      buyer: buyer,
      order-value: order-value,
      status: ORDER-CREATED,
      created-at: current-time,
      confirmed-at: none,
      shipped-at: none,
      delivered-at: none,
      description: description,
      delivery-address: delivery-address,
      expected-delivery: expected-delivery
    })
    
    (map-set order-milestones order-id {
      milestone-1: false,
      milestone-2: false,
      milestone-3: false,
      milestone-1-verified-by: none,
      milestone-2-verified-by: none,
      milestone-3-verified-by: none
    })
    
    (var-set order-counter order-id)
    (ok order-id)
  )
)

;; Update order status
(define-public (update-order-status (order-id uint) (new-status uint))
  (let (
    (order-data (unwrap! (map-get? orders order-id) ERR-ORDER-NOT-FOUND))
    (current-time burn-block-height)
  )
    (asserts! (is-valid-status new-status) ERR-INVALID-STATUS)
    (asserts! (is-order-owner order-id tx-sender) ERR-NOT-AUTHORIZED)
    
    (map-set orders order-id (merge order-data {
      status: new-status,
      confirmed-at: (if (is-eq new-status ORDER-CONFIRMED) (some current-time) (get confirmed-at order-data)),
      shipped-at: (if (is-eq new-status ORDER-SHIPPED) (some current-time) (get shipped-at order-data)),
      delivered-at: (if (is-eq new-status ORDER-DELIVERED) (some current-time) (get delivered-at order-data))
    }))
    
    (ok true)
  )
)

;; Verify delivery milestone
(define-public (verify-milestone (order-id uint) (milestone uint))
  (let (
    (order-data (unwrap! (map-get? orders order-id) ERR-ORDER-NOT-FOUND))
    (milestone-data (unwrap! (map-get? order-milestones order-id) ERR-ORDER-NOT-FOUND))
  )
    (asserts! (is-authorized-verifier tx-sender) ERR-NOT-AUTHORIZED)
    (asserts! (and (>= milestone u1) (<= milestone u3)) ERR-INVALID-STATUS)
    
    (if (is-eq milestone u1)
      (map-set order-milestones order-id (merge milestone-data {
        milestone-1: true,
        milestone-1-verified-by: (some tx-sender)
      }))
      (if (is-eq milestone u2)
        (map-set order-milestones order-id (merge milestone-data {
          milestone-2: true,
          milestone-2-verified-by: (some tx-sender)
        }))
        (map-set order-milestones order-id (merge milestone-data {
          milestone-3: true,
          milestone-3-verified-by: (some tx-sender)
        }))
      )
    )
    
    (ok true)
  )
)

;; Add authorized verifier
(define-public (add-verifier (verifier principal))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    (map-set authorized-verifiers verifier true)
    (ok true)
  )
)

;; Remove authorized verifier
(define-public (remove-verifier (verifier principal))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    (map-delete authorized-verifiers verifier)
    (ok true)
  )
)

;; Cancel order
(define-public (cancel-order (order-id uint))
  (let (
    (order-data (unwrap! (map-get? orders order-id) ERR-ORDER-NOT-FOUND))
  )
    (asserts! (is-order-owner order-id tx-sender) ERR-NOT-AUTHORIZED)
    (asserts! (< (get status order-data) ORDER-SHIPPED) ERR-INVALID-STATUS)
    
    (map-set orders order-id (merge order-data {
      status: ORDER-CANCELLED
    }))
    
    (ok true)
  )
)

;; Read-only Functions

;; Get order details
(define-read-only (get-order (order-id uint))
  (map-get? orders order-id)
)

;; Get order milestones
(define-read-only (get-order-milestones (order-id uint))
  (map-get? order-milestones order-id)
)

;; Check if verifier is authorized
(define-read-only (is-verifier-authorized (verifier principal))
  (is-authorized-verifier verifier)
)

;; Get current order counter
(define-read-only (get-order-counter)
  (var-get order-counter)
)

;; Check order status
(define-read-only (get-order-status (order-id uint))
  (match (map-get? orders order-id)
    order-data (some (get status order-data))
    none
  )
)

;; Check if all milestones are verified
(define-read-only (are-milestones-complete (order-id uint))
  (match (map-get? order-milestones order-id)
    milestone-data (and 
      (get milestone-1 milestone-data)
      (get milestone-2 milestone-data)
      (get milestone-3 milestone-data)
    )
    false
  )
)

;; title: order-tracker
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

