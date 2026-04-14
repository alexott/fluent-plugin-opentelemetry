# frozen_string_literal: true

require "excon"
require "json"
require "uri"
require "fluent/plugin/opentelemetry/constant"

class Fluent::Plugin::Opentelemetry::OAuth2Client
  # Test convenience: in production, Fluentd's config_section provides the same duck-typed interface.
  Config = Struct.new(:client_id, :client_secret, :token_url, :scope, keyword_init: true)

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
