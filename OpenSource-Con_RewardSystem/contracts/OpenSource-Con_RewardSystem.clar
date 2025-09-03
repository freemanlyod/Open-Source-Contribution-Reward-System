;; Open Source Contribution Reward System
;; A smart contract to manage and reward open source contributions

;; Constants
(define-constant CONTRACT_OWNER tx-sender)
(define-constant ERR_NOT_AUTHORIZED (err u100))
(define-constant ERR_INVALID_AMOUNT (err u101))
(define-constant ERR_INSUFFICIENT_FUNDS (err u102))
(define-constant ERR_PROJECT_NOT_FOUND (err u103))
(define-constant ERR_CONTRIBUTION_NOT_FOUND (err u104))
(define-constant ERR_ALREADY_REWARDED (err u105))
(define-constant ERR_INVALID_RATING (err u106))

;; Data Variables
(define-data-var next-project-id uint u1)
(define-data-var next-contribution-id uint u1)
(define-data-var contract-balance uint u0)
(define-data-var sequence-counter uint u0)

;; Data Maps
(define-map projects 
  { project-id: uint }
  {
    name: (string-ascii 64),
    description: (string-ascii 256),
    maintainer: principal,
    total-rewards-pool: uint,
    active: bool,
    created-sequence: uint
  }
)

(define-map contributions
  { contribution-id: uint }
  {
    project-id: uint,
    contributor: principal,
    description: (string-ascii 256),
    github-url: (string-ascii 128),
    reward-amount: uint,
    status: (string-ascii 20), ;; "pending", "approved", "rejected", "rewarded"
    rating: uint, ;; 1-5 stars
    submission-sequence: uint,
    review-sequence: (optional uint)
  }
)

(define-map user-stats
  { user: principal }
  {
    total-contributions: uint,
    total-rewards-earned: uint,
    average-rating: uint,
    last-activity-sequence: uint
  }
)

(define-map project-maintainers
  { project-id: uint, maintainer: principal }
  { authorized: bool }
)

;; Public Functions

;; Create a new project
(define-public (create-project (name (string-ascii 64)) (description (string-ascii 256)) (initial-pool uint))
  (let ((project-id (var-get next-project-id))
        (current-sequence (increment-sequence)))
    (asserts! (> initial-pool u0) ERR_INVALID_AMOUNT)
    (try! (stx-transfer? initial-pool tx-sender (as-contract tx-sender)))
    
    (map-set projects
      { project-id: project-id }
      {
        name: name,
        description: description,
        maintainer: tx-sender,
        total-rewards-pool: initial-pool,
        active: true,
        created-sequence: current-sequence
      }
    )
    
    (map-set project-maintainers
      { project-id: project-id, maintainer: tx-sender }
      { authorized: true }
    )
    
    (var-set next-project-id (+ project-id u1))
    (var-set contract-balance (+ (var-get contract-balance) initial-pool))
    (ok project-id)
  )
)

;; Add funds to project reward pool
(define-public (fund-project (project-id uint) (amount uint))
  (let ((project (unwrap! (map-get? projects { project-id: project-id }) ERR_PROJECT_NOT_FOUND)))
    (asserts! (> amount u0) ERR_INVALID_AMOUNT)
    (asserts! (get active project) ERR_PROJECT_NOT_FOUND)
    
    (try! (stx-transfer? amount tx-sender (as-contract tx-sender)))
    
    (map-set projects
      { project-id: project-id }
      (merge project { total-rewards-pool: (+ (get total-rewards-pool project) amount) })
    )
    
    (var-set contract-balance (+ (var-get contract-balance) amount))
    (ok true)
  )
)

;; Submit a contribution
(define-public (submit-contribution 
  (project-id uint) 
  (description (string-ascii 256)) 
  (github-url (string-ascii 128))
)
  (let ((contribution-id (var-get next-contribution-id))
        (project (unwrap! (map-get? projects { project-id: project-id }) ERR_PROJECT_NOT_FOUND))
        (submission-seq (increment-sequence)))
    
    (asserts! (get active project) ERR_PROJECT_NOT_FOUND)
    
    (map-set contributions
      { contribution-id: contribution-id }
      {
        project-id: project-id,
        contributor: tx-sender,
        description: description,
        github-url: github-url,
        reward-amount: u0,
        status: "pending",
        rating: u0,
        submission-sequence: submission-seq,
        review-sequence: none
      }
    )
    
    ;; Update user activity
    (update-user-activity tx-sender submission-seq)
    
    (var-set next-contribution-id (+ contribution-id u1))
    (ok contribution-id)
  )
)

