package io.flutter.plugins.videoplayer;

import androidx.media3.common.PlaybackException;
import androidx.media3.exoplayer.mediacodec.MediaCodecRenderer.DecoderInitializationException;

/** A candidate for user-requested output fallback, never an automatic diagnosis. */
final class SurfaceCompatibilityFailure {
  static boolean isCandidate(PlaybackException error) {
    if (error.errorCode != PlaybackException.ERROR_CODE_DECODER_INIT_FAILED) return false;
    Throwable cause = error.getCause();
    for (int depth = 0; cause != null && depth < 12; depth++, cause = cause.getCause()) {
      if (cause instanceof DecoderInitializationException) {
        DecoderInitializationException init = (DecoderInitializationException) cause;
        return init.codecInfo != null
            && init.codecInfo.name.startsWith("OMX.hisi.video.decoder.");
      }
    }
    return false;
  }
}
