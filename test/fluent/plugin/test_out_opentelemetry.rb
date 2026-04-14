# frozen_string_literal: true

require "helper"

require "fluent/plugin/out_opentelemetry"
require "fluent/test/driver/output"

require "webrick"
require "webrick/https"

class Fluent::Plugin::OpentelemetryOutputTest < Test::Unit::TestCase
  def setup
    Fluent::Test.setup

    @port = unused_tcp_port
  end

  def create_driver(conf = config)
    Fluent::Test::Driver::Output.new(Fluent::Plugin::OpentelemetryOutput).configure(conf)
  end

  def test_configure
    d = create_driver(%[
      <http>
        endpoint "http://127.0.0.1:#{@port}"
      </http>
      <buffer>
        @type file
        path /tmp
      </buffer>
    ])
    assert_equal "http://127.0.0.1:#{@port}", d.instance.http_config.endpoint
    assert_equal 8 * 1024 * 1024, d.instance.buffer.chunk_limit_size

    if defined?(GRPC)
      d = create_driver(%[
        <grpc>
          endpoint "127.0.0.1:#{@port}"
        </grpc>
      ])
      assert_equal "127.0.0.1:#{@port}", d.instance.grpc_config.endpoint
    else
      assert_raise(Fluent::ConfigError) do
        create_driver(%[
          <grpc>
            endpoint "127.0.0.1:#{@port}"
          </grpc>
        ])
      end
    end

    assert_raise(Fluent::ConfigError) do
      create_driver(%[])
    end
  end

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
end
