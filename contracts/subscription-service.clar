;; Subscription Service Smart Contract
;; A decentralized token-based recurring payment system for content and utility subscriptions

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-found (err u101))
(define-constant err-unauthorized (err u102))
(define-constant err-invalid-params (err u103))
(define-constant err-plan-inactive (err u104))
(define-constant err-plan-full (err u105))
(define-constant err-already-subscribed (err u106))
(define-constant err-not-subscribed (err u107))
(define-constant err-expired (err u108))
(define-constant err-insufficient-funds (err u109))
(define-constant err-payment-failed (err u110))
(define-constant err-already-exists (err u111))
(define-constant err-invalid-amount (err u112))

;; Data Variables
(define-data-var next-plan-id uint u1)
(define-data-var contract-paused bool false)

;; Data Maps

;; Subscription Plans: store plan details
(define-map plans
  { plan-id: uint }
  {
    owner: principal,
    price: uint,
    billing-period: uint,
    max-subscribers: uint,
    active: bool,
    subscriber-count: uint,
    total-revenue: uint,
    created-at: uint
  }
)

;; User Subscriptions: track individual subscriptions
(define-map subscriptions
  { subscriber: principal, plan-id: uint }
  {
    start-block: uint,
    expiry-block: uint,
    active: bool,
    total-paid: uint,
    renewal-count: uint
  }
)

;; Plan Owner Balances: track earnings per plan
(define-map plan-balances
  { plan-id: uint }
  { balance: uint }
)

;; User Subscription History: track total subscriptions per user
(define-map user-stats
  { user: principal }
  { total-subscriptions: uint, total-spent: uint }
)

;; Read-only functions

(define-read-only (get-plan (plan-id uint))
  (map-get? plans { plan-id: plan-id })
)

(define-read-only (get-subscription (subscriber principal) (plan-id uint))
  (map-get? subscriptions { subscriber: subscriber, plan-id: plan-id })
)

(define-read-only (get-plan-balance (plan-id uint))
  (default-to { balance: u0 } (map-get? plan-balances { plan-id: plan-id }))
)

(define-read-only (get-user-stats (user principal))
  (default-to { total-subscriptions: u0, total-spent: u0 } (map-get? user-stats { user: user }))
)

(define-read-only (is-subscription-active (subscriber principal) (plan-id uint))
  (match (map-get? subscriptions { subscriber: subscriber, plan-id: plan-id })
    subscription (and (get active subscription) (>= (get expiry-block subscription) burn-block-height))
    false
  )
)

(define-read-only (get-next-plan-id)
  (var-get next-plan-id)
)

(define-read-only (is-contract-paused)
  (var-get contract-paused)
)

(define-read-only (calculate-refund-amount (subscriber principal) (plan-id uint))
  (match (map-get? subscriptions { subscriber: subscriber, plan-id: plan-id })
    subscription
      (match (map-get? plans { plan-id: plan-id })
        plan
          (let
            (
              (remaining-blocks (- (get expiry-block subscription) burn-block-height))
              (total-blocks (get billing-period plan))
              (price (get price plan))
            )
            (if (and (get active subscription) (> remaining-blocks u0))
              (ok (/ (* price remaining-blocks) total-blocks))
              (ok u0)
            )
          )
        (err err-not-found)
      )
    (err err-not-subscribed)
  )
)

;; Private functions

(define-private (add-to-plan-balance (plan-id uint) (amount uint))
  (let
    (
      (current-balance (get balance (get-plan-balance plan-id)))
    )
    (map-set plan-balances
      { plan-id: plan-id }
      { balance: (+ current-balance amount) }
    )
    (ok true)
  )
)

(define-private (subtract-from-plan-balance (plan-id uint) (amount uint))
  (let
    (
      (current-balance (get balance (get-plan-balance plan-id)))
    )
    (if (>= current-balance amount)
      (begin
        (map-set plan-balances
          { plan-id: plan-id }
          { balance: (- current-balance amount) }
        )
        (ok true)
      )
      (err err-insufficient-funds)
    )
  )
)

(define-private (update-user-stats (user principal) (amount uint))
  (let
    (
      (stats (get-user-stats user))
    )
    (map-set user-stats
      { user: user }
      {
        total-subscriptions: (+ (get total-subscriptions stats) u1),
        total-spent: (+ (get total-spent stats) amount)
      }
    )
    (ok true)
  )
)

;; Public functions

