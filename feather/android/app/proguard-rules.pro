# Minimal R8 optimization rules for DSH Feather release builds (Flutter merges its own rules on top).
# Keep only reflection entry points so R8 strips unused XZ encoders and dead members.

-repackageclasses ''
-allowaccessmodification

-assumenosideeffects class android.util.Log {
    public static int v(...);
    public static int d(...);
    public static int i(...);
}

-keep class io.github.mjyoke1111.dsh_feather.MainActivity { <init>(); }
-keep class io.github.mjyoke1111.dsh_feather.runtime.FeatherDshService { <init>(); }
-keep class io.github.mjyoke1111.dsh_feather.runtime.NativeExtractor {
    native java.lang.String nativeExtractZstdTar(java.lang.String, java.lang.String, java.lang.String, int, long, long[]);
    boolean dispatchProgress(long, long, long, long);
}
-keep class io.flutter.plugins.GeneratedPluginRegistrant {
    public static void registerWith(io.flutter.embedding.engine.FlutterEngine);
}
