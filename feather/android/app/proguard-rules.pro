# R8 optimization rules for DSH Feather release builds (Flutter merges its own rules on top).

-keep class io.github.mjyoke1111.dsh_feather.MainActivity { *; }
-keep class io.github.mjyoke1111.dsh_feather.runtime.FeatherDshService { *; }
-keep class io.github.mjyoke1111.dsh_feather.runtime.FeatherRuntimePlugin { *; }
-keep class io.flutter.plugins.GeneratedPluginRegistrant { *; }
-keep class androidx.core.content.FileProvider { *; }

# Keep XZ decoder classes invoked during streaming rootfs extraction.
-keep class org.tukaani.xz.** { *; }
