// Copyright 2026 Jive contributors. See LICENSE for the upstream plugin license.
package io.flutter.plugins.videoplayer;

import android.view.Surface;
import androidx.annotation.NonNull;
import androidx.annotation.Nullable;
import io.flutter.view.TextureRegistry;

/** Video-only GL output adapter. The engine owns texture registration and frame notifications. */
final class LegacySurfaceProducer implements TextureRegistry.SurfaceProducer {
  private final TextureRegistry.SurfaceTextureEntry texture;
  @Nullable private Surface surface;
  private int width = 1;
  private int height = 1;
  private boolean released;

  LegacySurfaceProducer(TextureRegistry.SurfaceTextureEntry texture) {
    this.texture = texture;
  }

  @Override public long id() { return texture.id(); }
  @Override public int getWidth() { return width; }
  @Override public int getHeight() { return height; }
  @Override public boolean handlesCropAndRotation() { return true; }

  @Override public void setSize(int width, int height) {
    checkOpen();
    this.width = Math.max(1, width);
    this.height = Math.max(1, height);
    texture.surfaceTexture().setDefaultBufferSize(this.width, this.height);
  }

  @Override @NonNull public Surface getSurface() {
    checkOpen();
    if (surface == null || !surface.isValid()) {
      if (surface != null) surface.release();
      surface = new Surface(texture.surfaceTexture());
    }
    return surface;
  }

  @Override @NonNull public Surface getForcedNewSurface() {
    checkOpen();
    if (surface != null) surface.release();
    surface = null;
    return getSurface();
  }

  @Override public void setCallback(@Nullable Callback callback) {
    // SurfaceTexture is retained in the background, matching Flutter's GL producer.
  }

  @Override public void scheduleFrame() {
    // Frames are scheduled by the registered SurfaceTexture's frame-available listener.
  }

  @Override public void release() {
    if (released) return;
    released = true;
    if (surface != null) surface.release();
    surface = null;
    texture.release();
  }

  private void checkOpen() {
    if (released) throw new IllegalStateException("Video surface has been released");
  }
}
