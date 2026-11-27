Pod::Spec.new do |s|
  s.name             = 'astrchat_notifier'
  s.version          = '0.1.0'
  s.summary          = 'Zero-dependency native iOS local notifications for AstrChat.'
  s.description      = 'Native UNUserNotificationCenter bridge for AstrChat.'
  s.homepage         = 'https://github.com/Benalez/yeling-chat'
  s.license          = { :type => 'MIT' }
  s.author           = { 'AstrChat' => 'dev@astrchat.local' }
  s.source           = { :path => '.' }
  s.source_files     = 'Classes/**/*'
  s.public_header_files = 'Classes/**/*.h'
  s.resources        = ['Resources/*.wav']
  s.dependency 'Flutter'
  s.platform         = :ios, '12.0'
  s.frameworks       = 'UserNotifications', 'UIKit', 'AVFoundation'
  s.pod_target_xcconfig = { 'DEFINES_MODULE' => 'YES' }
end
