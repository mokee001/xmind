Pod::Spec.new do |s|
  s.name = 'EchooApple'
  s.version = '1.0.0'
  s.summary = 'Echoo pet template engine'
  s.homepage = 'https://github.com/mokee001/xmind'
  s.license = { :type => 'Proprietary' }
  s.author = 'Echoo'
  s.source = { :git => '' }
  s.platform = :ios, '15.1'
  s.swift_version = '5.9'
  s.static_framework = true
  s.source_files = 'Sources/EchooApple/**/*.swift'
  s.dependency 'EchooCore'
  s.resources = 'Sources/EchooApple/Resources/BlueSky', 'Sources/EchooApple/Resources/FivePet'
end
