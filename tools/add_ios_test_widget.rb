# Adds the TestWidget extension to the Xcode project (CI only, branch
# ios-widget-test). Uses the xcodeproj gem, so nobody edits project.pbxproj by hand.
require 'xcodeproj'

project = Xcodeproj::Project.open('app/ios/Runner.xcodeproj')
runner = project.targets.find { |t| t.name == 'Runner' }
abort 'already added' if project.targets.any? { |t| t.name == 'TestWidget' }

widget = project.new_target(:app_extension, 'TestWidget', :ios, '15.0')
group = project.main_group.new_group('TestWidget', 'TestWidget')
widget.add_file_references([group.new_file('TestWidget.swift')])
group.new_file('Info.plist')
widget.add_system_framework(%w[WidgetKit SwiftUI])

# Same modes as Runner (Debug, Release, Profile), with Flutter's version numbers.
runner.build_configurations.each do |c|
  next if widget.build_configurations.any? { |w| w.name == c.name }
  widget.add_build_configuration(c.name, :release)
end
flutter = project.files.find { |f| f.path.to_s.end_with?('Generated.xcconfig') }
widget.build_configurations.each do |c|
  c.base_configuration_reference = flutter if flutter
  c.build_settings.merge!(
    'PRODUCT_NAME' => '$(TARGET_NAME)',
    'PRODUCT_BUNDLE_IDENTIFIER' => 'io.github.kosokotemilade762.lorachat.TestWidget',
    'INFOPLIST_FILE' => 'TestWidget/Info.plist',
    'IPHONEOS_DEPLOYMENT_TARGET' => '15.0',
    'SWIFT_VERSION' => '5.0',
    'TARGETED_DEVICE_FAMILY' => '1,2',
    'SKIP_INSTALL' => 'YES',
    'APPLICATION_EXTENSION_API_ONLY' => 'YES',
    'CODE_SIGNING_ALLOWED' => 'NO',
    'LD_RUNPATH_SEARCH_PATHS' => ['$(inherited)', '@executable_path/Frameworks',
                                  '@executable_path/../../Frameworks'],
  )
end

runner.add_dependency(widget)
embed = runner.new_copy_files_build_phase('Embed Foundation Extensions')
embed.symbol_dst_subfolder_spec = :plug_ins
embed.add_file_reference(widget.product_reference).settings =
  { 'ATTRIBUTES' => ['RemoveHeadersOnCopy'] }
# Before Flutter's "Thin Binary" script, or Xcode reports a dependency cycle.
phases = runner.build_phases
thin = phases.find { |p| p.respond_to?(:name) && p.name == 'Thin Binary' }
if thin
  phases.delete(embed)
  phases.insert(phases.index(thin), embed)
end
project.save
puts 'TestWidget added'
