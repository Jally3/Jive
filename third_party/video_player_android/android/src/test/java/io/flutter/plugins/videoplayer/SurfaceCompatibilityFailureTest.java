package io.flutter.plugins.videoplayer;

import static org.junit.Assert.*;
import androidx.media3.common.Format;
import androidx.media3.common.PlaybackException;
import androidx.media3.exoplayer.mediacodec.MediaCodecInfo;
import androidx.media3.exoplayer.mediacodec.MediaCodecRenderer.DecoderInitializationException;
import org.junit.Test;
import org.junit.runner.RunWith;
import org.robolectric.RobolectricTestRunner;

@RunWith(RobolectricTestRunner.class)
public class SurfaceCompatibilityFailureTest {
  private PlaybackException failure(String decoder, int code) {
    MediaCodecInfo codec = MediaCodecInfo.newInstance(decoder, "video/avc", "video/avc", null,
        true, false, true, false, false);
    Throwable cause = new DecoderInitializationException(
        new Format.Builder().setSampleMimeType("video/avc").build(),
        new IllegalStateException("native init failed"), false, codec);
    return new PlaybackException("Video error", cause, code);
  }

  @Test public void onlyKnownDecoderInitializationIsCandidate() {
    assertTrue(SurfaceCompatibilityFailure.isCandidate(failure("OMX.hisi.video.decoder.avc", 4001)));
    assertFalse(SurfaceCompatibilityFailure.isCandidate(failure("OMX.other.video.decoder.avc", 4001)));
    assertFalse(SurfaceCompatibilityFailure.isCandidate(failure("OMX.hisi.video.decoder.avc", 2004)));
    assertFalse(SurfaceCompatibilityFailure.isCandidate(new PlaybackException("HTTP 403", null, 2004)));
    assertFalse(SurfaceCompatibilityFailure.isCandidate(new PlaybackException("unsupported format", null, 4005)));
  }
}
