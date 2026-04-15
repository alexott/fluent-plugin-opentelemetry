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

  def create_client(scope: nil)
    config = Fluent::Plugin::Opentelemetry::OAuth2Client::Config.new(
      client_id: "test-client-id",
      client_secret: "test-client-secret",
      token_url: "http://127.0.0.1:#{@port}/token",
      scope: scope
    )
    Fluent::Plugin::Opentelemetry::OAuth2Client.new(config, $log)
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
      assert_not_include req[:body], "scope="
    end
  end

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
end
