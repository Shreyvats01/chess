# Compiles Stockfish 19 and the UCI bridge for iOS. The .cpp files in Classes/
# forward to ../src so that Android, Linux and iOS share one copy of the source.
base_defines = 'NDEBUG=1 NNUE_EMBEDDING_OFF=1 SF_NO_SHM=1 IS_64BIT=1 USE_POPCNT=1'

Pod::Spec.new do |s|
  s.name             = 'stockfish_bridge'
  s.version          = '19.0.0'
  s.summary          = 'In-process Stockfish 19 spoken to over UCI.'
  s.description      = 'Stockfish 19 compiled into the app and driven over UCI through FFI.'
  s.homepage         = 'https://stockfishchess.org'
  s.license          = { :type => 'GPL-3.0', :file => '../src/stockfish/Copying.txt' }
  s.author           = { 'The Stockfish developers' => 'https://stockfishchess.org' }
  s.source           = { :path => '.' }
  s.source_files     = 'Classes/**/*.cpp'
  s.dependency 'Flutter'
  s.platform = :ios, '15.0'
  s.library = 'c++'

  s.pod_target_xcconfig = {
    'DEFINES_MODULE' => 'YES',
    'EXCLUDED_ARCHS[sdk=iphonesimulator*]' => 'i386',
    'CLANG_CXX_LANGUAGE_STANDARD' => 'c++17',
    'CLANG_CXX_LIBRARY' => 'libc++',
    'GCC_OPTIMIZATION_LEVEL' => '3',
    'GCC_PREPROCESSOR_DEFINITIONS' => "$(inherited) #{base_defines}",
    'GCC_PREPROCESSOR_DEFINITIONS[arch=arm64]' => "$(inherited) #{base_defines} USE_NEON=8",
    'GCC_PREPROCESSOR_DEFINITIONS[arch=x86_64]' => "$(inherited) #{base_defines} USE_SSE2=1 USE_SSSE3=1 USE_SSE41=1",
    'OTHER_CPLUSPLUSFLAGS' => '$(inherited) -fno-exceptions',
    'OTHER_CPLUSPLUSFLAGS[arch=x86_64]' => '$(inherited) -fno-exceptions -msse4.1 -mssse3 -mpopcnt',
  }
end
