# frozen_string_literal: true
# lib/routes/bootstrap_routes.rb
module DotForge
  module Routes
    module BootstrapRoutes
      FEATURE     = 'bootstrap'
      PRIORITY    = 20
      SOURCE_FILE = __FILE__

      def self.registered(app)
        app.get '/api/bootstrap/steps' do
          bm = BootstrapManager.new(config: engine.config.config)
          json bm.steps
        end

        app.post '/api/bootstrap/run' do
          body    = JSON.parse(request.body.read) rescue {}
          dry_run = body.fetch('dry_run', false)

          content_type 'text/event-stream'
          headers 'Cache-Control' => 'no-cache'

          stream do |out|
            bm = BootstrapManager.new(config: engine.config.config)
            bm.run!(dry_run: dry_run) do |result|
              out.write("data: #{JSON.generate(result)}\n\n")
            end
            out.write("data: #{JSON.generate({ done: true, summary: bm.status })}\n\n")
          end
        end
      end
    end
  end
end
