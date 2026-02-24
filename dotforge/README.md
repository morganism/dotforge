# DotForge

**Dotfiles synchronisation, bootstrap, and monitoring tool.**
Ruby + Sinatra PWA · SQLite3 · Cross-platform notifications · Plugin system · Ruby WASM

---

## Architecture

```
dotforge/
├── dotforge.rb              # Sinatra app, all routes
├── config.ru                # Rack entry point
├── Rakefile                 # CLI tasks
├── lib/
│   ├── db.rb                # SQLite3 — logs, KV, notifications, webhooks, machines, tags
│   ├── notifier.rb          # macOS (AppleScript) + Linux (zenity/notify-send)
│   ├── git_monitor.rb       # Git fetch/diff/status, vi swap detection, change windows
│   ├── config_manager.rb    # YAML config + rules engine
│   ├── sync_engine.rb       # Orchestrator — wires monitor + notifier + plugins
│   ├── bootstrap_manager.rb # Fresh machine setup (command/symlink/copy steps)
│   ├── tagger.rb            # Timestamped git tags
│   ├── plugin_loader.rb     # Plugin discovery + event dispatch
│   └── plugins/
│       ├── base_plugin.rb   # Plugin base class (subclass this)
│       ├── webhook_plugin.rb # HTTP webhook delivery with HMAC signing
│       └── slack_plugin.rb  # Slack incoming webhook
├── views/
│   └── index.erb            # Single-page PWA HTML
└── public/
    ├── manifest.json        # PWA manifest
    ├── sw.js                # Service worker (offline cache)
    ├── css/dotforge.css     # Terminal-amber industrial design
    └── js/dotforge.js       # SPA router, SSE, all page logic
```

---

## Install

```bash
# Clone your dotfiles repo if not already
git clone git@github.com:yourname/dotfiles.git ~/dotfiles

# Clone DotForge
git clone git@github.com:yourname/dotforge.git ~/dotforge
cd ~/dotforge

# Install deps
bundle install

# First run generates ~/.dotforge/dotforge.yml
bundle exec ruby dotforge.rb
```

Visit http://localhost:4567

---

## Config (~/.dotforge/dotforge.yml)

```yaml
git:
  repo: ~/dotfiles
  remote: origin
  branch: main

monitor:
  poll_interval: 60    # seconds between remote checks
  debounce: 5          # debounce local change notifications

scope:
  machines: [macbook.local, devbox]  # restrict to these hosts
  os: [macos, linux]
  days: [monday, tuesday, wednesday, thursday, friday]
  times: ["09:00-18:00"]

watch:
  - path: ~/.zshrc
    type: file
  - path: ~/.config/nvim
    type: directory

rules:
  - name: ssh_keys
    dirs: ["~/.ssh"]
    notify_only: true          # never auto-sync SSH keys

  - name: vim_configs
    regex: '.*\.(vim|lua)$'
    requires_approval: true
    approval_after: 3600       # approval required after 1hr change window

  - name: auto_sync_themes
    dirs: ["~/dotfiles/themes"]
    auto_sync: true            # pull silently, no notification

plugins:
  enabled:
    - webhook
    - slack

  slack:
    webhook_url: https://hooks.slack.com/services/...

bootstrap:
  steps:
    - name: install_homebrew
      os: [macos]
      command: '/bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"'
      check: 'which brew'

    - name: link_dotfiles
      type: symlink
      source: ~/dotfiles
      backup: true
      mappings:
        .zshrc:     ~/.zshrc
        .vimrc:     ~/.vimrc
        .gitconfig: ~/.gitconfig
```

---

## Notifications

### macOS
Uses `osascript` AppleScript `display dialog` — native buttons, no extra dependencies.

### Linux
- **zenity** (preferred): `apt install zenity` — full button support
- **notify-send** (fallback): buttons not supported, notification only

### Button actions
| Button  | Effect |
|---------|--------|
| Update  | Pulls remote changes immediately |
| Commit  | Auto-commits local changes |
| Details | Opens Sync page with diff viewer |
| Later   | Defers — no action |
| Cancel  | Dismisses |

