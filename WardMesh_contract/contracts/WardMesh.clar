;; WardMesh - Community Moderator Effectiveness Tracker
;; Quantifies moderator effectiveness through response cadence,
;; enforcement consistency, and appeal outcomes.

;; ============================================================
;; CONSTANTS
;; ============================================================

(define-constant CONTRACT-OWNER tx-sender)

(define-constant ERR-NOT-OWNER (err u100))
(define-constant ERR-NOT-MODERATOR (err u101))
(define-constant ERR-NOT-AUTHORIZED (err u102))
(define-constant ERR-MODERATOR-EXISTS (err u103))
(define-constant ERR-MODERATOR-NOT-FOUND (err u104))
(define-constant ERR-INCIDENT-NOT-FOUND (err u105))
(define-constant ERR-APPEAL-NOT-FOUND (err u106))
(define-constant ERR-APPEAL-ALREADY-EXISTS (err u107))
(define-constant ERR-INVALID-STATUS (err u108))
(define-constant ERR-INVALID-SCORE (err u109))
(define-constant ERR-INCIDENT-CLOSED (err u110))
(define-constant ERR-ALREADY-RESPONDED (err u111))
(define-constant ERR-APPEAL-CLOSED (err u112))
(define-constant ERR-SELF-APPEAL (err u113))
(define-constant ERR-INVALID-PARAM (err u114))
(define-constant ERR-COMMUNITY-NOT-FOUND (err u115))
(define-constant ERR-COMMUNITY-EXISTS (err u116))
(define-constant ERR-NOT-COMMUNITY-ADMIN (err u117))
(define-constant ERR-MOD-NOT-IN-COMMUNITY (err u118))

;; Incident status codes
(define-constant STATUS-OPEN u1)
(define-constant STATUS-RESPONDED u2)
(define-constant STATUS-RESOLVED u3)
(define-constant STATUS-CLOSED u4)

;; Appeal status codes
(define-constant APPEAL-PENDING u1)
(define-constant APPEAL-UPHELD u2)    ;; enforcement action overturned
(define-constant APPEAL-DENIED u3)    ;; enforcement action confirmed
(define-constant APPEAL-PARTIAL u4)   ;; partially overturned

;; Severity levels
(define-constant SEVERITY-LOW u1)
(define-constant SEVERITY-MEDIUM u2)
(define-constant SEVERITY-HIGH u3)
(define-constant SEVERITY-CRITICAL u4)

;; Score weights (out of 100 each dimension)
;; Composite = (cadence * 35 + consistency * 35 + appeal * 30) / 100
(define-constant WEIGHT-CADENCE u35)
(define-constant WEIGHT-CONSISTENCY u35)
(define-constant WEIGHT-APPEAL u30)

;; Response time thresholds in blocks (~10 min per block)
;; 12 blocks ~ 2 hours, 72 blocks ~ 12 hours, 144 blocks ~ 1 day
(define-constant RESPONSE-EXCELLENT u12)
(define-constant RESPONSE-GOOD u72)
(define-constant RESPONSE-FAIR u144)

;; ============================================================
;; DATA VARS
;; ============================================================

(define-data-var next-community-id uint u1)
(define-data-var next-moderator-id uint u1)
(define-data-var next-incident-id uint u1)
(define-data-var next-appeal-id uint u1)

;; ============================================================
;; DATA MAPS
;; ============================================================

;; Communities
(define-map communities
  { community-id: uint }
  {
    name: (string-ascii 64),
    admin: principal,
    created-at: uint,
    active: bool,
    total-incidents: uint,
    total-moderators: uint
  }
)

;; Index: admin principal -> community-id
(define-map community-by-admin
  { admin: principal }
  { community-id: uint }
)

