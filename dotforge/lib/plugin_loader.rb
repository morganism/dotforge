# frozen_string_literal: true
# lib/plugin_loader.rb — Plugin discovery, loading, and event dispatch
require_relative 'db'

module DotForge
  class PluginLoader
    PLUGIN_DIRS = [
      File.join(File.dirname(__FILE__), 'plugins'),
      File.expand_path('~/.dotforge/plugins')
    ].freeze

    def initialize(config: {})
      @config  = config
      @plugins = {}
      @db      = DB.instance
    end

    def load_all(enabled_list = nil)
      PLUGIN_DIRS.each do |dir|
        next unless Dir.exist?(dir)
        Dir.glob(File.join(dir, '*_plugin.rb')).each do |file|
          load_plugin(file, enabled_list)
        end
      end
      @db.log(:info, 'plugins', "Loaded: #{@plugins.keys.join(', ')}")
      self
    end

    def [](name) = @plugins[name.to_s]
    def plugins  = @plugins.values
    def names    = @plugins.keys

    # Dispatch an event to all enabled plugins
    def emit(event, *args)
      @plugins.each_value do |plugin|
        next unless plugin.enabled?
        method = :"on_#{event}"
        plugin.send(method, *args) if plugin.respond_to?(method)
      rescue => e
        @db.log(:error, 'plugins', "Plugin #{plugin.name} error on #{event}: #{e.message}")
      end
    end

    def enable!(name)
      @plugins[name.to_s]&.enable!
    end

    def disable!(name)
      @plugins[name.to_s]&.disable!
    end

    def status
      @plugins.map do |name, plugin|
        { name: name, enabled: plugin.enabled?, class: plugin.class.name }
      end
    end

    private

    def load_plugin(file, enabled_list)
      require file
      klass_name = File.basename(file, '.rb')
                       .split('_').map(&:capitalize).join
      klass = DotForge::Plugins.const_get(klass_name)
      plugin_name = klass_name.downcase.sub('plugin', '')
      cfg  = @config.fetch(plugin_name, {})
      inst = klass.new(config: cfg)

      # Enable only if in enabled_list (nil means load all but disabled)
      inst.disable! if enabled_list && !enabled_list.include?(plugin_name)

      @plugins[plugin_name] = inst
      @db.log(:info, 'plugins', "Loaded plugin: #{plugin_name} (#{inst.enabled? ? 'enabled' : 'disabled'})")
    rescue => e
      @db.log(:warn, 'plugins', "Failed to load #{file}: #{e.message}")
    end
  end
end
