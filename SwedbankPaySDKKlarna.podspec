Pod::Spec.new do |s|
  s.name             = 'SwedbankPaySDKKlarna'
  s.version          = ENV['RELEASE_TAG_NAME'] || '0.1-local'
  s.summary          = 'Swedbank Pay SDK Klarna additions for iOS.'

  s.description      = <<-DESC
This pod contains optional Klarna payment support for the native payment
session of the Swedbank Pay SDK.
                       DESC

  s.homepage         = 'https://github.com/SwedbankPay/swedbank-pay-sdk-ios'
  s.license          = { :type => 'Apache 2.0', :file => 'LICENSE' }
  s.author           = 'Swedbank Pay'
  s.source           = { :git => 'https://github.com/SwedbankPay/swedbank-pay-sdk-ios.git', :tag => s.version.to_s }

  s.ios.deployment_target = '11.0'
  s.swift_versions = '5.0', '5.1'
  
  s.dependency 'SwedbankPaySDK', s.version.to_s
  s.dependency 'KlarnaMobileSDK/KlarnaPayments', '2.17.0'

  s.source_files = 'SwedbankPaySDKKlarna/Classes/**/*'
end
