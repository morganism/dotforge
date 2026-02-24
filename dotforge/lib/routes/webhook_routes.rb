# frozen_string_literal: true
# lib/routes/webhook_routes.rb — Outbound registry + inbound receiver
require_relative '../webhooks/registry'
require_relative '../webhooks/inbound'
require_relative '../webhooks/outbound'

module DotForge
  module Routes
    module WebhookRoutes
      FEATURE     = 'webhooks'
      PRIORITY    = 20
      SOURCE_FILE = __FILE__

      def self.registered(app)

        # ── Outbound: registry management ──────────────────────────────────
        app.get '/api/webhooks' do
          hooks = db.webhooks
          json hooks.map { |h|
            h.merge('events' => (JSON.parse(h['events']) rescue []))
          }
        end

        app.get '/api/webhooks/:id' do
          hook = db.conn.get_first_row('SELECT * FROM webhooks WHERE id = ?', params[:id].to_i)
          halt 404, json({ error: 'Not found' }) unless hook
          json hook.merge('events' => (JSON.parse(hook['events']) rescue []))
        end

        app.post '/api/webhooks' do
          body = JSON.parse(request.body.read) rescue {}
          halt 422, json({ error: 'name and url required' }) unless body['name'] && body['url']
          db.webhook_register(
            name:   body['name'],
            url:    body['url'],
            events: Array(body['events'] || ['*']),
            secret: body['secret'],
            active: body.fetch('active', true)
          )
          json({ success: true })
        end

        app.put '/api/webhooks/:id' do
          body = JSON.parse(request.body.read) rescue {}
          sets = []
          vals = []
          %w[name url secret active].each do |field|
            next unless body.key?(field)
            sets << "#{field} = ?"
            vals << body[field]
          end
          if body.key?('events')
            sets << 'events = ?'
            vals << JSON.generate(Array(body['events']))
          end
          halt 422, json({ error: 'Nothing to update' }) if sets.empty?
          vals << params[:id].to_i
          db.conn.execute("UPDATE webhooks SET #{sets.join(', ')} WHERE id = ?", vals)
          json({ success: true })
        end

        app.delete '/api/webhooks/:id' do
          db.conn.execute('UPDATE webhooks SET active = 0 WHERE id = ?', params[:id].to_i)
          json({ success: true })
        end

        # ── Outbound: test fire ─────────────────────────────────────────────
        app.post '/api/webhooks/:id/ping' do
          hook = db.conn.get_first_row('SELECT * FROM webhooks WHERE id = ?', params[:id].to_i)
          halt 404, json({ error: 'Not found' }) unless hook
          result = DotForge::Webhooks::Outbound.fire_one(hook, 'ping', {
            message: 'DotForge ping',
            ts:      Time.now.iso8601
          })
          json result
        end

        # ── Outbound: delivery logs ─────────────────────────────────────────
        app.get '/api/webhooks/:id/logs' do
          rows = db.conn.execute(
            'SELECT * FROM webhook_log WHERE webhook_id = ? ORDER BY created_at DESC LIMIT ?',
            [params[:id].to_i, params[:limit]&.to_i || 50]
          )
          json rows.map { |r| r.merge('time' => Time.at(r['created_at']).iso8601) }
        end

        # ── Event type registry ─────────────────────────────────────────────
        app.get '/api/webhooks/events' do
          json DotForge::Webhooks::Registry.all_events
        end

        # ── Inbound: receive third-party webhooks (GitHub, Stripe, etc.) ────
        # POST /api/inbound/:provider
        # Verifies signature, dispatches to registered inbound handlers
        app.post '/api/inbound/:provider' do
          provider = params[:provider]
          raw_body = request.body.read
          headers_h = request.env.select { |k, _| k.start_with?('HTTP_') }
                              .transform_keys { |k| k.sub(/^HTTP_/, '').downcase.tr('_', '-') }

          result = DotForge::Webhooks::Inbound.receive(
            provider: provider,
            body:     raw_body,
            headers:  headers_h,
            db:       db
          )

          status result[:status_code] || 200
          json result
        end

        # ── Inbound: list registered providers ──────────────────────────────
        app.get '/api/inbound/providers' do
          json DotForge::Webhooks::Inbound.providers
        end

        # ── Inbound: delivery log ────────────────────────────────────────────
        app.get '/api/inbound/log' do
          rows = db.conn.execute(
            'SELECT * FROM inbound_webhook_log ORDER BY created_at DESC LIMIT ?',
            [params[:limit]&.to_i || 100]
          ) rescue []
          json rows.map { |r| r.merge('time' => Time.at(r['created_at']).iso8601) }
        end
      end
    end
  end
end