;; Moderator registry
(define-map moderators
  { moderator-id: uint }
  {
    principal: principal,
    community-id: uint,
    alias: (string-ascii 32),
    registered-at: uint,
    active: bool,
    ;; Incident counters
    total-incidents-assigned: uint,
    total-incidents-responded: uint,
    total-incidents-resolved: uint,
    ;; Response cadence tracking
    sum-response-blocks: uint,
    cadence-data-points: uint,
    ;; Enforcement consistency
    total-actions-taken: uint,
    total-actions-reviewed: uint,
    ;; Appeal outcomes
    total-appeals: uint,
    appeals-upheld: uint,
    appeals-denied: uint,
    appeals-partial: uint,
    ;; Computed scores (0-100)
    cadence-score: uint,
    consistency-score: uint,
    appeal-score: uint,
    composite-score: uint,
    last-score-update: uint
  }
)

;; Index: principal + community-id -> moderator-id
(define-map moderator-by-principal
  { principal: principal, community-id: uint }
  { moderator-id: uint }
)

;; Incidents (moderation events)
(define-map incidents
  { incident-id: uint }
  {
    community-id: uint,
    reporter: principal,
    reported-at: uint,
    severity: uint,
    description: (string-ascii 256),
    status: uint,
    assigned-moderator-id: uint,
    assigned-at: uint,
    responded-at: uint,
    resolved-at: uint,
    action-taken: (string-ascii 64),
    resolution-notes: (string-ascii 256)
  }
)

;; Appeals against moderator decisions
(define-map appeals
  { appeal-id: uint }
  {
    incident-id: uint,
    community-id: uint,
    appellant: principal,
    target-moderator-id: uint,
    filed-at: uint,
    reason: (string-ascii 256),
    status: uint,
    reviewer-id: uint,
    reviewed-at: uint,
    outcome-notes: (string-ascii 256)
  }
)

;; One appeal per incident
(define-map incident-appeal
  { incident-id: uint }
  { appeal-id: uint }
)

;; Community moderator roster
(define-map community-moderators
  { community-id: uint, moderator-id: uint }
  { joined-at: uint, active: bool }
)

;; Peer review scores submitted by admins
(define-map peer-reviews
  { incident-id: uint, reviewer: principal }
  {
    consistency-rating: uint,
    notes: (string-ascii 128),
    submitted-at: uint
  }
)

;; ============================================================
;; PRIVATE HELPERS
;; ============================================================

(define-private (is-community-admin (community-id uint))
  (match (map-get? communities { community-id: community-id })
    community (is-eq tx-sender (get admin community))
    false
  )
)

(define-private (get-moderator-id-for-principal (who principal) (community-id uint))
  (map-get? moderator-by-principal { principal: who, community-id: community-id })
)

(define-private (min-uint (a uint) (b uint))
  (if (<= a b) a b)
)

;; Compute cadence score from average response time in blocks.
;; 100 if avg <= RESPONSE-EXCELLENT, scales down linearly to ~0.
(define-private (compute-cadence-score (avg-blocks uint))
  (if (<= avg-blocks RESPONSE-EXCELLENT)
    u100
    (if (<= avg-blocks RESPONSE-GOOD)
      (let (
        (delta (- avg-blocks RESPONSE-EXCELLENT))
        (range (- RESPONSE-GOOD RESPONSE-EXCELLENT))
      )
        (- u99 (/ (* delta u39) range))
      )
      (if (<= avg-blocks RESPONSE-FAIR)
        (let (
          (delta (- avg-blocks RESPONSE-GOOD))
          (range (- RESPONSE-FAIR RESPONSE-GOOD))
        )
          (- u59 (/ (* delta u39) range))
        )
        (let ((delta (- avg-blocks RESPONSE-FAIR)))
          (if (>= delta u144)
            u0
            (- u19 (/ (* delta u19) u144))
          )
        )
      )
    )
  )
)

;; Compute appeal score: high = more denials, fewer upheld.
;; No appeals => 100 (benefit of the doubt).
(define-private (compute-appeal-score
    (total uint)
    (upheld uint)
    (denied uint)
    (partial uint))
  (if (is-eq total u0)
    u100
    (let (
      (good-points (+ (* denied u2) partial))
      (total-points (* total u2))
    )
      (min-uint u100 (/ (* good-points u100) total-points))
    )
  )
)

