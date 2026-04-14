# HTTP Output Enhancements Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Add OAuth2 client credentials, custom URI paths, and custom static headers to the OpenTelemetry HTTP output plugin.

**Architecture:** Three additive features on the existing `<http>` config section. Custom URIs and headers are straightforward config+wiring. OAuth2 adds a new `OAuth2Client` class that manages token lifecycle (fetch, cache, refresh) and is injected into `HttpOutputHandler`. All features are backward-compatible via defaults.

**Tech Stack:** Ruby, Fluentd plugin API, Excon HTTP client, Test::Unit, WEBrick (test server), RR (mocking)

---

## File Structure

| File | Role |
|------|------|
| `lib/fluent/plugin/out_opentelemetry.rb` | Modify: add config params for custom URIs, headers, and `<oauth2>` section |
| `lib/fluent/plugin/opentelemetry/http_output_handler.rb` | Modify: use custom URIs, merge headers, inject Bearer token |
| `lib/fluent/plugin/opentelemetry/oauth2_client.rb` | **Create:** OAuth2 client credentials token manager |
| `test/fluent/plugin/test_out_opentelemetry.rb` | Modify: add config validation tests |
| `test/fluent/plugin/test_out_opentelemetry_http.rb` | Modify: add integration tests for URIs, headers, OAuth2 |
| `test/fluent/plugin/opentelemetry/test_oauth2_client.rb` | **Create:** unit tests for OAuth2Client |

---

### Task 1: Custom URI Paths — Config

**Files:**
- Modify: `lib/fluent/plugin/out_opentelemetry.rb:30-50`

- [ ] **Step 1: Write the failing config test**

Add to `test/fluent/plugin/test_out_opentelemetry.rb`, inside the existing test class, after the `test_configure` method:

```ruby
def test_configure_custom_uris
  d = create_driver(%[
    <http>
      endpoint "http://127.0.0.1:#{@port}"
      logs_uri /api/2.0/otel/v1/logs
      metrics_uri /api/2.0/otel/v1/metrics
      traces_uri /api/2.0/otel/v1/traces
    </http>
  ])
  assert_equal "/api/2.0/otel/v1/logs", d.instance.http_config.logs_uri
  assert_equal "/api/2.0/otel/v1/metrics", d.instance.http_config.metrics_uri
  assert_equal "/api/2.0/otel/v1/traces", d.instance.http_config.traces_uri
end

def test_configure_default_uris
  d = create_driver(%[
    <http>
      endpoint "http://127.0.0.1:#{@port}"
    </http>
  ])
  assert_equal "/v1/logs", d.instance.http_config.logs_uri
  assert_equal "/v1/metrics", d.instance.http_config.metrics_uri
  assert_equal "/v1/traces", d.instance.http_config.traces_uri
end
```

- [ ] **Step 2: Run tests to verify they fail**

Run: `bundle exec rake test TEST=test/fluent/plugin/test_out_opentelemetry.rb`
Expected: FAIL — `NoMethodError: undefined method 'logs_uri'`

- [ ] **Step 3: Add config params to `<http>` section**

In `lib/fluent/plugin/out_opentelemetry.rb`, inside the `config_section :http` block (after line 49, before the closing `end`), add:

```ruby
desc "The URI path for logs endpoint"
config_param :logs_uri, :string, default: "/v1/logs"
desc "The URI path for metrics endpoint"
config_param :metrics_uri, :string, default: "/v1/metrics"
desc "The URI path for traces endpoint"
config_param :traces_uri, :string, default: "/v1/traces"
```

- [ ] **Step 4: Run tests to verify they pass**

Run: `bundle exec rake test TEST=test/fluent/plugin/test_out_opentelemetry.rb`
Expected: PASS — all tests green

- [ ] **Step 5: Commit**

```bash
git add lib/fluent/plugin/out_opentelemetry.rb test/fluent/plugin/test_out_opentelemetry.rb
git commit -m "feat(output): add custom URI path config params for logs/metrics/traces"
```

---

### Task 2: Custom URI Paths — Handler Wiring

