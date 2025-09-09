;; Pensionix Administration Contract
;; System management and employer programs for micro-pension system

;; Error constants
(define-constant err-owner-only (err u200))
(define-constant err-not-found (err u201))
(define-constant err-already-exists (err u202))
(define-constant err-invalid-input (err u203))
(define-constant err-unauthorized (err u204))
(define-constant err-program-inactive (err u205))
(define-constant err-insufficient-funds (err u206))
(define-constant err-invalid-percentage (err u207))

;; System constants
(define-constant max-matching-percentage u100) ;; 100% maximum employer matching
(define-constant min-employer-deposit u1000000) ;; 1 STX minimum employer deposit
(define-constant admin-fee-percentage u1) ;; 1% admin fee

;; Data variables
(define-data-var contract-owner principal tx-sender)
(define-data-var total-admin-fees uint u0)
(define-data-var next-employer-id uint u1)
(define-data-var system-maintenance-mode bool false)

;; Employer program structure
(define-map employer-programs uint {
    employer-address: principal,
    company-name: (string-ascii 100),
    industry: (string-ascii 50),
    matching-percentage: uint,
    max-match-per-employee: uint,
    total-fund: uint,
    active-employees: uint,
    program-status: (string-ascii 20),
    registration-block: uint,
    last-contribution-block: uint
})

;; Employee enrollment in employer programs
(define-map employee-enrollments { employee: principal, employer-id: uint } {
    enrollment-date: uint,
    total-employer-contributions: uint,
    last-match-date: uint,
    match-percentage: uint,
    status: (string-ascii 20)
})

;; Authorized system administrators
(define-map system-admins principal {
    admin-level: uint,
    permissions: (list 10 (string-ascii 30)),
    added-by: principal,
    added-date: uint,
    active: bool
})

;; System parameters that can be configured
(define-map system-parameters (string-ascii 30) uint)

;; Penalty and fee structure
(define-map fee-structure (string-ascii 30) {
    fee-type: (string-ascii 30),
    amount: uint,
    percentage: uint,
    active: bool
})

;; Employer fund tracking
(define-map employer-fund-history { employer-id: uint, transaction-id: uint } {
    transaction-type: (string-ascii 20),
    amount: uint,
    employee: (optional principal),
    transaction-date: uint,
    description: (string-ascii 200)
})

;; Authorization checks
(define-read-only (is-contract-owner)
    (is-eq tx-sender (var-get contract-owner))
)

(define-read-only (is-system-admin (admin principal))
    (default-to false (get active (map-get? system-admins admin)))
)

(define-read-only (has-admin-permission (admin principal) (permission (string-ascii 30)))
    (match (map-get? system-admins admin)
        admin-data
            (and (get active admin-data)
                 (is-some (index-of (get permissions admin-data) permission)))
        false
    )
)

;; Register employer program
(define-public (register-employer-program (company-name (string-ascii 100))
                                         (industry (string-ascii 50))
                                         (matching-percentage uint)
                                         (max-match-per-employee uint)
                                         (initial-fund uint))
    (let (
        (employer-id (var-get next-employer-id))
    )
        (asserts! (<= matching-percentage max-matching-percentage) err-invalid-percentage)
        (asserts! (>= initial-fund min-employer-deposit) err-invalid-input)
        (asserts! (> max-match-per-employee u0) err-invalid-input)
        
        ;; Transfer initial fund to contract
        (try! (stx-transfer? initial-fund tx-sender (as-contract tx-sender)))
        
        ;; Register employer program
        (map-set employer-programs employer-id {
            employer-address: tx-sender,
            company-name: company-name,
            industry: industry,
            matching-percentage: matching-percentage,
            max-match-per-employee: max-match-per-employee,
            total-fund: initial-fund,
            active-employees: u0,
            program-status: "active",
            registration-block: stacks-block-height,
            last-contribution-block: stacks-block-height
        })
        
        ;; Record fund deposit
        (record-employer-transaction employer-id u0 "deposit" initial-fund none "Initial program funding")
        
        (var-set next-employer-id (+ employer-id u1))
        (ok employer-id)
    )
)

