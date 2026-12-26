Pod::Spec.new do |s|
  s.name = 'maian_native'
  s.version = '0.1.0'
  s.summary = 'Core Audio PCM decoder for Mai An acoustic analysis.'
  s.homepage = 'https://github.com/cmitsakopoulos/Mai-An-Lab'
  s.license = 'GPL-3.0'
  s.author = 'Mai An contributors'
  s.source = { :path => '.' }
  s.source_files = 'Classes/*.swift'
  s.platform = :ios, '17.0'
  s.dependency 'Flutter'
  s.frameworks = 'AudioToolbox', 'AVFoundation', 'CoreHaptics', 'CoreMedia', 'Speech'
  s.swift_version = '5.0'
end
