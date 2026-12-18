# Tasks

## 1. Configuration delivery

- [x] 1.1 Add optional String/nil `trusted_client_ip_header` to CC's API schema and sample configuration, default unset. Verify `bundle exec rspec spec/unit/lib/cloud_controller/config_spec.rb`. Verified through the normal CC bootstrap in the affected-spec run below.
- [x] 1.2 Add `cc.trusted_client_ip_header` to capi-release's API job property, YAML rendering and rendering tests, with the ingress trust and fallback warning. Verify in capi-release: `BUNDLE_GEMFILE=spec/Gemfile bundle exec rspec spec/cloud_controller_ng/cloud_controller_ng_spec.rb`.

## 2. Shared IP attribution

- [x] 2.1 Normalize the configured literal HTTP header name and read only its HTTP key via `get_header`. Prefer its valid IP, otherwise a validated/canonicalized Rack `request.ip`, otherwise `unknown`. Preserve nil handling and the shared parser; never select raw Rack/CGI data or manually prefer REMOTE_ADDR. Verify `bundle exec rspec spec/unit/middleware/mixins/client_ip_spec.rb spec/unit/middleware/mixins/user_id_spec.rb`.
- [x] 2.2 Reuse `ClientIp` in Started/Incomplete request logs, preserve anonymization and nil configuration handling, and test real requests including an unauthenticated 401 and the reported fallback chain anonymized to 52.19.156.0. Verify `bundle exec rspec spec/unit/lib/cloud_controller/logs/request_logs_spec.rb spec/unit/middleware/request_logs_spec.rb`.
- [x] 2.3 Add the startup `CCInitializers.forwarded_priority` initializer, set XFF before Forwarded once for the process, and test the priority plus the reported XFF chain. Verify `bundle exec rspec spec/unit/lib/cloud_controller/forwarded_priority_spec.rb`.

## 3. Regression verification

- [x] 3.1 Add real-counter burst tests with a one-minute/250-request allowance, rotating spoofed prefixes with a constant authoritative header or ingress-appended fallback IP. Verify client isolation behind a common proxy and the unknown-identity path. Verify `bundle exec rspec spec/unit/middleware/rate_limiter_spec.rb`.
- [x] 3.2 Update affected consumer fixtures and expectations for Rack fallback, verify all four limiters and CEF `src`, leaving raw `cs5` and escaping out of scope. Verify `bundle exec rspec spec/unit/middleware/rate_limiter_spec.rb spec/unit/middleware/rate_limiter_v2_api_spec.rb spec/unit/middleware/concurrency_rate_limiter_spec.rb spec/unit/middleware/service_broker_rate_limiter_spec.rb spec/unit/middleware/cef_logs_spec.rb`.
- [ ] 3.3 Run the full unit suite (`bundle exec rspec spec/unit/`), including URL/redirect and other consumers of Rack's global forwarded host/port/scheme priority; record environment blockers rather than claiming success.

## 4. Deployment release gate

- [ ] 4.1 On cfp-dev10, verify trusted-header overwrite including duplicates and no bypass route, honest-client logs and SIEM `cc_source_ip`, actual limit enforcement, and Rack fallback selecting the reported ingress-appended address through nginx/Puma. Other landscapes must verify their own selected-address trust boundary and attribution granularity. Requires deployment access; preserve existing limiter topology and window semantics.

## Workflow follow-up

- Archive the change after review.

## Earlier verification record (REMOTE_ADDR-only variant, not final-fallback acceptance)

- CC's required Ruby 4.0.10 is not installed; the locked bundle also has missing gem versions. The normal database-backed unit bootstrap and full suite remain blocked. Checked implementation tasks above do not claim that full bootstrap passed.
- With installed Ruby 4.0.9, a temporary isolated bootstrap used real ActionDispatch, IPAddr, middleware, counters and error presenters, substituting only CC configuration/security-context setup and omitting database initialization: seven relevant spec files passed (150 examples, zero failures, three existing skips); the two new ServiceBroker attribution examples also passed. Existing database-backed broker examples were not run.
- The burst tests failed against the original resolver loaded in memory (request 251 returned 401 instead of 429) and passed against the changed resolver. No source files were reverted to establish the baseline.
- Direct validation against the actual API schema passed default, omitted, custom and invalid-type configuration checks. The Config spec additions still require the normal bootstrap in CI.
- capi-release's complete API configuration rendering spec passed with installed Ruby 4.0.7 and bosh-template 2.4.0 (82 examples, zero failures), without changing dependency files.
- RuboCop inspected the twelve changed CC Ruby files with no offenses; both repository diffs passed whitespace checks; OpenSpec strict validation passed.
- No live requests were sent to cfp-dev10. Ingress overwrite/bypass guarantees, deployed rate limiting, actual Unix-socket fallback, and SIEM attribution remain release-gate work.

## Follow-up during review