**Files:**
- Modify: `lib/fluent/plugin/opentelemetry/http_output_handler.rb:67-77`

- [ ] **Step 1: Write the failing integration test**

Add a new `sub_test_case` in `test/fluent/plugin/test_out_opentelemetry_http.rb`. The test server needs to handle the custom paths. Add this block after the existing `sub_test_case "HTTP"` block (after line 250):

```ruby
sub_test_case "Custom URIs" do
  def run_http_server
    server = ::WEBrick::HTTPServer.new(server_config)
    server.mount_proc("/api/2.0/otel/v1/logs") do |req, res|
      @@server_request = ServerRequest.new(req.request_method.dup, req.path.dup, req.header.dup, req.body.dup)
      @@server_requests << @@server_request
      res.status = @@server_response_code
    end
    server.mount_proc("/api/2.0/otel/v1/metrics") do |req, res|
      @@server_request = ServerRequest.new(req.request_method.dup, req.path.dup, req.header.dup, req.body.dup)
      @@server_requests << @@server_request
      res.status = @@server_response_code
    end
    server.mount_proc("/api/2.0/otel/v1/traces") do |req, res|
      @@server_request = ServerRequest.new(req.request_method.dup, req.path.dup, req.header.dup, req.body.dup)
      @@server_requests << @@server_request
      res.status = @@server_response_code
    end
    server.start
  ensure
    begin
      server.shutdown
    rescue StandardError
      nil
    end
  end

  def config
    <<~"CONFIG"
      <http>
        endpoint "http://127.0.0.1:#{@port}"
        logs_uri /api/2.0/otel/v1/logs
        metrics_uri /api/2.0/otel/v1/metrics
        traces_uri /api/2.0/otel/v1/traces
      </http>
    CONFIG
  end

  def test_send_logs_custom_uri
    event = { "type" => Fluent::Plugin::Opentelemetry::RECORD_TYPE_LOGS, "message" => TestData::JSON::LOGS }

    d = create_driver
    d.run(default_tag: "opentelemetry.test") do
      d.feed(event)
    end

    assert_equal("/api/2.0/otel/v1/logs", server_request.path)
    assert_equal("POST", server_request.request_method)
    assert_equal(TestData::ProtocolBuffers::LOGS, server_request.body)
  end

  def test_send_metrics_custom_uri
    event = { "type" => Fluent::Plugin::Opentelemetry::RECORD_TYPE_METRICS, "message" => TestData::JSON::METRICS }

    d = create_driver
    d.run(default_tag: "opentelemetry.test") do
      d.feed(event)
    end

    assert_equal("/api/2.0/otel/v1/metrics", server_request.path)
  end

  def test_send_traces_custom_uri
    event = { "type" => Fluent::Plugin::Opentelemetry::RECORD_TYPE_TRACES, "message" => TestData::JSON::TRACES }

    d = create_driver
    d.run(default_tag: "opentelemetry.test") do
      d.feed(event)
    end

    assert_equal("/api/2.0/otel/v1/traces", server_request.path)
  end
end
```

- [ ] **Step 2: Run tests to verify they fail**

Run: `bundle exec rake test TEST=test/fluent/plugin/test_out_opentelemetry_http.rb TESTOPTS="--testcase=/Custom/"`
Expected: FAIL — requests still go to `/v1/logs` etc., so WEBrick returns 404

- [ ] **Step 3: Update HttpOutputHandler endpoint methods**

In `lib/fluent/plugin/opentelemetry/http_output_handler.rb`, replace the three private endpoint methods (lines 67-77):

```ruby
def http_logs_endpoint
  "#{@http_config.endpoint}#{@http_config.logs_uri}"
end

def http_metrics_endpoint
  "#{@http_config.endpoint}#{@http_config.metrics_uri}"
end

def http_traces_endpoint
  "#{@http_config.endpoint}#{@http_config.traces_uri}"
end
```

- [ ] **Step 4: Run all output HTTP tests to verify they pass**

Run: `bundle exec rake test TEST=test/fluent/plugin/test_out_opentelemetry_http.rb`
Expected: PASS — all tests green (default URIs unchanged, custom URIs work)

