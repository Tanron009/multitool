#ifndef SWDecoder_h
#define SWDecoder_h

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

// A small wrapper around FFmpeg's decoders (libavcodec). It is only used for the formats the iPhone's own video chip
// and audio decoders can't handle: 10-bit H.264, VP9, MPEG-4 video, and FLAC / Opus / Vorbis / DTS audio.
// Only the decoders are included in the app (no demuxers: the player reads the files itself).

typedef struct SWDecoder SWDecoder;

// name: "h264", "hevc", "vp9", "vp8", "mpeg4", "flac", "opus", "vorbis", "dca". Returns NULL if it can't be opened.
SWDecoder *sw_open(const char *name, const uint8_t *extra, int extraSize, int channels, int sampleRate, int threads);
void sw_close(SWDecoder *d);
// Forget everything buffered (after a seek).
void sw_flush(SWDecoder *d);

// Give the decoder one packet (size 0 = "that was the last one"). Returns 0 = taken, 1 = full (read frames first), <0 = error.
int sw_send(SWDecoder *d, const uint8_t *data, int size, int64_t ptsUs, int64_t dtsUs);
// Ask for the next finished frame. Returns 1 = got one, 0 = needs more input, -1 = end of stream, -2 = error.
int sw_receive(SWDecoder *d);

int64_t sw_frame_pts(SWDecoder *d);   // microseconds

// Video frame (valid after sw_receive returned 1)
int sw_width(SWDecoder *d);
int sw_height(SWDecoder *d);
// 0 = not supported here, 1 = 4:2:0 8-bit, 2 = 4:2:0 10-bit
int sw_video_kind(SWDecoder *d);
int sw_video_full_range(SWDecoder *d);
// 1 = BT.709, 2 = BT.601, 3 = BT.2020
int sw_video_matrix(SWDecoder *d);
// Copies the frame into two planes: luma, and interleaved chroma (the layout of an iPhone "biplanar" pixel buffer).
// 10-bit samples are stored in the top 10 bits of each 16-bit value.
void sw_fill_biplanar(SWDecoder *d, uint8_t *yDst, int yStride, uint8_t *uvDst, int uvStride);

// Audio frame (valid after sw_receive returned 1)
int sw_audio_frames(SWDecoder *d);
int sw_audio_rate(SWDecoder *d);
// 1 or 2: surround sound is mixed down to stereo.
int sw_audio_channels_out(SWDecoder *d);
// Writes sw_audio_frames * sw_audio_channels_out interleaved 32-bit float samples.
void sw_audio_convert(SWDecoder *d, float *out);

#ifdef __cplusplus
}
#endif

#endif
