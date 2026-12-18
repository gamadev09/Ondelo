# Kept the same way as the phone app (app/proguard-rules.pro), minus what the TV doesn't ship.
-dontobfuscate
-keepattributes SourceFile,LineNumberTable,Signature,InnerClasses,EnclosingMethod,Exceptions,*Annotation*
-assumenosideeffects class android.util.Log {
    public static int v(...);
    public static int d(...);
    public static int i(...);
}
-keep class org.mozilla.javascript.** { *; }
-keep class org.mozilla.classfile.** { *; }
-keep class org.schabi.newpipe.** { *; }
-keep class com.grack.nanojson.** { *; }
-keep class org.jsoup.** { *; }
-keep class com.metrolist.** { *; }
-keep class com.dokar.quickjs.** { *; }
-keep class io.ktor.** { *; }
-keep @kotlinx.serialization.Serializable class com.music.ondelo.** { *; }
-keepclasseswithmembernames,includedescriptorclasses class * { native <methods>; }
-keep class * extends com.google.protobuf.GeneratedMessageLite { *; }
-dontwarn org.bouncycastle.**
-dontwarn java.beans.**
-dontwarn java.lang.management.**
-dontwarn javax.el.**
-dontwarn javax.script.**
-dontwarn jdk.dynalink.**
-dontwarn org.ietf.jgss.**
-dontwarn ai.onnxruntime.**
-dontwarn com.google.errorprone.annotations.**
-dontwarn org.jspecify.annotations.**