- [ ] **Step 5: Commit**

```bash
git add lib/fluent/plugin/opentelemetry/http_output_handler.rb test/fluent/plugin/test_out_opentelemetry_http.rb
git commit -m "feat(output): wire custom URI paths into HttpOutputHandler"
```

---

### Task 3: Custom Static Headers — Config & Wiring

**Files:**
- Modify: `lib/fluent/plugin/out_opentelemetry.rb:30-50`
- Modify: `lib/fluent/plugin/opentelemetry/http_output_handler.rb`

- [ ] **Step 1: Write the failing integration test**

Add a new `sub_test_case` in `test/fluent/plugin/test_out_opentelemetry_http.rb`, after the "Custom URIs" block:

```ruby
sub_test_case "Custom Headers" do
  def config
    <<~"CONFIG"
      <http>
        endpoint "http://127.0.0.1:#{@port}"
        headers ["X-Custom-Header my-value", "X-Multi-Header value1", "X-Multi-Header value2"]
      </http>
    CONFIG
  end

  def test_custom_headers_sent
    event = { "type" => Fluent::Plugin::Opentelemetry::RECORD_TYPE_LOGS, "message" => TestData::JSON::LOGS }

    d = create_driver
    d.run(default_tag: "opentelemetry.test") do
      d.feed(event)
    end

    assert_equal(["my-value"], server_request.header["x-custom-header"])
    assert_equal(["value1", "value2"], server_request.header["x-multi-header"])
  end

  def test_custom_headers_do_not_override_content_type
    event = { "type" => Fluent::Plugin::Opentelemetry::RECORD_TYPE_LOGS, "message" => TestData::JSON::LOGS }

    d = create_driver(%[
      <http>
        endpoint "http://127.0.0.1:#{@port}"
        headers ["Content-Type text/plain"]
      </http>
    ])
    d.run(default_tag: "opentelemetry.test") do
      d.feed(event)
    end

    assert_equal(["application/x-protobuf"], server_request.header["content-type"])
  end

  def test_no_custom_headers_by_default
    event = { "type" => Fluent::Plugin::Opentelemetry::RECORD_TYPE_LOGS, "message" => TestData::JSON::LOGS }

    d = create_driver(%[
      <http>
        endpoint "http://127.0.0.1:#{@port}"
      </http>
    ])
    d.run(default_tag: "opentelemetry.test") do
      d.feed(event)
    end

    assert_nil(server_request.header["x-custom-header"])
  end
end
```

- [ ] **Step 2: Run tests to verify they fail**

Run: `bundle exec rake test TEST=test/fluent/plugin/test_out_opentelemetry_http.rb TESTOPTS="--testcase=/Custom.*Header/"`
Expected: FAIL — `Fluent::ConfigError` (unknown param `headers`) or missing header assertions

- [ ] **Step 3: Add config param**

In `lib/fluent/plugin/out_opentelemetry.rb`, inside the `config_section :http` block, after the URI params added in Task 1:

```ruby
desc "Custom headers (format: 'Name Value')"
config_param :headers, :array, default: [], value_type: :string
```

- [ ] **Step 4: Add header parsing and merging in HttpOutputHandler**

In `lib/fluent/plugin/opentelemetry/http_output_handler.rb`, add a `parse_headers` method and integrate it.

In `initialize`, after the `@connections` hash is built, add:

```ruby
@custom_headers = parse_headers(@http_config.headers)
```

Add the `parse_headers` private method:

```ruby
def parse_headers(header_strings)
  result = {}
  header_strings.each do |header_string|
    name, value = header_string.split(" ", 2)
    next if name.nil? || value.nil?

    if result.key?(name)
      result[name] = Array(result[name]) << value
    else
      result[name] = value
    end
  end
  result
end
```

In the `get_post_data` method, merge custom headers **before** the protocol headers. Change the headers construction (currently at line 99-105) to:

