# Spec Delta

## Purpose

CC prefers a configurable authoritative client-IP header for logging and unauthenticated limiting,
with XFF-first Rack resolution for compatibility. Spoof resistance depends on the authoritative
ingress contract or a verified fallback trust boundary; it is not guaranteed for arbitrary proxies.

## ADDED Requirements

### Requirement: Trusted header is configurable and opt-in
CC SHALL expose optional `trusted_client_ip_header` configuration, rendered from capi-release's
`cc.trusted_client_ip_header` property. The default SHALL be unset. SAP deployments explicitly
configure `X-Cf-True-Client-Ip`; other landscapes may configure their authoritative single-IP header.
The setting SHALL name an HTTP header, not an internal Rack environment entry. CC SHALL read its
normalized HTTP key case-insensitively using Rack's header interface.

#### Scenario: Operator configures a different header
- **WHEN** the operator sets `cc.trusted_client_ip_header` to `X-Edge-Client-Ip`
- **THEN** the API job renders that value into CC configuration
- **AND** CC resolves that header case-insensitively, not an unconfigured `X-Cf-True-Client-Ip`

#### Scenario: Header name contains underscores or dots
- **WHEN** the configured HTTP header reaches CC with a name such as `X_Client_IP` or `x.client-ip`
- **THEN** CC reads its HTTP value and does not silently choose Rack IP fallback because of its name

#### Scenario: Header name resembles internal request data
- **WHEN** the operator configures `rack.input` or `Remote-Addr` as a literal HTTP header name
- **THEN** CC reads `HTTP_RACK.INPUT` or `HTTP_REMOTE_ADDR`, not the body stream or connection metadata
- **AND** a missing HTTP value falls back normally without a non-string parsing error

#### Scenario: No header configured
- **WHEN** the setting is unset or blank, even if the client supplies IP headers
- **THEN** CC uses Rack IP resolution for logging and unauthenticated rate-limit keying

### Requirement: Rack compatibility resolution prefers XFF
CC SHALL set `Rack::Request.forwarded_priority = [:x_forwarded, :forwarded]` in its startup
initializer. This is a process-wide setting affecting all `request.ip` callers, not a per-request
mutation. The compatibility path SHALL delegate to Rack rather than take first-XFF directly.

#### Scenario: Reported ingress-appended chain
- **WHEN** a request has spoofed Forwarded and XFF `(spoofed, 52.19.156.210, 10.0.72.0)`
- **AND** the standard Rack trust rules apply
- **THEN** Rack selects `52.19.156.210`, not the spoofed prefix or trusted private proxy

#### Scenario: Global priority configured at startup
- **WHEN** CC runs its configured initializers
- **THEN** Rack's priority is XFF before Forwarded for subsequent `request.ip` calls

### Requirement: Trusted header takes precedence for client IP resolution
CC SHALL read and canonicalize one valid IPv4/IPv6 literal from the configured trusted header.
When that header is valid, CC SHALL NOT consult `request.ip` or forwarding chains. Both consumers
SHALL reuse the same resolver. The following SAP scenarios
assume `trusted_client_ip_header` is explicitly set to `X-Cf-True-Client-Ip`.

#### Scenario: Trusted header present — used as client IP
- **WHEN** a request carries an `X-Cf-True-Client-Ip` header
- **THEN** CC uses that header's value as the client IP for request logging and rate-limit keying

#### Scenario: Spoofed Forwarded header ignored
- **WHEN** a request carries both a client-supplied `Forwarded: for=<spoofed-ip>` header and `X-Cf-True-Client-Ip: <real-ip>`
- **THEN** CC logs `<real-ip>` and keys the rate limit on `<real-ip>`, not `<spoofed-ip>`

#### Scenario: Spoofed X-Forwarded-For ignored
- **WHEN** a request carries a client-supplied `X-Forwarded-For: <spoofed-ip>` and `X-Cf-True-Client-Ip: <real-ip>`
- **THEN** CC logs `<real-ip>` and keys the rate limit on `<real-ip>`, not `<spoofed-ip>`

#### Scenario: Equivalent IPv6 addresses have the same identity
- **WHEN** the trusted header contains equivalent expanded or compressed IPv6 literals
- **THEN** CC uses the same canonical IP as the rate-limit key

### Requirement: Fallback to Rack IP resolution when trusted header is unavailable
When configuration is nil/blank or the configured header is absent, blank, or invalid, CC SHALL
use a validated, canonicalized `request.ip`. Rack already includes transport-peer fallback;
CC SHALL NOT manually prefer or reread `REMOTE_ADDR`. Fallback trust is topology-dependent,
not an unconditional anti-spoofing guarantee.

#### Scenario: No trusted header — appended client IP preserved
- **WHEN** a request does not carry `X-Cf-True-Client-Ip`
- **AND** Rack selects a trustworthy ingress-appended client IP
- **THEN** CC uses that IP for request logging and rate-limit keying, not the common proxy peer

#### Scenario: Empty trusted header — Rack resolution used
- **WHEN** a request carries `X-Cf-True-Client-Ip` with an empty or blank value
- **THEN** CC uses the Rack-resolved IP

