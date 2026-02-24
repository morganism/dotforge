# frozen_string_literal: true
# lib/config_manager.rb — YAML config parser + rules engine
require 'yaml'
require 'fileutils'
require_relative 'db'

module DotForge
  class ConfigManager
    DEFAULT_CONFIG_PATH = File.expand_path('~/.dotforge/dotforge.yml')
    EXAMPLE_CONFIG_PATH = File.join(File.dirname(__dir__), 'config', 'dotforge.yml')

    attr_reader :config, :path

    def initialize(path: nil)
      @path = path || DEFAULT_CONFIG_PATH
      ensure_config_exists!
      reload!
    end

    def reload!
      @config = YAML.safe_load_file(@path, permitted_classes: [Symbol, Regexp]) || {}
      DB.instance.log(:info, 'config', "Loaded config from #{@path}")
      self
    end

    def [](key) = @config[key.to_s]

    def dig(*keys) = @config.dig(*keys.map(&:to_s))

    # ── Rules Engine ──────────────────────────────────────────────────────────
    # Given a file path and context, return the applicable policy
    # Returns hash: { auto_sync:, requires_approval:, notify_only:, suppressed: }
    def policy_for(file_path, context: {})
      rules = @config.fetch('rules', [])
      matched = rules.find { |r| rule_matches?(r, file_path, context) }

      if matched
        {
          auto_sync:          !!matched['auto_sync'],
          requires_approval:  !!matched['requires_approval'],
          notify_only:        !!matched['notify_only'],
          approval_after:     (matched['approval_after'] || 0).to_i,
          suppressed:         !!matched['suppressed'],
          rule_name:          matched['name'] || 'unnamed'
        }
      else
        default_policy
      end
    end

    # Check if a machine/os/day/time combo is in scope for monitoring
    def in_scope?(context = {})
      scope = @config.fetch('scope', {})
      return true if scope.empty?

      checks = []
      checks << hostname_match?(scope['machines'])    if scope['machines']
      checks << os_match?(scope['os'])                if scope['os']
      checks << day_match?(scope['days'])             if scope['days']
      checks << time_in_window?(scope['times'])       if scope['times']
      checks.all?
    end

    def watched_entries
      @config.fetch('watch', []).map do |entry|
        normalise_watch_entry(entry)
      end
    end

    def repo_path
      @config.dig('git', 'repo') ||
        File.expand_path('~/dotfiles')
    end

    def to_yaml_string
      YAML.dump(@config)
    end

    def save!(new_yaml)
      parsed = YAML.safe_load(new_yaml, permitted_classes: [Symbol, Regexp])
      raise ArgumentError, 'Invalid YAML' unless parsed.is_a?(Hash)
      File.write(@path, new_yaml)
      reload!
    end

    private

    def default_policy
      {
        auto_sync:         false,
        requires_approval: true,
        notify_only:       false,
        approval_after:    0,
        suppressed:        false,
        rule_name:         'default'
      }
    end

    def rule_matches?(rule, file_path, context)
      # Match on file patterns
      if rule['files']
        patterns = Array(rule['files'])
        return false unless patterns.any? { |p| file_matches?(file_path, p) }
      end

      if rule['dirs']
        dirs = Array(rule['dirs'])
        return false unless dirs.any? { |d| file_path.start_with?(File.expand_path(d)) }
      end

      if rule['regex']
        return false unless Regexp.new(rule['regex']).match?(file_path)
      end

      # Contextual filters
      if rule['machines']
        return false unless hostname_match?(rule['machines'])
      end

      if rule['os']
        return false unless os_match?(rule['os'])
      end

      if rule['days']
        return false unless day_match?(rule['days'])
      end

      if rule['times']
        return false unless time_in_window?(rule['times'])
      end

      true
    end

    def file_matches?(path, pattern)
      if pattern.start_with?('~') || pattern.start_with?('/')
        File.fnmatch(File.expand_path(pattern), path, File::FNM_PATHNAME | File::FNM_DOTMATCH)
      else
        File.fnmatch(pattern, File.basename(path), File::FNM_DOTMATCH) ||
          File.fnmatch("**/#{pattern}", path, File::FNM_PATHNAME | File::FNM_DOTMATCH)
      end
    end

    def hostname_match?(machines)
      Array(machines).any? do |m|
        m == '*' || m.downcase == Socket.gethostname.downcase
      end
    rescue
      true
    end

    def os_match?(os_list)
      current = case RUBY_PLATFORM
                when /darwin/i  then 'macos'
                when /linux/i   then 'linux'
                else 'unknown'
                end
      Array(os_list).any? { |o| o.to_s.downcase == current }
    end

    def day_match?(days)
      today = Time.now.strftime('%A').downcase
      Array(days).map(&:downcase).any? { |d| d == today || d == 'all' || d == '*' }
    end

    def time_in_window?(times)
      now = Time.now
      Array(times).any? do |window|
        start_str, end_str = window.split('-').map(&:strip)
        t_start = parse_time(start_str, now)
        t_end   = parse_time(end_str,   now)
        now >= t_start && now <= t_end
      end
    rescue
      true
    end

    def parse_time(str, base)
      h, m = str.split(':').map(&:to_i)
      Time.new(base.year, base.month, base.day, h, m || 0)
    end

    def normalise_watch_entry(entry)
      return { path: entry, type: 'file' } if entry.is_a?(String)
      entry.transform_keys(&:to_sym)
    end

    def ensure_config_exists!
      return if File.exist?(@path)
      FileUtils.mkdir_p(File.dirname(@path))
      if File.exist?(EXAMPLE_CONFIG_PATH)
        FileUtils.cp(EXAMPLE_CONFIG_PATH, @path)
      else
        File.write(@path, default_config_yaml)
      end
    end

    def default_config_yaml
      <<~YAML
        # DotForge Configuration
        # Generated: #{Time.now.strftime('%Y-%m-%d %H:%M:%S')}

        git:
          repo: ~/dotfiles
          remote: origin
          branch: main

        monitor:
          poll_interval: 60        # seconds between remote checks
          debounce: 5              # seconds to wait before acting on local changes

        # ── Feature flags ──────────────────────────────────────────────────
        # Set false to disable features — also togglable at runtime via:
        #   dotforge feature enable/disable <name>
        #   PUT /api/features/<name>/enable
        features:
          dashboard:     true
          sync:          true
          logs:          true
          bootstrap:     true
          tags:          true
          config:        true
          webhooks:      true
          notifications: true
          plugins:       true
          machines:      true
          kv_store:      true
          diff:          true
          stream:        true
          feature_flags: true
          rubox:         false     # off by default — enable with: dotforge feature enable rubox
          api_tokens:    false     # future: bearer token auth

        scope:
          # machines: [hostname1, hostname2]
          # os: [macos, linux]
          # days: [monday, tuesday, wednesday, thursday, friday]
          # times: ["09:00-18:00"]

        watch:
          - path: ~/.zshrc
            type: file
          - path: ~/.bashrc
            type: file
          - path: ~/.vimrc
            type: file
          - path: ~/.config/nvim
            type: directory
          - path: ~/.config/git
            type: directory
          - path: ~/dotfiles
            type: directory
            recursive: true

        rules:
          - name: shell_configs
            files: ["*.zshrc", "*.bashrc", "*.bash_profile"]
            requires_approval: true
            notify_only: false

          - name: vim_configs
            regex: '.*\\.(vim|vimrc|lua)$'
            requires_approval: true
            approval_after: 3600

          - name: ssh_keys
            dirs: ["~/.ssh"]
            regex: '.*\\.(pem|key|pub)$'
            requires_approval: true
            notify_only: true

          - name: infra_configs
            dirs: ["~/dotfiles/terraform", "~/dotfiles/ansible"]
            machines: ['*']
            requires_approval: true
            approval_after: 0

        bootstrap:
          steps:
            - name: install_homebrew
              os: [macos]
              command: '/bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"'
              check: 'which brew'
            - name: install_rbenv
              command: 'git clone https://github.com/rbenv/rbenv.git ~/.rbenv'
              check: 'which rbenv'
            - name: link_dotfiles
              type: symlink
              source: ~/dotfiles
              mappings:
                .zshrc: ~/.zshrc
                .vimrc: ~/.vimrc
                .gitconfig: ~/.gitconfig
              backup: true

        notifications:
          backend: auto
          suppress_during: []
          vi_swap_suppress_update: true

        plugins:
          enabled: []
          # - slack
          # - webhook
        YAML
    end
  end
end
