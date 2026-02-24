# frozen_string_literal: true
# lib/api_client.rb — Faraday HTTP client for CLI → daemon communication
#
# Modelled on GitHub CLI / Stripe CLI patterns:
#   - Rich error messages with hint text
#   - Automatic JSON parsing
#   - Streaming SSE support
#   - Auth via Bearer token (when api_tokens feature enabled)
#   - Retry with backoff on 5xx

require 'faraday'
require 'faraday/retry'
require 'json'
require 'time'

module DotForge
  class APIClient
    class Error < StandardError
      attr_reader :status, :body

      def initialize(msg, status: nil, body: nil)
        super(msg)
        @status = status
        @body   = body
      end
    end

    class NotRunningError < Error; end
    class AuthError        < Error; end
    class FeatureError     < Error; end

    DEFAULT_HOST    = '127.0.0.1'
    DEFAULT_PORT    = 4567
    DEFAULT_TIMEOUT = 30

    attr_reader :host, :port, :base_url

    def initialize(host: nil, port: nil, token: nil, timeout: DEFAULT_TIMEOUT)
      @host    = host || ENV.fetch('DOTFORGE_HOST', DEFAULT_HOST)
      @port    = (port || ENV.fetch('DOTFORGE_PORT', DEFAULT_PORT)).to_i
      @token   = token || ENV['DOTFORGE_TOKEN']
      @timeout = timeout
      @base    = "http://#{@host}:#{@port}"
    end

    # ── HTTP verbs ────────────────────────────────────────────────────────
    def get(path, params: {})
      request(:get, path, params: params)
    end

    def post(path, body: {}, params: {})
      request(:post, path, body: body, params: params)
    end

    def put(path, body:, params: {})
      request(:put, path, body: body, params: params)
    end

    def delete(path, params: {})
      request(:delete, path, params: params)
    end

    # Raw text PUT (for config YAML)
    def put_text(path, text)
      resp = conn.put(path) do |req|
        req.headers['Content-Type'] = 'text/plain'
        req.body = text
      end
      handle_response(resp)
    end

    # ── Daemon check ──────────────────────────────────────────────────────
    def ping
      get('/api/health')
      true
    rescue Faraday::ConnectionFailed, Faraday::TimeoutError
      false
    rescue Error
      false
    end

    def assert_running!
      unless ping
        raise NotRunningError.new(
          "DotForge daemon is not running.\n" \
          "  Start it with: dotforge daemon start\n" \
          "  Or run in foreground: dotforge daemon start --foreground",
          status: 0
        )
      end
    end

    # ── Convenience wrappers ──────────────────────────────────────────────
    def status               = get('/api/status')
    def git_status           = get('/api/git/status')
    def health               = get('/api/health')
    def features             = get('/api/features')
    def logs(**params)       = get('/api/logs', params: params.compact)
    def notifications(**p)   = get('/api/notifications', params: p.compact)
    def sync_history(**p)    = get('/api/sync/history', params: p.compact)
    def machines             = get('/api/machines')
    def plugins              = get('/api/plugins')
    def tags(**p)            = get('/api/tags', params: p.compact)
    def webhooks             = get('/api/webhooks')
    def config               = get('/api/config')

    def pull(files: nil)     = post('/api/sync/pull', body: files ? { files: files } : {})
    def fetch!               = post('/api/sync/fetch')
    def diff(file: nil)      = get('/api/diff', params: { file: file }.compact)

    def feature_enable(name)  = post("/api/features/#{name}/enable")
    def feature_disable(name) = post("/api/features/#{name}/disable")
    def feature_reset(name)   = post("/api/features/#{name}/reset")

    def create_tag(comment: nil, prefix: 'dotforge')
      post('/api/tags', body: { comment: comment, prefix: prefix }.compact)
    end

    def push_tags = post('/api/tags/push')

    def save_config(yaml)    = put_text('/api/config', yaml)

    def plugin_toggle(name)  = post("/api/plugins/#{name}/toggle")
    def plugin_enable(name)  = post("/api/plugins/#{name}/enable")
    def plugin_disable(name) = post("/api/plugins/#{name}/disable")

    def webhook_add(name:, url:, events: ['*'], secret: nil)
      post('/api/webhooks', body: { name: name, url: url, events: events, secret: secret }.compact)
    end

    def webhook_delete(id)   = delete("/api/webhooks/#{id}")
    def webhook_ping(id)     = post("/api/webhooks/#{id}/ping")
    def webhook_logs(id, limit: 50) = get("/api/webhooks/#{id}/logs", params: { limit: limit })

    def bootstrap_steps      = get('/api/bootstrap/steps')

    def kv_get(key)          = get("/api/kv/#{URI.encode_www_form_component(key)}")
    def kv_set(key, value)   = put("/api/kv/#{URI.encode_www_form_component(key)}", body: { value: value })
    def kv_delete(key)       = delete("/api/kv/#{URI.encode_www_form_component(key)}")

    private

    def request(method, path, body: nil, params: {})
      response = conn.send(method, path) do |req|
        req.params.merge!(params) if params.any?
        if body
          req.headers['Content-Type'] = 'application/json'
          req.body = JSON.generate(body)
        end
        req.options.timeout      = @timeout
        req.options.open_timeout = 5
      end
      handle_response(response)
    rescue Faraday::ConnectionFailed, Errno::ECONNREFUSED
      raise NotRunningError.new("Cannot connect to DotForge daemon at #{@base}\nRun: dotforge daemon start")
    rescue Faraday::TimeoutError
      raise Error.new("Request timed out (#{@timeout}s)")
    end

    def handle_response(resp)
      body = resp.body
      ct   = resp.headers['content-type'] || ''

      parsed = if ct.include?('json') || ct.include?('yaml')
        ct.include?('yaml') ? body : (JSON.parse(body) rescue body)
      else
        body
      end

      case resp.status
      when 200..299
        parsed
      when 401, 403
        raise AuthError.new("Authentication failed (#{resp.status})", status: resp.status, body: parsed)
      when 404
        # Feature-disabled 404
        if parsed.is_a?(Hash) && parsed['feature']
          raise FeatureError.new(
            "Feature '#{parsed['feature']}' is disabled.\nEnable with: dotforge feature enable #{parsed['feature']}",
            status: 404, body: parsed
          )
        end
        raise Error.new("Not found: #{parsed.is_a?(Hash) ? parsed['error'] : parsed}", status: 404, body: parsed)
      when 422
        msg = parsed.is_a?(Hash) ? (parsed['error'] || parsed.inspect) : parsed.to_s
        raise Error.new("Validation error: #{msg}", status: 422, body: parsed)
      when 500..599
        raise Error.new("Server error #{resp.status}", status: resp.status, body: parsed)
      else
        raise Error.new("Unexpected status #{resp.status}", status: resp.status, body: parsed)
      end
    end

    def conn
      @conn ||= Faraday.new(url: @base) do |f|
        f.request :retry,
          max:             2,
          interval:        0.5,
          retry_statuses:  [429, 500, 502, 503, 504],
          methods:         %i[get]
        f.headers['User-Agent']    = "DotForge-CLI/#{DotForge::VERSION}"
        f.headers['Accept']        = 'application/json'
        f.headers['Authorization'] = "Bearer #{@token}" if @token
        f.adapter Faraday.default_adapter
      end
    end
  end
end
