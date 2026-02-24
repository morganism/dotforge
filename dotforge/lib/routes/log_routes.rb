# frozen_string_literal: true
# lib/routes/log_routes.rb
module DotForge
  module Routes
    module LogRoutes
      FEATURE     = 'logs'
      PRIORITY    = 10
      SOURCE_FILE = __FILE__

      def self.registered(app)
        app.get '/api/logs' do
          rows = db.logs(
            limit:     params[:limit]&.to_i || 200,
            level:     params[:level],
            component: params[:component],
            since:     params[:since]&.to_i
          )
          json rows.map { |r|
            r.merge('meta' => r['meta'] ? (JSON.parse(r['meta']) rescue nil) : nil,
                    'time' => Time.at(r['created_at']).iso8601)
          }
        end

        app.delete '/api/logs' do
          days = params[:days]&.to_i || 30
          db.log_purge(older_than_days: days)
          json({ message: "Purged logs older than #{days} days" })
        end
      end
    end
  end
end
