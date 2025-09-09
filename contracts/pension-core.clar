;; Pensionix Core Contract - Micro-Pension System
;; Weekly deposits with time-locked retirement funds

;; Error constants
(define-constant err-owner-only (err u100))
(define-constant err-not-found (err u101))
(define-constant err-already-exists (err u102))
(define-constant err-insufficient-balance (err u103))
(define-constant err-invalid-amount (err u104))
(define-constant err-not-retirement-age (err u105))
(define-constant err-too-early-withdrawal (err u106))
(define-constant err-invalid-beneficiary (err u107))
(define-constant err-deposit-too-frequent (err u108))
(define-constant err-emergency-not-approved (err u109))

;; Constants for pension system
(define-constant blocks-per-week u1008) ;; Approximately 7 days worth of blocks
(define-constant retirement-age-blocks u3153600) ;; Approximately 65 years in blocks
(define-constant min-weekly-deposit u500000) ;; 0.5 STX minimum deposit
(define-constant early-withdrawal-penalty u25) ;; 25% penalty for early withdrawal
(define-constant emergency-withdrawal-limit u10) ;; 10% of balance for emergencies

;; Data variables
(define-data-var contract-owner principal tx-sender)
(define-data-var total-pension-fund uint u0)
(define-data-var base-interest-rate uint u500) ;; 5% annual interest (500 basis points)
(define-data-var system-paused bool false)

;; Pension account structure
(define-map pension-accounts principal {
    balance: uint,
    birth-block: uint,
    retirement-block: uint,
    last-deposit-block: uint,
    total-contributions: uint,
    weekly-target: uint,
    beneficiary: (optional principal),
    emergency-withdrawals-used: uint,
    account-status: (string-ascii 20)
})

;; Weekly contribution tracking
(define-map weekly-contributions { account: principal, week-number: uint } {
    amount: uint,
    deposit-block: uint,
    interest-earned: uint
})

;; Withdrawal history
(define-map withdrawal-history { account: principal, withdrawal-id: uint } {
    amount: uint,
    withdrawal-type: (string-ascii 20),
    penalty-applied: uint,
    withdrawal-block: uint,
    reason: (string-ascii 200)
})

;; Emergency withdrawal requests
(define-map emergency-requests principal {
    requested-amount: uint,
    reason: (string-ascii 200),
    request-block: uint,
    status: (string-ascii 20),
    approved-by: (optional principal)
})

;; System statistics
(define-map system-stats (string-ascii 20) uint)

;; Authorization check
(define-read-only (is-contract-owner)
    (is-eq tx-sender (var-get contract-owner))
)

;; Calculate current week number based on block height
(define-read-only (get-current-week)
    (/ stacks-block-height blocks-per-week)
)

;; Check if user can make deposit (once per week)
(define-read-only (can-deposit-this-week (account principal))
    (let (
        (current-week (get-current-week))
        (last-deposit-week 
            (match (map-get? weekly-contributions { account: account, week-number: current-week })
                contribution false
                true))
    )
        last-deposit-week
    )
)

;; Register new pension account
(define-public (register-pension-account (birth-block uint) (weekly-target uint) (beneficiary (optional principal)))
    (begin
        (asserts! (> weekly-target u0) err-invalid-amount)
        (asserts! (>= weekly-target min-weekly-deposit) err-invalid-amount)
        (asserts! (is-none (map-get? pension-accounts tx-sender)) err-already-exists)
        
        (map-set pension-accounts tx-sender {
            balance: u0,
            birth-block: birth-block,
            retirement-block: (+ birth-block retirement-age-blocks),
            last-deposit-block: u0,
            total-contributions: u0,
            weekly-target: weekly-target,
            beneficiary: beneficiary,
            emergency-withdrawals-used: u0,
            account-status: "active"
        })
        
        ;; Update system statistics
        (map-set system-stats "total-accounts" 
            (+ (default-to u0 (map-get? system-stats "total-accounts")) u1))
        
        (ok true)
    )
)

