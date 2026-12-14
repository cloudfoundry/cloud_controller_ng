# Design

## Context

See proposal.md — Why.

Two independent code paths in CC resolve the client IP from client-controlled headers today:

1. **`middleware/mixins/client_ip.rb:8`** — returns the first XFF element or `request.ip`. Used by `cef_logs.rb` (`src=` field) and `user_id.rb` (unauthenticated rate-limit key).
2. **`lib/cloud_controller/logs/request_logs.rb:20,53`** — calls `anonymize_ip(request.ip)`. `request.ip` goes through Rails → Rack's `#ip` with `forwarded_priority = [:forwarded, :x_forwarded]`, which honours a client-supplied RFC 7239 `Forwarded:` header when `REMOTE_ADDR` is a trusted proxy (the gorouter).

The SAP haproxy edge reportedly injects `X-Cf-True-Client-Ip` with the real peer IP before gorouter. Any client can send this header: it is authoritative only if the edge overwrites all client-supplied occurrences and cannot be bypassed. This guarantee must be verified before enabling the setting.

## Goals / Non-Goals

**Goals:**
- Both code paths reuse the existing `ClientIp` mixin to read an explicitly configured authoritative header.
- When configuration is unset or the header is missing or invalid, use XFF-first Rack IP resolution, then `unknown` if no valid result exists.
- Unauthenticated rate-limit identity is not attacker-controlled when the authoritative-header contract or the verified fallback trust boundary holds.
- `cef_logs.rb` `src=` field fixed as a side effect of fixing the shared mixin.

**Non-Goals:**
- Pre-auth multipart parse DoS (`security_context_setter.rb`) — separate tracked issue.
- CEF `escape_extension` space-escaping — separate tracked issue.
- Implementing a custom proxy walk or adding new trusted-proxy configuration.

## Decisions

### D1: Configurable, opt-in header with one shared resolver

**Chosen:** Add optional `trusted_client_ip_header` (String or nil) to CC's API schema and sample config, and `cc.trusted_client_ip_header` to capi-release's API job property and YAML template. Both default to nil. SAP explicitly sets `X-Cf-True-Client-Ip`. The configured value is a literal HTTP header name, not a Rack environment key. The existing mixin normalizes it to the server's HTTP key and reads it with `request.get_header`; request logs reuse that mixin. Authenticated GUID keys and anonymization remain unchanged.

Normalize names case-insensitively and translate hyphens to underscores, preserving dots and the literal HTTP namespace. Only the actual HTTP `Content-Type` and `Content-Length` names use their dedicated Rack keys. For example, `Remote-Addr` reads `HTTP_REMOTE_ADDR`, `rack.input` reads `HTTP_RACK.INPUT`, and a literal `HTTP_X_CF_TRUE_CLIENT_IP` header reads `HTTP_HTTP_X_CF_TRUE_CLIENT_IP`. Never let a configured name select the body stream or arbitrary CGI/Rack metadata. Underscore-bearing headers still require the routing stack to forward them.

**Alternatives considered:**
- *Use first-XFF as fallback* — attacker-controlled even when later hops append real addresses. Rejected.
- *Use only `REMOTE_ADDR` as fallback* — keeps a non-header identity but merges clients and loses attribution behind nginx/Puma. Superseded by the user's chosen compatibility fallback.
- *Add a custom trusted-proxy walk* — unnecessary: use Rack's existing behavior only in the fallback path, keeping the authoritative-header path independent.

### D2: XFF-first Rack compatibility fallback

**Chosen:** Prefer the configured header when it contains one valid IP. Otherwise use a validated, canonicalized `request.ip`; if it yields no valid IP, return `unknown`. Rack already falls back to the transport peer internally, so the mixin does not manually prefer or reread `REMOTE_ADDR`.

Add `config/initializers/forwarded_priority.rb` using the existing `CCInitializers` startup convention. Set `Rack::Request.forwarded_priority = [:x_forwarded, :forwarded]` at initialization, not per request. This process-wide class attribute affects every `request.ip` caller and Rack's forwarded host, port and scheme resolution. It is not a new proxy-trust algorithm or allowlist; URL/redirect consumers need regression coverage as well as IP consumers.

