Pod::Spec.new do |s|
  s.name             = 'mobile_video_pro'
  s.version          = '0.1.0'
  s.summary          = 'Flutter mobile video export toolkit'
  s.description      = 'Cross-platform video export utilities and native bridge.'
  s.homepage         = 'https://example.invalid/mobile_video_pro'
  s.license          = { :type => 'MIT' }
  s.author           = { 'Mobile Video Pro' => 'dev@example.invalid' }
  s.source           = { :path => '.' }
  s.source_files     = 'Classes/**/*'
  s.dependency 'Flutter'
  # AVFoundation: reader/writer export pipeline. VideoToolbox + CoreMedia:
  # encoder capability probes (HDR Main10, HEVC-with-alpha). Photos: gallery
  # publishing. ImageIO: watermark image loading. (PhotosUI is not needed:
  # the plugin presents no picker.)
  s.frameworks       = 'AVFoundation', 'CoreMedia', 'VideoToolbox', 'Photos', 'ImageIO'
  # iOS 14 floor: the Swift code references HEVC-with-alpha and HEVC
  # Main10 profile symbols (AVVideoCodecType.hevcWithAlpha,
  # AVVideoProfileLevelH265Main10AutoLevel) without availability guards.
  s.platform = :ios, '14.0'
  s.swift_version = '5.0'
end
