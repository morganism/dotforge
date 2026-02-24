# frozen_string_literal: true
# lib/cli/sync_cli.rb
require_relative 'base'

module DotForge
  module CLI
    class SyncCLI < Base
      namespace :sync
      desc 'status', 'Show git sync status'
      def status
        handle_errors { with_daemon do
          st = options[:json] ? client.git_status : with_spinner('Checking status') { client.git_status }
          return json_out(st) if options[:json]

          git = st.is_a?(Hash) ? st : {}
          say "\n#{bold('Git Status')}"
          say "  Branch:  #{info(git['branch'] || '?')}"
          say "  Remote:  #{git['remote_ahead'] ? warning('⬆ ahead') : success('✓ up to date')}"
          say "  Local:   #{git['local_changed'] ? warning('● changes') : success('✓ clean')}"

          remote_f = Array(git['remote_files'])
          local_f  = Array(git['local_files'])

          if remote_f.any?
            say "\n  #{bold('Remote ahead:')}"
            remote_f.each { |f| say "    #{c.yellow('+')} #{f}" }
          end
          if local_f.any?
            say "\n  #{bold('Local changes:')}"
            local_f.each { |f| say "    #{c.blue('M')} #{f}" }
          end
          say ""
        end }
      end

      desc 'pull [FILE...]', 'Pull remote changes (optionally specific files)'
      def pull(*files)
        handle_errors { with_daemon do
          result = with_spinner('Pulling') { client.pull(files: files.empty? ? nil : files) }
          options[:json] ? json_out(result) :
            (result['success'] ? say_ok('Pulled') : say_err("Pull failed: #{result['error']}"))
        end }
      end

      desc 'fetch', 'Fetch remote without merging'
      def fetch
        handle_errors { with_daemon do
          result = with_spinner('Fetching') { client.fetch! }
          options[:json] ? json_out(result) : say_ok('Fetched')
        end }
      end

      desc 'diff [FILE]', 'Show diff against remote'
      def diff(file = nil)
        handle_errors { with_daemon do
          result = client.diff(file: file)
          raw = result.is_a?(Hash) ? result['diff'] : result.to_s
          if raw.to_s.strip.empty?
            say dim('No differences')
          else
            # Colour the diff
            raw.each_line do |line|
              print case line[0]
              when '+' then c.green(line)
              when '-' then c.red(line)
              when '@' then c.cyan(line)
              else dim(line)
              end
            end
          end
        end }
      end

      desc 'history', 'Show sync history'
      option :limit, type: :numeric, default: 20, aliases: '-n'
      def history
        handle_errors { with_daemon do
          rows = client.sync_history(limit: options[:limit])
          return json_out(rows) if options[:json]
          return say(dim('No history yet')) if rows.empty?
          table(
            rows.map { |r| [r['direction'], r['file_path'], r['status'], r['time']] },
            headers: ['Direction', 'File', 'Status', 'Time']
          )
        end }
      end
    end
  end
end

# ─────────────────────────────────────────────────────────────────────────────

# lib/cli/feature_cli.rb
module DotForge
  module CLI
    class FeatureCLI < Base
      namespace :feature
      desc 'list', 'List all feature flags'
      def list
        handle_errors { with_daemon do
          flags = client.features
          return json_out(flags) if options[:json]
          return say(dim('No flags')) if flags.empty?
          flags.each do |f|
            state  = f['enabled'] ? success('on ') : error('off')
            known  = f['known']   ? '' : dim(' (custom)')
            source = dim("[#{f['source']}]")
            say "  #{bool_badge(f['enabled'])} #{f['name'].ljust(22)} #{state}  #{source}#{known}"
          end
        end }
      end

      desc 'enable NAME', 'Enable a feature flag'
      def enable(name)
        handle_errors { with_daemon do
          client.feature_enable(name)
          say_ok "Feature #{bold(name)} enabled"
        end }
      end

      desc 'disable NAME', 'Disable a feature flag'
      def disable(name)
        handle_errors { with_daemon do
          client.feature_disable(name)
          say_ok "Feature #{bold(name)} disabled"
        end }
      end

      desc 'reset NAME', 'Reset feature flag to config/default'
      def reset(name)
        handle_errors { with_daemon do
          result = client.feature_reset(name)
          say_ok "Feature #{bold(name)} reset → #{result['enabled'] ? 'enabled' : 'disabled'} (#{result['source']})"
        end }
      end
    end
  end
