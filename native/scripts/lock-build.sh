# Sourced from the native directory by each compiler entry point. The Swift
# bindings and CEF objects are shared even when the .app destinations differ.
# macOS lockf holds this file descriptor until the build script exits.
mkdir -p .build
exec 9>>.build/compile.lock
/usr/bin/lockf 9
