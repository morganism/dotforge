# frozen_string_literal: true
# lib/git_monitor.rb — Git change detection engine
require_relative 'db'
require_relative 'notifier'
require 'set'

module DotForge
  class GitMonitor
    attr_reader :repo_path, :running

    POLL_INTERVAL     = 60   # seconds between remote checks
    CHANGE_WINDOW     = 3600 # 1 hour in seconds
    FETCH_LOCK_TTL    = 30   # seconds before another fetch is allowed

    def initialize(repo_path:, config:)
      @repo_path    = File.expand_path(repo_path)
      @config       = config
      @db           = DB.instance
      @running      = false
      @callbacks    = { remote_changed: [], local_changed: [], error: [] }
      @change_first_seen = {} # file_path => first_change_timestamp
    end

    # Register callbacks: on(:remote_changed) { |files| ... }
    def on(event, &block)
      @callbacks[event.to_sym] << block
      self
    end

    def emit(event, *args)
      @callbacks[event.to_sym].each { |cb| cb.call(*args) }
    end

    def start
      @running = true
      @thread  = Thread.new { run_loop }
      @db.log(:info, 'git_monitor', "Started monitoring #{@repo_path}")
      self
    end

    def stop
      @running = false
      @thread&.kill
      @db.log(:info, 'git_monitor', 'Monitor stopped')
    end

    # One-shot status check — returns hash with :remote_ahead, :local_changed, :files
    def status
      {
        remote_ahead:  remote_ahead?,
        local_changed: local_changed?,
        remote_files:  remote_changed_files,
        local_files:   local_changed_files,
        last_commit:   last_commit_info,
        branch:        current_branch,
        remote_url:    remote_url
      }
    rescue => e
      @db.log(:error, 'git_monitor', "Status error: #{e.message}")
      { error: e.message }
    end

    def fetch!
      # Rate-limit fetches
      last_fetch = @db.kv_get('git_monitor.last_fetch', default: 0)
      return if Time.now.to_i - last_fetch < FETCH_LOCK_TTL

      git('fetch --quiet --prune origin 2>&1')
      @db.kv_set('git_monitor.last_fetch', Time.now.to_i)
      true
    rescue => e
      @db.log(:warn, 'git_monitor', "Fetch failed: #{e.message}")
      false
    end

    def pull!(files: nil)
      if files && !files.empty?
        files.each { |f| git("checkout origin/#{current_branch} -- #{f}") }
      else
        git('pull --rebase --autostash origin')
      end
      @db.log(:info, 'git_monitor', 'Pull complete')
      true
    rescue => e
      @db.log(:error, 'git_monitor', "Pull failed: #{e.message}")
      false
    end

    # ── Vi swap file detection ──────────────────────────────────────────────
    def swap_exists?(file_path)
      dir  = File.dirname(file_path)
      base = File.basename(file_path)
      swap_patterns = [
        File.join(dir, ".#{base}.swp"),
        File.join(dir, ".#{base}.swo"),
        File.join(dir, "#{base}.swp"),
        # nvim-style
        File.join(ENV.fetch('XDG_DATA_HOME', File.expand_path('~/.local/share')),
                  'nvim/swap', "#{file_path.gsub('/', '%')}.swp")
      ]
      swap_patterns.any? { |p| File.exist?(p) }
    end

    # Returns true if file is within approval change window (< 1hr since first change)
    def within_change_window?(file_path)
      first = @change_first_seen[file_path]
      return false unless first
      (Time.now.to_i - first) < CHANGE_WINDOW
    end

    def record_first_change(file_path)
      @change_first_seen[file_path] ||= Time.now.to_i
    end

    def clear_change_window(file_path)
      @change_first_seen.delete(file_path)
    end

    def current_branch
      git('rev-parse --abbrev-ref HEAD').strip
    rescue
      'unknown'
    end

    def remote_url
      git('remote get-url origin').strip
    rescue
      'unknown'
    end

    def last_commit_info
      out = git('log -1 --pretty=format:"%H|%an|%ae|%ar|%s"').strip
      sha, author, email, rel, subject = out.split('|', 5)
      { sha: sha, author: author, email: email, relative: rel, subject: subject }
    rescue
      {}
    end

    private

    def run_loop
      loop do
        break unless @running
        check_remote
        check_local
        sleep(@config.dig('monitor', 'poll_interval') || POLL_INTERVAL)
      rescue => e
        @db.log(:error, 'git_monitor', "Loop error: #{e.message}")
        emit(:error, e)
        sleep 10
      end
    end

    def check_remote
      fetch!
      changed = remote_changed_files
      return if changed.empty?

      @db.log(:info, 'git_monitor', "Remote changes: #{changed.join(', ')}")
      emit(:remote_changed, changed)
    end

    def check_local
      changed = local_changed_files
      return if changed.empty?

      changed.each { |f| record_first_change(f) }
      @db.log(:info, 'git_monitor', "Local changes: #{changed.join(', ')}")
      emit(:local_changed, changed)
    end

    def remote_ahead?
      out = git('rev-list HEAD..origin/$(git rev-parse --abbrev-ref HEAD) --count 2>/dev/null').strip
      out.to_i > 0
    rescue
      false
    end

    def local_changed?
      !git('status --porcelain').strip.empty?
    rescue
      false
    end

    def remote_changed_files
      branch = current_branch
      out = git("diff --name-only HEAD...origin/#{branch} 2>/dev/null").strip
      out.empty? ? [] : out.split("\n").map(&:strip)
    rescue
      []
    end

    def local_changed_files
      out = git('status --porcelain').strip
      return [] if out.empty?
      out.split("\n").map { |l| l[3..] || l }.map(&:strip).reject(&:empty?)
    rescue
      []
    end

    def git(cmd)
      full = "git -C #{@repo_path} #{cmd}"
      out  = `#{full} 2>&1`
      raise "git failed (#{$?.exitstatus}): #{out}" unless $?.success? || cmd.include?('2>/dev/null')
      out
    end
  end
end
