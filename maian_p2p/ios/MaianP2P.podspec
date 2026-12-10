Pod::Spec.new do |s|
  s.name = 'MaianP2P'
  s.version = '0.1.0'
  s.summary = 'Mai An Companion remote link over iroh.'
  s.homepage = 'https://github.com/cmitsakopoulos/Mai-An-Lab'
  s.license = 'GPL-3.0'
  s.author = 'Mai An contributors'
  s.source = { :path => '.' }
  s.platform = :ios, '17.0'
  s.user_target_xcconfig = { 'MAIAN_EMBEDDED_P2P' => 'YES' }
  s.vendored_frameworks = 'MaianP2P.xcframework'
end
