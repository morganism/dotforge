# frozen_string_literal: true
# lib/webhooks/outbound.rb — Outbound webhook delivery
require 'faraday'
require 'faraday/retry'
require 'json'
require 'openssl'
require 'time'

module DotForge
  module Webhooks
    class Outbound
      TIMEOUT        = 10
      MAX_RETRIES    = 2
      RETRY_INTERVAL = 2

      # Fire an event to all registered subscribers
      def self.fire(event, payload, db: nil)
        db ||= DotForge::DB.instance rescue nil
        return unless db

        hooks = db.webhooks(event: event)
        return if hooks.empty?

        results = hooks.map { |hook| fire_one(hook, event, payload, db: db) }
        results
      end

      # Fire to a single webhook — returns result hash
      def self.fire_one(hook, event, payload, db: nil)
        db ||= DotForge::DB.instance rescue nil
        body = build_body(event, payload)
        uri  = hook.is_a?(Hash) ? hook['url'] : hook[:url]
        secret = hook.is_a?(Hash) ? hook['secret'] : hook[:secret]
        hook_id = hook.is_a?(Hash) ? hook['id'] : hook[:id]

        conn = build_faraday(uri)

        headers = {
          'Content-Type'       => 'application/json',
          'User-Agent'         => "DotForge/#{DotForge::VERSION}",
          'X-DotForge-Event'   => event.to_s,
          'X-DotForge-Delivery'=> SecureRandom.hex(16)
        }

        if secret && !secret.to_s.empty?
          sig = OpenSSL::HMAC.hexdigest('SHA256', secret.to_s, body)
          headers['X-DotForge-Signature-256'] = "sha256=#{sig}"
          # Also provide GitHub-style header for convenience
          headers['X-Hub-Signature-256'] = "sha256=#{sig}"
        end

        begin
          resp = conn.post do |req|
            req.url       uri
            req.headers.merge!(headers)
            req.body      = body
            req.options.timeout      = TIMEOUT
            req.options.open_timeout = 5
          end

          result = {
            success:     resp.success?,
            status_code: resp.status,
            hook_id:     hook_id,
            event:       event,
            response:    resp.body.to_s[0..500]
          }
        rescue Faraday::TimeoutError => e
          result = { success: false, status_code: 0, hook_id: hook_id, event: event, response: "Timeout: #{e.message}" }
        rescue Faraday::ConnectionFailed => e
          result = { success: false, status_code: 0, hook_id: hook_id, event: event, response: "Connection failed: #{e.message}" }
        rescue => e
          result = { success: false, status_code: 0, hook_id: hook_id, event: event, response: "Error: #{e.message}" }
        end

        # Log delivery
        if db && hook_id
          db.webhook_log(
            webhook_id: hook_id,
            event:      event.to_s,
            status:     result[:status_code],
            response:   result[:response]
          )
        end

        result
      end

      private

      def self.build_body(event, payload)
        JSON.generate({
          event:     event.to_s,
          timestamp: Time.now.iso8601,
          dotforge: {
            version: DotForge::VERSION,
            host:    Socket.gethostname
          },
          payload: payload
        })
      rescue
        JSON.generate({ event: event.to_s, timestamp: Time.now.iso8601, payload: payload.to_s })
      end

      def self.build_faraday(uri)
        Faraday.new do |f|
          f.request :retry, max: MAX_RETRIES, interval: RETRY_INTERVAL,
                    retry_statuses: [429, 500, 502, 503, 504],
                    methods: [:post]
          f.adapter Faraday.default_adapter
        end
      end
    end
  end
end
