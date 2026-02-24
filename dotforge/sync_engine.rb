# frozen_string_literal: true
# lib/sync_engine.rb — Orchestrates monitoring, decisions, and sync actions
require_relative 'db'
require_relative 'notifier'
require_relative 'git_monitor'
require_relative 'config_manager'
require_relative 'plugin_loader'

module DotForge
  class SyncEngine
    SSE_SUBSCRIBERS = []

    attr_reader :monitor, :plugins, :config

    def initialize(config_path: nil)
      @config  = ConfigManager.new(path: config_path)
      @db      = DB.instance
      @monitor = GitMonitor.new(
        repo_path: @config.repo_path,
        config:    @config.config
      )
      @plugins = PluginLoader.new(
        config: @config['plugins'] || {}
      ).load_all(@config.dig('plugins', 'enabled'))

      @hostname = hostname
      register_machine
      wire_monitor
    end

    def start
      @monitor.start
      @db.log(:info, 'engine', 'SyncEngine started')
      broadcast_sse(event: 'status', data: { running: true })
      self
    end

    def stop
      @monitor.stop
      @db.log(:info, 'engine', 'SyncEngine stopped')
    end

    # Manual pull trigger — returns result hash
    def pull_now!(files: nil)
      result = { success: false, files: files }
      if @monitor.pull!(files: files)
        result[:success] = true
        @db.sync_record(
          direction: 'pull', file_path: files&.first || 'all',
          status: 'success', message: 'Manual pull'
        )
        @plugins.emit(:sync_complete, result)
        broadcast_sse(event: 'sync_complete', data: result)
      end
      result
    rescue => e
      @db.log(:error, 'engine', "Pull failed: #{e.message}")
      result.merge(error: e.message)
    end

    def status
      git_st = @monitor.status
      {
        git:       git_st,
        machine:   @hostname,
        os:        detect_os,
        db_path:   @db.instance_variable_get(:@path),
        config:    @config.path,
        plugins:   @plugins.status,
        uptime:    Process.clock_gettime(Process::CLOCK_MONOTONIC).to_i
      }
    end

    # SSE subscription management
    def self.add_subscriber(out)
      SSE_SUBSCRIBERS << out
    end

    def self.remove_subscriber(out)
      SSE_SUBSCRIBERS.delete(out)
    end

    def broadcast_sse(event:, data:)
      payload = "event: #{event}\ndata: #{JSON.generate(data)}\n\n"
      SSE_SUBSCRIBERS.reject! do |out|
        begin
          out.write(payload)
          false
        rescue
          true
        end
      end
    end

    private

    def wire_monitor
      @monitor.on(:remote_changed) do |files|
        handle_remote_changed(files)
      end

      @monitor.on(:local_changed) do |files|
        handle_local_changed(files)
      end

      @monitor.on(:error) do |err|
        @db.log(:error, 'engine', "Monitor error: #{err.message}")
        @plugins.emit(:error, err)
        broadcast_sse(event: 'error', data: { message: err.message })
      end
    end

    def handle_remote_changed(files)
      @plugins.emit(:remote_changed, files)
      broadcast_sse(event: 'remote_changed', data: { files: files })

      files.each do |file|
        policy = @config.policy_for(file)
        @db.log(:info, 'engine', "#{file}: policy=#{policy[:rule_name]}")

        # Check for vi swap — suppress Update option
        has_swap      = @monitor.swap_exists?(file)
        suppress_upd  = has_swap || policy[:notify_only]

        if policy[:suppressed]
          @db.log(:info, 'engine', "#{file}: suppressed by config")
          next
        end

        if policy[:auto_sync] && !has_swap
          perform_auto_pull([file])
          next
        end

        # Determine if within approval window
        needs_approval = policy[:requires_approval]
        if needs_approval && policy[:approval_after] > 0
          within_window = @monitor.within_change_window?(file)
          needs_approval = !within_window  # no approval needed while within window
        end

        body = has_swap ?
          "#{File.basename(file)} has remote changes\n⚠️  Vi swap file detected — save first!" :
          "#{File.basename(file)} has been updated remotely"

        Notifier.notify(
          type:      :remote_changed,
          title:     'Remote files have changed',
          body:      body,
          file_path: file,
          options:   { suppress_update: suppress_upd }
        ) do |action, notif_id|
          handle_notification_action(action, [file], notif_id)
        end
      end
    end

    def handle_local_changed(files)
      @plugins.emit(:local_changed, files)
      broadcast_sse(event: 'local_changed', data: { files: files })

      # Debounce — group files and notify once
      @local_debounce_timer&.kill
      @local_debounce_timer = Thread.new do
        sleep(@config.dig('monitor', 'debounce') || 5)

        file_list = files.first(5).join(', ')
        file_list += " +#{files.size - 5} more" if files.size > 5

        Notifier.notify(
          type:  :local_changed,
          title: 'Commit local changes',
          body:  "Local changes detected:\n#{file_list}"
        ) do |action, _|
          case action
          when 'Commit'
            auto_commit(files)
          when 'Details'
            broadcast_sse(event: 'show_diff', data: { files: files })
          end
        end
      end
    end

    def handle_notification_action(action, files, notif_id)
      @db.log(:info, 'engine', "Notification action: #{action} for #{files.join(', ')}")
      broadcast_sse(event: 'notification_action', data: { action: action, files: files, id: notif_id })

      case action
      when 'Update', 'Run Bootstrap'
        pull_now!(files: files)
      when 'Details'
        broadcast_sse(event: 'show_diff', data: { files: files })
      when 'Later', 'Cancel'
        # no-op — user deferred
      end
    end

    def perform_auto_pull(files)
      @db.log(:info, 'engine', "Auto-syncing: #{files.join(', ')}")
      pull_now!(files: files)
    end

    def auto_commit(files)
      msg = "dotforge: auto-commit #{files.size} file(s) on #{@hostname}"
      `git -C #{@config.repo_path} add #{files.map { |f| "'#{f}'" }.join(' ')} 2>&1`
      `git -C #{@config.repo_path} commit -m "#{msg}" 2>&1`
      @db.sync_record(direction: 'commit', file_path: files.first, status: 'success', message: msg)
      @db.log(:info, 'engine', "Auto-committed: #{msg}")
    end

    def register_machine
      @db.machine_upsert(
        hostname: @hostname,
        os:       detect_os,
        arch:     RUBY_PLATFORM
      )
    end

    def hostname
      require 'socket'
      Socket.gethostname
    rescue
      'unknown'
    end

    def detect_os
      case RUBY_PLATFORM
      when /darwin/ then 'macOS'
      when /linux/  then 'Linux'
      else 'unknown'
      end
    end
  end
end
