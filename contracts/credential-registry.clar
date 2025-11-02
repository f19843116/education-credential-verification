;; Credential Registry Smart Contract
;; Issue academic credentials, verify authenticity, manage revocations,
;; provide employer access, and maintain tamper-proof records

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-found (err u101))
(define-constant err-already-exists (err u102))
(define-constant err-unauthorized (err u103))
(define-constant err-revoked (err u104))
(define-constant err-invalid-issuer (err u105))
(define-constant err-access-denied (err u106))
(define-constant err-invalid-credential (err u107))
(define-constant err-already-revoked (err u108))

;; Data Variables
(define-data-var next-issuer-id uint u1)
(define-data-var next-credential-id uint u1)
(define-data-var next-verification-id uint u1)
(define-data-var total-credentials-issued uint u0)
(define-data-var total-verifications uint u0)

;; Data Maps

;; Registered issuers (educational institutions)
(define-map issuers
  principal
  {
    issuer-id: uint,
    name: (string-ascii 100),
    institution-type: (string-ascii 50),
    credentials-issued: uint,
    reputation-score: uint,
    is-active: bool,
    registered-at: uint
  }
)

;; Credentials issued to holders
(define-map credentials
  uint ;; credential-id
  {
    holder: principal,
    issuer: principal,
    credential-type: (string-ascii 50), ;; "degree", "certificate", "license", etc.
    credential-name: (string-ascii 100),
    field-of-study: (string-ascii 100),
    issue-date: uint,
    expiration-date: (optional uint),
    is-revoked: bool,
    metadata-hash: (string-ascii 64) ;; IPFS hash or SHA256 of credential details
  }
)

;; Access permissions for employers
(define-map access-permissions
  { credential-id: uint, verifier: principal }
  {
    granted-by: principal,
    granted-at: uint,
    expires-at: (optional uint),
    is-active: bool
  }
)

;; Credential revocations
(define-map revocations
  uint ;; credential-id
  {
    revoked-by: principal,
    revoked-at: uint,
    reason: (string-ascii 200)
  }
)

;; Verification logs
(define-map verification-logs
  uint ;; verification-id
  {
    credential-id: uint,
    verifier: principal,
    verified-at: uint,
    verification-result: bool
  }
)

;; Credential ownership tracking
(define-map holder-credentials
  { holder: principal, index: uint }
  uint ;; credential-id
)

(define-map holder-credential-count
  principal
  uint
)

;; Read-only functions

(define-read-only (get-issuer (issuer principal))
  (map-get? issuers issuer)
)

(define-read-only (get-credential (credential-id uint))
  (map-get? credentials credential-id)
)

(define-read-only (get-revocation (credential-id uint))
  (map-get? revocations credential-id)
)

(define-read-only (get-access-permission (credential-id uint) (verifier principal))
  (map-get? access-permissions { credential-id: credential-id, verifier: verifier })
)

(define-read-only (get-verification-log (verification-id uint))
  (map-get? verification-logs verification-id)
)

(define-read-only (get-total-credentials-issued)
  (ok (var-get total-credentials-issued))
)

(define-read-only (get-total-verifications)
  (ok (var-get total-verifications))
)

(define-read-only (is-credential-valid (credential-id uint))
  (match (map-get? credentials credential-id)
    credential (ok (not (get is-revoked credential)))
    (err err-not-found)
  )
)

(define-read-only (can-verify (credential-id uint) (verifier principal))
  (match (map-get? credentials credential-id)
    credential
      (match (map-get? access-permissions { credential-id: credential-id, verifier: verifier })
        permission (ok (get is-active permission))
        (ok false)
      )
    (err err-not-found)
  )
)

(define-read-only (get-holder-credential-count (holder principal))
  (ok (default-to u0 (map-get? holder-credential-count holder)))
)

;; Public functions

;; Register as credential issuer (educational institution)
(define-public (register-issuer (name (string-ascii 100)) (institution-type (string-ascii 50)))
  (let
    (
      (issuer-id (var-get next-issuer-id))
    )
    (asserts! (is-none (map-get? issuers tx-sender)) err-already-exists)
    (map-set issuers tx-sender {
      issuer-id: issuer-id,
      name: name,
      institution-type: institution-type,
      credentials-issued: u0,
      reputation-score: u100,
      is-active: true,
      registered-at: stacks-block-height
    })
    (var-set next-issuer-id (+ issuer-id u1))
    (ok issuer-id)
  )
)

