# frozen_string_literal: true
# lib/plugins/base_plugin.rb — Plugin base class
module DotForge
  module Plugins
    class Base
      attr_reader :name, :config, :db

      def initialize(config: {})
        @config  = config
        @db      = DB.instance
        @enabled = true
      end

      # Lifecycle hooks — override in subclass
      def on_remote_changed(files) = nil
      def on_local_changed(files)  = nil
      def on_sync_complete(result) = nil
      def on_bootstrap(step)       = nil
      def on_error(error)          = nil
      def on_tag(tag_name)         = nil

      def enabled? = @enabled
      def enable!  = (@enabled = true)
      def disable! = (@enabled = false)

      def name
        self.class.name.split('::').last.downcase
      end

      def log(level, msg)
        @db.log(level, "plugin:#{name}", msg)
      end
    end
  end
end
