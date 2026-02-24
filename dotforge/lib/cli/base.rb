# frozen_string_literal: true
# lib/cli/base.rb — Thor base class with shared helpers
require 'thor'
require 'pastel'
require 'json'
require 'time'

module DotForge
  module CLI
    class Base < Thor
      # ── Class-level config ───────────────────────────────────────────────
      def self.exit_on_failure? = true

      # ── Shared options ───────────────────────────────────────────────────
      class_option :host,    type: :string,  desc: 'DotForge host',   default: '127.0.0.1', aliases: '-H'
      class_option :port,    type: :numeric, desc: 'DotForge port',   default: 4567,        aliases: '-p'
      class_option :json,    type: :boolean, desc: 'JSON output',     default: false,       aliases: '-j'
      class_option :quiet,   type: :boolean, desc: 'Suppress output', default: false,       aliases: '-q'
      class_option :no_color,type: :boolean, desc: 'Disable colour',  default: false

      no_commands do
        # ── Terminal colours ───────────────────────────────────────────────
        def paint
          @paint ||= options[:no_color] || !$stdout.tty? ?
            Pastel.new(enabled: false) :
            Pastel.new
        end

        def c = paint

        # Semantic colours
        def success(str) = c.green(str)
        def warning(str) = c.yellow(str)
        def error(str)   = c.red(str)
        def info(str)    = c.cyan(str)
        def dim(str)     = c.dim(str)
        def bold(str)    = c.bold(str)
        def amber(str)   = c.color(str, :color256, 208)

        # ── Output helpers ─────────────────────────────────────────────────
        def say_ok(msg)
          say "#{c.green('✓')} #{msg}" unless options[:quiet]
        end

        def say_err(msg)
          $stderr.puts "#{c.red('✗')} #{msg}"
        end

        def say_warn(msg)
          $stderr.puts "#{c.yellow('!')} #{msg}" unless options[:quiet]
        end

        def say_info(msg)
          say "#{c.cyan('·')} #{msg}" unless options[:quiet]
        end

        def json_out(data)
          say JSON.pretty_generate(data)
        end

        def table(rows, headers: nil)
          require 'tty-table'
          t = headers ? TTY::Table.new(headers, rows) : TTY::Table.new(rows)
          say t.render(:unicode, padding: [0, 1], border: { style: :unicode })
        end

        def with_spinner(label, &block)
          require 'tty-spinner'
          spinner = TTY::Spinner.new("[:spinner] #{label}", format: :dots)
          spinner.auto_spin
          result = block.call
          spinner.success(c.green('done'))
          result
        rescue => e
          spinner.error(c.red(e.message)) if defined?(spinner)
          raise
        end

        # ── API client ─────────────────────────────────────────────────────
        def client
          @client ||= DotForge::APIClient.new(
            host: options[:host],
            port: options[:port]
          )
        end

        def with_daemon
          client.assert_running!
          yield
        rescue DotForge::APIClient::NotRunningError => e
          say_err e.message
          exit 1
        rescue DotForge::APIClient::FeatureError => e
          say_err e.message
          exit 1
        rescue DotForge::APIClient::Error => e
          say_err "API error: #{e.message}"
          exit 1
        end

        # ── Time formatting ────────────────────────────────────────────────
        def relative_time(ts)
          return '—' unless ts
          secs = Time.now.to_i - (ts.is_a?(Integer) ? ts : Time.parse(ts.to_s).to_i)
          case secs
          when 0..59       then "#{secs}s ago"
          when 60..3599    then "#{secs / 60}m ago"
          when 3600..86399 then "#{secs / 3600}h ago"
          else "#{secs / 86400}d ago"
          end
        end

        # Status badge
        def status_badge(status)
          case status.to_s
          when 'success', 'passed', 'true', 'enabled', 'online'
            c.on_green(c.black(" #{status} "))
          when 'failed', 'error', 'false', 'disabled'
            c.on_red(c.white(" #{status} "))
          when 'skipped', 'pending', 'warning'
            c.on_yellow(c.black(" #{status} "))
          else
            c.on_dark(c.white(" #{status} "))
          end
        end

        def bool_badge(val)
          val ? c.green('●') : c.red('○')
        end

        # ── Error handling wrapper ─────────────────────────────────────────
        def handle_errors
          yield
        rescue DotForge::APIClient::NotRunningError => e
          say_err e.message
          exit 1
        rescue DotForge::APIClient::FeatureError => e
          say_err e.message
          exit 1
        rescue DotForge::APIClient::Error => e
          say_err e.message
          exit 1
        rescue Interrupt
          say "\n#{dim('Cancelled.')}"
          exit 130
        rescue => e
          say_err "Unexpected error: #{e.message}"
          say_err e.backtrace.first(3).join("\n") if ENV['DEBUG']
          exit 1
        end
      end
    end
  end
end