;; Add funds to employer program
(define-public (add-employer-funds (employer-id uint) (amount uint))
    (let (
        (program (unwrap! (map-get? employer-programs employer-id) err-not-found))
    )
        (asserts! (is-eq tx-sender (get employer-address program)) err-unauthorized)
        (asserts! (is-eq (get program-status program) "active") err-program-inactive)
        (asserts! (> amount u0) err-invalid-input)
        
        ;; Transfer funds to contract
        (try! (stx-transfer? amount tx-sender (as-contract tx-sender)))
        
        ;; Update program fund
        (map-set employer-programs employer-id
            (merge program {
                total-fund: (+ (get total-fund program) amount),
                last-contribution-block: stacks-block-height
            })
        )
        
        ;; Record transaction
        (record-employer-transaction employer-id u1 "deposit" amount none "Additional program funding")
        
        (ok (+ (get total-fund program) amount))
    )
)

;; Enroll employee in employer program
(define-public (enroll-employee (employee principal) (employer-id uint) (match-percentage uint))
    (let (
        (program (unwrap! (map-get? employer-programs employer-id) err-not-found))
    )
        (asserts! (is-eq tx-sender (get employer-address program)) err-unauthorized)
        (asserts! (is-eq (get program-status program) "active") err-program-inactive)
        (asserts! (<= match-percentage (get matching-percentage program)) err-invalid-percentage)
        (asserts! (is-none (map-get? employee-enrollments { employee: employee, employer-id: employer-id })) err-already-exists)
        
        ;; Enroll employee
        (map-set employee-enrollments { employee: employee, employer-id: employer-id } {
            enrollment-date: stacks-block-height,
            total-employer-contributions: u0,
            last-match-date: u0,
            match-percentage: match-percentage,
            status: "active"
        })
        
        ;; Update active employee count
        (map-set employer-programs employer-id
            (merge program {
                active-employees: (+ (get active-employees program) u1)
            })
        )
        
        (ok true)
    )
)

;; Process employer matching contribution
(define-public (process-employer-match (employee principal) (employee-contribution uint) (employer-id uint))
    (let (
        (program (unwrap! (map-get? employer-programs employer-id) err-not-found))
        (enrollment (unwrap! (map-get? employee-enrollments { employee: employee, employer-id: employer-id }) err-not-found))
        (match-amount (/ (* employee-contribution (get match-percentage enrollment)) u100))
        (max-match (get max-match-per-employee program))
        (actual-match (if (<= match-amount max-match) match-amount max-match))
    )
        (asserts! (or (is-contract-owner) (has-admin-permission tx-sender "process-matches")) err-unauthorized)
        (asserts! (is-eq (get program-status program) "active") err-program-inactive)
        (asserts! (is-eq (get status enrollment) "active") err-unauthorized)
        (asserts! (<= actual-match (get total-fund program)) err-insufficient-funds)
        
        ;; Transfer matching funds to employee (in practice, this would go to their pension account)
        (try! (as-contract (stx-transfer? actual-match tx-sender employee)))
        
        ;; Update program fund
        (map-set employer-programs employer-id
            (merge program {
                total-fund: (- (get total-fund program) actual-match)
            })
        )
        
        ;; Update employee enrollment
        (map-set employee-enrollments { employee: employee, employer-id: employer-id }
            (merge enrollment {
                total-employer-contributions: (+ (get total-employer-contributions enrollment) actual-match),
                last-match-date: stacks-block-height
            })
        )
        
        ;; Record transaction
        (record-employer-transaction employer-id u2 "match" actual-match (some employee) "Employer matching contribution")
        
        (ok actual-match)
    )
)

;; Record employer transaction
(define-private (record-employer-transaction (employer-id uint) (tx-id uint) (tx-type (string-ascii 20)) 
                                           (amount uint) (employee (optional principal)) (description (string-ascii 200)))
    (map-set employer-fund-history { employer-id: employer-id, transaction-id: tx-id } {
        transaction-type: tx-type,
        amount: amount,
        employee: employee,
        transaction-date: stacks-block-height,
        description: description
    })
)

;; Admin function to add system administrator
(define-public (add-system-admin (admin principal) (admin-level uint) (permissions (list 10 (string-ascii 30))))
    (begin
        (asserts! (is-contract-owner) err-owner-only)
        (asserts! (is-none (map-get? system-admins admin)) err-already-exists)
        
        (map-set system-admins admin {
            admin-level: admin-level,
            permissions: permissions,
            added-by: tx-sender,
            added-date: stacks-block-height,
            active: true
        })
        
        (ok true)
    )
)

