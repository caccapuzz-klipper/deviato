#!/usr/bin/env ruby
# frozen_string_literal: true

require 'xcodeproj'

project_path = ARGV[0] || File.expand_path('../test/ios/Runner.xcodeproj', __dir__)
project = Xcodeproj::Project.open(project_path)

runner_target = project.targets.find { |t| t.name == 'Runner' }
raise 'Target Runner non trovato nel progetto Xcode' unless runner_target

# Assicura entitlements App Group su Runner.
runner_target.build_configurations.each do |config|
  config.build_settings['CODE_SIGN_ENTITLEMENTS'] = 'Runner/Runner.entitlements'
end

widget_target = project.targets.find { |t| t.name == 'DeviatoWidget' }
unless widget_target
  widget_target = project.new_target(:app_extension, 'DeviatoWidget', :ios, '17.0')
end

# Gruppo file DeviatoWidget.
widget_group = project.main_group.find_subpath('DeviatoWidget', true)
widget_group.set_source_tree('<group>')
widget_group.set_path('DeviatoWidget')

swift_file = widget_group.files.find { |f| f.path == 'DeviatoWidget.swift' } ||
             widget_group.new_file('DeviatoWidget.swift')
plist_file = widget_group.files.find { |f| f.path == 'Info.plist' } ||
             widget_group.new_file('Info.plist')
entitlements_file = widget_group.files.find { |f| f.path == 'DeviatoWidget.entitlements' } ||
                    widget_group.new_file('DeviatoWidget.entitlements')

# Evita avvisi per file non compilati; solo DeviatoWidget.swift sta in Compile Sources.
unless widget_target.source_build_phase.files_references.include?(swift_file)
  widget_target.add_file_references([swift_file])
end
_ = [plist_file, entitlements_file]

# Configurazioni di build della Widget Extension.
team_id = runner_target.build_configurations.first&.build_settings&.fetch('DEVELOPMENT_TEAM', nil)
widget_target.build_configurations.each do |config|
  bs = config.build_settings
  bs['PRODUCT_NAME'] = '$(TARGET_NAME)'
  bs['PRODUCT_BUNDLE_IDENTIFIER'] = 'it.caccapuzz.deviato.DeviatoWidget'
  bs['INFOPLIST_FILE'] = 'DeviatoWidget/Info.plist'
  bs['CODE_SIGN_ENTITLEMENTS'] = 'DeviatoWidget/DeviatoWidget.entitlements'
  bs['APPLICATION_EXTENSION_API_ONLY'] = 'YES'
  bs['CODE_SIGN_STYLE'] = 'Automatic'
  bs['SWIFT_VERSION'] = '5.0'
  bs['IPHONEOS_DEPLOYMENT_TARGET'] = '17.0'
  bs['TARGETED_DEVICE_FAMILY'] = '1,2'
  bs['GENERATE_INFOPLIST_FILE'] = 'NO'
  bs['SKIP_INSTALL'] = 'YES'
  bs['MARKETING_VERSION'] = '1.0.0'
  bs['CURRENT_PROJECT_VERSION'] = '1'
  bs['CLANG_ENABLE_MODULES'] = 'YES'
  bs['LD_RUNPATH_SEARCH_PATHS'] = [
    '$(inherited)',
    '@executable_path/Frameworks',
    '@executable_path/../../Frameworks'
  ]
  bs['DEVELOPMENT_TEAM'] = team_id if team_id && !team_id.empty?
end

# Dipendenza Runner -> DeviatoWidget.
unless runner_target.dependencies.any? { |d| d.target == widget_target }
  runner_target.add_dependency(widget_target)
end

# Embedding in Runner.app/PlugIns.
embed_phase = runner_target.copy_files_build_phases.find do |p|
  p.name == 'Embed Foundation Extensions' || p.dst_subfolder_spec == '13'
end
unless embed_phase
  embed_phase = runner_target.new_copy_files_build_phase('Embed Foundation Extensions')
  embed_phase.dst_subfolder_spec = '13'
end

product_ref = widget_target.product_reference
unless embed_phase.files_references.include?(product_ref)
  build_file = embed_phase.add_file_reference(product_ref, true)
  build_file.settings = { 'ATTRIBUTES' => ['RemoveHeadersOnCopy'] }
end

# Evita il ciclo di build Xcode 15+ spostando "Embed Foundation Extensions" prima di "Thin Binary".
thin_idx = runner_target.build_phases.index { |p| p.respond_to?(:name) && p.name == 'Thin Binary' }
embed_idx = runner_target.build_phases.index(embed_phase)
if thin_idx && embed_idx && embed_idx > thin_idx
  runner_target.build_phases.delete_at(embed_idx)
  runner_target.build_phases.insert(thin_idx, embed_phase)
end

project.save
puts 'DeviatoWidget extension configurata con successo in Runner.xcodeproj'
