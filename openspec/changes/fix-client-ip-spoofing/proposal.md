# Proposal

## Why

CC reads the client IP from client-controlled forwarding headers (`Forwarded:` via Rack 3's default
`forwarded_priority`, and the first `X-Forwarded-For` element in `client_ip.rb`). This means any
unauthenticated or authenticated client can inject an arbitrary IP into CC's request logs and SIEM
`cc_source_ip` field, and can bypass the unauthenticated rate-limit entirely by rotating a fake IP
per request — confirmed live on cfp-dev10. The routing team will not change gorouter behaviour, so
the fix must live in CC.

## What Changes

- **`middleware/mixins/client_ip.rb`**: stop returning the first `X-Forwarded-For` element; instead
  read the operator-configured `trusted_client_ip_header`. Accept and canonicalize one IPv4/IPv6
  literal, otherwise use Rack's `request.ip`, and finally `unknown` when no valid IP is available.
- **`config/initializers/forwarded_priority.rb`**: prefer XFF over RFC 7239 Forwarded via
  `Rack::Request.forwarded_priority = [:x_forwarded, :forwarded]`, set at startup for the process.
- **CC configuration and `capi-release`**: expose `cc.trusted_client_ip_header`, unset by default.
  SAP explicitly configures `X-Cf-True-Client-Ip`. Trust requires the ingress to overwrite every
  client-supplied occurrence, including duplicate headers, and to be impossible to bypass.
- **`lib/cloud_controller/logs/request_logs.rb`**: reuse the existing `ClientIp` mixin for the `ip:`
  field in both `start_request` and `log_incomplete_requests`, preserving anonymization.
- **Tests**: cover configuration rendering, validation and fallback, both log paths, unauthenticated
  401 attribution, real-counter burst rejection, honest-client isolation, and all four rate limiters.

Out of scope (tracked separately):
- Pre-auth multipart parse DoS (`security_context_setter.rb`) — needs coordinated nginx change.
- CEF `escape_extension` space-escaping — allows field injection when `security_event_logging` is on.
- Log-line injection via crafted query strings.
- A custom trusted-proxy walk or new proxy-trust configuration; the compatibility path uses Rack's existing behavior.

## Capabilities

### New Capabilities

- `request-attribution/trusted-client-ip`: CC prefers a configurable authoritative header for
  logging and unauthenticated rate-limit keying, with XFF-first Rack resolution for compatibility.

### Modified Capabilities

(none — no existing spec covers this behaviour)

## Impact

- **`middleware/mixins/client_ip.rb`** — consumed by `cef_logs.rb` (`src=` field) and
  `user_id.rb` (rate-limit key for unauthenticated requests). CEF `cs5` still reads raw XFF;
  CEF field injection is not closed by this change.
- **`lib/cloud_controller/logs/request_logs.rb`** — `ip:` field in Started/Incomplete log lines,
  and the `cc_source_ip` SIEM field derived from it.
- **Rate limiters** (`RateLimiter`, `RateLimiterV2API`, `ServiceBrokerRateLimiter`,
  `ConcurrencyRateLimiter`) — unauthenticated partition key changes from first-XFF to
  configured header / Rack-resolved IP / `unknown`; authenticated key (user GUID) is unaffected.
- **Deployments without a configured header** — preserve client granularity where Rack can select
  a trustworthy ingress-appended address, as shown by the user's cfp-dev10 report. Each deployment
  must verify this boundary: all appended addresses being skipped, absent XFF, or uncontrolled
  forwarding can leave the fallback spoofable. A selected public LB address may still merge clients.
- **Process-wide behavior** — the initializer affects every `request.ip` caller and Rack's forwarded
  host/port/scheme resolution; regression testing must account for that global change.
- No API surface changes; no dependency additions.
