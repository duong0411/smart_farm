Pod::Spec.new do |s|
  s.name             = 'pest_ncnn'
  s.version          = '1.0.0'
  s.summary          = 'Pest / object NCNN FFI for Smart Farm'
  s.description      = 'C API pest_ncnn_* YOLOv8 detect (bestsau) via ncnn'
  s.homepage         = 'https://github.com/duong0411/smart_farm'
  s.license          = { :type => 'MIT' }
  s.author           = { 'duong0411' => 'duong0411@users.noreply.github.com' }
  s.source           = { :path => '.' }
  s.platform         = :ios, '15.0'

  s.source_files = [
    'Classes/**/*.{h,m,mm,cpp}',
    'Sources/**/*.{h,cpp}',
  ]
  s.public_header_files = 'Sources/pest_ncnn_api.h', 'Classes/PestNcnnPlugin.h'

  s.dependency 'Flutter'
  s.libraries = 'c++'
  s.static_framework = true

  s.prepare_command = <<-CMD
    set -e
    test -f Sources/pest_engine.cpp
    test -f Sources/pest_ncnn_api.h
    if [ ! -d "ncnn.framework" ] || [ ! -d "openmp.framework" ]; then
      echo "Downloading ncnn iOS frameworks..."
      curl -fL --retry 3 -o ncnn-ios.zip "https://github.com/Tencent/ncnn/releases/download/20250916/ncnn-20250916-ios.zip"
      unzip -qo ncnn-ios.zip
      rm -f ncnn-ios.zip
    fi
    test -d ncnn.framework
    test -d openmp.framework
  CMD

  s.vendored_frameworks = 'ncnn.framework', 'openmp.framework'

  s.pod_target_xcconfig = {
    'DEFINES_MODULE' => 'YES',
    'CLANG_CXX_LANGUAGE_STANDARD' => 'c++17',
    'CLANG_CXX_LIBRARY' => 'libc++',
    'GCC_SYMBOLS_PRIVATE_EXTERN' => 'NO',
    'GCC_INLINES_ARE_PRIVATE_EXTERN' => 'NO',
    'HEADER_SEARCH_PATHS' => '$(inherited) "${PODS_TARGET_SRCROOT}/Sources" "${PODS_TARGET_SRCROOT}/Classes" "${PODS_TARGET_SRCROOT}/ncnn.framework/Headers"',
    'FRAMEWORK_SEARCH_PATHS' => '$(inherited) "${PODS_TARGET_SRCROOT}"',
    'OTHER_CPLUSPLUSFLAGS' => '-frtti -fexceptions -fvisibility=default',
    'OTHER_CFLAGS' => '-fvisibility=default',
    'EXCLUDED_ARCHS[sdk=iphonesimulator*]' => 'i386',
  }

  s.user_target_xcconfig = {
    'OTHER_LDFLAGS' => '$(inherited) -ObjC',
  }
end
