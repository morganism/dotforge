# frozen_string_literal: true
# lib/routes/config_routes.rb
module DotForge
  module Routes
    module ConfigRoutes
      FEATURE     = 'config'
      PRIORITY    = 10
      SOURCE_FILE = __FILE__

      def self.registered(app)
        app.get '/api/config' do
          content_type 'application/yaml'
          engine.config.to_yaml_string
        end

        app.put '/api/config' do
          yaml = request.body.read
          begin
            engine.config.save!(yaml)
            # Reload feature flags from new config
            FeatureFlags.instance.load_config!(engine.config.config)
            json({ success: true, message: 'Config saved and reloaded' })
          rescue => e
            status 422
            json({ success: false, error: e.message })
          end
        end

        app.get '/api/config/validate' do
          yaml = params[:yaml] || request.body.read
          begin
            YAML.safe_load(yaml || '', permitted_classes: [Symbol, Regexp])
            json({ valid: true })
          rescue => e
            json({ valid: false, error: e.message })
          end
        end
      end
    end
  end
end
