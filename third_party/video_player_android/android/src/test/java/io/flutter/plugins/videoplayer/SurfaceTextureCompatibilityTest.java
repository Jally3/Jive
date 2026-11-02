package io.flutter.plugins.videoplayer;

import static org.junit.Assert.*;
import static org.mockito.Mockito.*;

import android.graphics.SurfaceTexture;
import android.view.Surface;
import io.flutter.view.TextureRegistry;
import org.junit.Test;
import org.junit.runner.RunWith;
import org.robolectric.RobolectricTestRunner;

@RunWith(RobolectricTestRunner.class)
public class SurfaceTextureCompatibilityTest {
  @Test
  public void surfaceUsesRegisteredTextureAndReleasesOnce() {
    TextureRegistry.SurfaceTextureEntry entry = mock(TextureRegistry.SurfaceTextureEntry.class);
    SurfaceTexture texture = new SurfaceTexture(0);
    when(entry.id()).thenReturn(42L);
    when(entry.surfaceTexture()).thenReturn(texture);
    LegacySurfaceProducer producer = new LegacySurfaceProducer(entry);
    producer.setSize(1920, 1080);
    assertEquals(42L, producer.id());
    assertEquals(1920, producer.getWidth());
    assertEquals(1080, producer.getHeight());
    assertTrue(producer.handlesCropAndRotation());
    Surface surface = producer.getSurface();
    assertSame(surface, producer.getSurface());
    producer.release();
    producer.release();
    verify(entry, times(1)).release();
    assertThrows(IllegalStateException.class, producer::getSurface);
    texture.release();
  }
}