```ruby
headers = {}.merge(@custom_headers)
headers[Fluent::Plugin::Opentelemetry::CONTENT_TYPE] = Fluent::Plugin::Opentelemetry::CONTENT_TYPE_PROTOBUF
if @http_config.compress == :gzip
  headers[Fluent::Plugin::Opentelemetry::CONTENT_ENCODING] = Fluent::Plugin::Opentelemetry::CONTENT_ENCODING_GZIP
  gz = Zlib::GzipWriter.new(StringIO.new)
  gz << body
  body = gz.close.string
end
```

- [ ] **Step 5: Run all output HTTP tests to verify they pass**

Run: `bundle exec rake test TEST=test/fluent/plugin/test_out_opentelemetry_http.rb`
Expected: PASS — all tests green

- [ ] **Step 6: Commit**

```bash
git add lib/fluent/plugin/out_opentelemetry.rb lib/fluent/plugin/opentelemetry/http_output_handler.rb test/fluent/plugin/test_out_opentelemetry_http.rb
git commit -m "feat(output): add custom static headers support"
```

---

### Task 4: OAuth2Client — Token Fetch

**Files:**
- Create: `lib/fluent/plugin/opentelemetry/oauth2_client.rb`
- Create: `test/fluent/plugin/opentelemetry/test_oauth2_client.rb`

- [ ] **Step 1: Write the failing test for successful token fetch**

Create `test/fluent/plugin/opentelemetry/test_oauth2_client.rb`:

```ruby
# frozen_string_literal: true

require "helper"

require "fluent/plugin/opentelemetry/oauth2_client"

require "webrick"

class Fluent::Plugin::Opentelemetry::OAuth2ClientTest < Test::Unit::TestCase
  DEFAULT_LOGGER = ::WEBrick::Log.new($stdout, ::WEBrick::BasicLog::FATAL)

  def setup
    @port = unused_tcp_port
    @token_response = {
      "access_token" => "test-token-abc123",
      "token_type" => "Bearer",
      "expires_in" => 3600
    }
  end

  def teardown
    @server_thread&.kill
  end

  def start_token_server(response_code: 200, response_body: nil)
    body = (response_body || @token_response).to_json
    @received_requests = []
    port = @port

    @server_thread = Thread.new do
      server = ::WEBrick::HTTPServer.new(
        BindAddress: "127.0.0.1",
        Port: port,
        Logger: DEFAULT_LOGGER,
        AccessLog: []
      )
      server.mount_proc("/token") do |req, res|
        @received_requests << { method: req.request_method, body: req.body, content_type: req["Content-Type"] }
        res.status = response_code
        res["Content-Type"] = "application/json"
        res.body = body
      end
      server.start
    ensure
      server&.shutdown
    end
    sleep 0.1 # wait for server to start
  end

  def create_config(scope: nil)
    config_str = %[
      client_id test-client-id
      client_secret test-client-secret
      token_url http://127.0.0.1:#{@port}/token
    ]
    config_str += "      scope #{scope}\n" if scope
    Fluent::Config.parse(config_str, "(test)")
  end

  def create_client(scope: nil)
    config = create_config(scope: scope)
    oauth2_section = Fluent::Plugin::Opentelemetry::OAuth2Client::ConfigProxy.new(config)
    Fluent::Plugin::Opentelemetry::OAuth2Client.new(oauth2_section, $log)
  end

  sub_test_case "token fetch" do
    def test_fetches_token_successfully
      start_token_server
      client = create_client
      token = client.access_token

      assert_equal "test-token-abc123", token
    end

    def test_sends_correct_grant_type
      start_token_server
      client = create_client
      client.access_token

      req = @received_requests.first
      assert_equal "POST", req[:method]
      assert_include req[:body], "grant_type=client_credentials"
      assert_include req[:body], "client_id=test-client-id"
      assert_include req[:body], "client_secret=test-client-secret"
    end

    def test_sends_scope_when_configured
      start_token_server
      client = create_client(scope: "all-apis")
      client.access_token

      req = @received_requests.first
      assert_include req[:body], "scope=all-apis"
    end

    def test_omits_scope_when_not_configured
      start_token_server
      client = create_client
      client.access_token

      req = @received_requests.first
      refute_include req[:body], "scope="
    end
  end
end
```