;; Compute consistency score: blends appeal score with appeal-rate penalty.
(define-private (compute-consistency-score
    (appeal-score uint)
    (total-actions uint)
    (reviewed-actions uint))
  (if (is-eq total-actions u0)
    u100
    (let (
      (appeal-rate-pct (/ (* reviewed-actions u100) total-actions))
      (penalty (/ appeal-rate-pct u2))
      (base (if (>= appeal-score penalty) (- appeal-score penalty) u0))
    )
      (/ (+ base appeal-score) u2)
    )
  )
)

;; Recompute and persist all scores for a moderator.
(define-private (refresh-moderator-scores (moderator-id uint))
  (match (map-get? moderators { moderator-id: moderator-id })
    mod-data
      (let (
        (data-points (get cadence-data-points mod-data))
        (avg-blocks
          (if (is-eq data-points u0)
            u0
            (/ (get sum-response-blocks mod-data) data-points)))
        (cad-score (compute-cadence-score avg-blocks))
        (app-score
          (compute-appeal-score
            (get total-appeals mod-data)
            (get appeals-upheld mod-data)
            (get appeals-denied mod-data)
            (get appeals-partial mod-data)))
        (con-score
          (compute-consistency-score
            app-score
            (get total-actions-taken mod-data)
            (get total-actions-reviewed mod-data)))
        (composite
          (/ (+ (* cad-score WEIGHT-CADENCE)
                (* con-score WEIGHT-CONSISTENCY)
                (* app-score WEIGHT-APPEAL))
             u100))
      )
        (map-set moderators { moderator-id: moderator-id }
          (merge mod-data {
            cadence-score: cad-score,
            consistency-score: con-score,
            appeal-score: app-score,
            composite-score: composite,
            last-score-update: stacks-block-height
          })
        )
        true
      )
    false
  )
)

;; ============================================================
;; COMMUNITY MANAGEMENT
;; ============================================================

;; Register a new community. Caller becomes admin.
(define-public (register-community (name (string-ascii 64)))
  (let ((community-id (var-get next-community-id)))
    (asserts! (> (len name) u0) ERR-INVALID-PARAM)
    (asserts!
      (is-none (map-get? community-by-admin { admin: tx-sender }))
      ERR-COMMUNITY-EXISTS)
    (map-set communities { community-id: community-id }
      {
        name: name,
        admin: tx-sender,
        created-at: stacks-block-height,
        active: true,
        total-incidents: u0,
        total-moderators: u0
      }
    )
    (map-set community-by-admin { admin: tx-sender } { community-id: community-id })
    (var-set next-community-id (+ community-id u1))
    (ok community-id)
  )
)

;; Transfer community admin role to a new principal.
(define-public (transfer-community-admin (community-id uint) (new-admin principal))
  (let (
    (community
      (unwrap! (map-get? communities { community-id: community-id })
               ERR-COMMUNITY-NOT-FOUND))
  )
    (asserts! (is-eq tx-sender (get admin community)) ERR-NOT-COMMUNITY-ADMIN)
    (asserts! (not (is-eq new-admin tx-sender)) ERR-INVALID-PARAM)
    (map-delete community-by-admin { admin: tx-sender })
    (map-set community-by-admin { admin: new-admin } { community-id: community-id })
    (map-set communities { community-id: community-id }
      (merge community { admin: new-admin }))
    (ok true)
  )
)

;; ============================================================
;; MODERATOR REGISTRATION
;; ============================================================

