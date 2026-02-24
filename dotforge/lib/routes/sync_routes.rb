# frozen_string_literal: true
# lib/routes/sync_routes.rb
module DotForge
  module Routes
    module SyncRoutes
      FEATURE     = 'sync'
      PRIORITY    = 10
      SOURCE_FILE = __FILE__

      def self.registered(app)
        app.post '/api/sync/pull' do
          body  = JSON.parse(request.body.read) rescue {}
          files = body['files']
          json engine.pull_now!(files: files)
        end

        app.post '/api/sync/fetch' do
          json({ success: engine.monitor.fetch! })
        end

        app.get '/api/sync/history' do
          json db.sync_history(limit: params[:limit]&.to_i || 100).map { |r|
            r.merge('time' => Time.at(r['created_at']).iso8601)
          }
        end

        app.get '/api/diff' do
          file   = params[:file]
          branch = engine.monitor.current_branch
          cmd    = file ?
            "git -C #{engine.config.repo_path} diff origin/#{branch} -- #{file.shellescape} 2>&1" :
            "git -C #{engine.config.repo_path} diff origin/#{branch} 2>&1"
          json({ diff: `#{cmd}` })
        end
      end
    end
  end
end
