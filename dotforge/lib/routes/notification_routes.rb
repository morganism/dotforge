# frozen_string_literal: true
# lib/routes/notification_routes.rb
module DotForge
  module Routes
    module NotificationRoutes
      FEATURE     = 'notifications'
      PRIORITY    = 10
      SOURCE_FILE = __FILE__

      def self.registered(app)
        app.get '/api/notifications' do
          rows = db.notifications(status: params[:status], limit: params[:limit]&.to_i || 100)
          json rows.map { |r|
            r.merge('meta'    => r['meta'] ? (JSON.parse(r['meta']) rescue nil) : nil,
                    'created' => Time.at(r['created_at']).iso8601)
          }
        end

        app.post '/api/notifications/:id/action' do
          body   = JSON.parse(request.body.read) rescue {}
          action = body['action'] || 'Cancel'
          db.notification_update(params[:id].to_i, status: 'resolved', action: action)
          json({ success: true, action: action })
        end
      end
    end
  end
end