;; Self-register as a moderator candidate for a community.
;; Admin must call activate-moderator before they can act.
(define-public (register-moderator
    (community-id uint)
    (alias (string-ascii 32)))
  (let (
    (moderator-id (var-get next-moderator-id))
    (community
      (unwrap! (map-get? communities { community-id: community-id })
               ERR-COMMUNITY-NOT-FOUND))
  )
    (asserts! (get active community) ERR-COMMUNITY-NOT-FOUND)
    (asserts! (> (len alias) u0) ERR-INVALID-PARAM)
    (asserts!
      (is-none (map-get? moderator-by-principal
                  { principal: tx-sender, community-id: community-id }))
      ERR-MODERATOR-EXISTS)
    (map-set moderators { moderator-id: moderator-id }
      {
        principal: tx-sender,
        community-id: community-id,
        alias: alias,
        registered-at: stacks-block-height,
        active: false,
        total-incidents-assigned: u0,
        total-incidents-responded: u0,
        total-incidents-resolved: u0,
        sum-response-blocks: u0,
        cadence-data-points: u0,
        total-actions-taken: u0,
        total-actions-reviewed: u0,
        total-appeals: u0,
        appeals-upheld: u0,
        appeals-denied: u0,
        appeals-partial: u0,
        cadence-score: u100,
        consistency-score: u100,
        appeal-score: u100,
        composite-score: u100,
        last-score-update: stacks-block-height
      }
    )
    (map-set moderator-by-principal
      { principal: tx-sender, community-id: community-id }
      { moderator-id: moderator-id })
    (map-set community-moderators
      { community-id: community-id, moderator-id: moderator-id }
      { joined-at: stacks-block-height, active: false })
    (var-set next-moderator-id (+ moderator-id u1))
    (ok moderator-id)
  )
)

;; Admin activates a registered moderator.
(define-public (activate-moderator (community-id uint) (moderator-id uint))
  (let (
    (community
      (unwrap! (map-get? communities { community-id: community-id })
               ERR-COMMUNITY-NOT-FOUND))
    (mod-data
      (unwrap! (map-get? moderators { moderator-id: moderator-id })
               ERR-MODERATOR-NOT-FOUND))
    (roster-entry
      (unwrap!
        (map-get? community-moderators
                  { community-id: community-id, moderator-id: moderator-id })
        ERR-MOD-NOT-IN-COMMUNITY))
  )
    (asserts! (is-eq tx-sender (get admin community)) ERR-NOT-COMMUNITY-ADMIN)
    (asserts! (is-eq (get community-id mod-data) community-id) ERR-MOD-NOT-IN-COMMUNITY)
    (map-set moderators { moderator-id: moderator-id }
      (merge mod-data { active: true }))
    (map-set community-moderators
      { community-id: community-id, moderator-id: moderator-id }
      (merge roster-entry { active: true }))
    (map-set communities { community-id: community-id }
      (merge community
             { total-moderators: (+ (get total-moderators community) u1) }))
    (ok true)
  )
)

;; Admin deactivates a moderator.
(define-public (deactivate-moderator (community-id uint) (moderator-id uint))
  (let (
    (community
      (unwrap! (map-get? communities { community-id: community-id })
               ERR-COMMUNITY-NOT-FOUND))
    (mod-data
      (unwrap! (map-get? moderators { moderator-id: moderator-id })
               ERR-MODERATOR-NOT-FOUND))
  )
    (asserts! (is-eq tx-sender (get admin community)) ERR-NOT-COMMUNITY-ADMIN)
    (asserts! (is-eq (get community-id mod-data) community-id) ERR-MOD-NOT-IN-COMMUNITY)
    (map-set moderators { moderator-id: moderator-id }
      (merge mod-data { active: false }))
    (ok true)
  )
)

;; ============================================================
;; INCIDENT MANAGEMENT
;; ============================================================