end

# ─────────────────────────────────────────────────────────────────────────────

# lib/cli/tag_cli.rb
module DotForge
  module CLI
    class TagCLI < Base
      namespace :tag
      desc 'create [COMMENT]', 'Create a timestamped snapshot tag'
      option :prefix, type: :string, default: 'dotforge', desc: 'Tag prefix'
      def create(comment = nil)
        handle_errors { with_daemon do
          result = with_spinner('Tagging') { client.create_tag(comment: comment, prefix: options[:prefix]) }
          return json_out(result) if options[:json]
          if result['success']
            say_ok "Tagged: #{bold(result['tag_name'])}"
            say dim("       @ #{result['sha']&.slice(0, 8)}")
          else
            say_err result['error']
            exit 1
          end
        end }
      end

      desc 'list', 'List tags'
      option :limit, type: :numeric, default: 20, aliases: '-n'
      def list
        handle_errors { with_daemon do
          tags = client.tags(limit: options[:limit])
          return json_out(tags) if options[:json]
          return say(dim('No tags yet')) if tags.empty?
          tags.each do |t|
            sha  = dim(t['commit_sha']&.slice(0, 8) || '?')
            note = t['comment'] ? c.cyan(" — #{t['comment']}") : ''
            say "  #{amber('◈')} #{t['name']}  #{sha}#{note}"
          end
        end }
      end

      desc 'push', 'Push tags to remote'
      def push
        handle_errors { with_daemon do
          result = with_spinner('Pushing tags') { client.push_tags }
          result['success'] ? say_ok('Tags pushed') : say_err('Push failed')
        end }
      end
    end
  end
end

# ─────────────────────────────────────────────────────────────────────────────