**Evidence:** The user-provided cfp-dev10 report shows XFF `(spoofed, 52.19.156.210, 10.0.72.0)`. With XFF selected, Rack skips the trusted private proxy and selects `52.19.156.210`, ignoring the spoofed prefix. Logged `52.19.156.0` is that address anonymized, not a proxy address. This evidence covers that route; it is not a live test of the changed code by this agent.

**Trust boundary:** A fallback is spoof-resistant only when Rack selects an address appended by a trusted proxy that the client cannot control. Every hop appending XFF alone is not sufficient if all appended addresses are skipped as trusted. If the selected address is a public LB rather than the client, attribution and buckets are coarser but not client-controlled. Absent XFF, uncontrolled proxies, or an incorrectly defined trust boundary can leave fallback values spoofable; those deployments need verified authoritative metadata.

**Initialization and empty metadata:** Treat a nil Config singleton as an unset setting; skip anonymization-setting access safely until configuration exists. `unknown` remains one explicit fallback bucket when no valid identity exists, avoiding nil passed into the limiter's XXHash calculation. It is not presented as a verified client IP.

### D3: Single-value read for the trusted header (no splitting)

The trusted header must contain one IPv4/IPv6 literal. Reject empty/whitespace values, malformed addresses, comma lists, CIDRs, bracketed addresses, and scoped IPv6. Reuse one private `parse_client_ip` method for the trusted-header and Rack results, using standard-library `IPAddr` with a literal-character check. The specific helper name reduces collision risk with unrelated host parsers; private visibility does not provide namespace isolation. Canonicalize values so equivalent IPv6 representations share a key. Do not split the trusted header or implement a proxy walk; only the fallback delegates to Rack.

### D4: Verify at the actual seams

Use real ActionDispatch requests for resolver and logging regressions. Exercise the actual initializer and pin the reported XFF chain plus anonymization. Exercise RateLimiter with a real in-memory counter and a one-minute/250-request test configuration: rotating spoofed prefixes with a constant trusted header or a stable ingress-appended fallback address must not bypass the limit. Verify separate clients behind one peer, empty metadata, all four limiter consumers, CEF `src`, both log paths, 401 attribution and IPv4/IPv6 anonymization. Do not change deployed limits.

## Risks / Trade-offs

| Risk | Mitigation |
|---|---|
| Fallback is spoofable if Rack's selected address is client-controlled | Verify each landscape's route and trust boundary; use an authoritative header when fallback cannot be trusted |
| Selected public LB or empty metadata merges clients | Document attribution granularity; authoritative metadata is needed for per-client buckets |
| Priority is global, including forwarded host/port/scheme | Set only at startup; verify request metadata locally and run full URL/redirect and other-consumer regressions |
| Configured header is attacker-controlled if ingress does not overwrite it or can be bypassed | Release gate: verify overwrite including duplicate headers and exclude bypass paths |
| CEF field injection remains through raw XFF in `cs5` | Keep escaping follow-up separate; only `src` attribution is hardened here |
| Tests currently expect first-XFF or stub `request.ip` | Update affected fixtures and assertions without rewriting unrelated tests |

## Migration Plan

- No data migration required.
- No API surface changes.
- Coordinate CC and capi-release configuration delivery, then roll out normally after verifying the ingress trust guarantee.
- Build the deployment release with both the modified CCNG source/revision and the capi-release templates; deploying the property alone does not package the resolver or initializer. Coordinate the CCNG package/submodule revision before deployment; the template change alone does not update that source reference.
- On cfp-dev10, verify the configured header survives the complete route, honest-client logs and SIEM `cc_source_ip`, rotating-header bursts, and Rack fallback through nginx/Puma. Account for existing per-instance limits and fixed-window boundaries. Other landscapes must verify their own routing and proxy-trust assumptions on first rollout and when that boundary changes.
- Rollback both code and the new deployment property together; reverting restores the original spoofing vulnerability.
