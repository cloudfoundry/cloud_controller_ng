ENV['BUNDLE_GEMFILE'] ||= File.expand_path('../Gemfile', __dir__)

$LOAD_PATH.unshift(File.expand_path('../lib', __dir__))
$LOAD_PATH.unshift(File.expand_path('../app', __dir__))
$LOAD_PATH.unshift(File.expand_path('../middleware', __dir__))

require 'bundler/setup' # Set up gems listed in the Gemfile.

begin
  require 'bootsnap/setup' # Speed up boot time by caching expensive operations (development/test only).
rescue LoadError
  # bootsnap is not available in production; skip it.
end
