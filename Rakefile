# frozen_string_literal: true
# Rakefile — Root Rakefile. Loads dotforge tasks + adds repo-level tasks.

DOTFORGE_ROOT = File.expand_path('dotforge', __dir__)

# ── Import all dotforge rake tasks ────────────────────────────────────────────
# We load the dotforge Rakefile in its own namespace so task names don't clash
# with any root-level tasks.
namespace :dotforge do
  # Switch cwd for the sub-Rakefile so its relative paths work
  Dir.chdir(DOTFORGE_ROOT) do
    load File.join(DOTFORGE_ROOT, 'Rakefile')
  end
end

# ── Convenience aliases at root level ─────────────────────────────────────────
desc 'Start DotForge daemon'
task start:   :'dotforge:daemon:start'

desc 'Stop DotForge daemon'
task stop:    :'dotforge:daemon:stop'

desc 'Restart DotForge daemon'
task restart: :'dotforge:daemon:restart'

desc 'Show DotForge daemon status'
task status:  :'dotforge:daemon:status'

desc 'Run in foreground (dev mode with reloader)'
task dev:     :'dotforge:dev'

desc 'Bootstrap this machine'
task bootstrap: :'dotforge:bootstrap:run'

desc 'Run test suite'
task :spec do
  exec 'bundle exec rspec'
end

desc 'Run linter'
task :lint do
  exec 'bundle exec rubocop --parallel dotforge/lib dotforge/bin'
end

# Default: show daemon status
task default: :status