#### Scenario: Configuration is not initialized
- **WHEN** the Config singleton is nil
- **THEN** IP resolution and Started/Incomplete logging do not raise a configuration-access error
- **AND** CC uses Rack IP resolution

#### Scenario: Invalid or multi-value header
- **WHEN** the configured header contains a malformed IP, comma list, CIDR, bracketed or scoped IPv6, or injected fields
- **THEN** CC uses Rack IP resolution without splitting the configured header value

### Requirement: Unavailable IP resolution has an explicit identity
If neither the configured header nor Rack yields a valid IP, CC SHALL use `unknown` rather than
nil for logging and limiting. This is one shared fallback bucket, not a verified client IP.

#### Scenario: No usable IP metadata
- **WHEN** no trusted header, forwarding metadata, or transport-peer IP is available
- **THEN** CC uses `unknown` and enforces the existing allowance without a nil-key error

#### Scenario: Malformed Rack result
- **WHEN** Rack yields a non-IP value and no configured valid IP is available
- **THEN** CC logs and keys on `unknown`, not the injected value

### Requirement: Unauthenticated rate-limit key uses the resolved identity
For requests without a valid user token, CC SHALL key the unauthenticated rate-limit bucket on the
resolved IP or `unknown`. Rotating spoofed prefixes SHALL NOT bypass the limit when either the
authoritative header contract or the verified ingress-appended fallback boundary holds.

#### Scenario: Rotating spoofed IPs do not bypass the rate limit
- **WHEN** an unauthenticated client sends requests with unique `Forwarded` and `X-Forwarded-For` values per request
- **AND** `X-Cf-True-Client-Ip` is present and constant
- **THEN** all requests count against the same rate-limit bucket
- **AND** requests beyond the configured allowance are rejected (request 251 returns 429 in a single-counter test configured for 250 requests per minute)

#### Scenario: Rotating spoofed IPs cannot bypass fallback limiting
- **WHEN** an unauthenticated client rotates forwarding headers without an available trusted IP
- **AND** the ingress appends a constant real-client address that Rack selects
- **THEN** requests count against the same bucket and the configured allowance is enforced

#### Scenario: Honest clients remain independent
- **WHEN** two requests have different authoritative client IPs
- **THEN** exhausting one client's allowance does not exhaust the other client's bucket

#### Scenario: Fallback clients behind one proxy remain independent
- **WHEN** two clients share a proxy peer but Rack selects different ingress-appended client IPs
- **THEN** exhausting one client's allowance does not exhaust the other client's bucket

#### Scenario: Authenticated rate-limit key is unaffected
- **WHEN** a request carries a valid user token
- **THEN** the rate-limit key is the user GUID, unaffected by any IP header

### Requirement: Request logs record the resolved client IP
CC SHALL write the resolved identity (configured IP, Rack-resolved IP, or `unknown`) to the `ip:`
field in Started and Incomplete request log lines, and therefore to the `cc_source_ip` SIEM field.

#### Scenario: Resolved IP appears in Started log line
- **WHEN** a request is received with `X-Cf-True-Client-Ip: <edge-ip>`
- **THEN** the Started log line contains `ip: <anonymized-edge-ip>` (last-octet-zeroed when GDPR anonymization is on)

#### Scenario: Reported fallback IP is anonymized, not replaced by the proxy
- **WHEN** no trusted header is configured and Rack selects `52.19.156.210` from the reported chain
- **AND** GDPR anonymization is enabled
- **THEN** Started and Incomplete log lines contain `ip: 52.19.156.0`

#### Scenario: Spoofed IP does not appear in log
- **WHEN** a request carries `Forwarded: for=<spoofed-ip>` and `X-Cf-True-Client-Ip: <real-ip>`
- **THEN** the Started log line does not contain `<spoofed-ip>`

#### Scenario: Incomplete log line uses the same attribution
- **WHEN** a request with spoofed forwarding headers and a trusted IP remains incomplete
- **THEN** the Incomplete log line uses the resolved IP with existing IPv4/IPv6 anonymization

#### Scenario: Unauthenticated 401 request attribution
- **WHEN** an unauthenticated request with spoofed forwarding headers and a trusted IP returns 401
- **THEN** its Started log line records the resolved IP and its completion records 401

### Requirement: Enabling trust requires verified ingress enforcement
Operators SHALL enable a trusted header only after verifying that the ingress overwrites every
client-supplied occurrence, including duplicates, and that clients cannot bypass that ingress.
Other deployments SHALL verify their own fallback routing/trust boundary before claiming spoof
resistance. The cfp-dev10 report is not proof for every landscape.

#### Scenario: Forged trusted header reaches the edge
- **WHEN** a client supplies forged single or duplicate trusted-header values through the deployment's edge
- **THEN** the request reaching CC carries only the edge's authoritative client IP
- **AND** rollout verification confirms honest-client log attribution and the derived SIEM `cc_source_ip`

#### Scenario: Fallback boundary changes
- **WHEN** a deployment's routing chain or trusted-proxy assumptions change
- **THEN** operators verify that the selected address is proxy-appended and not client-controlled
- **AND** they distinguish real-client attribution from a shared public-LB identity
