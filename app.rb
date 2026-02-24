# frozen_string_literal: true
# app.rb — Root entry point. Delegates entirely to dotforge/.
#
# This file exists so the repo root looks like a normal Ruby app to
# hosting tooling (Heroku, Render, Fly.io, etc.) while all real logic
# lives in the dotforge/ subdirectory.

DOTFORGE_ROOT = File.expand_path('dotforge', __dir__)
$LOAD_PATH.unshift(File.join(DOTFORGE_ROOT, 'lib'))

require File.join(DOTFORGE_ROOT, 'dotforge')