;; Any principal reports an incident in a community.
(define-public (report-incident
    (community-id uint)
    (severity uint)
    (description (string-ascii 256)))
  (let (
    (incident-id (var-get next-incident-id))
    (community
      (unwrap! (map-get? communities { community-id: community-id })
               ERR-COMMUNITY-NOT-FOUND))
  )
    (asserts! (get active community) ERR-COMMUNITY-NOT-FOUND)
    (asserts!
      (and (>= severity SEVERITY-LOW) (<= severity SEVERITY-CRITICAL))
      ERR-INVALID-PARAM)
    (asserts! (> (len description) u0) ERR-INVALID-PARAM)
    (map-set incidents { incident-id: incident-id }
      {
        community-id: community-id,
        reporter: tx-sender,
        reported-at: stacks-block-height,
        severity: severity,
        description: description,
        status: STATUS-OPEN,
        assigned-moderator-id: u0,
        assigned-at: u0,
        responded-at: u0,
        resolved-at: u0,
        action-taken: "",
        resolution-notes: ""
      }
    )
    (map-set communities { community-id: community-id }
      (merge community
             { total-incidents: (+ (get total-incidents community) u1) }))
    (var-set next-incident-id (+ incident-id u1))
    (ok incident-id)
  )
)

;; Admin assigns an open incident to an active moderator.
(define-public (assign-incident (incident-id uint) (moderator-id uint))
  (let (
    (incident
      (unwrap! (map-get? incidents { incident-id: incident-id })
               ERR-INCIDENT-NOT-FOUND))
    (mod-data
      (unwrap! (map-get? moderators { moderator-id: moderator-id })
               ERR-MODERATOR-NOT-FOUND))
  )
    (asserts! (is-community-admin (get community-id incident)) ERR-NOT-COMMUNITY-ADMIN)
    (asserts!
      (is-eq (get community-id mod-data) (get community-id incident))
      ERR-MOD-NOT-IN-COMMUNITY)
    (asserts! (get active mod-data) ERR-NOT-MODERATOR)
    (asserts! (is-eq (get status incident) STATUS-OPEN) ERR-INCIDENT-CLOSED)
    (map-set incidents { incident-id: incident-id }
      (merge incident {
        assigned-moderator-id: moderator-id,
        assigned-at: stacks-block-height
      })
    )
    (map-set moderators { moderator-id: moderator-id }
      (merge mod-data {
        total-incidents-assigned: (+ (get total-incidents-assigned mod-data) u1)
      })
    )
    (ok true)
  )
)

;; Assigned moderator logs first response and records cadence.
(define-public (respond-to-incident
    (incident-id uint)
    (action-taken (string-ascii 64)))
  (let (
    (incident
      (unwrap! (map-get? incidents { incident-id: incident-id })
               ERR-INCIDENT-NOT-FOUND))
    (community-id (get community-id incident))
    (mod-lookup
      (unwrap!
        (get-moderator-id-for-principal tx-sender community-id)
        ERR-NOT-MODERATOR))
    (moderator-id (get moderator-id mod-lookup))
    (mod-data
      (unwrap! (map-get? moderators { moderator-id: moderator-id })
               ERR-MODERATOR-NOT-FOUND))
  )
    (asserts! (get active mod-data) ERR-NOT-MODERATOR)
    (asserts! (is-eq moderator-id (get assigned-moderator-id incident)) ERR-NOT-AUTHORIZED)
    (asserts! (is-eq (get status incident) STATUS-OPEN) ERR-INCIDENT-CLOSED)
    (asserts! (is-eq (get responded-at incident) u0) ERR-ALREADY-RESPONDED)
    (asserts! (> (len action-taken) u0) ERR-INVALID-PARAM)
    (let (
      (assigned-at (get assigned-at incident))
      (response-blocks
        (if (> assigned-at u0)
          (- stacks-block-height assigned-at)
          u0))
    )
      (map-set incidents { incident-id: incident-id }
        (merge incident {
          status: STATUS-RESPONDED,
          responded-at: stacks-block-height,
          action-taken: action-taken
        })
      )
      (map-set moderators { moderator-id: moderator-id }
        (merge mod-data {
          total-incidents-responded: (+ (get total-incidents-responded mod-data) u1),
          total-actions-taken: (+ (get total-actions-taken mod-data) u1),
          sum-response-blocks: (+ (get sum-response-blocks mod-data) response-blocks),
          cadence-data-points: (+ (get cadence-data-points mod-data) u1)
        })
      )
      (refresh-moderator-scores moderator-id)
      (ok true)
    )
  )
)

