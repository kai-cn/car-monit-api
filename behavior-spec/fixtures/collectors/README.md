# Target-specific side-effect collector manifests

The matrix runner expects one manifest per enabled scenario and target:

`behavior-spec/fixtures/collectors/<variant>/<BEHAVIOR_ID>.json`

The target's `side_effect_manifest_dir` must point to its own variant directory. Do not share a manifest across implementations when their datastore connections or namespaces differ. Each manifest must use the same logical `fixture_id` as the approved Oracle, but target-specific isolated namespace environment variables and connection environment variable names are expected.

The manifest contains no connection string, password, namespace value, row, key, document or message. The isolated GitHub Environment provides one `BEHAVIOR_SPEC_COLLECTOR_ENV_JSON` secret containing only the environment-variable names referenced by the currently enabled manifests. The runner rejects unused names, missing values and invalid manifest references before sending the first HTTP request.

For each target and scenario, the matrix runner performs a read-only data-source preflight, then captures `before`, executes the approved HTTP scenario, captures `after`, combines signed counter deltas and HMAC state digests, and attaches the result to that target's artifact. Any preflight or post-action collection failure invalidates the matrix; missing evidence is never treated as zero.

All target variants remain disabled by default. This directory contains no live connection configuration.