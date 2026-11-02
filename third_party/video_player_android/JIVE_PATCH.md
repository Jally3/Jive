# Jive Android playback output patch

Base: video_player_android 2.9.5. Upstream source, license, generated bindings,
Dart API and tests are retained; the example app is omitted. The root
pubspec.yaml overrides only this Android implementation through this local path.
No pub-cache files or Flutter SDK files are modified.

Changes:

- VideoPlayerPlugin.setSurfaceTextureCompatibilityEnabled(boolean), configured
  before engine/player creation by the Android app's startup policy.
- LegacySurfaceProducer implements the public TextureRegistry.SurfaceProducer
  interface using createSurfaceTexture(), a cached Surface, delegated texture
  frame scheduling and idempotent cleanup. Crop/rotation remains handled by the
  SurfaceTexture transform. The texture is retained while backgrounded, as in
  Flutter 3.41.3's GL producer; normal player disposal releases it.
- ExoPlayerEventListener appends JIVE_SURFACE_COMPAT_CANDIDATE only for Media3
  decoder initialization failures on OMX.hisi.video.decoder.*. This offers a
  user-confirmed experiment, not a definitive diagnosis or an automatic switch.
- Native tests cover output lifecycle and classification. Native unit testing
  uses -Pandroid.enableJetifier=false because the upstream Mockito/ByteBuddy
  test dependency includes Java 24 classes unsupported by the current Jetifier.
  Production builds retain the repository's existing Jetifier configuration.

The adapter requires a GL engine. MainActivity chooses --enable-impeller=false
before engine initialization for compatible mode, including release builds.
FlutterRenderer debug flags are not referenced. The verified automatic policy
is exactly HUAWEI / JAD-AL50 / API 31; user mode overrides are persisted separately.

Upgrade together with .fvmrc, the root lockfile and this patch. Revalidate the
public TextureRegistry interfaces, crop/rotation, background resume, disposal,
and rendering backend selection on both affected and ordinary devices. The GL
engine opt-out is deprecated upstream; it is supported by pinned Flutter 3.41.3
and needs reevaluation before upgrading. Prefer an upstream engine fix covering
the actually affected API 31 combination when one is available.

Native tests, from android/:

```bash
JAVA_HOME='/Applications/Android Studio.app/Contents/jbr/Contents/Home' ./gradlew :app:testDebugUnitTest :video_player_android:testDebugUnitTest --no-parallel -Pandroid.enableJetifier=false
```
