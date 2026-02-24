# frozen_string_literal: true
# config.ru — Root Rack configuration. Delegates to dotforge/config.ru.
#
# This is what `rackup`, Puma, and hosting platforms look for.
# All application logic lives in dotforge/.

dotforge_root = File.expand_path('dotforge', __dir__)
$LOAD_PATH.unshift(File.join(dotforge_root, 'lib'))

# Change to dotforge dir so relative paths inside the app (views, public)
# resolve correctly without any changes to the dotforge codebase.
Dir.chdir(dotforge_root)

require File.join(dotforge_root, 'dotforge')

run DotForge::App