;; Make weekly deposit
(define-public (deposit-weekly (amount uint))
    (let (
        (account (unwrap! (map-get? pension-accounts tx-sender) err-not-found))
        (current-week (get-current-week))
        (current-balance (get balance account))
    )
        (asserts! (> amount u0) err-invalid-amount)
        (asserts! (>= amount min-weekly-deposit) err-invalid-amount)
        (asserts! (can-deposit-this-week tx-sender) err-deposit-too-frequent)
        (asserts! (not (var-get system-paused)) err-owner-only)
        
        ;; Transfer STX to contract
        (try! (stx-transfer? amount tx-sender (as-contract tx-sender)))
        
        ;; Calculate interest on previous balance
        (let (
            (interest-earned (calculate-weekly-interest current-balance))
            (new-balance (+ current-balance amount interest-earned))
        )
            ;; Update pension account
            (map-set pension-accounts tx-sender 
                (merge account {
                    balance: new-balance,
                    last-deposit-block: stacks-block-height,
                    total-contributions: (+ (get total-contributions account) amount)
                })
            )
            
            ;; Record weekly contribution
            (map-set weekly-contributions { account: tx-sender, week-number: current-week } {
                amount: amount,
                deposit-block: stacks-block-height,
                interest-earned: interest-earned
            })
            
            ;; Update system totals
            (var-set total-pension-fund (+ (var-get total-pension-fund) amount))
            (map-set system-stats "total-deposits" 
                (+ (default-to u0 (map-get? system-stats "total-deposits")) amount))
            
            (ok new-balance)
        )
    )
)

;; Calculate weekly interest (simple interest calculation)
(define-read-only (calculate-weekly-interest (balance uint))
    (let (
        (annual-rate (var-get base-interest-rate))
        (weekly-rate (/ annual-rate u5200)) ;; Divide by 52 weeks and 100 for percentage
    )
        (/ (* balance weekly-rate) u100)
    )
)

;; Check if eligible for retirement withdrawal
(define-read-only (is-retirement-eligible (account principal))
    (match (map-get? pension-accounts account)
        pension-account 
            (>= stacks-block-height (get retirement-block pension-account))
        false
    )
)

;; Retirement withdrawal
(define-public (withdraw-retirement (amount uint))
    (let (
        (account (unwrap! (map-get? pension-accounts tx-sender) err-not-found))
        (current-balance (get balance account))
    )
        (asserts! (is-retirement-eligible tx-sender) err-not-retirement-age)
        (asserts! (<= amount current-balance) err-insufficient-balance)
        (asserts! (> amount u0) err-invalid-amount)
        
        ;; Transfer STX to user
        (try! (as-contract (stx-transfer? amount tx-sender tx-sender)))
        
        ;; Update account balance
        (map-set pension-accounts tx-sender 
            (merge account {
                balance: (- current-balance amount)
            })
        )
        
        ;; Record withdrawal
        (unwrap! (record-withdrawal tx-sender amount "retirement" u0 "Regular retirement withdrawal") err-invalid-amount)
        
        (ok (- current-balance amount))
    )
)

;; Request emergency withdrawal
(define-public (request-emergency-withdrawal (amount uint) (reason (string-ascii 200)))
    (let (
        (account (unwrap! (map-get? pension-accounts tx-sender) err-not-found))
        (max-emergency (/ (* (get balance account) emergency-withdrawal-limit) u100))
    )
        (asserts! (<= amount max-emergency) err-invalid-amount)
        (asserts! (> amount u0) err-invalid-amount)
        (asserts! (is-none (map-get? emergency-requests tx-sender)) err-already-exists)
        
        (map-set emergency-requests tx-sender {
            requested-amount: amount,
            reason: reason,
            request-block: stacks-block-height,
            status: "pending",
            approved-by: none
        })
        
        (ok true)
    )
)

