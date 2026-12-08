require 'json'

package = JSON.parse(File.read(File.join(__dir__, 'package.json')))

Pod::Spec.new do |s|
  s.name = 'YbSpeech'
  s.version = package['version']
  s.summary = package['description']
  s.license = package['license']
  s.homepage = 'https://call.aevis.cn'
  s.author = 'yiban'
  # 本地 :path 引入，source 不会被真正拉取，占位即可
  s.source = { :path => '.' }
  s.source_files = 'ios/Sources/**/*.{swift,h,m,c,cc,mm,cpp}'
  s.ios.deployment_target = '14.0'
  s.dependency 'Capacitor'
  s.swift_version = '5.1'
end
