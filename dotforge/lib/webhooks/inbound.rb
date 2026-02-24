# frozen_string_literal: true
# lib/webhooks/inbound.rb — Inbound webhook receiver and dispatcher
#
# Third parties (GitHub, Stripe, Slack, custom) POST to:
#   POST /api/inbound/:provider
#
# Inbound handlers are registered via:
#   DotForge::Webhooks::Inbound.register('myprovider') do |event|
#     # event = { provider:, type:, payload:, headers:, verified: }
#   end
#
# Built-in providers: github, stripe, slack, custom

require 'openssl'
require 'json'
require 'time'

module DotForge
  module Webhooks
    module Inbound
      @handlers = {}  # provider_name => [callable, ...]

      class << self
        # Register a handler for a provider
        # handler receives: { provider:, type:, payload:, headers:, verified:, raw: }
        def register(provider, &block)
          @handlers[provider.to_s] ||= []
          @handlers[provider.to_s] << block
        end

        def providers
          (VERIFIERS.keys + @handlers.keys).uniq.sort.map do |p|
            {
              name:         p,
              has_verifier: VERIFIERS.key?(p),
              has_handler:  @handlers.key?(p)
            }
          end
        end

        # Main receive entrypoint — called from route
        def receive(provider:, body:, headers:, db: nil)
          provider = provider.to_s.downcase

          # 1. Parse body
          payload = JSON.parse(body) rescue { raw: body }

          # 2. Determine event type
          event_type = extract_event_type(provider, headers, payload)

          # 3. Verify signature
          verified, verify_error = verify_signature(provider, body, headers, db)

          # 4. Log inbound
          log_inbound(db, provider, event_type, verified, body.size)

          unless verified
            return {
              success:     false,
              status_code: 401,
              error:       "Signature verification failed: #{verify_error}",
              provider:    provider,
              event:       event_type
            }
          end

          # 5. Dispatch to registered handlers
          event_obj = {
            provider: provider,
            type:     event_type,
            payload:  payload,
            headers:  headers,
            verified: verified,
            raw:      body,
            ts:       Time.now.iso8601
          }

          dispatch(provider, event_obj)

          # 6. Fire internal sync if it's a dotfiles-related push
          if provider == 'github' && event_type == 'push'
            handle_github_push(payload, db)
          end

          { success: true, status_code: 200, provider: provider, event: event_type, received: true }
        end

        private

        # ── Signature verifiers by provider ──────────────────────────────
        VERIFIERS = {
          'github' => lambda { |body, headers, secret|
            sig = headers['x-hub-signature-256']
            return [false, 'Missing signature'] unless sig
            expected = "sha256=#{OpenSSL::HMAC.hexdigest('SHA256', secret.to_s, body)}"
            [secure_compare(sig, expected), sig == expected ? nil : 'Signature mismatch']
          },
          'stripe' => lambda { |body, headers, secret|
            # Stripe uses timestamp + signature Stripe-Signature: t=...,v1=...
            sig_header = headers['stripe-signature']
            return [false, 'Missing Stripe-Signature'] unless sig_header
            parts = sig_header.split(',').map { |p| p.split('=', 2) }.to_h
            ts    = parts['t']
            v1    = parts['v1']
            return [false, 'Invalid Stripe-Signature format'] unless ts && v1
            payload = "#{ts}.#{body}"
            expected = OpenSSL::HMAC.hexdigest('SHA256', secret.to_s, payload)
            [secure_compare(v1, expected), nil]
          },
          'slack' => lambda { |body, headers, secret|
            ts  = headers['x-slack-request-timestamp']
            sig = headers['x-slack-signature']
            return [false, 'Missing Slack headers'] unless ts && sig
            # Reject if timestamp is >5 min old (replay protection)
            return [false, 'Stale timestamp'] if (Time.now.to_i - ts.to_i).abs > 300
            base     = "v0:#{ts}:#{body}"
            expected = "v0=#{OpenSSL::HMAC.hexdigest('SHA256', secret.to_s, base)}"
            [secure_compare(sig, expected), nil]
          },
          'custom' => lambda { |body, headers, secret|
            sig = headers['x-dotforge-signature'] || headers['x-signature'] || headers['x-hub-signature-256']
            return [true, nil] unless secret && !secret.empty?  # no secret = unverified but accepted
            return [false, 'Missing signature'] unless sig
            clean_sig = sig.sub(/^sha256=/, '')
            expected  = OpenSSL::HMAC.hexdigest('SHA256', secret.to_s, body)
            [secure_compare(clean_sig, expected), nil]
          }
        }.freeze

        def verify_signature(provider, body, headers, db)
          verifier = VERIFIERS[provider] || VERIFIERS['custom']

          # Look up provider secret from DB
          secret = fetch_provider_secret(provider, db)

          # If no secret configured, skip verification (return true with warning)
          if secret.nil? || secret.empty?
            return [true, nil] if provider == 'custom'
            # For known providers, require secret
            return [false, "No secret configured for #{provider}"]
          end

          verifier.call(body, headers, secret)
        rescue => e
          [false, "Verification error: #{e.message}"]
        end

        def fetch_provider_secret(provider, db)
          return nil unless db
          db.kv_get("inbound.secret.#{provider}") rescue nil
        end

        def extract_event_type(provider, headers, payload)
          case provider
          when 'github'
            headers['x-github-event'] || 'unknown'
          when 'stripe'
            payload['type'] || payload.dig('data', 'object', 'object') || 'unknown'
          when 'slack'
            payload['type'] || payload.dig('event', 'type') || 'unknown'
          else
            headers['x-event-type'] || payload['event'] || payload['type'] || 'custom'
          end
        end

        def dispatch(provider, event_obj)
          # Registered handlers for this provider
          handlers = @handlers[provider] || @handlers['*'] || []
          handlers.each do |handler|
            handler.call(event_obj)
          rescue => e
            $stderr.puts "[inbound] Handler error for #{provider}: #{e.message}"
          end
        end

        def handle_github_push(payload, db)
          # If the push is to the dotfiles repo, trigger a sync notification
          return unless db
          repo = payload['repository']&.dig('full_name') || ''
          branch = payload['ref']&.sub('refs/heads/', '') || ''

          db.log(:info, 'webhooks.inbound', "GitHub push: #{repo} #{branch}")

          # Fire internal engine notification via SSE
          begin
            DotForge::SyncEngine::SSE_SUBSCRIBERS.each do |sub|
              sub.write("event: github_push\ndata: #{JSON.generate({ repo: repo, branch: branch })}\n\n")
            rescue; end
          rescue
            nil
          end
        end

        def log_inbound(db, provider, event_type, verified, body_size)
          return unless db
          begin
            db.conn.execute(
              'INSERT OR IGNORE INTO inbound_webhook_log (provider, event_type, verified, body_size, created_at) VALUES (?, ?, ?, ?, ?)',
              [provider, event_type, verified ? 1 : 0, body_size, Time.now.to_i]
            )
          rescue
            nil
          end
        end

        def secure_compare(a, b)
          return false unless a.bytesize == b.bytesize
          l = a.unpack('C*')
          r = b.unpack('C*')
          l.zip(r).reduce(0) { |s, (x, y)| s | (x ^ y) }.zero?
        end
      end

      # ── Register default handlers ─────────────────────────────────────────
      register('github') do |event|
        DotForge::DB.instance.log(:info, 'webhooks.inbound.github',
          "#{event[:type]}: #{event[:payload]['repository']&.dig('full_name') || '?'}")
      rescue; end

      register('stripe') do |event|
        DotForge::DB.instance.log(:info, 'webhooks.inbound.stripe', "Event: #{event[:type]}")
      rescue; end
    end
  end
end