- Fixed nil configuration access in both the shared IP resolver and request-log anonymization. Added regression examples for resolver and Started/Incomplete logging before configuration is loaded.
- A missing valid identity uses explicit `unknown`, avoiding nil passed to the limiter's XXHash reset calculation (which raises TypeError). The final fallback also consults Rack first; the earlier transport-only policy is superseded.
- Local Puma 8.0.2 over a Unix socket reported `REMOTE_ADDR=127.0.0.1` for two different XFF values. This confirms the shared-peer concern locally, NOT the value in cfp-dev10.
- With installed Rack 3.2.8, `forwarded_priority = [:x_forwarded, :forwarded]` still selected an attacker-supplied Forwarded value when XFF was absent, and the first spoofed XFF when only a private proxy was appended. It is not an equivalent security fix for limiter identity or log attribution.
- The user subsequently selected authoritative header first, then XFF-first Rack `request.ip`, then `unknown`. The startup initializer is process-wide; its compatibility fallback is not an unconditional spoof-protection promise. There is no global SAP-header default.
- Both the normal Config spec command and full-unit command were attempted and failed before startup because Ruby 4.0.10 is not installed. Task 1.1 was reopened; 3.3 and 4.1 remain open. No dependency or Ruby-version files were changed to bypass the project's requirements.
- Current CF CLI target is yoda, not cfp-dev10; no cfp-dev10 profile was found in the inspected landscape/state locations. A correct target and access are needed for the requested live check.
- Unrelated untracked files in both repositories remain untouched and are excluded from this change; nothing has been staged or committed.

## Final combined-policy verification

- Authoritative configured IP first; validated/canonicalized XFF-first Rack `request.ip` second; `unknown` last. The mixin no longer reads REMOTE_ADDR directly. Both sources share the literal-IP validator, and a valid authoritative header bypasses Rack lookup entirely.
- With installed Ruby 4.0.9 and the temporary leaf-component bootstrap, eight relevant spec files passed: 163 examples, zero failures, three pre-existing skips. Both new ServiceBroker attribution examples passed separately. This includes actual startup priority-setting code, the reported XFF chain, preservation/anonymization of 52.19.156.210, nil configuration, invalid metadata, real counters, and independent fallback clients behind a common proxy.
- The initializer's process-wide effect on Rack forwarded host/scheme/port was checked explicitly. Framework URL/redirect integration coverage still requires the full suite; low-level Rack checks are not a substitute.
- capi-release's complete API configuration-rendering spec passed again: 82 examples, zero failures, using installed Ruby 4.0.7. Property documentation now explains Rack fallback and its deployment-specific trust boundary.
- RuboCop inspected all fourteen changed/new CC Ruby files with no offenses. Strict OpenSpec validation and both repository whitespace checks passed.
- Both standard Config-spec and full-unit commands were attempted again and failed before bootstrap because required Ruby 4.0.10 is not installed. Task 1.1, full-suite task 3.3, and live deployment task 4.1 remain open; no matching-bundle/full-bootstrap success is claimed.
- The user's cfp-dev10 report supplied the route evidence; the agent has not deployed or sent live requests there. Other routing landscapes need their own boundary verification, especially when all appended IPs are skipped, XFF is absent, or the selected IP belongs to a shared public LB.

## Header-name review fix

- Replaced ActionDispatch's ambiguous `headers[configured_name]` lookup with normalized HTTP keys and Rack's existing `get_header`. Literal HTTP names cannot select arbitrary environment data; Content-Type/Length retain their standard dedicated HTTP keys.
- Added regressions for underscores, dots, CGI-name collisions, a body-stream-name collision, literal HTTP-prefixed names, standard Content-Type mapping, and a missing environment-looking header. Before the fix, seven targeted cases had six failures; after the fix all 29 resolver examples passed.
- Updated affected limiter/CEF mocks to the native header interface and removed unnecessary Header wrappers/eager mocks. Eight component spec files passed with installed Ruby 4.0.9: 170 examples, zero failures, three existing skips; the two ServiceBroker attribution examples passed separately. These remain isolated checks, not full-bootstrap results.
- A local Puma 8.0.2 Unix-socket HTTP check verified all six configured names against actual server-parsed requests. Ingress authentication and live cfp-dev10 behavior were not tested by this check.
- After the header-name fix and caller-mock cleanup, all fourteen changed/new CC Ruby files passed RuboCop, the complete capi-release rendering spec passed (82 examples), and strict OpenSpec plus both whitespace checks passed. The required Ruby 4.0.10 is still unavailable; full Config/CC bootstrap and live checks remain open.
- Renamed the private instance helper to `parse_client_ip` to reduce host-method collision risk. No current host collision was found; the independent `RuleValidator.parse_ip` class method is unrelated. A regression checks that a host's generic `parse_ip` method is not called on either resolution path. All 30 isolated resolver examples, focused RuboCop, OpenSpec validation and whitespace checks passed; this does not claim full-bootstrap verification.

## Normal-bootstrap review verification (2026-12-14)

- Required Ruby 4.0.10 is now installed and the CC bundle is satisfied; the earlier Ruby/bundle blocker no longer applies to CC.
- Ran the ten affected Config, initializer, resolver, logging and limiter spec files through the normal CC bootstrap with `NO_DB_MIGRATION=1 DB=postgres`: 256 examples, zero failures, three existing skips. This validates the actual Config-spec additions and clears task 1.1.
- Fresh header-lookup/host-parser/fallback checks, all fourteen Ruby-file lint checks, strict OpenSpec validation and both whitespace checks passed. Capi rendering passed again with available installed gems (82 examples); its exact spec bundle still has missing versions.
- The full CC unit suite was started against the local test database with migrations disabled; its result is not yet available. Task 3.3 stays open. No cfp-dev10 deployment test was run; task 4.1 stays open.
