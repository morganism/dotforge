# frozen_string_literal: true
# lib/routes/rubox_routes.rb — Ruby WASM playground proxy/info
# Feature: rubox — DEFAULT OFF. Enable with:
#   dotforge feature enable rubox
#   or in config: features: { rubox: true }
module DotForge
  module Routes
    module RuboxRoutes
      FEATURE     = 'rubox'
      PRIORITY    = 90
      SOURCE_FILE = __FILE__

      def self.registered(app)
        app.get '/api/rubox/status' do
          json({
            enabled:     true,
            provider:    'rubox.vercel.app',
            type:        'ruby-wasm',
            description: 'Client-side Ruby interpreter via WebAssembly',
            url:         'https://rubox.vercel.app/',
            limitations: %w[experimental large_load limited_io no_filesystem]
          })
        end
      end
    end
  end
end