- [ ] **Step 2: Run tests to verify they fail**

Run: `bundle exec ruby -Ilib:test test/fluent/plugin/opentelemetry/test_oauth2_client.rb`
Expected: FAIL — `LoadError: cannot load such file -- fluent/plugin/opentelemetry/oauth2_client`

- [ ] **Step 3: Create OAuth2Client with basic token fetch**

Create `lib/fluent/plugin/opentelemetry/oauth2_client.rb`:

```ruby
# frozen_string_literal: true

require "excon"
require "json"

class Fluent::Plugin::Opentelemetry::OAuth2Client
  # Lightweight config proxy for tests that don't use Fluentd's config_section
  class ConfigProxy
    attr_reader :client_id, :client_secret, :token_url, :scope

    def initialize(config)
      @client_id = config["client_id"]
      @client_secret = config["client_secret"]
      @token_url = config["token_url"]
      @scope = config["scope"]
    end
  end

  REFRESH_MARGIN_SECONDS = 30

  def initialize(oauth2_config, logger)
    @config = oauth2_config
    @logger = logger
    @mutex = Mutex.new
    @token = nil
    @expires_at = nil
  end

  def access_token
    @mutex.synchronize do
      fetch_token if token_expired?
      @token
    end
  end

  private

  def token_expired?
    @token.nil? || @expires_at.nil? || Time.now >= @expires_at
  end

  def fetch_token
    body = URI.encode_www_form(build_token_params)

    response = Excon.post(
      @config.token_url,
      body: body,
      headers: { "Content-Type" => "application/x-www-form-urlencoded" }
    )

    handle_token_response(response)
  end

  def build_token_params
    params = {
      "grant_type" => "client_credentials",
      "client_id" => @config.client_id,
      "client_secret" => @config.client_secret
    }
    params["scope"] = @config.scope if @config.scope
    params
  end

  def handle_token_response(response)
    if response.status >= 400 && response.status < 500
      raise Fluent::UnrecoverableError,
            "OAuth2 token request failed with status #{response.status}: #{response.body}"
    end

    if response.status >= 500
      raise "OAuth2 token request failed with status #{response.status}: #{response.body}"
    end

    data = JSON.parse(response.body)
    @token = data["access_token"]
    expires_in = data["expires_in"] || 3600
    @expires_at = Time.now + expires_in - REFRESH_MARGIN_SECONDS
    @logger.debug "OAuth2 token fetched, expires in #{expires_in}s"
  end
end
```

- [ ] **Step 4: Run tests to verify they pass**

Run: `bundle exec ruby -Ilib:test test/fluent/plugin/opentelemetry/test_oauth2_client.rb`
Expected: PASS

- [ ] **Step 5: Commit**

```bash
git add lib/fluent/plugin/opentelemetry/oauth2_client.rb test/fluent/plugin/opentelemetry/test_oauth2_client.rb
git commit -m "feat(output): add OAuth2Client with basic token fetch"
```

---

### Task 5: OAuth2Client — Caching & Refresh

**Files:**
- Modify: `test/fluent/plugin/opentelemetry/test_oauth2_client.rb`

- [ ] **Step 1: Write the failing test for token caching**

Add to the test file, inside a new `sub_test_case "token caching"`:

```ruby
sub_test_case "token caching" do
  def test_caches_token_across_calls
    start_token_server
    client = create_client
    token1 = client.access_token
    token2 = client.access_token

    assert_equal token1, token2
    assert_equal 1, @received_requests.size
  end

  def test_refreshes_token_when_expired
    start_token_server
    client = create_client

    client.access_token
    assert_equal 1, @received_requests.size

    # Advance time past the expiry (3600s) minus margin (30s)
    Timecop.travel(Time.now + 3571) do
      client.access_token
      assert_equal 2, @received_requests.size
    end
  end

  def test_does_not_refresh_token_before_expiry
    start_token_server
    client = create_client

    client.access_token
    assert_equal 1, @received_requests.size

    # Advance time, but not past expiry minus margin
    Timecop.travel(Time.now + 3500) do
      client.access_token
      assert_equal 1, @received_requests.size
    end
  end
end
```

