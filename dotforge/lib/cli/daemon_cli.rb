# frozen_string_literal: true
# lib/cli/daemon_cli.rb
require_relative 'base'
require_relative '../daemon'

module DotForge
  module CLI
    class DaemonCLI < Base
      namespace :daemon
      desc 'start', 'Start DotForge daemon'
      option :foreground, type: :boolean, aliases: '-f', default: false, desc: 'Run in foreground (no fork)'
      option :port,       type: :numeric, aliases: '-p', default: 4567,  desc: 'Port to listen on'
      option :config,     type: :string,  aliases: '-c',                 desc: 'Config file path'
      def start
        handle_errors do
          if DotForge::Daemon.running?
            pid = DotForge::Daemon.read_pid
            say "#{warning('!')} DotForge already running (PID #{pid})"
            return
          end

          say "#{amber('⬡')} #{bold('DotForge')} starting..." unless options[:quiet]

          result = DotForge::Daemon.start!(
            foreground:  options[:foreground],
            port:        options[:port],
            config_path: options[:config]
          )

          if result[:success]
            say_ok "Started (PID #{result[:pid]}, port #{options[:port]})"
            say dim("  Logs: #{DotForge::Daemon::LOG_FILE}") unless options[:quiet]
          else
            say_err result[:message]
            say_err "  Log: #{result[:log]}" if result[:log]
            exit 1
          end
        end
      end

      desc 'stop', 'Stop DotForge daemon'
      option :timeout, type: :numeric, default: 15, desc: 'Shutdown timeout (seconds)'
      def stop
        handle_errors do
          unless DotForge::Daemon.running?
            say "#{dim('·')} Not running"
            return
          end
          result = DotForge::Daemon.stop!(timeout: options[:timeout])
          result[:success] ? say_ok(result[:message]) : say_err(result[:message])
          exit 1 unless result[:success]
        end
      end

      desc 'restart', 'Restart DotForge daemon'
      option :port,   type: :numeric, default: 4567
      option :config, type: :string
      def restart
        handle_errors do
          say "#{amber('⟳')} Restarting..." unless options[:quiet]
          result = DotForge::Daemon.restart!(port: options[:port], config_path: options[:config])
          result[:success] ? say_ok(result[:message]) : say_err(result[:message])
        end
      end

      desc 'reload', 'Send SIGHUP — reload config without restart'
      def reload
        handle_errors do
          result = DotForge::Daemon.reload!
          result[:success] ? say_ok(result[:message]) : say_err(result[:message])
        end
      end

      desc 'status', 'Show daemon process status'
      def status
        handle_errors do
          st = DotForge::Daemon.status

          if options[:json]
            json_out(st)
            return
          end

          if st[:running]
            say "#{c.green('●')} #{bold('DotForge')} #{c.green('running')}"
            say "    PID:    #{st[:pid]}"
            say "    Port:   #{st[:port]}"
            say "    Uptime: #{st[:uptime_h] || '?'}"
            say "    Log:    #{dim(st[:log])}"
            say "    DB:     #{dim(st[:db])}"

            # Also pull engine status if reachable
            begin
              engine_st = client.status
              git = engine_st.dig('engine', 'git') || {}
              say ""
              say "    Branch: #{git['branch'] || '?'}"
              remote = git['remote_ahead'] ? warning('⬆ remote ahead') : success('✓ up to date')
              local  = git['local_changed'] ? warning('● local changes') : success('✓ clean')
              say "    Remote: #{remote}"
              say "    Local:  #{local}"
            rescue; end
          else
            say "#{c.red('○')} #{bold('DotForge')} #{c.red('stopped')}"
            say "    Run: #{info('dotforge daemon start')}"
          end
        end
      end

      desc 'log', 'Tail daemon log file'
      option :lines, type: :numeric, aliases: '-n', default: 50, desc: 'Number of lines'
      option :follow, type: :boolean, aliases: '-f', default: false, desc: 'Follow log (tail -f)'
      def log
        handle_errors do
          if options[:follow]
            exec("tail -f #{DotForge::Daemon::LOG_FILE}")
          else
            lines = DotForge::Daemon.tail_log(lines: options[:lines])
            if lines.empty?
              say dim('(no log entries)')
            else
              lines.each { |l| say l }
            end
          end
        end
      end
    end
  end
end