;; Create a new subscription plan
(define-public (create-plan (price uint) (billing-period uint) (max-subscribers uint))
  (let
    (
      (plan-id (var-get next-plan-id))
    )
    (asserts! (not (var-get contract-paused)) err-unauthorized)
    (asserts! (> price u0) err-invalid-params)
    (asserts! (> billing-period u0) err-invalid-params)
    (asserts! (> max-subscribers u0) err-invalid-params)
    
    (map-set plans
      { plan-id: plan-id }
      {
        owner: tx-sender,
        price: price,
        billing-period: billing-period,
        max-subscribers: max-subscribers,
        active: true,
        subscriber-count: u0,
        total-revenue: u0,
        created-at: burn-block-height
      }
    )
    
    (map-set plan-balances
      { plan-id: plan-id }
      { balance: u0 }
    )
    
    (var-set next-plan-id (+ plan-id u1))
    (ok plan-id)
  )
)

;; Subscribe to a plan
(define-public (subscribe (plan-id uint))
  (let
    (
      (plan (unwrap! (map-get? plans { plan-id: plan-id }) err-not-found))
      (existing-sub (map-get? subscriptions { subscriber: tx-sender, plan-id: plan-id }))
    )
    (asserts! (not (var-get contract-paused)) err-unauthorized)
    (asserts! (get active plan) err-plan-inactive)
    (asserts! (< (get subscriber-count plan) (get max-subscribers plan)) err-plan-full)
    
    ;; Check if already has active subscription
    (asserts! (not (is-subscription-active tx-sender plan-id)) err-already-subscribed)
    
    ;; Transfer payment to contract
    (try! (stx-transfer? (get price plan) tx-sender (as-contract tx-sender)))
    
    ;; Add to plan balance
    (unwrap-panic (add-to-plan-balance plan-id (get price plan)))
    
    ;; Create or update subscription
    (map-set subscriptions
      { subscriber: tx-sender, plan-id: plan-id }
      {
        start-block: burn-block-height,
        expiry-block: (+ burn-block-height (get billing-period plan)),
        active: true,
        total-paid: (get price plan),
        renewal-count: u0
      }
    )
    
    ;; Update plan stats
    (map-set plans
      { plan-id: plan-id }
      (merge plan {
        subscriber-count: (+ (get subscriber-count plan) u1),
        total-revenue: (+ (get total-revenue plan) (get price plan))
      })
    )
    
    ;; Update user stats
    (unwrap-panic (update-user-stats tx-sender (get price plan)))
    
    (ok true)
  )
)

;; Renew an existing subscription
(define-public (renew-subscription (plan-id uint))
  (let
    (
      (plan (unwrap! (map-get? plans { plan-id: plan-id }) err-not-found))
      (subscription (unwrap! (map-get? subscriptions { subscriber: tx-sender, plan-id: plan-id }) err-not-subscribed))
    )
    (asserts! (not (var-get contract-paused)) err-unauthorized)
    (asserts! (get active plan) err-plan-inactive)
    (asserts! (get active subscription) err-not-subscribed)
    
    ;; Transfer payment to contract
    (try! (stx-transfer? (get price plan) tx-sender (as-contract tx-sender)))
    
    ;; Add to plan balance
    (unwrap-panic (add-to-plan-balance plan-id (get price plan)))
    
    ;; Extend subscription from current expiry or now (whichever is later)
    (let
      (
        (base-block (if (> (get expiry-block subscription) burn-block-height)
                       (get expiry-block subscription)
                       burn-block-height))
      )
      (map-set subscriptions
        { subscriber: tx-sender, plan-id: plan-id }
        (merge subscription {
          expiry-block: (+ base-block (get billing-period plan)),
          active: true,
          total-paid: (+ (get total-paid subscription) (get price plan)),
          renewal-count: (+ (get renewal-count subscription) u1)
        })
      )
    )
    
    ;; Update plan revenue
    (map-set plans
      { plan-id: plan-id }
      (merge plan {
        total-revenue: (+ (get total-revenue plan) (get price plan))
      })
    )
    
    ;; Update user stats
    (let
      (
        (stats (get-user-stats tx-sender))
      )
      (map-set user-stats
        { user: tx-sender }
        (merge stats {
          total-spent: (+ (get total-spent stats) (get price plan))
        })
      )
    )
    
    (ok true)
  )
)

