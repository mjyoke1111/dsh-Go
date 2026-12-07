# Minimal R8 optimization rules for DSH Feather release builds (Flutter merges its own rules on top).
# Keep only reflection entry points so R8 strips unused XZ encoders and dead members.

-keep class io.github.mjyoke1111.dsh_feather.MainActivity { <init>(); }
-keep class io.github.mjyoke1111.dsh_feather.runtime.FeatherDshService { <init>(); }
-keep class io.github.mjyoke1111.dsh_feather.runtime.NativeExtractor { *; }
-keep class io.github.mjyoke1111.dsh_feather.runtime.NativeExtractor$* { *; }
-keep class io.flutter.plugins.GeneratedPluginRegistrant {
    public static void registerWith(io.flutter.embedding.engine.FlutterEngine);
}