;; Assigned moderator marks the incident resolved with notes.
(define-public (resolve-incident
    (incident-id uint)
    (resolution-notes (string-ascii 256)))
  (let (
    (incident
      (unwrap! (map-get? incidents { incident-id: incident-id })
               ERR-INCIDENT-NOT-FOUND))
    (community-id (get community-id incident))
    (mod-lookup
      (unwrap!
        (get-moderator-id-for-principal tx-sender community-id)
        ERR-NOT-MODERATOR))
    (moderator-id (get moderator-id mod-lookup))
    (mod-data
      (unwrap! (map-get? moderators { moderator-id: moderator-id })
               ERR-MODERATOR-NOT-FOUND))
  )
    (asserts! (get active mod-data) ERR-NOT-MODERATOR)
    (asserts! (is-eq moderator-id (get assigned-moderator-id incident)) ERR-NOT-AUTHORIZED)
    (asserts!
      (or (is-eq (get status incident) STATUS-OPEN)
          (is-eq (get status incident) STATUS-RESPONDED))
      ERR-INCIDENT-CLOSED)
    (map-set incidents { incident-id: incident-id }
      (merge incident {
        status: STATUS-RESOLVED,
        resolved-at: stacks-block-height,
        resolution-notes: resolution-notes
      })
    )
    (map-set moderators { moderator-id: moderator-id }
      (merge mod-data {
        total-incidents-resolved: (+ (get total-incidents-resolved mod-data) u1)
      })
    )
    (ok true)
  )
)

;; Admin closes a resolved incident, making it immutable.
(define-public (close-incident (incident-id uint))
  (let (
    (incident
      (unwrap! (map-get? incidents { incident-id: incident-id })
               ERR-INCIDENT-NOT-FOUND))
  )
    (asserts! (is-community-admin (get community-id incident)) ERR-NOT-COMMUNITY-ADMIN)
    (asserts! (is-eq (get status incident) STATUS-RESOLVED) ERR-INVALID-STATUS)
    (map-set incidents { incident-id: incident-id }
      (merge incident { status: STATUS-CLOSED }))
    (ok true)
  )
)

;; ============================================================
;; APPEAL SYSTEM
;; ============================================================

;; File an appeal against a moderator's enforcement decision.
(define-public (file-appeal
    (incident-id uint)
    (reason (string-ascii 256)))
  (let (
    (incident
      (unwrap! (map-get? incidents { incident-id: incident-id })
               ERR-INCIDENT-NOT-FOUND))
    (appeal-id (var-get next-appeal-id))
    (target-mod-id (get assigned-moderator-id incident))
    (target-mod
      (unwrap! (map-get? moderators { moderator-id: target-mod-id })
               ERR-MODERATOR-NOT-FOUND))
  )
    (asserts! (not (is-eq tx-sender (get principal target-mod))) ERR-SELF-APPEAL)
    (asserts!
      (is-none (map-get? incident-appeal { incident-id: incident-id }))
      ERR-APPEAL-ALREADY-EXISTS)
    ;; Can only appeal after the moderator has taken an action
    (asserts!
      (or (is-eq (get status incident) STATUS-RESPONDED)
          (is-eq (get status incident) STATUS-RESOLVED)
          (is-eq (get status incident) STATUS-CLOSED))
      ERR-INVALID-STATUS)
    (asserts! (> (len reason) u0) ERR-INVALID-PARAM)
    (map-set appeals { appeal-id: appeal-id }
      {
        incident-id: incident-id,
        community-id: (get community-id incident),
        appellant: tx-sender,
        target-moderator-id: target-mod-id,
        filed-at: stacks-block-height,
        reason: reason,
        status: APPEAL-PENDING,
        reviewer-id: u0,
        reviewed-at: u0,
        outcome-notes: ""
      }
    )
    (map-set incident-appeal { incident-id: incident-id } { appeal-id: appeal-id })
    (map-set moderators { moderator-id: target-mod-id }
      (merge target-mod {
        total-appeals: (+ (get total-appeals target-mod) u1),
        total-actions-reviewed: (+ (get total-actions-reviewed target-mod) u1)
      })
    )
    (var-set next-appeal-id (+ appeal-id u1))
    (ok appeal-id)
  )
)

