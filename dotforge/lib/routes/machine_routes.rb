# frozen_string_literal: true
# lib/routes/machine_routes.rb
module DotForge
  module Routes
    module MachineRoutes
      FEATURE     = 'machines'
      PRIORITY    = 30
      SOURCE_FILE = __FILE__

      def self.registered(app)
        app.get '/api/machines' do
          json db.machines.map { |r|
            r.merge('last_seen_human' => r['last_seen'] ? Time.at(r['last_seen']).iso8601 : nil)
          }
        end
      end
    end
  end
end

# ─────────────────────────────────────────────────────────────────────────────

# lib/routes/kv_routes.rb — in same file for brevity
module DotForge
  module Routes
    module KvRoutes
      FEATURE     = 'kv_store'
      PRIORITY    = 30
      SOURCE_FILE = __FILE__

      def self.registered(app)
        app.get '/api/kv' do
          prefix = params[:prefix]
          json({ keys: db.kv_keys(prefix: prefix) })
        end

        app.get '/api/kv/:key' do
          begin
            val = db.kv_get(params[:key])
            json({ key: params[:key], value: val })
          rescue
            status 404
            json({ error: 'Not found' })
          end
        end

        app.put '/api/kv/:key' do
          body = JSON.parse(request.body.read) rescue {}
          db.kv_set(params[:key], body['value'], ttl: body['ttl'])
          json({ success: true })
        end

        app.delete '/api/kv/:key' do
          db.kv_delete(params[:key])
          json({ success: true })
        end
      end
    end
  end
end
