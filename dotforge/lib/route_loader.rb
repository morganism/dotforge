# frozen_string_literal: true
# lib/route_loader.rb — Pluggable Sinatra route discovery and registration
#
# Scans two directories for route modules:
#   1. lib/routes/           (built-in routes shipped with DotForge)
#   2. ~/.dotforge/routes/   (user/third-party custom routes)
#
# Each route file must define a module DotForge::Routes::<Name> that:
#   - Calls `FEATURE = 'feature_name'` to declare its gating flag (optional)
#   - Calls `PRIORITY = N` to control load order (default 100, lower = earlier)
#   - Is a valid Sinatra extension (defines `self.registered(app)` with routes)
#
# Template:
#   module DotForge::Routes::MyRoutes
#     FEATURE  = 'my_feature'   # optional — skipped if feature disabled
#     PRIORITY = 50             # optional — load order
#
#     def self.registered(app)
#       app.get '/api/my/thing' do
#         json({ hello: 'world' })
#       end
#     end
#   end

require_relative 'feature_flags'

module DotForge
  class RouteLoader
    BUILTIN_DIR  = File.join(File.dirname(__FILE__), 'routes')
    USER_DIR     = File.expand_path('~/.dotforge/routes')

    attr_reader :loaded, :skipped, :failed

    def initialize(app:)
      @app     = app
      @loaded  = []
      @skipped = []
      @failed  = []
      @flags   = FeatureFlags.instance
    end

    # Scan dirs, load files, register modules with app
    def load_all!
      candidates = collect_candidates
      candidates.each { |c| load_candidate(c) }
      log_summary
      self
    end

    def reload!
      # Re-scan user dir for new hot-loaded routes
      candidates = collect_candidates(dirs: [USER_DIR])
      candidates.each { |c| load_candidate(c) }
      self
    end

    def route_info
      @loaded.map do |mod|
        {
          name:     mod.name,
          feature:  mod.const_defined?(:FEATURE) ? mod.const_get(:FEATURE) : nil,
          priority: mod.const_defined?(:PRIORITY) ? mod.const_get(:PRIORITY) : 100,
          enabled:  true,
          source:   mod.const_defined?(:SOURCE) ? mod.const_get(:SOURCE) : 'builtin'
        }
      end
    end

    private

    def collect_candidates(dirs: nil)
      dirs ||= [BUILTIN_DIR, USER_DIR]
      files = []
      dirs.each do |dir|
        next unless Dir.exist?(dir)
        Dir.glob(File.join(dir, '*_routes.rb')).sort.each do |f|
          files << { path: f, source: dir == BUILTIN_DIR ? 'builtin' : 'user' }
        end
      end
      files
    end

    def load_candidate(candidate)
      path   = candidate[:path]
      source = candidate[:source]

      # Don't double-load
      return if @loaded.any? { |m| m.const_defined?(:SOURCE_FILE) && m.const_get(:SOURCE_FILE) == path }

      require path

      # Find the module that was just defined
      mod = find_module_for(path)
      unless mod
        @failed << { path: path, reason: 'Could not find module after require' }
        return
      end

      # Check feature flag
      if mod.const_defined?(:FEATURE)
        feature = mod.const_get(:FEATURE)
        unless @flags.enabled?(feature)
          @skipped << { path: path, feature: feature, module: mod.name }
          db_log(:debug, "Skipped route #{mod.name} — feature '#{feature}' disabled")
          return
        end
      end

      # Register with Sinatra app
      @app.register(mod)
      @loaded << mod
      db_log(:info, "Loaded route module: #{mod.name} [#{source}]")
    rescue LoadError, SyntaxError => e
      @failed << { path: path, reason: e.message }
      db_log(:error, "Route load error #{path}: #{e.message}")
    rescue => e
      @failed << { path: path, reason: e.message }
      db_log(:error, "Route register error #{path}: #{e.message}")
    end

    def find_module_for(path)
      # Convert filename to expected module name: foo_bar_routes.rb → FooBarRoutes
      basename  = File.basename(path, '.rb')
      mod_name  = basename.split('_').map(&:capitalize).join
      full_name = "DotForge::Routes::#{mod_name}"

      begin
        Object.const_get(full_name)
      rescue NameError
        # Try the Routes namespace directly
        DotForge::Routes.constants.map { |c| DotForge::Routes.const_get(c) }
                        .find { |m| m.is_a?(Module) }
      end
    end

    def log_summary
      db_log(:info, "Routes: #{@loaded.size} loaded, #{@skipped.size} skipped (feature-gated), #{@failed.size} failed")
      @failed.each { |f| db_log(:warn, "  Failed: #{f[:path]} — #{f[:reason]}") }
    end

    def db_log(level, msg)
      DotForge::DB.instance.log(level, 'route_loader', msg) if defined?(DotForge::DB)
    rescue
      $stderr.puts "[route_loader] #{level.upcase}: #{msg}"
    end
  end

  # Namespace for all route modules
  module Routes; end
end
