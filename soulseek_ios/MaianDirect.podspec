Pod::Spec.new do |s|
  s.name = 'MaianDirect'
  s.version = '0.1.0'
  s.summary = 'Mai An foreground Soulseek client for iPhone.'
  s.homepage = 'https://github.com/cmitsakopoulos/Mai-An-Lab'
  s.license = { :type => 'GPL-3.0 with section 7 additional terms', :file => '../soulseek_engine/LICENSE' }
  s.author = 'Mai An contributors'
  s.source = { :path => '.' }
  s.platform = :ios, '17.0'
  sim_arch = { 'EXCLUDED_ARCHS[sdk=iphonesimulator*]' => 'i386 x86_64' }
  s.pod_target_xcconfig = sim_arch
  s.user_target_xcconfig = sim_arch.merge('MAIAN_EMBEDDED_DIRECT' => 'YES')
  s.vendored_frameworks = 'MaianDirect.xcframework'
end
