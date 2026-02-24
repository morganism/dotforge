# frozen_string_literal: true
# Gemfile — Root Gemfile delegates to dotforge/Gemfile.
#
# This means `bundle install` at the repo root installs all DotForge
# dependencies. Add repo-level dev/CI gems here — they won't bleed
# into the dotforge runtime.

source 'https://rubygems.org'

# Pull in the full dotforge gem set
eval_gemfile File.expand_path('dotforge/Gemfile', __dir__)

# ── Root-level extras (CI, testing, tooling) ──────────────────────────────
group :development, :test do
  gem 'rspec',   '~> 3.13'
  gem 'rack-test','~> 2.1'
  gem 'rubocop', '~> 1.65', require: false
end
