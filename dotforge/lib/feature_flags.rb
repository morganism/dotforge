# frozen_string_literal: true
# lib/feature_flags.rb — Feature toggle system
#
# Feature flags are read from two sources (in priority order):
#   1. Runtime overrides in KV store  (key: "feature.{name}")
#   2. config YAML `features:` section
#
# Both the API and CLI can toggle flags at runtime. Changes in KV survive
# restarts. Config YAML changes require a reload (SIGHUP or API PUT /api/config).
#
# A flag that doesn't exist anywhere defaults to TRUE (safe default: features on).
# Set `default_off: [feature_name]` in config to flip that default.
#
# Each feature can gate:
#   - Sinatra routes (checked at registration AND request time)
#   - API endpoints   (404 returned with feature name if disabled)
#   - CLI commands    (graceful error with enable hint)

require 'singleton'

module DotForge
  class FeatureFlags
    include Singleton

    # Canonical list of known features
    KNOWN_FEATURES = %w[
      dashboard
      sync
      logs
      bootstrap
      tags
      config
      webhooks
      notifications
      plugins
      machines
      kv_store
      diff
      stream
      feature_flags
      rubox
      api_tokens
    ].freeze

    # Features that are OFF by default if not configured
    DEFAULT_OFF = %w[
      api_tokens
      rubox
    ].freeze

    def initialize
      @runtime_overrides = {}   # in-memory cache of KV overrides
      @config_flags      = {}   # from loaded YAML
      @db                = nil  # lazy — DB may not be ready yet
    end

    # ── Primary interface ─────────────────────────────────────────────────
    def enabled?(name)
      name = name.to_s

      # 1. In-memory runtime override (highest priority)
      return @runtime_overrides[name] unless @runtime_overrides[name].nil?

      # 2. KV store override (persisted runtime change)
      kv_val = kv_get("feature.#{name}")
      unless kv_val.nil?
        @runtime_overrides[name] = kv_val
        return kv_val
      end

      # 3. Config YAML
      return @config_flags[name] unless @config_flags[name].nil?

      # 4. Default
      !DEFAULT_OFF.include?(name)
    end

    alias_method :on?,  :enabled?
    alias_method :off?, ->(n) { !enabled?(n) }

    def disabled?(name) = !enabled?(name)

    # Enable a feature (runtime, persisted to KV)
    def enable!(name)
      set!(name, true)
    end

    # Disable a feature (runtime, persisted to KV)
    def disable!(name)
      set!(name, false)
    end

    # Toggle a feature
    def toggle!(name)
      enabled?(name) ? disable!(name) : enable!(name)
      enabled?(name)
    end

    # Reset to config/default (remove runtime override)
    def reset!(name)
      @runtime_overrides.delete(name.to_s)
      kv_delete("feature.#{name}")
    end

    # Load flags from config YAML `features:` section
    def load_config!(config_hash)
      flags = config_hash.fetch('features', {})
      @config_flags = flags.transform_keys(&:to_s).transform_values do |v|
        case v
        when true, 'true', 'on', 'yes', 1    then true
        when false, 'false', 'off', 'no', 0  then false
        else !!v
        end
      end
      # Invalidate runtime cache so KV is re-read on next check
      @runtime_overrides = {}
      self
    end

    # List all flags with their current state and source
    def all_flags
      all_names = (KNOWN_FEATURES + @config_flags.keys + @runtime_overrides.keys).uniq.sort
      all_names.map do |name|
        {
          name:    name,
          enabled: enabled?(name),
          source:  flag_source(name),
          known:   KNOWN_FEATURES.include?(name)
        }
      end
    end

    def to_h
      all_flags.each_with_object({}) { |f, h| h[f[:name]] = f[:enabled] }
    end

    # Guard block — yields if feature is enabled, returns 503 info hash if not
    def guard(name)
      if enabled?(name)
        yield
      else
        { error: "Feature '#{name}' is disabled", feature: name, enabled: false }
      end
    end

    # Sinatra helper — halt with 404 if feature disabled
    def require_feature!(name, sinatra_app)
      return if enabled?(name)
      sinatra_app.halt(404, JSON.generate({
        error:   "Feature '#{name}' is disabled",
        feature: name,
        hint:    "dotforge feature enable #{name}"
      }))
    end

    private

    def set!(name, value)
      name = name.to_s
      @runtime_overrides[name] = value
      kv_set("feature.#{name}", value)
      value
    end

    def flag_source(name)
      name = name.to_s
      return 'runtime' unless @runtime_overrides[name].nil?
      kv_val = kv_get("feature.#{name}")
      return 'kv_store' unless kv_val.nil?
      return 'config'   unless @config_flags[name].nil?
      'default'
    end

    def db
      return @db if @db
      require_relative 'db' unless defined?(DotForge::DB)
      @db = DotForge::DB.instance
    rescue
      nil
    end

    def kv_get(key)
      db&.kv_get(key)
    rescue
      nil
    end

    def kv_set(key, value)
      db&.kv_set(key, value)
    rescue
      nil
    end

    def kv_delete(key)
      db&.kv_delete(key)
    rescue
      nil
    end
  end

  # Convenience module — include in classes that need feature checks
  module FeatureGuard
    def feature_enabled?(name) = DotForge::FeatureFlags.instance.enabled?(name)
    def feature_disabled?(name) = DotForge::FeatureFlags.instance.disabled?(name)
  end
end
