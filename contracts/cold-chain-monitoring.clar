;; Cold-Chain Monitoring System
;; Monitors temperature-sensitive pharmaceutical storage and distribution
;; Integrates IoT sensors and creates immutable storage condition records

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u200))
(define-constant err-not-found (err u201))
(define-constant err-unauthorized (err u202))
(define-constant err-invalid-temp (err u203))
(define-constant err-batch-compromised (err u204))
(define-constant err-sensor-exists (err u205))

;; Temperature thresholds (in tenths of degrees Celsius)
(define-constant temp-min-threshold 20)  ;; 2C
(define-constant temp-max-threshold 80)  ;; 8C
(define-constant critical-temp-min 0)    ;; 0C
(define-constant critical-temp-max 100)  ;; 10C

;; Data Variables
(define-data-var monitoring-session-counter uint u0)
(define-data-var temperature-reading-counter uint u0)
(define-data-var alert-counter uint u0)

;; Data Maps

;; Monitoring sessions for batches
(define-map monitoring-sessions
  { session-id: uint }
  {
    batch-id: uint,
    started-by: principal,
    start-time: uint,
    end-time: (optional uint),
    sensor-id: (string-ascii 50),
    origin-location: (string-ascii 100),
    destination-location: (string-ascii 100),
    is-active: bool,
    compromised: bool
  }
)

;; Temperature readings from IoT sensors
(define-map temperature-readings
  { reading-id: uint }
  {
    session-id: uint,
    sensor-id: (string-ascii 50),
    temperature: int,
    humidity: uint,
    timestamp: uint,
    location: (string-ascii 100),
    verified: bool,
    sensor-signature: (buff 64)
  }
)

;; Map session to temperature reading IDs
(define-map session-readings
  { session-id: uint }
  { reading-ids: (list 100 uint) }
)

;; Temperature excursion alerts
(define-map temperature-alerts
  { alert-id: uint }
  {
    session-id: uint,
    reading-id: uint,
    alert-type: (string-ascii 50),
    severity: uint,
    detected-at: uint,
    temperature: int,
    acknowledged: bool,
    acknowledged-by: (optional principal)
  }
)

;; Registered IoT sensors
(define-map registered-sensors
  { sensor-id: (string-ascii 50) }
  {
    owner: principal,
    sensor-type: (string-ascii 50),
    calibration-date: uint,
    is-active: bool,
    public-key: (buff 33)
  }
)

;; Batch compliance records
(define-map batch-compliance
  { batch-id: uint }
  {
    total-sessions: uint,
    total-excursions: uint,
    compromised: bool,
    last-check: uint,
    compliance-score: uint
  }
)

;; Authorized operators
(define-map authorized-operators
  { operator: principal }
  {
    authorized: bool,
    operator-type: (string-ascii 50),
    registered-at: uint
  }
)

;; Public Functions

;; Register IoT sensor
(define-public (register-sensor
    (sensor-id (string-ascii 50))
    (sensor-type (string-ascii 50))
    (public-key (buff 33)))
  (let
    (
      (operator-info (unwrap! (map-get? authorized-operators { operator: tx-sender }) err-unauthorized))
    )
    (asserts! (get authorized operator-info) err-unauthorized)
    (asserts! (is-none (map-get? registered-sensors { sensor-id: sensor-id })) err-sensor-exists)
    
    (map-set registered-sensors
      { sensor-id: sensor-id }
      {
        owner: tx-sender,
        sensor-type: sensor-type,
        calibration-date: stacks-block-height,
        is-active: true,
        public-key: public-key
      }
    )
    
    (ok true)
  )
)