;; Approve contribution and set reward (only project maintainer)
(define-public (approve-contribution (contribution-id uint) (reward-amount uint) (rating uint))
  (let ((contribution (unwrap! (map-get? contributions { contribution-id: contribution-id }) ERR_CONTRIBUTION_NOT_FOUND))
        (project (unwrap! (map-get? projects { project-id: (get project-id contribution) }) ERR_PROJECT_NOT_FOUND))
        (review-seq (increment-sequence)))
    
    (asserts! (is-project-maintainer (get project-id contribution) tx-sender) ERR_NOT_AUTHORIZED)
    (asserts! (is-eq (get status contribution) "pending") ERR_ALREADY_REWARDED)
    (asserts! (and (>= rating u1) (<= rating u5)) ERR_INVALID_RATING)
    (asserts! (<= reward-amount (get total-rewards-pool project)) ERR_INSUFFICIENT_FUNDS)
    
    ;; Update contribution
    (map-set contributions
      { contribution-id: contribution-id }
      (merge contribution {
        reward-amount: reward-amount,
        status: "approved",
        rating: rating,
        review-sequence: (some review-seq)
      })
    )
    
    ;; Update project pool
    (map-set projects
      { project-id: (get project-id contribution) }
      (merge project { total-rewards-pool: (- (get total-rewards-pool project) reward-amount) })
    )
    
    ;; Transfer reward to contributor
    (try! (as-contract (stx-transfer? reward-amount tx-sender (get contributor contribution))))
    
    ;; Update user stats
    (update-user-stats (get contributor contribution) reward-amount rating review-seq)
    
    (var-set contract-balance (- (var-get contract-balance) reward-amount))
    (ok true)
  )
)

;; Reject contribution (only project maintainer)
(define-public (reject-contribution (contribution-id uint))
  (let ((contribution (unwrap! (map-get? contributions { contribution-id: contribution-id }) ERR_CONTRIBUTION_NOT_FOUND))
        (review-seq (increment-sequence)))
    
    (asserts! (is-project-maintainer (get project-id contribution) tx-sender) ERR_NOT_AUTHORIZED)
    (asserts! (is-eq (get status contribution) "pending") ERR_ALREADY_REWARDED)
    
    (map-set contributions
      { contribution-id: contribution-id }
      (merge contribution {
        status: "rejected",
        review-sequence: (some review-seq)
      })
    )
    
    (ok true)
  )
)

;; Add maintainer to project (only current maintainer)
(define-public (add-project-maintainer (project-id uint) (new-maintainer principal))
  (let ((project (unwrap! (map-get? projects { project-id: project-id }) ERR_PROJECT_NOT_FOUND)))
    
    (asserts! (is-eq tx-sender (get maintainer project)) ERR_NOT_AUTHORIZED)
    
    (map-set project-maintainers
      { project-id: project-id, maintainer: new-maintainer }
      { authorized: true }
    )
    
    (ok true)
  )
)

;; Toggle project active status (only maintainer)
(define-public (toggle-project-status (project-id uint))
  (let ((project (unwrap! (map-get? projects { project-id: project-id }) ERR_PROJECT_NOT_FOUND)))
    
    (asserts! (is-project-maintainer project-id tx-sender) ERR_NOT_AUTHORIZED)
    
    (map-set projects
      { project-id: project-id }
      (merge project { active: (not (get active project)) })
    )
    
    (ok true)
  )
)

;; Private Functions

;; Increment and return sequence counter
(define-private (increment-sequence)
  (let ((current-seq (var-get sequence-counter)))
    (var-set sequence-counter (+ current-seq u1))
    (+ current-seq u1)
  )
)

;; Check if user is project maintainer
(define-private (is-project-maintainer (project-id uint) (user principal))
  (default-to false 
    (get authorized 
      (map-get? project-maintainers { project-id: project-id, maintainer: user })
    )
  )
)

;; Update user activity sequence
(define-private (update-user-activity (user principal) (sequence uint))
  (let ((current-stats (default-to 
          { total-contributions: u0, total-rewards-earned: u0, average-rating: u0, last-activity-sequence: u0 }
          (map-get? user-stats { user: user }))))
    
    (map-set user-stats
      { user: user }
      (merge current-stats { last-activity-sequence: sequence })
    )
  )
)

;; Update user statistics
(define-private (update-user-stats (user principal) (reward uint) (rating uint) (sequence uint))
  (let ((current-stats (default-to 
          { total-contributions: u0, total-rewards-earned: u0, average-rating: u0, last-activity-sequence: u0 }
          (map-get? user-stats { user: user }))))
    
    (let ((new-total-contributions (+ (get total-contributions current-stats) u1))
          (new-total-rewards (+ (get total-rewards-earned current-stats) reward))
          (current-avg (get average-rating current-stats))
          (new-avg (if (is-eq current-avg u0) 
                     rating 
                     (/ (+ (* current-avg (get total-contributions current-stats)) rating) new-total-contributions))))
      
      (map-set user-stats
        { user: user }
        {
          total-contributions: new-total-contributions,
          total-rewards-earned: new-total-rewards,
          average-rating: new-avg,
          last-activity-sequence: sequence
        }
      )
    )
  )
)

;; Read-only Functions

;; Get project details
(define-read-only (get-project (project-id uint))
  (map-get? projects { project-id: project-id })
)

;; Get contribution details
(define-read-only (get-contribution (contribution-id uint))
  (map-get? contributions { contribution-id: contribution-id })
)

;; Get user statistics
(define-read-only (get-user-stats (user principal))
  (map-get? user-stats { user: user })
)

;; Get contract balance
(define-read-only (get-contract-balance)
  (var-get contract-balance)
)

;; Get next project ID
(define-read-only (get-next-project-id)
  (var-get next-project-id)
)

;; Get next contribution ID
(define-read-only (get-next-contribution-id)
  (var-get next-contribution-id)
)

;; Get current sequence counter
(define-read-only (get-sequence-counter)
  (var-get sequence-counter)
)

;; Check if user is maintainer for a project
(define-read-only (is-maintainer (project-id uint) (user principal))
  (is-project-maintainer project-id user)
)