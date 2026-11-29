# DEC-TEST-001 — Synthetic runner validation fixture

- Status: APPROVED_FOR_UNIT_TESTS_ONLY
- Scope: `behavior-spec/tests/**`
- This decision validates the benchmark harness using synthetic inputs only.
- It does not approve any production API behavior, route, response, database side effect, or service environment.
- Fixture: `synthetic-health-v1`
- Oracle source: `FIXED_EXPECTATION`
- Reviewer: behavior-spec test maintainers
- Approved at: 2026-01-01T00:00:00Z

## Expected behavior

The test harness uses a synthetic HTTP response document `{"ok":true}` and status 200 to verify comparison mechanics only.

## Restrictions

This record must never be copied into a production `approved-catalog.json` entry. Production scenarios require a product/security Oracle, dedicated synthetic service fixture, and human review.