;; Start monitoring session for a batch
(define-public (start-monitoring-session
    (batch-id uint)
    (sensor-id (string-ascii 50))
    (origin-location (string-ascii 100))
    (destination-location (string-ascii 100)))
  (let
    (
      (session-id (+ (var-get monitoring-session-counter) u1))
      (sensor (unwrap! (map-get? registered-sensors { sensor-id: sensor-id }) err-not-found))
      (operator-info (unwrap! (map-get? authorized-operators { operator: tx-sender }) err-unauthorized))
    )
    (asserts! (get authorized operator-info) err-unauthorized)
    (asserts! (get is-active sensor) err-unauthorized)
    
    (map-set monitoring-sessions
      { session-id: session-id }
      {
        batch-id: batch-id,
        started-by: tx-sender,
        start-time: stacks-block-height,
        end-time: none,
        sensor-id: sensor-id,
        origin-location: origin-location,
        destination-location: destination-location,
        is-active: true,
        compromised: false
      }
    )
    
    (map-set session-readings
      { session-id: session-id }
      { reading-ids: (list) }
    )
    
    ;; Initialize or update batch compliance
    (match (map-get? batch-compliance { batch-id: batch-id })
      existing-compliance
        (map-set batch-compliance
          { batch-id: batch-id }
          (merge existing-compliance { 
            total-sessions: (+ (get total-sessions existing-compliance) u1),
            last-check: stacks-block-height
          })
        )
      (map-set batch-compliance
        { batch-id: batch-id }
        {
          total-sessions: u1,
          total-excursions: u0,
          compromised: false,
          last-check: stacks-block-height,
          compliance-score: u100
        }
      )
    )
    
    (var-set monitoring-session-counter session-id)
    (ok session-id)
  )
)

;; Record temperature reading
(define-public (record-temperature
    (session-id uint)
    (sensor-id (string-ascii 50))
    (temperature int)
    (humidity uint)
    (location (string-ascii 100))
    (sensor-signature (buff 64)))
  (let
    (
      (session (unwrap! (map-get? monitoring-sessions { session-id: session-id }) err-not-found))
      (sensor (unwrap! (map-get? registered-sensors { sensor-id: sensor-id }) err-not-found))
      (reading-id (+ (var-get temperature-reading-counter) u1))
      (current-readings (default-to { reading-ids: (list) } (map-get? session-readings { session-id: session-id })))
    )
    (asserts! (get is-active session) err-unauthorized)
    (asserts! (is-eq (get sensor-id session) sensor-id) err-unauthorized)
    (asserts! (get is-active sensor) err-unauthorized)
    
    ;; Record temperature reading
    (map-set temperature-readings
      { reading-id: reading-id }
      {
        session-id: session-id,
        sensor-id: sensor-id,
        temperature: temperature,
        humidity: humidity,
        timestamp: stacks-block-height,
        location: location,
        verified: true,
        sensor-signature: sensor-signature
      }
    )
    
    ;; Update session readings
    (map-set session-readings
      { session-id: session-id }
      { reading-ids: (unwrap! (as-max-len? (append (get reading-ids current-readings) reading-id) u100) err-invalid-temp) }
    )
    
    (var-set temperature-reading-counter reading-id)
    
    ;; Check for temperature excursions
    (if (or (< temperature temp-min-threshold) (> temperature temp-max-threshold))
      (begin
        (try! (create-temperature-alert session-id reading-id temperature))
        (ok reading-id)
      )
      (ok reading-id)
    )
  )
)

