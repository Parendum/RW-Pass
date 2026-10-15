#!/usr/bin/env ruby
# Idempotent source registration. Checked-in pbxproj files already contain these changes.
require 'xcodeproj'
root=File.expand_path('..',__dir__)
%w[ios macos].each do |platform|
  project=Xcodeproj::Project.open("#{root}/app/#{platform}/Runner.xcodeproj")
  runner=project.targets.find {|t|t.name=='Runner'}
  group=project.main_group.find_subpath('Runner',false)
  (%w[RWKeychain.swift PlatformBridge.swift] + (platform=='ios' ? ['SceneDelegate.swift'] : [])).each do |file|
    ref=group.files.find {|f|f.path==file} || group.new_file(file)
    runner.add_file_references([ref]) unless runner.source_build_phase.files_references.include?(ref)
  end
  project.build_configurations.each {|c|c.build_settings['MACOSX_DEPLOYMENT_TARGET']='12.0';c.build_settings['ARCHS']='$(ARCHS_STANDARD)'} if platform=='macos'
  project.targets.each {|t|t.build_configurations.each {|c|c.build_settings['MACOSX_DEPLOYMENT_TARGET']='12.0';c.build_settings['ARCHS']='$(ARCHS_STANDARD)'}} if platform=='macos'
  if platform=='macos'
    # Data Protection Keychain access requires a genuine developer signature/profile.
    project.build_configurations.each {|c|c.build_settings.delete('CODE_SIGN_IDENTITY') if c.build_settings['CODE_SIGN_IDENTITY']=='-'}
    attributes=project.root_object.attributes['TargetAttributes'] ||= {}
    project.targets.select {|t|['Runner','RunnerTests'].include?(t.name)}.each do |target|
      target.build_configurations.each do |config|
        config.build_settings.merge!({'CODE_SIGN_STYLE'=>'Automatic','CODE_SIGN_IDENTITY'=>'Apple Development','DEVELOPMENT_TEAM'=>'$(RW_PASS_DEVELOPMENT_TEAM)','PROVISIONING_PROFILE_SPECIFIER'=>''})
        config.build_settings.delete('PROVISIONING_PROFILE')
        config.build_settings['CODE_SIGN_ENTITLEMENTS']=config.name=='Release' ? 'Runner/Release.entitlements' : 'Runner/DebugProfile.entitlements' if target==runner
      end
      target_attributes=attributes[target.uuid] ||= {}
      target_attributes.delete('DevelopmentTeam')
      target_attributes['ProvisioningStyle']='Automatic'
    end
    # Keep workstation-specific team selection outside the tracked project.
    %w[Debug Release].each do |name|
      path="#{root}/app/macos/Runner/Configs/#{name}.xcconfig"
      contents=File.read(path)
      local_include='#include? "../../../../.local-notes/apple-signing.xcconfig"'
      File.write(path,"#{contents.chomp}\n#{local_include}\n") unless contents.lines.any? {|line|line.strip==local_include}
    end
    capabilities=attributes[runner.uuid]['SystemCapabilities'] ||= {}
    capabilities['com.apple.Keychain']={'enabled'=>1}
    capabilities['com.apple.Sandbox']={'enabled'=>0}
    %w[DebugProfile Release].each do |name|
      path="#{root}/app/macos/Runner/#{name}.entitlements"
      entitlements=Xcodeproj::Plist.read_from_path(path)
      groups=['$(AppIdentifierPrefix)$(PRODUCT_BUNDLE_IDENTIFIER)']
      if entitlements['keychain-access-groups']!=groups || entitlements['com.apple.security.app-sandbox']!=false
        entitlements['keychain-access-groups']=groups
        entitlements['com.apple.security.app-sandbox']=false
        Xcodeproj::Plist.write_to_path(entitlements,path)
      end
    end
  end
  runner.build_configurations.each do |config|
    config.build_settings['ENABLE_USER_SCRIPT_SANDBOXING']='NO'
    if platform=='ios'
      config.build_settings['IPHONEOS_DEPLOYMENT_TARGET']='15.0'
      config.build_settings['CODE_SIGN_ENTITLEMENTS']='Runner/Runner.entitlements'
      config.build_settings['PRODUCT_BUNDLE_IDENTIFIER']='wang.ruiz.rwpass'
      config.build_settings['OTHER_LDFLAGS']=['$(inherited)','-force_load','$(BUILT_PRODUCTS_DIR)/rw-pass-rust/librw_pass_core.a','-Wl,-u,_rw_call','-Wl,-u,_rw_free','-framework','Security','-framework','SystemConfiguration','-lc++','-lresolv']
    end
  end
  phase=runner.shell_script_build_phases.find {|p|p.name=='Build Rust vault engine'} || runner.new_shell_script_build_phase('Build Rust vault engine')
  phase.shell_script="\"$PROJECT_DIR/../../scripts/build-rust-apple.sh\" #{platform}\n"
  phase.always_out_of_date='1'
  phase.output_paths=['$(BUILT_PRODUCTS_DIR)/rw-pass-rust/librw_pass_core.a'] if platform=='ios'
  runner.build_phases.delete(phase);runner.build_phases.insert(0,phase)
  if platform=='ios'
    ext=project.targets.find {|t|t.name=='CredentialProvider'} || project.new_target(:app_extension,'CredentialProvider',:ios,'15.0')
    eg=project.main_group.find_subpath('CredentialProvider',true);eg.set_source_tree('<group>');eg.set_path('CredentialProvider')
    %w[CredentialProviderViewController.swift RWKeychain.swift].each do |file|
      ref=eg.files.find {|f|f.path==file} || eg.new_file(file)
      ext.add_file_references([ref]) unless ext.source_build_phase.files_references.include?(ref)
    end
    ext.build_configurations.each do |config|
      config.build_settings.merge!({'PRODUCT_NAME'=>'CredentialProvider','PRODUCT_BUNDLE_IDENTIFIER'=>'wang.ruiz.rwpass.CredentialProvider','INFOPLIST_FILE'=>'CredentialProvider/Info.plist','CODE_SIGN_ENTITLEMENTS'=>'CredentialProvider/CredentialProvider.entitlements','SWIFT_VERSION'=>'5.0','TARGETED_DEVICE_FAMILY'=>'1,2','IPHONEOS_DEPLOYMENT_TARGET'=>'15.0','SKIP_INSTALL'=>'YES','APPLICATION_EXTENSION_API_ONLY'=>'YES','LD_RUNPATH_SEARCH_PATHS'=>['$(inherited)','@executable_path/Frameworks','@executable_path/../../Frameworks'],'CODE_SIGN_STYLE'=>'Automatic'})
    end
    runner.add_dependency(ext) unless runner.dependencies.any? {|d|d.target==ext}
    embed=runner.copy_files_build_phases.find {|p|p.name=='Embed App Extensions'} || runner.new_copy_files_build_phase('Embed App Extensions')
    embed.dst_subfolder_spec='13'
    unless embed.files_references.include?(ext.product_reference)
      build=embed.add_file_reference(ext.product_reference);build.settings={'ATTRIBUTES'=>['RemoveHeadersOnCopy']}
    end
    # Put embedding before Flutter thinning to avoid a dependency cycle.
    runner.build_phases.delete(embed); index=runner.build_phases.index {|p|p.respond_to?(:name) && p.name=='Thin Binary'} || runner.build_phases.length;runner.build_phases.insert(index,embed)
    project.build_configurations.each {|c|c.build_settings['IPHONEOS_DEPLOYMENT_TARGET']='15.0';c.build_settings['ARCHS[sdk=iphonesimulator*]']='arm64'}
  end
  project.save
end
