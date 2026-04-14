# HTTP Output Enhancements: OAuth2, Custom URIs, Custom Headers

**Date:** 2026-04-14
**Status:** Approved

## Overview

Enhance the `opentelemetry` output plugin's HTTP transport with:
1. OAuth2 client credentials authentication
2. Configurable URI paths for logs/metrics/traces endpoints
3. Custom static HTTP headers

These features enable pushing OTLP data to endpoints that require authentication and non-standard URI paths (e.g., Databricks).

## Scope

**In scope:** HTTP output only.

**Deferred:** gRPC OAuth2/TLS/custom URIs, dynamic headers, other auth methods (API key, Basic auth).

## Design

### Approach

All new configuration lives inside the existing `<http>` section of the output plugin. OAuth2 uses a nested `<oauth2>` subsection — its presence enables OAuth2 (no explicit `enable` flag). Custom URIs are flat params. Custom headers use an array of strings.

### 1. Custom URI Paths

Three optional parameters added to the `<http>` config section:

```ruby
config_param :logs_uri, :string, default: "/v1/logs"
config_param :metrics_uri, :string, default: "/v1/metrics"
config_param :traces_uri, :string, default: "/v1/traces"
```

`HttpOutputHandler` endpoint methods change from hardcoded paths to:

```ruby
def http_logs_endpoint
  "#{@http_config.endpoint}#{@http_config.logs_uri}"
end
```

Defaults preserve backward compatibility. The URI is appended directly to the endpoint, so users set `endpoint` to `https://host:443` and `logs_uri` to `/api/2.0/otel/v1/logs`.

### 2. Custom Static Headers

An array parameter on `<http>`:

```ruby
config_param :headers, :array, default: [], value_type: :string
```

Each element is a string in `"Name Value"` format (split on first space), matching fluent-bit's convention:

```xml
<http>
  headers ["X-Databricks-UC-Table-Name main.tmp.fluentbit_otel_logs", "X-Custom value1", "X-Custom value2"]
</http>
```

At initialization, `HttpOutputHandler` parses these into a structure that supports duplicate header names. Excon supports duplicate headers by passing an array as the value for a key:

```ruby
# Parsed at init: {"X-Custom" => ["value1", "value2"], "X-Other" => "single"}
@custom_headers = parse_headers(@http_config.headers)
```

In `get_post_data`, custom headers are merged into the request headers. Protocol headers (`Content-Type`, `Content-Encoding`) are set **after** the merge and cannot be overridden by custom headers.

### 3. OAuth2 Client Credentials

#### Configuration

A nested `<oauth2>` subsection inside `<http>`:

```ruby
config_section :oauth2, required: false, multi: false, init: false, param_name: :oauth2_config do
  config_param :client_id, :string
  config_param :client_secret, :string, secret: true
  config_param :token_url, :string
  config_param :scope, :string, default: nil
end
```

Example config:

```xml
<match opentelemetry.**>
  @type opentelemetry
  <http>
    endpoint https://my-host.example.com
    logs_uri /api/2.0/otel/v1/logs
    metrics_uri /api/2.0/otel/v1/metrics
    traces_uri /api/2.0/otel/v1/traces
    headers ["X-Databricks-UC-Table-Name main.tmp.fluentbit_otel_logs"]
    <oauth2>
      client_id my-client-id
      client_secret my-secret
      token_url https://my-host/oidc/v1/token
      scope all-apis
    </oauth2>
  </http>
  <transport tls>
  </transport>
</match>
```

#### OAuth2Client Class

New file: `lib/fluent/plugin/opentelemetry/oauth2_client.rb`

**Responsibilities:**
- POST to `token_url` with `grant_type=client_credentials`, `client_id`, `client_secret`, and optional `scope` (standard form-encoded body)
- Parse JSON response: extract `access_token` and `expires_in`
- Cache the token; refresh 30 seconds before expiry
- Thread-safe via Mutex (Fluentd can have multiple flush threads)
- Uses Excon for HTTP (already a dependency)

**Public interface:**

```ruby
class OAuth2Client
  def initialize(oauth2_config, logger)
  def access_token  # Returns cached or freshly fetched Bearer token string
end
```

**Error handling:**
- 4xx from token endpoint: `Fluent::UnrecoverableError` (bad credentials)
- 5xx / network errors: retryable error (Fluentd buffer retry kicks in)

#### Integration with HttpOutputHandler

- At init: if `@http_config.oauth2_config` is present, create an `OAuth2Client` instance
- In `get_post_data`: add `Authorization: Bearer <token>` header
- Authorization header is added alongside custom headers, after protocol headers

## File Changes

| Area | Files | Change |
|------|-------|--------|
| Custom URIs | `out_opentelemetry.rb`, `http_output_handler.rb` | 3 new config params, update endpoint methods |
| Custom Headers | `out_opentelemetry.rb`, `http_output_handler.rb` | 1 new config param (array), parse at init, merge into requests |
| OAuth2 | `out_opentelemetry.rb`, `http_output_handler.rb`, **new** `oauth2_client.rb` | New config section, new class, Bearer token injection |
| Tests | Extend 2 existing test files, **new** `test_oauth2_client.rb` | Unit + integration tests |

## Dependencies

**No new gem dependencies.** Excon handles both OTLP export and OAuth2 token fetches.

## Backward Compatibility

All new parameters have sensible defaults. Existing configs work unchanged:
- URIs default to `/v1/logs`, `/v1/metrics`, `/v1/traces`
- Headers default to empty array
- OAuth2 is disabled when `<oauth2>` section is absent

## Testing Strategy

### Unit tests for OAuth2Client (`test/fluent/plugin/opentelemetry/test_oauth2_client.rb`)
- Successful token fetch and caching
- Token refresh when expired
- Thread safety (concurrent access returns valid token)
- Error handling: 4xx -> unrecoverable, 5xx/network -> retryable
- Scope parameter optional

### Integration tests for HttpOutputHandler (extend `test/fluent/plugin/test_out_opentelemetry_http.rb`)
- Custom URI paths: verify requests hit correct endpoints
- Custom headers: verify headers appear in requests, including duplicate header names
- OAuth2: verify Bearer token is added to requests
- OAuth2 + custom headers + custom URIs combined

### Configuration tests (extend `test/fluent/plugin/test_out_opentelemetry.rb`)
- Valid config with `<oauth2>` section
- Valid config with custom URIs
- Valid config with headers
- Defaults preserved when new params omitted

Tests follow existing patterns: Test::Unit with RR mocking. HTTP requests to the token endpoint are stubbed/mocked.
