Pod::Spec.new do |s|
  s.name             = 'file_bridge'
  s.version          = '0.0.1'
  s.summary          = 'Files app picker for Spellbook.'
  s.description      = 'Pick a file from, or save a file to, the iOS Files app.'
  s.homepage         = 'https://github.com/vMariik/Spellbook-IOS'
  s.license          = { :type => 'Private' }
  s.author           = { 'Spellbook' => 'spellbook@example.com' }
  s.source           = { :path => '.' }
  s.source_files     = 'file_bridge/Sources/**/*.swift'
  s.dependency 'Flutter'
  s.platform         = :ios, '14.0'
  s.swift_version    = '5.0'
  s.pod_target_xcconfig = { 'DEFINES_MODULE' => 'YES' }
end
