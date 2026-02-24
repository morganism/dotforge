# frozen_string_literal: true
# dotforge.rb — DotForge Sinatra application (viewer layer)
#
# This file is thin. All routes live in lib/routes/*_routes.rb and are
# discovered + registered by RouteLoader. Feature flags gate each route
# module at load time and again at request time.

require 'sinatra/base'
require 'sinatra/json'
require 'json'
require 'yaml'
require 'time'
require 'tempfile'
require 'socket'

$LOAD_PATH.unshift(File.join(File.dirname(__FILE__), 'lib'))

require_relative 'lib/db'
require_relative 'lib/feature_flags'
require_relative 'lib/notifier'
require_relative 'lib/config_manager'
require_relative 'lib/git_monitor'
require_relative 'lib/bootstrap_manager'
require_relative 'lib/tagger'
require_relative 'lib/plugin_loader'
require_relative 'lib/sync_engine'
require_relative 'lib/daemon'
require_relative 'lib/route_loader'

module DotForge
  VERSION = '2.0.0'

  class App < Sinatra::Base
    configure do
      set :root,          File.dirname(__FILE__)
      set :views,         File.join(File.dirname(__FILE__), 'views')
      set :public_folder, File.join(File.dirname(__FILE__), 'public')
      set :bind,          ENV.fetch('DOTFORGE_HOST', '127.0.0.1')
      set :port,          ENV.fetch('DOTFORGE_PORT', 4567).to_i
      set :server,        'puma'
      set :route_loader,  nil
      enable  :logging
      enable  :static
      disable :show_exceptions
    end

    configure :production do
      disable :dump_errors
    end

    # ── Engine singleton ────────────────────────────────────────────────────
    def self.engine
      @engine ||= begin
        cfg_path = ENV['DOTFORGE_CONFIG']
        eng = SyncEngine.new(config_path: cfg_path)
        FeatureFlags.instance.load_config!(eng.config.config)
        eng.start
        eng
      end
    end

    # ── Boot routes ─────────────────────────────────────────────────────────
    def self.load_routes!
      loader = RouteLoader.new(app: self)
      loader.load_all!
      set :route_loader, loader
      loader
    end

    # ── Helpers ─────────────────────────────────────────────────────────────
    helpers do
      def engine   = self.class.engine
      def db       = DotForge::DB.instance
      def features = DotForge::FeatureFlags.instance

      def require_feature(name)
        features.require_feature!(name, self)
      end

      def json_body
        JSON.parse(request.body.read) rescue {}
      end
    end

    before do
      content_type :json if request.path.start_with?('/api/')
      db.machine_upsert(
        hostname: (Socket.gethostname rescue 'unknown'),
        os:       RUBY_PLATFORM =~ /darwin/ ? 'macOS' : 'Linux',
        arch:     RUBY_PLATFORM
      ) rescue nil
    end

    error Sinatra::NotFound do
      if request.path.start_with?('/api/')
        content_type :json
        JSON.generate({ error: 'Not found', path: request.path })
      else
        content_type :html
        erb :index
      end
    end

    error do |e|
      content_type :json
      JSON.generate({ error: e.message })
    end
  end

  App.engine
  App.load_routes!
end

if $PROGRAM_NAME == __FILE__
  DotForge::App.run!
end
