@echo off
setlocal
rem Local APK build helper: JDK 21 (Capacitor 7 needs Java 21), SDK and gradle cache from F:/Operit/android-build
set JAVA_HOME=F:\Operit\android-build\jdk-21.0.12.1+1
set ANDROID_HOME=F:\Operit\android-build\sdk
set ANDROID_SDK_ROOT=F:\Operit\android-build\sdk
set GRADLE_USER_HOME=F:\Operit\android-build\gradle-home
set GRADLE_OPTS=-Xmx128m -XX:+UseSerialGC
rem Child JVMs (javac/jlink spawned by AGP) default to 1/4 of physical RAM; cap them too
set JAVA_TOOL_OPTIONS=-Xmx512m -XX:+UseSerialGC
call F:\Operit\android-build\gradle-8.13\bin\gradle.bat --no-daemon --console=plain -Dorg.gradle.workers.max=1 -Dorg.gradle.parallel=false "-Dorg.gradle.jvmargs=-Xmx1024m -Xss512k -XX:+UseSerialGC -XX:MaxMetaspaceSize=384m -XX:ReservedCodeCacheSize=96m" %*
endlocal
