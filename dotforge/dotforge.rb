# frozen_string_literal: true
# dotforge.rb — DotForge main Sinatra application
require 'sinatra/base'
require 'sinatra/json'
require 'json'
require 'time'
require 'socket'

$LOAD_PATH.unshift(File.join(File.dirname(__FILE__), 'lib'))

require_relative 'lib/db'
require_relative 'lib/notifier'
require_relative 'lib/config_manager'
require_relative 'lib/git_monitor'
require_relative 'lib/bootstrap_manager'
require_relative 'lib/tagger'
require_relative 'lib/plugin_loader'
require_relative 'lib/sync_engine'

module DotForge
  VERSION = '1.0.0'

  class App < Sinatra::Base
    configure do
      set :root,          File.dirname(__FILE__)
      set :views,         File.join(File.dirname(__FILE__), 'views')
      set :public_folder, File.join(File.dirname(__FILE__), 'public')
      set :bind,          '127.0.0.1'
      set :port,          ENV.fetch('DOTFORGE_PORT', 4567).to_i
      set :server,        'puma'
      enable :logging
      enable :static
    end

    configure :production do
      disable :dump_errors
    end

    # ── Boot engine ───────────────────────────────────────────────────────────
    def self.engine
      @engine ||= begin
        eng = SyncEngine.new
        eng.start
        eng
      end
    end

    def engine = self.class.engine
    def db     = DB.instance

    before do
      content_type :json if request.path.start_with?('/api/')
    end

    # ── PWA root ──────────────────────────────────────────────────────────────
    get '/' do
      content_type :html
      erb :index
    end

    # ── SSE stream ────────────────────────────────────────────────────────────
    get '/stream', provides: 'text/event-stream' do
      content_type 'text/event-stream'
      headers 'Cache-Control' => 'no-cache',
              'X-Accel-Buffering' => 'no',
              'Connection' => 'keep-alive'

      stream(:keep_open) do |out|
        out.write("event: connected\ndata: #{JSON.generate({ ts: Time.now.to_i })}\n\n")
        SyncEngine.add_subscriber(out)
        out.callback { SyncEngine.remove_subscriber(out) }
        out.errback  { SyncEngine.remove_subscriber(out) }
      end
    end

    # ── Status API ────────────────────────────────────────────────────────────
    get '/api/status' do
      json engine.status
    end

    get '/api/git/status' do
      json engine.monitor.status
    end

    # ── Sync API ──────────────────────────────────────────────────────────────
    post '/api/sync/pull' do
      body = JSON.parse(request.body.read) rescue {}
      files = body['files']
      json engine.pull_now!(files: files)
    end

    post '/api/sync/fetch' do
      ok = engine.monitor.fetch!
      json({ success: ok })
    end

    # ── Log API ───────────────────────────────────────────────────────────────
    get '/api/logs' do
      limit     = params[:limit]&.to_i || 200
      level     = params[:level]
      component = params[:component]
      since     = params[:since]&.to_i
      rows = db.logs(limit: limit, level: level, component: component, since: since)
      json rows.map { |r|
        r.merge('meta' => r['meta'] ? JSON.parse(r['meta']) : nil,
                'time' => Time.at(r['created_at']).iso8601)
      }
    end

    delete '/api/logs' do
      days = params[:days]&.to_i || 30
      db.log_purge(older_than_days: days)
      json({ message: "Purged logs older than #{days} days" })
    end

    # ── Notifications API ─────────────────────────────────────────────────────
    get '/api/notifications' do
      status = params[:status]
      rows = db.notifications(status: status, limit: 100)
      json rows.map { |r|
        r.merge('meta' => r['meta'] ? JSON.parse(r['meta']) : nil,
                'created' => Time.at(r['created_at']).iso8601)
      }
    end

    post '/api/notifications/:id/action' do
      body   = JSON.parse(request.body.read) rescue {}
      action = body['action'] || 'Cancel'
      db.notification_update(params[:id].to_i, status: 'resolved', action: action)
      json({ success: true, action: action })
    end

    # ── Config API ────────────────────────────────────────────────────────────
    get '/api/config' do
      content_type :text
      engine.config.to_yaml_string
    end

    put '/api/config' do
      yaml = request.body.read
      begin
        engine.config.save!(yaml)
        json({ success: true, message: 'Config saved and reloaded' })
      rescue => e
        status 422
        json({ success: false, error: e.message })
      end
    end

    # ── Bootstrap API ─────────────────────────────────────────────────────────
    get '/api/bootstrap/steps' do
      bm = BootstrapManager.new(config: engine.config.config)
      json bm.steps
    end

    post '/api/bootstrap/run' do
      body    = JSON.parse(request.body.read) rescue {}
      dry_run = body.fetch('dry_run', false)

      headers 'Content-Type'  => 'text/event-stream',
              'Cache-Control' => 'no-cache'

      stream do |out|
        bm = BootstrapManager.new(config: engine.config.config)
        bm.run!(dry_run: dry_run) do |result|
          out.write("data: #{JSON.generate(result)}\n\n")
        end
        out.write("data: #{JSON.generate({ done: true, status: bm.status })}\n\n")
      end
    end

    # ── Tag API ───────────────────────────────────────────────────────────────
    get '/api/tags' do
      json db.tags(limit: 50)
    end

    post '/api/tags' do
      body    = JSON.parse(request.body.read) rescue {}
      comment = body['comment']
      prefix  = body['prefix'] || 'dotforge'
      tagger  = Tagger.new(repo_path: engine.config.repo_path)
      result  = tagger.tag!(comment: comment, prefix: prefix)
      engine.plugins.emit(:tag, result[:tag_name]) if result[:success]
      json result
    end

    post '/api/tags/push' do
      tagger = Tagger.new(repo_path: engine.config.repo_path)
      ok = tagger.push_tags!
      json({ success: ok })
    end

    # ── Webhook API ───────────────────────────────────────────────────────────
    get '/api/webhooks' do
      json db.webhooks
    end

    post '/api/webhooks' do
      body = JSON.parse(request.body.read)
      db.webhook_register(
        name:   body['name'],
        url:    body['url'],
        events: body['events'] || ['*'],
        secret: body['secret']
      )
      json({ success: true })
    end

    delete '/api/webhooks/:id' do
      db.conn.execute('UPDATE webhooks SET active = 0 WHERE id = ?', params[:id].to_i)
      json({ success: true })
    end

    # ── KV Store API ──────────────────────────────────────────────────────────
    get '/api/kv/:key' do
      val = db.kv_get(params[:key])
      val ? json({ key: params[:key], value: val }) : (status 404; json({ error: 'Not found' }))
    end

    put '/api/kv/:key' do
      body = JSON.parse(request.body.read)
      db.kv_set(params[:key], body['value'], ttl: body['ttl'])
      json({ success: true })
    end

    delete '/api/kv/:key' do
      db.kv_delete(params[:key])
      json({ success: true })
    end

    # ── Machines API ──────────────────────────────────────────────────────────
    get '/api/machines' do
      json db.machines.map { |r|
        r.merge('last_seen_human' => r['last_seen'] ? Time.at(r['last_seen']).iso8601 : nil)
      }
    end

    # ── Plugin API ────────────────────────────────────────────────────────────
    get '/api/plugins' do
      json engine.plugins.status
    end

    post '/api/plugins/:name/toggle' do
      plugin = engine.plugins[params[:name]]
      halt 404, json({ error: 'Plugin not found' }) unless plugin
      plugin.enabled? ? plugin.disable! : plugin.enable!
      json({ name: params[:name], enabled: plugin.enabled? })
    end

    # ── Sync history ──────────────────────────────────────────────────────────
    get '/api/sync/history' do
      json db.sync_history(limit: 100).map { |r|
        r.merge('time' => Time.at(r['created_at']).iso8601)
      }
    end

    # ── Diff API ──────────────────────────────────────────────────────────────
    get '/api/diff' do
      file   = params[:file]
      branch = engine.monitor.current_branch
      out    = if file
        `git -C #{engine.config.repo_path} diff origin/#{branch} -- "#{file}" 2>&1`
      else
        `git -C #{engine.config.repo_path} diff origin/#{branch} 2>&1`
      end
      json({ diff: out })
    end

    # ── Error handling ────────────────────────────────────────────────────────
    error 404 do
      content_type :html
      erb :index  # SPA fallback
    end

    error 500 do |e|
      json({ error: e.message })
    end
  end
end

# Start the engine immediately on load
DotForge::App.engine

# Run if called directly
if $PROGRAM_NAME == __FILE__
  DotForge::App.run!
end
