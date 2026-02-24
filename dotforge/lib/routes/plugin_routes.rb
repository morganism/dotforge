# frozen_string_literal: true
# lib/routes/plugin_routes.rb
module DotForge
  module Routes
    module PluginRoutes
      FEATURE     = 'plugins'
      PRIORITY    = 30
      SOURCE_FILE = __FILE__

      def self.registered(app)
        app.get '/api/plugins' do
          json engine.plugins.status
        end

        app.post '/api/plugins/:name/enable' do
          plugin = engine.plugins[params[:name]]
          halt 404, json({ error: 'Plugin not found' }) unless plugin
          plugin.enable!
          json({ name: params[:name], enabled: true })
        end

        app.post '/api/plugins/:name/disable' do
          plugin = engine.plugins[params[:name]]
          halt 404, json({ error: 'Plugin not found' }) unless plugin
          plugin.disable!
          json({ name: params[:name], enabled: false })
        end

        app.post '/api/plugins/:name/toggle' do
          plugin = engine.plugins[params[:name]]
          halt 404, json({ error: 'Plugin not found' }) unless plugin
          plugin.enabled? ? plugin.disable! : plugin.enable!
          json({ name: params[:name], enabled: plugin.enabled? })
        end
      end
    end
  end
end
