# config.ru — DotForge Rack configuration
$LOAD_PATH.unshift(File.join(File.dirname(__FILE__), 'lib'))
require_relative 'dotforge'

run DotForge::App