;; Admin adjudicates a pending appeal.
;; outcome must be APPEAL-UPHELD (u2), APPEAL-DENIED (u3), or APPEAL-PARTIAL (u4).
(define-public (adjudicate-appeal
    (appeal-id uint)
    (outcome uint)
    (outcome-notes (string-ascii 256)))
  (let (
    (appeal
      (unwrap! (map-get? appeals { appeal-id: appeal-id })
               ERR-APPEAL-NOT-FOUND))
    (community-id (get community-id appeal))
    (target-mod-id (get target-moderator-id appeal))
    (target-mod
      (unwrap! (map-get? moderators { moderator-id: target-mod-id })
               ERR-MODERATOR-NOT-FOUND))
    (admin-mod-lookup (get-moderator-id-for-principal tx-sender community-id))
  )
    (asserts! (is-community-admin community-id) ERR-NOT-COMMUNITY-ADMIN)
    (asserts! (is-eq (get status appeal) APPEAL-PENDING) ERR-APPEAL-CLOSED)
    (asserts!
      (or (is-eq outcome APPEAL-UPHELD)
          (is-eq outcome APPEAL-DENIED)
          (is-eq outcome APPEAL-PARTIAL))
      ERR-INVALID-STATUS)
    (let (
      (reviewer-id
        (match admin-mod-lookup
          lookup (get moderator-id lookup)
          u0))
      (new-upheld
        (if (is-eq outcome APPEAL-UPHELD)
          (+ (get appeals-upheld target-mod) u1)
          (get appeals-upheld target-mod)))
      (new-denied
        (if (is-eq outcome APPEAL-DENIED)
          (+ (get appeals-denied target-mod) u1)
          (get appeals-denied target-mod)))
      (new-partial
        (if (is-eq outcome APPEAL-PARTIAL)
          (+ (get appeals-partial target-mod) u1)
          (get appeals-partial target-mod)))
    )
      (map-set appeals { appeal-id: appeal-id }
        (merge appeal {
          status: outcome,
          reviewer-id: reviewer-id,
          reviewed-at: stacks-block-height,
          outcome-notes: outcome-notes
        })
      )
      (map-set moderators { moderator-id: target-mod-id }
        (merge target-mod {
          appeals-upheld: new-upheld,
          appeals-denied: new-denied,
          appeals-partial: new-partial
        })
      )
      (refresh-moderator-scores target-mod-id)
      (ok true)
    )
  )
)

;; ============================================================
;; PEER REVIEW
;; ============================================================

;; Admin submits a consistency peer review for a resolved incident.
;; consistency-rating: 1-10 (10 = perfectly consistent enforcement)
(define-public (submit-peer-review
    (incident-id uint)
    (consistency-rating uint)
    (notes (string-ascii 128)))
  (let (
    (incident
      (unwrap! (map-get? incidents { incident-id: incident-id })
               ERR-INCIDENT-NOT-FOUND))
  )
    (asserts! (is-community-admin (get community-id incident)) ERR-NOT-COMMUNITY-ADMIN)
    (asserts!
      (or (is-eq (get status incident) STATUS-RESOLVED)
          (is-eq (get status incident) STATUS-CLOSED))
      ERR-INVALID-STATUS)
    (asserts!
      (and (>= consistency-rating u1) (<= consistency-rating u10))
      ERR-INVALID-SCORE)
    (map-set peer-reviews { incident-id: incident-id, reviewer: tx-sender }
      {
        consistency-rating: consistency-rating,
        notes: notes,
        submitted-at: stacks-block-height
      }
    )
    (ok true)
  )
)

