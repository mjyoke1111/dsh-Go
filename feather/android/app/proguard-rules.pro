# Minimal R8 rules for DSH Feather release builds (Flutter adds its own rules on top).

-keep class io.github.mjyoke1111.dsh_feather.MainActivity { *; }
-keep class io.github.mjyoke1111.dsh_feather.runtime.FeatherDshService { *; }
-keep class io.github.mjyoke1111.dsh_feather.runtime.FeatherRuntimePlugin { *; }

# Keep XZ decoder classes invoked during streaming rootfs extraction.
-keep class org.tukaani.xz.** { *; }
