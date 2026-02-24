# frozen_string_literal: true
# lib/daemon.rb — DotForge daemon process manager
#
# The daemon owns the SyncEngine. The web app and CLI are clients of the daemon.
# Communicates via the Puma HTTP server on localhost.
#
# Usage:
#   DotForge::Daemon.start!    # forks and daemonises
#   DotForge::Daemon.stop!     # sends TERM to PID
#   DotForge::Daemon.restart!  # stop + start
#   DotForge::Daemon.status    # returns hash
#   DotForge::Daemon.running?  # boolean

require 'fileutils'
require 'json'

module DotForge
  class Daemon
    DOTFORGE_DIR = File.expand_path('~/.dotforge')
    PID_FILE     = File.join(DOTFORGE_DIR, 'dotforge.pid')
    LOG_FILE     = File.join(DOTFORGE_DIR, 'dotforge.log')
    LOCK_FILE    = File.join(DOTFORGE_DIR, 'dotforge.lock')

    class << self
      def start!(foreground: false, port: nil, config_path: nil)
        if running?
          return { success: false, message: "Already running (PID #{read_pid})", pid: read_pid }
        end

        port ||= ENV.fetch('DOTFORGE_PORT', 4567).to_i
        FileUtils.mkdir_p(DOTFORGE_DIR)

        if foreground
          run_server(port: port, config_path: config_path)
        else
          daemonise(port: port, config_path: config_path)
        end
      end

      def stop!(timeout: 15)
        pid = read_pid
        return { success: false, message: 'Not running' } unless pid

        begin
          Process.kill('TERM', pid)
          # Wait for graceful shutdown
          timeout.times do
            sleep 1
            begin
              Process.kill(0, pid)
            rescue Errno::ESRCH
              cleanup_pid
              return { success: true, message: "Stopped (was PID #{pid})" }
            end
          end
          # Force kill if still alive
          Process.kill('KILL', pid)
          cleanup_pid
          { success: true, message: "Force-killed PID #{pid}" }
        rescue Errno::ESRCH
          cleanup_pid
          { success: true, message: "Process #{pid} already gone" }
        rescue Errno::EPERM => e
          { success: false, message: "Permission denied: #{e.message}" }
        end
      end

      def restart!(port: nil, config_path: nil)
        result = stop!
        sleep 1
        start!(port: port, config_path: config_path)
      end

      def reload!
        pid = read_pid
        return { success: false, message: 'Not running' } unless pid
        Process.kill('HUP', pid)
        { success: true, message: "Sent HUP to PID #{pid} (config reloaded)" }
      rescue Errno::ESRCH
        { success: false, message: 'Process not found' }
      end

      def status
        pid = read_pid
        unless pid
          return {
            running: false,
            pid:     nil,
            uptime:  nil,
            port:    ENV.fetch('DOTFORGE_PORT', 4567).to_i,
            log:     LOG_FILE,
            pid_file: PID_FILE
          }
        end

        alive = process_alive?(pid)
        cleanup_pid unless alive

        uptime_s = nil
        if alive
          # Try to get process start time
          start_time = process_start_time(pid)
          uptime_s   = start_time ? (Time.now - start_time).to_i : nil
        end

        {
          running:  alive,
          pid:      alive ? pid : nil,
          uptime:   uptime_s,
          uptime_h: uptime_s ? format_uptime(uptime_s) : nil,
          port:     ENV.fetch('DOTFORGE_PORT', 4567).to_i,
          log:      LOG_FILE,
          pid_file: PID_FILE,
          db:       ENV.fetch('DOTFORGE_DB', File.join(DOTFORGE_DIR, 'dotforge.db'))
        }
      end

      def running?
        pid = read_pid
        return false unless pid
        process_alive?(pid).tap { |alive| cleanup_pid unless alive }
      end

      def read_pid
        return nil unless File.exist?(PID_FILE)
        pid = File.read(PID_FILE).strip.to_i
        pid > 0 ? pid : nil
      rescue
        nil
      end

      def write_pid(pid)
        File.write(PID_FILE, pid.to_s)
      end

      def cleanup_pid
        File.delete(PID_FILE) if File.exist?(PID_FILE)
      rescue
        nil
      end

      def tail_log(lines: 50)
        return [] unless File.exist?(LOG_FILE)
        `tail -n #{lines} #{LOG_FILE} 2>/dev/null`.split("\n")
      end

      private

      def daemonise(port:, config_path:)
        # Double fork to fully detach from terminal
        child_pid = fork do
          Process.setsid

          grandchild_pid = fork do
            # Redirect stdio
            $stdin.reopen('/dev/null', 'r')
            $stdout.reopen(LOG_FILE, 'a').tap { |f| f.sync = true }
            $stderr.reopen($stdout)

            write_pid(Process.pid)
            setup_signal_handlers
            run_server(port: port, config_path: config_path)
          end

          # Parent of grandchild exits immediately
          Process.detach(grandchild_pid)
          exit 0
        end

        Process.waitpid(child_pid)

        # Wait briefly for PID file to appear
        5.times do
          sleep 0.5
          break if File.exist?(PID_FILE)
        end

        pid = read_pid
        if pid && process_alive?(pid)
          { success: true, message: "Started (PID #{pid})", pid: pid }
        else
          { success: false, message: 'Failed to start — check log', log: LOG_FILE }
        end
      end

      def run_server(port:, config_path:)
        # Load app in-process (this runs in the daemon process)
        require_relative 'db'
        require_relative 'feature_flags'
        require_relative 'config_manager'
        require_relative 'sync_engine'
        require_relative 'route_loader'

        root = File.expand_path('..', __dir__)
        require File.join(root, 'dotforge')

        ENV['DOTFORGE_PORT']   = port.to_s
        ENV['DOTFORGE_CONFIG'] = config_path if config_path

        DotForge::App.run!(
          host:   '127.0.0.1',
          port:   port,
          server: 'puma',
          quiet:  false
        )
      end

      def setup_signal_handlers
        trap('TERM') do
          $stdout.puts "[#{Time.now.iso8601}] SIGTERM received — shutting down"
          cleanup_pid
          exit 0
        end

        trap('INT') do
          $stdout.puts "[#{Time.now.iso8601}] SIGINT received — shutting down"
          cleanup_pid
          exit 0
        end

        trap('HUP') do
          $stdout.puts "[#{Time.now.iso8601}] SIGHUP received — reloading config"
          # Signal engine to reload config if running
          begin
            DotForge::App.engine.config.reload! if defined?(DotForge::App)
          rescue => e
            $stdout.puts "[#{Time.now.iso8601}] Config reload error: #{e.message}"
          end
        end
      end

      def process_alive?(pid)
        Process.kill(0, pid)
        true
      rescue Errno::ESRCH, Errno::EPERM
        false
      end

      def process_start_time(pid)
        case RUBY_PLATFORM
        when /darwin/
          out = `ps -p #{pid} -o lstart= 2>/dev/null`.strip
          out.empty? ? nil : Time.parse(out)
        when /linux/
          stat = File.read("/proc/#{pid}/stat") rescue nil
          return nil unless stat
          # /proc/pid/stat field 22 is starttime in jiffies
          jiffies   = stat.split[21].to_i
          hz        = `getconf CLK_TCK 2>/dev/null`.to_i
          hz        = 100 if hz.zero?
          boot_time = File.read('/proc/uptime').split.first.to_f
          boot_epoch = Time.now.to_f - boot_time
          Time.at(boot_epoch + jiffies.to_f / hz)
        end
      rescue
        nil
      end

      def format_uptime(seconds)
        d, r = seconds.divmod(86_400)
        h, r = r.divmod(3_600)
        m, s = r.divmod(60)
        parts = []
        parts << "#{d}d" if d > 0
        parts << "#{h}h" if h > 0
        parts << "#{m}m" if m > 0
        parts << "#{s}s"
        parts.join(' ')
      end
    end
  end
end
