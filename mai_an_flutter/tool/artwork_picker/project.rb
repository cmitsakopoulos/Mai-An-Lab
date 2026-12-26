# Build a standalone XCUITest runner in the caller's temporary directory.
require 'xcodeproj'
require 'zlib'

# Two 900 x 600 PNGs. No input files or real photos.
def chunk(type, data)
  [data.bytesize].pack('N') + type + data + [Zlib.crc32(type + data)].pack('N')
end
{ 'Magenta' => "\xff\0\xff".b, 'Cyan' => "\0\xff\xff".b }.each do |name, rgb|
  rows = ("\0".b + rgb * 900) * 600
  File.binwrite("#{name}.png", "\x89PNG\r\n\x1a\n".b +
    chunk('IHDR', [900, 600, 8, 2, 0, 0, 0].pack('NNCCCCC')) +
    chunk('IDAT', Zlib.deflate(rows)) + chunk('IEND', ''))
end

project = Xcodeproj::Project.new('PhotoChecks.xcodeproj')
target = project.new_target(:ui_test_bundle, 'PhotoChecks', :ios, '17.0')
target.add_file_references([project.main_group.new_file('ArtworkUITests.swift')])
target.build_configurations.each do |config|
  config.build_settings['PRODUCT_BUNDLE_IDENTIFIER'] = 'lab.maian.PhotoChecks'
  config.build_settings['GENERATE_INFOPLIST_FILE'] = 'YES'
  config.build_settings['SWIFT_VERSION'] = '5.0'
end
project.save
scheme = Xcodeproj::XCScheme.new
scheme.add_build_target(target)
scheme.add_test_target(target)
scheme.save_as(project.path, 'PhotoChecks')