;; Cancel subscription and receive prorated refund
(define-public (cancel-subscription (plan-id uint))
  (let
    (
      (plan (unwrap! (map-get? plans { plan-id: plan-id }) err-not-found))
      (subscription (unwrap! (map-get? subscriptions { subscriber: tx-sender, plan-id: plan-id }) err-not-subscribed))
      (refund-amount (unwrap! (calculate-refund-amount tx-sender plan-id) err-invalid-amount))
    )
    (asserts! (get active subscription) err-not-subscribed)
    (asserts! (>= (get expiry-block subscription) burn-block-height) err-expired)
    
    ;; Deactivate subscription
    (map-set subscriptions
      { subscriber: tx-sender, plan-id: plan-id }
      (merge subscription { active: false })
    )
    
    ;; Update subscriber count
    (map-set plans
      { plan-id: plan-id }
      (merge plan {
        subscriber-count: (- (get subscriber-count plan) u1)
      })
    )
    
    ;; Process refund if applicable
    (if (> refund-amount u0)
      (begin
        (unwrap-panic (subtract-from-plan-balance plan-id refund-amount))
        (unwrap! (as-contract (stx-transfer? refund-amount tx-sender tx-sender)) err-payment-failed)
        (ok refund-amount)
      )
      (ok u0)
    )
  )
)

;; Update plan price (only by plan owner)
(define-public (update-plan-price (plan-id uint) (new-price uint))
  (let
    (
      (plan (unwrap! (map-get? plans { plan-id: plan-id }) err-not-found))
    )
    (asserts! (is-eq tx-sender (get owner plan)) err-unauthorized)
    (asserts! (> new-price u0) err-invalid-params)
    
    (map-set plans
      { plan-id: plan-id }
      (merge plan { price: new-price })
    )
    (ok true)
  )
)

;; Toggle plan active status (only by plan owner)
(define-public (toggle-plan-status (plan-id uint))
  (let
    (
      (plan (unwrap! (map-get? plans { plan-id: plan-id }) err-not-found))
    )
    (asserts! (is-eq tx-sender (get owner plan)) err-unauthorized)
    
    (map-set plans
      { plan-id: plan-id }
      (merge plan { active: (not (get active plan)) })
    )
    (ok true)
  )
)

;; Update max subscribers (only by plan owner)
(define-public (update-max-subscribers (plan-id uint) (new-max uint))
  (let
    (
      (plan (unwrap! (map-get? plans { plan-id: plan-id }) err-not-found))
    )
    (asserts! (is-eq tx-sender (get owner plan)) err-unauthorized)
    (asserts! (> new-max u0) err-invalid-params)
    (asserts! (>= new-max (get subscriber-count plan)) err-invalid-params)
    
    (map-set plans
      { plan-id: plan-id }
      (merge plan { max-subscribers: new-max })
    )
    (ok true)
  )
)

;; Transfer plan ownership
(define-public (transfer-plan-ownership (plan-id uint) (new-owner principal))
  (let
    (
      (plan (unwrap! (map-get? plans { plan-id: plan-id }) err-not-found))
    )
    (asserts! (is-eq tx-sender (get owner plan)) err-unauthorized)
    
    (map-set plans
      { plan-id: plan-id }
      (merge plan { owner: new-owner })
    )
    (ok true)
  )
)

;; Withdraw earnings from a plan (only by plan owner)
(define-public (withdraw-earnings (plan-id uint) (amount uint))
  (let
    (
      (plan (unwrap! (map-get? plans { plan-id: plan-id }) err-not-found))
      (balance (get balance (get-plan-balance plan-id)))
    )
    (asserts! (is-eq tx-sender (get owner plan)) err-unauthorized)
    (asserts! (> amount u0) err-invalid-amount)
    (asserts! (<= amount balance) err-insufficient-funds)
    
    (unwrap-panic (subtract-from-plan-balance plan-id amount))
    (unwrap! (as-contract (stx-transfer? amount tx-sender (get owner plan))) err-payment-failed)
    
    (ok amount)
  )
)

;; Pause contract (only contract owner)
(define-public (pause-contract)
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (var-set contract-paused true)
    (ok true)
  )
)

;; Unpause contract (only contract owner)
(define-public (unpause-contract)
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (var-set contract-paused false)
    (ok true)
  )
)

;; Batch subscribe to multiple plans
(define-public (batch-subscribe (plan-ids (list 10 uint)))
  (begin
    (asserts! (not (var-get contract-paused)) err-unauthorized)
    (ok (map subscribe-helper plan-ids))
  )
)

(define-private (subscribe-helper (plan-id uint))
  (match (subscribe plan-id)
    success true
    error false
  )
)

;; Check multiple subscriptions at once
(define-read-only (check-multiple-subscriptions (subscriber principal) (plan-ids (list 10 uint)))
  (map check-sub-helper (map make-sub-tuple plan-ids))
)

(define-private (make-sub-tuple (plan-id uint))
  { subscriber: tx-sender, plan-id: plan-id }
)

(define-private (check-sub-helper (data { subscriber: principal, plan-id: uint }))
  (is-subscription-active (get subscriber data) (get plan-id data))
)

;; title: subscription-service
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