- [ ] **Step 2: Run tests to verify they pass**

Run: `bundle exec ruby -Ilib:test test/fluent/plugin/opentelemetry/test_oauth2_client.rb`
Expected: PASS — the caching logic is already implemented in the `access_token` method

- [ ] **Step 3: Commit**

```bash
git add test/fluent/plugin/opentelemetry/test_oauth2_client.rb
git commit -m "test(output): add OAuth2Client caching and refresh tests"
```

---

### Task 6: OAuth2Client — Error Handling

**Files:**
- Modify: `test/fluent/plugin/opentelemetry/test_oauth2_client.rb`

- [ ] **Step 1: Write the failing tests for error handling**

Add to the test file, inside a new `sub_test_case "error handling"`:

```ruby
sub_test_case "error handling" do
  def test_4xx_raises_unrecoverable_error
    start_token_server(response_code: 401, response_body: { "error" => "invalid_client" })
    client = create_client

    assert_raise(Fluent::UnrecoverableError) do
      client.access_token
    end
  end

  def test_5xx_raises_retryable_error
    start_token_server(response_code: 500, response_body: { "error" => "server_error" })
    client = create_client

    assert_raise(RuntimeError) do
      client.access_token
    end
  end
end
```

- [ ] **Step 2: Run tests to verify they pass**

Run: `bundle exec ruby -Ilib:test test/fluent/plugin/opentelemetry/test_oauth2_client.rb`
Expected: PASS — error handling is already implemented in `handle_token_response`

- [ ] **Step 3: Commit**

```bash
git add test/fluent/plugin/opentelemetry/test_oauth2_client.rb
git commit -m "test(output): add OAuth2Client error handling tests"
```

---

### Task 7: OAuth2 — Config Section & Handler Integration

**Files:**
- Modify: `lib/fluent/plugin/out_opentelemetry.rb`
- Modify: `lib/fluent/plugin/opentelemetry/http_output_handler.rb`
- Modify: `test/fluent/plugin/test_out_opentelemetry.rb`
- Modify: `test/fluent/plugin/test_out_opentelemetry_http.rb`

- [ ] **Step 1: Write the failing config test**

Add to `test/fluent/plugin/test_out_opentelemetry.rb`:

```ruby
def test_configure_oauth2
  d = create_driver(%[
    <http>
      endpoint "http://127.0.0.1:#{@port}"
      <oauth2>
        client_id my-client-id
        client_secret my-secret
        token_url https://example.com/token
        scope all-apis
      </oauth2>
    </http>
  ])
  assert_equal "my-client-id", d.instance.http_config.oauth2_config.client_id
  assert_equal "my-secret", d.instance.http_config.oauth2_config.client_secret
  assert_equal "https://example.com/token", d.instance.http_config.oauth2_config.token_url
  assert_equal "all-apis", d.instance.http_config.oauth2_config.scope
end

def test_configure_without_oauth2
  d = create_driver(%[
    <http>
      endpoint "http://127.0.0.1:#{@port}"
    </http>
  ])
  assert_nil d.instance.http_config.oauth2_config
end
```

- [ ] **Step 2: Run tests to verify they fail**

Run: `bundle exec rake test TEST=test/fluent/plugin/test_out_opentelemetry.rb`
Expected: FAIL — `Fluent::ConfigError` (unknown section `<oauth2>`)

- [ ] **Step 3: Add `<oauth2>` config section**

In `lib/fluent/plugin/out_opentelemetry.rb`, inside the `config_section :http` block, after the `headers` param added in Task 3:

```ruby
config_section :oauth2, required: false, multi: false, init: false, param_name: :oauth2_config do
  desc "OAuth2 client ID"
  config_param :client_id, :string
  desc "OAuth2 client secret"
  config_param :client_secret, :string, secret: true
  desc "Token endpoint URL"
  config_param :token_url, :string
  desc "OAuth2 scope"
  config_param :scope, :string, default: nil
end
```

