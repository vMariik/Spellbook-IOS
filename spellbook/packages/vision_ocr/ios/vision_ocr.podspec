Pod::Spec.new do |s|
  s.name             = 'vision_ocr'
  s.version          = '0.0.1'
  s.summary          = 'Apple Vision text recognition for Spellbook.'
  s.description      = 'Apple Vision text recognition for Spellbook (iOS).'
  s.homepage         = 'https://github.com/vMariik/Spellbook-IOS'
  s.license          = { :type => 'Private' }
  s.author           = { 'Spellbook' => 'spellbook@example.com' }
  s.source           = { :path => '.' }
  s.source_files     = 'vision_ocr/Sources/**/*.swift'
  s.dependency 'Flutter'
  s.platform         = :ios, '13.0'
  s.swift_version    = '5.0'
  s.pod_target_xcconfig = { 'DEFINES_MODULE' => 'YES' }
end