### Vi swap detection
If a `.swp` file exists for a watched file, the **Update** button is suppressed and a warning is shown. You must save/close the file first.

### Change windows
`approval_after: 3600` — the first change within an hour requires no approval. After the window expires, approval is required before sync.

---

## CLI Tasks

```bash
bundle exec rake start          # start server
bundle exec rake dev            # start with file watcher (rerun)
bundle exec rake status         # git status summary
bundle exec rake bootstrap      # run bootstrap on this machine
bundle exec rake 'bootstrap:dry' # dry run
bundle exec rake 'tag[my comment]' # create timestamped tag
bundle exec rake 'logs:purge[7]'   # purge logs older than 7 days
```

---

## Plugins

Drop a `.rb` file into `~/.dotforge/plugins/` and restart.

```ruby
# ~/.dotforge/plugins/ntfy_plugin.rb
module DotForge::Plugins
  class NtfyPlugin < Base
    def on_remote_changed(files)
      # POST to ntfy.sh or similar
    end

    def on_sync_complete(result)
      log(:info, "Sync complete: #{result[:success]}")
    end
  end
end
```

Enable in config:
```yaml
plugins:
  enabled: [ntfy]
  ntfy:
    topic: my-dotforge-topic
    url: https://ntfy.sh
```

---

## SSE Events

The `/stream` endpoint emits Server-Sent Events:

| Event | Data |
|-------|------|
| `connected` | `{ ts }` |
| `remote_changed` | `{ files: [] }` |
| `local_changed` | `{ files: [] }` |
| `sync_complete` | `{ success:, files: }` |
| `show_diff` | `{ files: [] }` |
| `error` | `{ message }` |
| `notification_action` | `{ action:, files:, id: }` |

---

## API

| Method | Path | Description |
|--------|------|-------------|
| GET | `/api/status` | Full engine status |
| GET | `/api/git/status` | Git status |
| POST | `/api/sync/pull` | Pull remote changes |
| POST | `/api/sync/fetch` | Fetch from remote |
| GET | `/api/logs` | Application logs |
| GET | `/api/notifications` | Notification history |
| GET | `/api/config` | Current config YAML |
| PUT | `/api/config` | Save config YAML |
| GET | `/api/bootstrap/steps` | List bootstrap steps |
| POST | `/api/bootstrap/run` | Run bootstrap (SSE stream) |
| GET | `/api/tags` | Tag list |
| POST | `/api/tags` | Create tag |
| POST | `/api/tags/push` | Push tags to remote |
| GET | `/api/webhooks` | Registered webhooks |
| POST | `/api/webhooks` | Register webhook |
| GET | `/api/plugins` | Plugin status |
| POST | `/api/plugins/:name/toggle` | Enable/disable plugin |
| GET | `/api/machines` | Registered machines |
| GET | `/api/diff` | Git diff output |
| GET,PUT,DELETE | `/api/kv/:key` | KV store |

---

## Rubox / Ruby WASM

The **Rubox WASM** page embeds [rubox.vercel.app](https://rubox.vercel.app/) — a Ruby
interpreter running via WebAssembly in the browser. Useful for:

- Testing config parsing snippets
- Prototyping DotForge plugin logic
- Quick Ruby REPL without leaving the app

Rubox is experimental and third-party. Large initial load (~10–30s). Limited I/O.
See the [Rubox article](https://rubystacknews.com/2026/02/22/ruby-in-the-browser-exploring-rubox-and-the-future-of-ruby-wasm/) for details on its architecture.

---

## Database

SQLite3 WAL mode at `~/.dotforge/dotforge.db`.

Tables: `logs`, `kv_store`, `notifications`, `sync_history`, `webhooks`, `webhook_log`, `machines`, `tags`

Override path: `DOTFORGE_DB=/path/to/other.db`

---

## Environment Variables

| Variable | Default | Description |
|----------|---------|-------------|
| `DOTFORGE_PORT` | `4567` | HTTP port |
| `DOTFORGE_DB` | `~/.dotforge/dotforge.db` | SQLite3 path |