- [ ] **Step 4: Run config tests to verify they pass**

Run: `bundle exec rake test TEST=test/fluent/plugin/test_out_opentelemetry.rb`
Expected: PASS

- [ ] **Step 5: Write the failing integration test for OAuth2 Bearer token**

Add to `test/fluent/plugin/test_out_opentelemetry_http.rb`, a new `sub_test_case` block:

```ruby
sub_test_case "OAuth2" do
  def setup
    super
    @token_port = unused_tcp_port
    @token_response = { "access_token" => "bearer-test-token", "token_type" => "Bearer", "expires_in" => 3600 }

    @token_server_thread = Thread.new do
      server = ::WEBrick::HTTPServer.new(
        BindAddress: "127.0.0.1",
        Port: @token_port,
        Logger: DEFAULT_LOGGER,
        AccessLog: []
      )
      server.mount_proc("/token") do |_req, res|
        res.status = 200
        res["Content-Type"] = "application/json"
        res.body = @token_response.to_json
      end
      server.start
    ensure
      server&.shutdown
    end
    sleep 0.1
  end

  def teardown
    @token_server_thread&.kill
    super
  end

  def config
    <<~"CONFIG"
      <http>
        endpoint "http://127.0.0.1:#{@port}"
        <oauth2>
          client_id test-client-id
          client_secret test-client-secret
          token_url http://127.0.0.1:#{@token_port}/token
          scope all-apis
        </oauth2>
      </http>
    CONFIG
  end

  def test_sends_bearer_token
    event = { "type" => Fluent::Plugin::Opentelemetry::RECORD_TYPE_LOGS, "message" => TestData::JSON::LOGS }

    d = create_driver
    d.run(default_tag: "opentelemetry.test") do
      d.feed(event)
    end

    assert_equal(["Bearer bearer-test-token"], server_request.header["authorization"])
    assert_equal("/v1/logs", server_request.path)
  end

  def test_sends_without_bearer_token_when_no_oauth2
    event = { "type" => Fluent::Plugin::Opentelemetry::RECORD_TYPE_LOGS, "message" => TestData::JSON::LOGS }

    d = create_driver(%[
      <http>
        endpoint "http://127.0.0.1:#{@port}"
      </http>
    ])
    d.run(default_tag: "opentelemetry.test") do
      d.feed(event)
    end

    assert_nil(server_request.header["authorization"])
  end
end
```

- [ ] **Step 6: Run tests to verify they fail**

Run: `bundle exec rake test TEST=test/fluent/plugin/test_out_opentelemetry_http.rb TESTOPTS="--testcase=/OAuth2/"`
Expected: FAIL — no `Authorization` header present

- [ ] **Step 7: Integrate OAuth2Client into HttpOutputHandler**

In `lib/fluent/plugin/opentelemetry/http_output_handler.rb`:

Add require at the top (after the existing requires):

```ruby
require "fluent/plugin/opentelemetry/oauth2_client"
```

In `initialize`, after the `@custom_headers = parse_headers(...)` line, add:

```ruby
@oauth2_client = nil
if @http_config.oauth2_config
  @oauth2_client = Fluent::Plugin::Opentelemetry::OAuth2Client.new(@http_config.oauth2_config, @logger)
end
```

In `get_post_data`, after building the `headers` hash (after custom headers merge, before the return), add:

```ruby
if @oauth2_client
  headers["Authorization"] = "Bearer #{@oauth2_client.access_token}"
end
```

- [ ] **Step 8: Run all output HTTP tests to verify they pass**

Run: `bundle exec rake test TEST=test/fluent/plugin/test_out_opentelemetry_http.rb`
Expected: PASS — all tests green

- [ ] **Step 9: Commit**

```bash
git add lib/fluent/plugin/out_opentelemetry.rb lib/fluent/plugin/opentelemetry/http_output_handler.rb test/fluent/plugin/test_out_opentelemetry.rb test/fluent/plugin/test_out_opentelemetry_http.rb
git commit -m "feat(output): integrate OAuth2 client credentials into HTTP output"
```

---

### Task 8: Combined Feature Test & Full Suite

