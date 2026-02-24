# frozen_string_literal: true
# lib/routes/core_routes.rb — Root PWA, SSE stream, global status
module DotForge
  module Routes
    module CoreRoutes
      PRIORITY    = 0   # Always first
      SOURCE_FILE = __FILE__

      def self.registered(app)
        app.get '/' do
          content_type :html
          erb :index
        end

        # ── SSE event stream ────────────────────────────────────────────────
        app.get '/stream' do
          halt(404, JSON.generate({ error: 'Feature stream disabled' })) if
            FeatureFlags.instance.disabled?('stream')

          content_type  'text/event-stream'
          headers 'Cache-Control'    => 'no-cache',
                  'X-Accel-Buffering'=> 'no',
                  'Connection'       => 'keep-alive'

          stream(:keep_open) do |out|
            out.write("event: connected\ndata: #{JSON.generate({ ts: Time.now.to_i })}\n\n")
            SyncEngine.add_subscriber(out)
            out.callback { SyncEngine.remove_subscriber(out) }
            out.errback  { SyncEngine.remove_subscriber(out) }
          end
        end

        # ── Status ──────────────────────────────────────────────────────────
        app.get '/api/status' do
          json({
            version:  DotForge::VERSION,
            engine:   engine.status,
            daemon:   DotForge::Daemon.status,
            features: FeatureFlags.instance.to_h,
            routes:   settings.route_loader&.route_info || []
          })
        end

        app.get '/api/git/status' do
          FeatureFlags.instance.require_feature!('sync', self)
          json engine.monitor.status
        end

        # ── Feature flags API ───────────────────────────────────────────────
        app.get '/api/features' do
          json FeatureFlags.instance.all_flags
        end

        app.post '/api/features/:name/enable' do
          FeatureFlags.instance.enable!(params[:name])
          json({ feature: params[:name], enabled: true })
        end

        app.post '/api/features/:name/disable' do
          FeatureFlags.instance.disable!(params[:name])
          json({ feature: params[:name], enabled: false })
        end

        app.post '/api/features/:name/reset' do
          FeatureFlags.instance.reset!(params[:name])
          current = FeatureFlags.instance.enabled?(params[:name])
          json({ feature: params[:name], enabled: current, source: 'default/config' })
        end

        # ── Health ──────────────────────────────────────────────────────────
        app.get '/api/health' do
          json({ ok: true, ts: Time.now.iso8601, version: DotForge::VERSION })
        end

        # ── Catch-all SPA fallback ───────────────────────────────────────────
        app.not_found do
          if request.path.start_with?('/api/')
            content_type :json
            json({ error: 'Not found', path: request.path })
          else
            content_type :html
            erb :index
          end
        end
      end
    end
  end
end