# lib/cli/webhook_cli.rb
module DotForge
  module CLI
    class WebhookCLI < Base
      namespace :webhook
      desc 'list', 'List registered webhooks'
      def list
        handle_errors { with_daemon do
          hooks = client.webhooks
          return json_out(hooks) if options[:json]
          return say(dim('No webhooks registered')) if hooks.empty?
          table(
            hooks.map { |h| [h['id'], h['name'], h['url'], Array(h['events']).join(','), h['active'] ? success('on') : error('off')] },
            headers: ['ID', 'Name', 'URL', 'Events', 'Active']
          )
        end }
      end

      desc 'add NAME URL', 'Register a webhook'
      option :events, type: :array,  default: ['*'],  aliases: '-e', desc: 'Events to subscribe to'
      option :secret, type: :string,                  aliases: '-s', desc: 'HMAC signing secret'
      def add(name, url)
        handle_errors { with_daemon do
          client.webhook_add(name: name, url: url, events: options[:events], secret: options[:secret])
          say_ok "Webhook #{bold(name)} registered → #{url}"
          say dim("  Events: #{options[:events].join(', ')}")
        end }
      end

      desc 'delete ID', 'Deactivate a webhook'
      def delete(id)
        handle_errors { with_daemon do
          client.webhook_delete(id)
          say_ok "Webhook #{id} deactivated"
        end }
      end

      desc 'ping ID', 'Send a ping to a webhook'
      def ping(id)
        handle_errors { with_daemon do
          result = with_spinner("Pinging webhook #{id}") { client.webhook_ping(id) }
          options[:json] ? json_out(result) :
            (result['success'] ? say_ok("Delivered (HTTP #{result['status_code']})") :
             say_err("Failed: #{result['response']}"))
        end }
      end

      desc 'logs ID', 'Show delivery log for a webhook'
      option :limit, type: :numeric, default: 20, aliases: '-n'
      def logs(id)
        handle_errors { with_daemon do
          rows = client.webhook_logs(id, limit: options[:limit])
          return json_out(rows) if options[:json]
          return say(dim('No deliveries yet')) if rows.empty?
          table(
            rows.map { |r| [r['event'], r['status'], r['time'], r['response']&.to_s[0..60]] },
            headers: ['Event', 'Status', 'Time', 'Response']
          )
        end }
      end

      desc 'events', 'List known event types'
      def events
        handle_errors { with_daemon do
          rows = client.get('/api/webhooks/events')
          return json_out(rows) if options[:json]
          outbound = rows.select { |e| e['direction'] == 'outbound' }
          inbound  = rows.select { |e| e['direction'] == 'inbound' }
          say bold('Outbound events (fired by DotForge):')
          outbound.each { |e| say "  #{c.cyan(e['name'].ljust(24))} #{dim(e['description'])}" }
          say "\n#{bold('Inbound events (received from third parties):')}"
          inbound.each { |e| say "  #{c.yellow(e['name'].ljust(24))} #{dim("[#{e['provider']}] #{e['description']}")}" }
        end }
      end
    end
  end
end

# ─────────────────────────────────────────────────────────────────────────────

# lib/cli/config_cli.rb
module DotForge
  module CLI
    class ConfigCLI < Base
      namespace :config
      desc 'show', 'Print current config'
      def show
        handle_errors { with_daemon do
          yaml = client.config
          options[:json] ? json_out(YAML.safe_load(yaml)) : say(yaml)
        end }
      end

      desc 'edit', 'Open config in $EDITOR'
      def edit
        handle_errors { with_daemon do
          yaml    = client.config
          tmpfile = Tempfile.new(['dotforge-config', '.yml'])
          tmpfile.write(yaml)
          tmpfile.flush

          editor = ENV['VISUAL'] || ENV['EDITOR'] || 'vi'
          system("#{editor} #{tmpfile.path}")

          new_yaml = File.read(tmpfile.path)
          if new_yaml == yaml
            say dim('No changes.')
            return
          end

          result = client.save_config(new_yaml)
          result.is_a?(Hash) && result['success'] ? say_ok('Config saved') : say_err(result.to_s)
        ensure
          tmpfile.close
          tmpfile.unlink
        end }
      end

      desc 'get KEY', 'Get a config value by dot-path'
      def get(key)
        handle_errors { with_daemon do
          yaml   = client.config
          parsed = YAML.safe_load(yaml)
          val    = key.split('.').reduce(parsed) { |h, k| h.is_a?(Hash) ? h[k] : nil }
          say val.inspect
        end }
      end

      desc 'reload', 'Reload config (send SIGHUP to daemon)'
      def reload
        handle_errors do
          result = DotForge::Daemon.reload!
          result[:success] ? say_ok(result[:message]) : say_err(result[:message])
        end
      end

      desc 'path', 'Show config file path'
      def path
        say DotForge::Daemon::DOTFORGE_DIR + '/dotforge.yml'
      end
    end
  end
end

# ─────────────────────────────────────────────────────────────────────────────

# lib/cli/plugin_cli.rb
module DotForge
  module CLI
    class PluginCLI < Base
      namespace :plugin
      desc 'list', 'List loaded plugins'
      def list
        handle_errors { with_daemon do
          plugins = client.plugins
          return json_out(plugins) if options[:json]
          return say(dim('No plugins loaded')) if plugins.empty?
          plugins.each do |p|
            say "  #{bool_badge(p['enabled'])} #{p['name'].ljust(20)} #{dim(p['class'])}"
          end
        end }
      end

      desc 'enable NAME', 'Enable a plugin'
      def enable(name)
        handle_errors { with_daemon do
          client.plugin_enable(name)
          say_ok "Plugin #{bold(name)} enabled"
        end }
      end

      desc 'disable NAME', 'Disable a plugin'
      def disable(name)
        handle_errors { with_daemon do
          client.plugin_disable(name)
          say_ok "Plugin #{bold(name)} disabled"
        end }
      end

      desc 'toggle NAME', 'Toggle a plugin on/off'
      def toggle(name)
        handle_errors { with_daemon do
          result = client.plugin_toggle(name)
          say_ok "Plugin #{bold(name)}: #{result['enabled'] ? success('enabled') : error('disabled')}"
        end }
      end
    end
  end
end