;; Issue a new credential
(define-public (issue-credential
  (holder principal)
  (credential-type (string-ascii 50))
  (credential-name (string-ascii 100))
  (field-of-study (string-ascii 100))
  (expiration-date (optional uint))
  (metadata-hash (string-ascii 64))
)
  (let
    (
      (credential-id (var-get next-credential-id))
      (issuer-data (unwrap! (map-get? issuers tx-sender) err-invalid-issuer))
      (holder-count (default-to u0 (map-get? holder-credential-count holder)))
    )
    (asserts! (get is-active issuer-data) err-unauthorized)
    
    ;; Create credential
    (map-set credentials credential-id {
      holder: holder,
      issuer: tx-sender,
      credential-type: credential-type,
      credential-name: credential-name,
      field-of-study: field-of-study,
      issue-date: stacks-block-height,
      expiration-date: expiration-date,
      is-revoked: false,
      metadata-hash: metadata-hash
    })
    
    ;; Update issuer stats
    (map-set issuers tx-sender (merge issuer-data {
      credentials-issued: (+ (get credentials-issued issuer-data) u1),
      reputation-score: (+ (get reputation-score issuer-data) u1)
    }))
    
    ;; Track holder credentials
    (map-set holder-credentials { holder: holder, index: holder-count } credential-id)
    (map-set holder-credential-count holder (+ holder-count u1))
    
    ;; Update global stats
    (var-set total-credentials-issued (+ (var-get total-credentials-issued) u1))
    (var-set next-credential-id (+ credential-id u1))
    
    (ok credential-id)
  )
)

;; Grant access to verifier (employer)
(define-public (grant-access (credential-id uint) (verifier principal) (duration (optional uint)))
  (let
    (
      (credential (unwrap! (map-get? credentials credential-id) err-not-found))
      (expiration (match duration
        d (some (+ stacks-block-height d))
        none
      ))
    )
    (asserts! (is-eq tx-sender (get holder credential)) err-unauthorized)
    (asserts! (not (get is-revoked credential)) err-revoked)
    
    (map-set access-permissions { credential-id: credential-id, verifier: verifier } {
      granted-by: tx-sender,
      granted-at: stacks-block-height,
      expires-at: expiration,
      is-active: true
    })
    (ok true)
  )
)

;; Revoke access from verifier
(define-public (revoke-access (credential-id uint) (verifier principal))
  (let
    (
      (credential (unwrap! (map-get? credentials credential-id) err-not-found))
      (permission (unwrap! (map-get? access-permissions { credential-id: credential-id, verifier: verifier }) err-not-found))
    )
    (asserts! (is-eq tx-sender (get holder credential)) err-unauthorized)
    
    (map-set access-permissions { credential-id: credential-id, verifier: verifier } (merge permission {
      is-active: false
    }))
    (ok true)
  )
)

;; Verify credential (employer verification)
(define-public (verify-credential (credential-id uint))
  (let
    (
      (credential (unwrap! (map-get? credentials credential-id) err-not-found))
      (permission (map-get? access-permissions { credential-id: credential-id, verifier: tx-sender }))
      (verification-id (var-get next-verification-id))
      (is-valid (and (not (get is-revoked credential))
                     (match (get expiration-date credential)
                       exp (<= stacks-block-height exp)
                       true
                     )))
    )
    ;; Check if verifier has access
    (asserts! 
      (match permission
        p (and (get is-active p)
               (match (get expires-at p)
                 exp-at (<= stacks-block-height exp-at)
                 true
               ))
        false
      )
      err-access-denied
    )
    
    ;; Log verification
    (map-set verification-logs verification-id {
      credential-id: credential-id,
      verifier: tx-sender,
      verified-at: stacks-block-height,
      verification-result: is-valid
    })
    
    (var-set total-verifications (+ (var-get total-verifications) u1))
    (var-set next-verification-id (+ verification-id u1))
    
    (ok {
      credential-id: credential-id,
      holder: (get holder credential),
      issuer: (get issuer credential),
      credential-type: (get credential-type credential),
      credential-name: (get credential-name credential),
      is-valid: is-valid,
      is-revoked: (get is-revoked credential)
    })
  )
)

;; Revoke a credential (issuer only)
(define-public (revoke-credential (credential-id uint) (reason (string-ascii 200)))
  (let
    (
      (credential (unwrap! (map-get? credentials credential-id) err-not-found))
    )
    (asserts! (is-eq tx-sender (get issuer credential)) err-unauthorized)
    (asserts! (not (get is-revoked credential)) err-already-revoked)
    
    ;; Update credential
    (map-set credentials credential-id (merge credential {
      is-revoked: true
    }))
    
    ;; Record revocation
    (map-set revocations credential-id {
      revoked-by: tx-sender,
      revoked-at: stacks-block-height,
      reason: reason
    })
    
    (ok true)
  )
)

;; Update issuer status (admin only)
(define-public (update-issuer-status (issuer principal) (is-active bool))
  (let
    (
      (issuer-data (unwrap! (map-get? issuers issuer) err-not-found))
    )
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (map-set issuers issuer (merge issuer-data { is-active: is-active }))
    (ok true)
  )
)

;; Update issuer reputation (admin only)
(define-public (update-issuer-reputation (issuer principal) (new-score uint))
  (let
    (
      (issuer-data (unwrap! (map-get? issuers issuer) err-not-found))
    )
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (map-set issuers issuer (merge issuer-data { reputation-score: new-score }))
    (ok true)
  )
)

;; title: credential-registry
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