**Files:**
- Modify: `test/fluent/plugin/test_out_opentelemetry_http.rb`

- [ ] **Step 1: Write the combined feature test**

Add a new `sub_test_case` in `test/fluent/plugin/test_out_opentelemetry_http.rb`:

```ruby
sub_test_case "Combined: Custom URIs + Headers + OAuth2" do
  def setup
    super
    @token_port = unused_tcp_port
    @token_response = { "access_token" => "combined-test-token", "token_type" => "Bearer", "expires_in" => 3600 }

    @token_server_thread = Thread.new do
      server = ::WEBrick::HTTPServer.new(
        BindAddress: "127.0.0.1",
        Port: @token_port,
        Logger: DEFAULT_LOGGER,
        AccessLog: []
      )
      server.mount_proc("/token") do |_req, res|
        res.status = 200
        res["Content-Type"] = "application/json"
        res.body = @token_response.to_json
      end
      server.start
    ensure
      server&.shutdown
    end
    sleep 0.1
  end

  def teardown
    @token_server_thread&.kill
    super
  end

  def run_http_server
    server = ::WEBrick::HTTPServer.new(server_config)
    server.mount_proc("/api/2.0/otel/v1/logs") do |req, res|
      @@server_request = ServerRequest.new(req.request_method.dup, req.path.dup, req.header.dup, req.body.dup)
      @@server_requests << @@server_request
      res.status = @@server_response_code
    end
    server.start
  ensure
    begin
      server.shutdown
    rescue StandardError
      nil
    end
  end

  def config
    <<~"CONFIG"
      <http>
        endpoint "http://127.0.0.1:#{@port}"
        logs_uri /api/2.0/otel/v1/logs
        headers ["X-Databricks-UC-Table-Name main.tmp.fluentbit_otel_logs"]
        <oauth2>
          client_id test-client-id
          client_secret test-client-secret
          token_url http://127.0.0.1:#{@token_port}/token
          scope all-apis
        </oauth2>
      </http>
    CONFIG
  end

  def test_all_features_combined
    event = { "type" => Fluent::Plugin::Opentelemetry::RECORD_TYPE_LOGS, "message" => TestData::JSON::LOGS }

    d = create_driver
    d.run(default_tag: "opentelemetry.test") do
      d.feed(event)
    end

    assert_equal("/api/2.0/otel/v1/logs", server_request.path)
    assert_equal(["main.tmp.fluentbit_otel_logs"], server_request.header["x-databricks-uc-table-name"])
    assert_equal(["Bearer combined-test-token"], server_request.header["authorization"])
    assert_equal(["application/x-protobuf"], server_request.header["content-type"])
  end
end
```

- [ ] **Step 2: Run the combined test to verify it passes**

Run: `bundle exec rake test TEST=test/fluent/plugin/test_out_opentelemetry_http.rb TESTOPTS="--testcase=/Combined/"`
Expected: PASS

- [ ] **Step 3: Run the full test suite**

Run: `bundle exec rake test`
Expected: PASS — all existing tests still pass, all new tests pass

- [ ] **Step 4: Commit**

```bash
git add test/fluent/plugin/test_out_opentelemetry_http.rb
git commit -m "test(output): add combined integration test for URIs + headers + OAuth2"
```

---

### Task 9: Update README

**Files:**
- Modify: `README.md`

- [ ] **Step 1: Read the current README**

Read `README.md` to understand the existing documentation structure and where to add the new output config documentation.

- [ ] **Step 2: Add documentation for new features**

Add a section documenting the new `<http>` parameters. Include:
- Custom URI paths (`logs_uri`, `metrics_uri`, `traces_uri`)
- Custom headers (`headers`)
- OAuth2 configuration (`<oauth2>` section)
- A full example config matching the Databricks use case from the design spec

- [ ] **Step 3: Run full test suite one final time**

Run: `bundle exec rake test`
Expected: PASS

- [ ] **Step 4: Commit**

```bash
git add README.md
git commit -m "docs: document custom URIs, headers, and OAuth2 for HTTP output"
```