;; Admin approve emergency withdrawal
(define-public (approve-emergency-withdrawal (account principal))
    (let (
        (request (unwrap! (map-get? emergency-requests account) err-not-found))
        (pension-account (unwrap! (map-get? pension-accounts account) err-not-found))
        (withdrawal-amount (get requested-amount request))
        (penalty (/ (* withdrawal-amount early-withdrawal-penalty) u100))
        (net-amount (- withdrawal-amount penalty))
    )
        (asserts! (is-contract-owner) err-owner-only)
        (asserts! (is-eq (get status request) "pending") err-emergency-not-approved)
        
        ;; Transfer net amount to user
        (try! (as-contract (stx-transfer? net-amount tx-sender account)))
        
        ;; Update pension account
        (map-set pension-accounts account
            (merge pension-account {
                balance: (- (get balance pension-account) withdrawal-amount),
                emergency-withdrawals-used: (+ (get emergency-withdrawals-used pension-account) u1)
            })
        )
        
        ;; Update request status
        (map-set emergency-requests account
            (merge request {
                status: "approved",
                approved-by: (some tx-sender)
            })
        )
        
        ;; Record withdrawal
        (unwrap! (record-withdrawal account net-amount "emergency" penalty (get reason request)) err-invalid-amount)
        
        (ok net-amount)
    )
)

;; Record withdrawal in history
(define-private (record-withdrawal (account principal) (amount uint) (w-type (string-ascii 20)) (penalty uint) (reason (string-ascii 200)))
    (let (
        (withdrawal-count (default-to u0 (map-get? system-stats "total-withdrawals")))
        (withdrawal-id (+ withdrawal-count u1))
    )
        (map-set withdrawal-history { account: account, withdrawal-id: withdrawal-id } {
            amount: amount,
            withdrawal-type: w-type,
            penalty-applied: penalty,
            withdrawal-block: stacks-block-height,
            reason: reason
        })
        
        (map-set system-stats "total-withdrawals" withdrawal-id)
        (ok true)
    )
)

;; Update beneficiary
(define-public (update-beneficiary (new-beneficiary (optional principal)))
    (let (
        (account (unwrap! (map-get? pension-accounts tx-sender) err-not-found))
    )
        (map-set pension-accounts tx-sender
            (merge account { beneficiary: new-beneficiary })
        )
        (ok true)
    )
)

;; Get pension account details
(define-read-only (get-pension-account (account principal))
    (map-get? pension-accounts account)
)

;; Get weekly contribution
(define-read-only (get-weekly-contribution (account principal) (week-number uint))
    (map-get? weekly-contributions { account: account, week-number: week-number })
)

;; Get account balance
(define-read-only (get-account-balance (account principal))
    (match (map-get? pension-accounts account)
        pension-account (some (get balance pension-account))
        none
    )
)

;; Calculate projected retirement balance
(define-read-only (calculate-retirement-projection (account principal) (weeks-remaining uint))
    (let (
        (pension-account (unwrap! (map-get? pension-accounts account) (err u404)))
        (current-balance (get balance pension-account))
        (weekly-target (get weekly-target pension-account))
    )
        (let (
            (total-future-deposits (* weekly-target weeks-remaining))
            (total-interest (* current-balance (/ (* (var-get base-interest-rate) weeks-remaining) u5200)))
        )
            (ok (+ current-balance total-future-deposits total-interest))
        )
    )
)

;; Admin functions
(define-public (set-interest-rate (new-rate uint))
    (begin
        (asserts! (is-contract-owner) err-owner-only)
        (var-set base-interest-rate new-rate)
        (ok true)
    )
)

(define-public (pause-system (paused bool))
    (begin
        (asserts! (is-contract-owner) err-owner-only)
        (var-set system-paused paused)
        (ok true)
    )
)

(define-public (set-contract-owner (new-owner principal))
    (begin
        (asserts! (is-contract-owner) err-owner-only)
        (var-set contract-owner new-owner)
        (ok true)
    )
)

;; System statistics
(define-read-only (get-system-stats)
    {
        total-pension-fund: (var-get total-pension-fund),
        base-interest-rate: (var-get base-interest-rate),
        total-accounts: (default-to u0 (map-get? system-stats "total-accounts")),
        total-deposits: (default-to u0 (map-get? system-stats "total-deposits")),
        total-withdrawals: (default-to u0 (map-get? system-stats "total-withdrawals")),
        system-paused: (var-get system-paused)
    }
)

;; Get emergency request
(define-read-only (get-emergency-request (account principal))
    (map-get? emergency-requests account)
)