;; Set system parameter
(define-public (set-system-parameter (param-name (string-ascii 30)) (value uint))
    (begin
        (asserts! (or (is-contract-owner) (has-admin-permission tx-sender "manage-params")) err-unauthorized)
        (map-set system-parameters param-name value)
        (ok true)
    )
)

;; Configure fee structure
(define-public (set-fee-structure (fee-name (string-ascii 30)) 
                                 (fee-type (string-ascii 30))
                                 (amount uint) 
                                 (percentage uint))
    (begin
        (asserts! (or (is-contract-owner) (has-admin-permission tx-sender "manage-fees")) err-unauthorized)
        (asserts! (<= percentage u100) err-invalid-percentage)
        
        (map-set fee-structure fee-name {
            fee-type: fee-type,
            amount: amount,
            percentage: percentage,
            active: true
        })
        
        (ok true)
    )
)

;; Pause/resume employer program
(define-public (toggle-employer-program (employer-id uint) (active bool))
    (let (
        (program (unwrap! (map-get? employer-programs employer-id) err-not-found))
    )
        (asserts! (or (is-contract-owner) 
                     (is-eq tx-sender (get employer-address program))
                     (has-admin-permission tx-sender "manage-programs")) err-unauthorized)
        
        (map-set employer-programs employer-id
            (merge program {
                program-status: (if active "active" "paused")
            })
        )
        
        (ok true)
    )
)

;; Emergency system controls
(define-public (emergency-pause-system)
    (begin
        (asserts! (or (is-contract-owner) (has-admin-permission tx-sender "emergency-controls")) err-unauthorized)
        (var-set system-maintenance-mode true)
        (ok true)
    )
)

(define-public (resume-system)
    (begin
        (asserts! (is-contract-owner) err-owner-only)
        (var-set system-maintenance-mode false)
        (ok true)
    )
)

;; Read-only functions
(define-read-only (get-employer-program (employer-id uint))
    (map-get? employer-programs employer-id)
)

(define-read-only (get-employee-enrollment (employee principal) (employer-id uint))
    (map-get? employee-enrollments { employee: employee, employer-id: employer-id })
)

(define-read-only (get-system-parameter (param-name (string-ascii 30)))
    (map-get? system-parameters param-name)
)

(define-read-only (get-fee-structure (fee-name (string-ascii 30)))
    (map-get? fee-structure fee-name)
)

(define-read-only (get-employer-transaction (employer-id uint) (transaction-id uint))
    (map-get? employer-fund-history { employer-id: employer-id, transaction-id: transaction-id })
)

;; Calculate employer match for contribution
(define-read-only (calculate-employer-match (employee principal) (employer-id uint) (contribution-amount uint))
    (match (map-get? employee-enrollments { employee: employee, employer-id: employer-id })
        enrollment
            (match (map-get? employer-programs employer-id)
                program
                    (let (
                        (match-percentage (get match-percentage enrollment))
                        (max-match (get max-match-per-employee program))
                        (calculated-match (/ (* contribution-amount match-percentage) u100))
                    )
                        (ok (if (<= calculated-match max-match) calculated-match max-match))
                    )
                (err u404)
            )
        (err u404)
    )
)

;; System statistics for admins
(define-read-only (get-admin-stats)
    {
        total-employers: (- (var-get next-employer-id) u1),
        total-admin-fees: (var-get total-admin-fees),
        system-maintenance: (var-get system-maintenance-mode),
        contract-owner: (var-get contract-owner)
    }
)

;; Get employer program summary
(define-read-only (get-employer-summary (employer-id uint))
    (match (map-get? employer-programs employer-id)
        program
            (some {
                company-name: (get company-name program),
                total-fund: (get total-fund program),
                active-employees: (get active-employees program),
                program-status: (get program-status program),
                matching-percentage: (get matching-percentage program)
            })
        none
    )
)

;; Transfer contract ownership
(define-public (transfer-ownership (new-owner principal))
    (begin
        (asserts! (is-contract-owner) err-owner-only)
        (var-set contract-owner new-owner)
        (ok true)
    )
)