;; ============================================================
;; SCORE REFRESH
;; ============================================================

;; Anyone can trigger a public score refresh for any moderator.
(define-public (refresh-scores (moderator-id uint))
  (begin
    (unwrap! (map-get? moderators { moderator-id: moderator-id }) ERR-MODERATOR-NOT-FOUND)
    (refresh-moderator-scores moderator-id)
    (ok true)
  )
)

;; ============================================================
;; READ-ONLY FUNCTIONS
;; ============================================================

;; Get community details.
(define-read-only (get-community (community-id uint))
  (map-get? communities { community-id: community-id })
)

;; Get community ID for an admin principal.
(define-read-only (get-community-by-admin (admin principal))
  (map-get? community-by-admin { admin: admin })
)

;; Get moderator profile.
(define-read-only (get-moderator (moderator-id uint))
  (map-get? moderators { moderator-id: moderator-id })
)

;; Look up moderator ID for a principal in a given community.
(define-read-only (get-moderator-id (who principal) (community-id uint))
  (map-get? moderator-by-principal { principal: who, community-id: community-id })
)

;; Get incident details.
(define-read-only (get-incident (incident-id uint))
  (map-get? incidents { incident-id: incident-id })
)

;; Get appeal details.
(define-read-only (get-appeal (appeal-id uint))
  (map-get? appeals { appeal-id: appeal-id })
)

;; Get the appeal associated with an incident.
(define-read-only (get-incident-appeal (incident-id uint))
  (map-get? incident-appeal { incident-id: incident-id })
)

;; Get a peer review for an incident by a specific reviewer.
(define-read-only (get-peer-review (incident-id uint) (reviewer principal))
  (map-get? peer-reviews { incident-id: incident-id, reviewer: reviewer })
)

;; Get aggregated effectiveness scores for a moderator.
(define-read-only (get-effectiveness-scores (moderator-id uint))
  (match (map-get? moderators { moderator-id: moderator-id })
    mod-data
      (some {
        moderator-id: moderator-id,
        alias: (get alias mod-data),
        cadence-score: (get cadence-score mod-data),
        consistency-score: (get consistency-score mod-data),
        appeal-score: (get appeal-score mod-data),
        composite-score: (get composite-score mod-data),
        last-score-update: (get last-score-update mod-data),
        total-incidents-assigned: (get total-incidents-assigned mod-data),
        total-incidents-responded: (get total-incidents-responded mod-data),
        total-incidents-resolved: (get total-incidents-resolved mod-data),
        total-appeals: (get total-appeals mod-data),
        appeals-upheld: (get appeals-upheld mod-data),
        appeals-denied: (get appeals-denied mod-data)
      })
    none
  )
)

;; Get average response time in blocks for a moderator.
(define-read-only (get-avg-response-blocks (moderator-id uint))
  (match (map-get? moderators { moderator-id: moderator-id })
    mod-data
      (let ((data-points (get cadence-data-points mod-data)))
        (if (is-eq data-points u0)
          (some u0)
          (some (/ (get sum-response-blocks mod-data) data-points))
        )
      )
    none
  )
)

;; Get community roster membership entry for a moderator.
(define-read-only (get-community-moderator-entry (community-id uint) (moderator-id uint))
  (map-get? community-moderators
            { community-id: community-id, moderator-id: moderator-id })
)

;; Get total communities registered.
(define-read-only (get-community-count)
  (- (var-get next-community-id) u1)
)

;; Get total moderators registered.
(define-read-only (get-moderator-count)
  (- (var-get next-moderator-id) u1)
)

;; Get total incidents reported.
(define-read-only (get-incident-count)
  (- (var-get next-incident-id) u1)
)

;; Get total appeals filed.
(define-read-only (get-appeal-count)
  (- (var-get next-appeal-id) u1)
)