;; Create temperature alert (internal)
(define-public (create-temperature-alert
    (session-id uint)
    (reading-id uint)
    (temperature int))
  (let
    (
      (alert-id (+ (var-get alert-counter) u1))
      (session (unwrap! (map-get? monitoring-sessions { session-id: session-id }) err-not-found))
      (batch-id (get batch-id session))
      (severity (if (or (< temperature critical-temp-min) (> temperature critical-temp-max)) u3 u2))
      (compliance (unwrap! (map-get? batch-compliance { batch-id: batch-id }) err-not-found))
    )
    (map-set temperature-alerts
      { alert-id: alert-id }
      {
        session-id: session-id,
        reading-id: reading-id,
        alert-type: "temperature-excursion",
        severity: severity,
        detected-at: stacks-block-height,
        temperature: temperature,
        acknowledged: false,
        acknowledged-by: none
      }
    )
    
    ;; Update batch compliance
    (map-set batch-compliance
      { batch-id: batch-id }
      (merge compliance {
        total-excursions: (+ (get total-excursions compliance) u1),
        compromised: (if (is-eq severity u3) true (get compromised compliance)),
        compliance-score: (if (> (get compliance-score compliance) u10) 
                            (- (get compliance-score compliance) u10) 
                            u0)
      })
    )
    
    ;; Mark session as compromised if critical
    (if (is-eq severity u3)
      (map-set monitoring-sessions
        { session-id: session-id }
        (merge session { compromised: true })
      )
      true
    )
    
    (var-set alert-counter alert-id)
    (ok alert-id)
  )
)

;; End monitoring session
(define-public (end-monitoring-session (session-id uint))
  (let
    (
      (session (unwrap! (map-get? monitoring-sessions { session-id: session-id }) err-not-found))
    )
    (asserts! (or (is-eq tx-sender (get started-by session)) 
                  (is-eq tx-sender contract-owner)) err-unauthorized)
    (asserts! (get is-active session) err-unauthorized)
    
    (map-set monitoring-sessions
      { session-id: session-id }
      (merge session {
        end-time: (some stacks-block-height),
        is-active: false
      })
    )
    
    (ok true)
  )
)

;; Acknowledge alert
(define-public (acknowledge-alert (alert-id uint))
  (let
    (
      (alert (unwrap! (map-get? temperature-alerts { alert-id: alert-id }) err-not-found))
      (operator-info (unwrap! (map-get? authorized-operators { operator: tx-sender }) err-unauthorized))
    )
    (asserts! (get authorized operator-info) err-unauthorized)
    (asserts! (not (get acknowledged alert)) err-unauthorized)
    
    (map-set temperature-alerts
      { alert-id: alert-id }
      (merge alert {
        acknowledged: true,
        acknowledged-by: (some tx-sender)
      })
    )
    
    (ok true)
  )
)

;; Register authorized operator
(define-public (register-operator
    (operator principal)
    (operator-type (string-ascii 50)))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    
    (map-set authorized-operators
      { operator: operator }
      {
        authorized: true,
        operator-type: operator-type,
        registered-at: stacks-block-height
      }
    )
    
    (ok true)
  )
)

;; Read-only Functions

;; Get monitoring session info
(define-read-only (get-session-info (session-id uint))
  (map-get? monitoring-sessions { session-id: session-id })
)

;; Get temperature reading
(define-read-only (get-temperature-reading (reading-id uint))
  (map-get? temperature-readings { reading-id: reading-id })
)

;; Get session readings
(define-read-only (get-session-readings (session-id uint))
  (map-get? session-readings { session-id: session-id })
)

;; Get alert info
(define-read-only (get-alert-info (alert-id uint))
  (map-get? temperature-alerts { alert-id: alert-id })
)

;; Get batch compliance
(define-read-only (get-batch-compliance (batch-id uint))
  (map-get? batch-compliance { batch-id: batch-id })
)

;; Get sensor info
(define-read-only (get-sensor-info (sensor-id (string-ascii 50)))
  (map-get? registered-sensors { sensor-id: sensor-id })
)

;; Check if operator is authorized
(define-read-only (is-operator-authorized (operator principal))
  (match (map-get? authorized-operators { operator: operator })
    operator-data (ok (get authorized operator-data))
    (ok false)
  )
)

;; Get total monitoring sessions
(define-read-only (get-total-sessions)
  (ok (var-get monitoring-session-counter))
)

;; Get total temperature readings
(define-read-only (get-total-readings)
  (ok (var-get temperature-reading-counter))
)

;; Get total alerts
(define-read-only (get-total-alerts)
  (ok (var-get alert-counter))
)

