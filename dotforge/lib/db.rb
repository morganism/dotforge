# frozen_string_literal: true
# lib/db.rb — DotForge SQLite3 database layer
require 'sqlite3'
require 'json'
require 'singleton'

module DotForge
  class DB
    include Singleton

    SCHEMA_VERSION = 8

    def initialize
      @path = ENV.fetch('DOTFORGE_DB', File.expand_path('~/.dotforge/dotforge.db'))
      FileUtils.mkdir_p(File.dirname(@path))
      @db = SQLite3::Database.new(@path)
      @db.results_as_hash = true
      @db.execute('PRAGMA journal_mode=WAL')
      @db.execute('PRAGMA foreign_keys=ON')
      @db.execute('PRAGMA synchronous=NORMAL')
      migrate!
    end

    def self.conn = instance.conn
    def conn = @db

    # ── KV Store ──────────────────────────────────────────────────────────────
    def kv_get(key, default: nil)
      row = @db.get_first_row('SELECT value, type FROM kv_store WHERE key = ?', key)
      return default unless row
      deserialise(row['value'], row['type'])
    end

    def kv_set(key, value, ttl: nil)
      type = value_type(value)
      expires = ttl ? Time.now.to_i + ttl : nil
      @db.execute(
        'INSERT OR REPLACE INTO kv_store (key, value, type, expires_at, updated_at)
         VALUES (?, ?, ?, ?, ?)',
        [key, serialise(value, type), type, expires, Time.now.to_i]
      )
    end

    def kv_delete(key)
      @db.execute('DELETE FROM kv_store WHERE key = ?', key)
    end

    def kv_keys(prefix: nil)
      if prefix
        @db.execute('SELECT key FROM kv_store WHERE key LIKE ?', "#{prefix}%").map { |r| r['key'] }
      else
        @db.execute('SELECT key FROM kv_store').map { |r| r['key'] }
      end
    end

    # ── Logs ──────────────────────────────────────────────────────────────────
    def log(level, component, message, meta: {})
      @db.execute(
        'INSERT INTO logs (level, component, message, meta, created_at)
         VALUES (?, ?, ?, ?, ?)',
        [level.to_s.upcase, component.to_s, message.to_s,
         meta.empty? ? nil : JSON.generate(meta), Time.now.to_i]
      )
    end

    def logs(limit: 200, level: nil, component: nil, since: nil)
      clauses = []
      params  = []
      clauses << 'level = ?'     and params << level.to_s.upcase if level
      clauses << 'component = ?' and params << component.to_s    if component
      clauses << 'created_at > ?' and params << since.to_i       if since
      where = clauses.empty? ? '' : "WHERE #{clauses.join(' AND ')}"
      params << limit
      @db.execute(
        "SELECT * FROM logs #{where} ORDER BY created_at DESC LIMIT ?", params
      )
    end

    def log_purge(older_than_days: 30)
      cutoff = Time.now.to_i - (older_than_days * 86_400)
      @db.execute('DELETE FROM logs WHERE created_at < ?', cutoff)
    end

    # ── Notifications ─────────────────────────────────────────────────────────
    def notification_create(type:, title:, body:, file_path: nil, meta: {})
      @db.execute(
        'INSERT INTO notifications (type, title, body, file_path, meta, status, created_at)
         VALUES (?, ?, ?, ?, ?, ?, ?)',
        [type, title, body, file_path,
         JSON.generate(meta), 'pending', Time.now.to_i]
      )
      @db.last_insert_row_id
    end

    def notification_update(id, status:, action: nil)
      @db.execute(
        'UPDATE notifications SET status = ?, action = ?, resolved_at = ? WHERE id = ?',
        [status, action, Time.now.to_i, id]
      )
    end

    def notifications(status: nil, limit: 50)
      where = status ? "WHERE status = '#{@db.quote(status)}'" : ''
      @db.execute(
        "SELECT * FROM notifications #{where} ORDER BY created_at DESC LIMIT ?", limit
      )
    end

    # ── Sync History ──────────────────────────────────────────────────────────
    def sync_record(direction:, file_path:, status:, commit: nil, message: nil)
      @db.execute(
        'INSERT INTO sync_history (direction, file_path, status, commit_sha, message, created_at)
         VALUES (?, ?, ?, ?, ?, ?)',
        [direction, file_path, status, commit, message, Time.now.to_i]
      )
    end

    def sync_history(limit: 100, file_path: nil)
      where = file_path ? "WHERE file_path = '#{@db.quote(file_path)}'" : ''
      @db.execute(
        "SELECT * FROM sync_history #{where} ORDER BY created_at DESC LIMIT ?", limit
      )
    end

    # ── Webhooks ──────────────────────────────────────────────────────────────
    def webhook_register(name:, url:, events:, secret: nil, active: true)
      @db.execute(
        'INSERT OR REPLACE INTO webhooks (name, url, events, secret, active, created_at)
         VALUES (?, ?, ?, ?, ?, ?)',
        [name, url, JSON.generate(events), secret, active ? 1 : 0, Time.now.to_i]
      )
    end

    def webhooks(event: nil)
      rows = @db.execute('SELECT * FROM webhooks WHERE active = 1')
      return rows unless event
      rows.select { |r| JSON.parse(r['events']).include?(event.to_s) }
    end

    def webhook_log(webhook_id:, event:, status:, response: nil)
      @db.execute(
        'INSERT INTO webhook_log (webhook_id, event, status, response, created_at)
         VALUES (?, ?, ?, ?, ?)',
        [webhook_id, event, status, response, Time.now.to_i]
      )
    end

    # ── Machines ──────────────────────────────────────────────────────────────
    def machine_upsert(hostname:, os:, arch:, last_seen: nil)
      last_seen ||= Time.now.to_i
      @db.execute(
        'INSERT INTO machines (hostname, os, arch, last_seen, first_seen)
         VALUES (?, ?, ?, ?, ?)
         ON CONFLICT(hostname) DO UPDATE SET os=excluded.os, arch=excluded.arch, last_seen=excluded.last_seen',
        [hostname, os, arch, last_seen, last_seen]
      )
    end

    def machines
      @db.execute('SELECT * FROM machines ORDER BY last_seen DESC')
    end

    # ── Tags ──────────────────────────────────────────────────────────────────
    def tag_record(name:, commit:, comment: nil)
      @db.execute(
        'INSERT INTO tags (name, commit_sha, comment, created_at) VALUES (?, ?, ?, ?)',
        [name, commit, comment, Time.now.to_i]
      )
    end

    def tags(limit: 50)
      @db.execute('SELECT * FROM tags ORDER BY created_at DESC LIMIT ?', limit)
    end

    # ── Schema ────────────────────────────────────────────────────────────────
    private

    def migrate!
      @db.execute <<~SQL
        CREATE TABLE IF NOT EXISTS schema_meta (
          key   TEXT PRIMARY KEY,
          value TEXT
        )
      SQL

      current = (@db.get_first_value('SELECT value FROM schema_meta WHERE key = ?', 'version') || '0').to_i
      return if current >= SCHEMA_VERSION

      @db.transaction do
        @db.execute_batch <<~SQL
          CREATE TABLE IF NOT EXISTS kv_store (
            key        TEXT PRIMARY KEY,
            value      TEXT,
            type       TEXT NOT NULL DEFAULT 'string',
            expires_at INTEGER,
            updated_at INTEGER NOT NULL
          );

          CREATE TABLE IF NOT EXISTS logs (
            id         INTEGER PRIMARY KEY AUTOINCREMENT,
            level      TEXT NOT NULL,
            component  TEXT,
            message    TEXT NOT NULL,
            meta       TEXT,
            created_at INTEGER NOT NULL
          );
          CREATE INDEX IF NOT EXISTS idx_logs_created ON logs(created_at DESC);
          CREATE INDEX IF NOT EXISTS idx_logs_level   ON logs(level);

          CREATE TABLE IF NOT EXISTS notifications (
            id          INTEGER PRIMARY KEY AUTOINCREMENT,
            type        TEXT NOT NULL,
            title       TEXT NOT NULL,
            body        TEXT,
            file_path   TEXT,
            meta        TEXT,
            status      TEXT NOT NULL DEFAULT 'pending',
            action      TEXT,
            created_at  INTEGER NOT NULL,
            resolved_at INTEGER
          );
          CREATE INDEX IF NOT EXISTS idx_notif_status ON notifications(status);

          CREATE TABLE IF NOT EXISTS sync_history (
            id          INTEGER PRIMARY KEY AUTOINCREMENT,
            direction   TEXT NOT NULL,
            file_path   TEXT,
            status      TEXT NOT NULL,
            commit_sha  TEXT,
            message     TEXT,
            created_at  INTEGER NOT NULL
          );

          CREATE TABLE IF NOT EXISTS webhooks (
            id         INTEGER PRIMARY KEY AUTOINCREMENT,
            name       TEXT NOT NULL,
            url        TEXT NOT NULL,
            events     TEXT NOT NULL,
            secret     TEXT,
            active     INTEGER NOT NULL DEFAULT 1,
            created_at INTEGER NOT NULL,
            UNIQUE(name)
          );

          CREATE TABLE IF NOT EXISTS webhook_log (
            id         INTEGER PRIMARY KEY AUTOINCREMENT,
            webhook_id INTEGER NOT NULL,
            event      TEXT NOT NULL,
            status     INTEGER,
            response   TEXT,
            created_at INTEGER NOT NULL
          );

          CREATE TABLE IF NOT EXISTS machines (
            hostname   TEXT PRIMARY KEY,
            os         TEXT,
            arch       TEXT,
            last_seen  INTEGER,
            first_seen INTEGER
          );

          CREATE TABLE IF NOT EXISTS tags (
            id         INTEGER PRIMARY KEY AUTOINCREMENT,
            name       TEXT NOT NULL,
            commit_sha TEXT,
            comment    TEXT,
            created_at INTEGER NOT NULL
          );

          CREATE TABLE IF NOT EXISTS inbound_webhook_log (
            id          INTEGER PRIMARY KEY AUTOINCREMENT,
            provider    TEXT NOT NULL,
            event_type  TEXT,
            verified    INTEGER NOT NULL DEFAULT 0,
            body_size   INTEGER,
            created_at  INTEGER NOT NULL
          );
          CREATE INDEX IF NOT EXISTS idx_inbound_provider ON inbound_webhook_log(provider);

          INSERT OR REPLACE INTO schema_meta (key, value) VALUES ('version', '#{SCHEMA_VERSION}');
        SQL
      end
    end

    def serialise(value, type)
      case type
      when 'json'   then JSON.generate(value)
      when 'integer' then value.to_s
      when 'float'  then value.to_s
      else value.to_s
      end
    end

    def deserialise(value, type)
      case type
      when 'json'    then JSON.parse(value)
      when 'integer' then value.to_i
      when 'float'   then value.to_f
      when 'boolean' then value == 'true'
      else value
      end
    end

    def value_type(value)
      case value
      when Hash, Array then 'json'
      when Integer     then 'integer'
      when Float       then 'float'
      when TrueClass, FalseClass then 'boolean'
      else 'string'
      end
    end
  end
end
