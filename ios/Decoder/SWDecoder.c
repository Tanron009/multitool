#include "SWDecoder.h"

#include <libavcodec/avcodec.h>
#include <libavutil/channel_layout.h>
#include <libavutil/mem.h>
#include <libavutil/samplefmt.h>
#include <stdlib.h>
#include <string.h>

struct SWDecoder {
    AVCodecContext *ctx;
    AVPacket *pkt;
    AVFrame *frame;
    int isAudio;
    // AV1: the sequence header from the file's av1C box. It is put in front of the first packet after opening or seeking,
    // so decoding can start even when the blocks themselves don't repeat it. A repeated identical header is harmless.
    uint8_t *prefix;
    int prefixSize;
    int prefixPending;
};

void sw_close(SWDecoder *d) {
    if (!d) return;
    if (d->ctx) avcodec_free_context(&d->ctx);
    if (d->pkt) av_packet_free(&d->pkt);
    if (d->frame) av_frame_free(&d->frame);
    free(d->prefix);
    free(d);
}

SWDecoder *sw_open(const char *name, const uint8_t *extra, int extraSize, int channels, int sampleRate, int threads) {
    const AVCodec *codec = avcodec_find_decoder_by_name(name);
    if (!codec) return NULL;
    SWDecoder *d = calloc(1, sizeof(SWDecoder));
    if (!d) return NULL;
    d->ctx = avcodec_alloc_context3(codec);
    d->pkt = av_packet_alloc();
    d->frame = av_frame_alloc();
    if (!d->ctx || !d->pkt || !d->frame) { sw_close(d); return NULL; }
    d->isAudio = codec->type == AVMEDIA_TYPE_AUDIO;

    if (extra && extraSize > 0) {
        d->ctx->extradata = av_mallocz(extraSize + AV_INPUT_BUFFER_PADDING_SIZE);
        if (!d->ctx->extradata) { sw_close(d); return NULL; }
        memcpy(d->ctx->extradata, extra, extraSize);
        d->ctx->extradata_size = extraSize;
    }
    if (strcmp(name, "libdav1d") == 0 && extra && extraSize > 4 && (extra[0] & 0x80)) {
        d->prefix = malloc(extraSize - 4);
        if (d->prefix) {
            memcpy(d->prefix, extra + 4, extraSize - 4);
            d->prefixSize = extraSize - 4;
            d->prefixPending = 1;
        }
    }
    if (d->isAudio) {
        if (sampleRate > 0) d->ctx->sample_rate = sampleRate;
        if (channels > 0) av_channel_layout_default(&d->ctx->ch_layout, channels);
    } else if (threads > 1) {
        d->ctx->thread_count = threads;
        d->ctx->thread_type = FF_THREAD_FRAME | FF_THREAD_SLICE;
    }
    if (avcodec_open2(d->ctx, codec, NULL) < 0) { sw_close(d); return NULL; }
    return d;
}

void sw_flush(SWDecoder *d) {
    if (d && d->ctx) avcodec_flush_buffers(d->ctx);
    if (d && d->prefixSize > 0) d->prefixPending = 1;
}

int sw_send(SWDecoder *d, const uint8_t *data, int size, int64_t ptsUs, int64_t dtsUs) {
    if (!d) return -1;
    int r;
    if (size <= 0 || !data) {
        r = avcodec_send_packet(d->ctx, NULL);
    } else {
        av_packet_unref(d->pkt);
        int head = (d->prefixPending && d->prefixSize > 0) ? d->prefixSize : 0;
        if (av_new_packet(d->pkt, size + head) < 0) return -1;
        if (head) memcpy(d->pkt->data, d->prefix, head);
        memcpy(d->pkt->data + head, data, size);
        d->pkt->pts = ptsUs;
        d->pkt->dts = dtsUs;
        r = avcodec_send_packet(d->ctx, d->pkt);
        if (r == 0) d->prefixPending = 0;
        av_packet_unref(d->pkt);
    }
    if (r == 0) return 0;
    if (r == AVERROR(EAGAIN)) return 1;
    if (r == AVERROR_EOF) return 0;
    return -1;
}

int sw_receive(SWDecoder *d) {
    if (!d) return -2;
    av_frame_unref(d->frame);
    int r = avcodec_receive_frame(d->ctx, d->frame);
    if (r == 0) return 1;
    if (r == AVERROR(EAGAIN)) return 0;
    if (r == AVERROR_EOF) return -1;
    return -2;
}

int64_t sw_frame_pts(SWDecoder *d) {
    return d->frame->pts == AV_NOPTS_VALUE ? 0 : d->frame->pts;
}

// MARK: Video

int sw_width(SWDecoder *d) { return d->frame->width; }
int sw_height(SWDecoder *d) { return d->frame->height; }

int sw_video_kind(SWDecoder *d) {
    switch (d->frame->format) {
        case AV_PIX_FMT_YUV420P:
        case AV_PIX_FMT_YUVJ420P:
            return 1;
        case AV_PIX_FMT_YUV420P10LE:
            return 2;
        default:
            return 0;
    }
}

int sw_video_full_range(SWDecoder *d) {
    return d->frame->format == AV_PIX_FMT_YUVJ420P || d->frame->color_range == AVCOL_RANGE_JPEG;
}

int sw_video_matrix(SWDecoder *d) {
    switch (d->frame->colorspace) {
        case AVCOL_SPC_BT709: return 1;
        case AVCOL_SPC_BT2020_NCL:
        case AVCOL_SPC_BT2020_CL: return 3;
        case AVCOL_SPC_BT470BG:
        case AVCOL_SPC_SMPTE170M:
        case AVCOL_SPC_SMPTE240M: return 2;
        default: return d->frame->height >= 720 ? 1 : 2;
    }
}

void sw_fill_biplanar(SWDecoder *d, uint8_t *yDst, int yStride, uint8_t *uvDst, int uvStride) {
    const AVFrame *f = d->frame;
    int w = f->width, h = f->height;
    int cw = (w + 1) / 2, ch = (h + 1) / 2;
    if (f->format == AV_PIX_FMT_YUV420P10LE) {
        for (int y = 0; y < h; y++) {
            const uint16_t *src = (const uint16_t *)(f->data[0] + (size_t)y * f->linesize[0]);
            uint16_t *dst = (uint16_t *)(yDst + (size_t)y * yStride);
            for (int x = 0; x < w; x++) dst[x] = (uint16_t)(src[x] << 6);
        }
        for (int y = 0; y < ch; y++) {
            const uint16_t *u = (const uint16_t *)(f->data[1] + (size_t)y * f->linesize[1]);
            const uint16_t *v = (const uint16_t *)(f->data[2] + (size_t)y * f->linesize[2]);
            uint16_t *dst = (uint16_t *)(uvDst + (size_t)y * uvStride);
            for (int x = 0; x < cw; x++) {
                dst[2 * x] = (uint16_t)(u[x] << 6);
                dst[2 * x + 1] = (uint16_t)(v[x] << 6);
            }
        }
    } else {
        for (int y = 0; y < h; y++) memcpy(yDst + (size_t)y * yStride, f->data[0] + (size_t)y * f->linesize[0], w);
        for (int y = 0; y < ch; y++) {
            const uint8_t *u = f->data[1] + (size_t)y * f->linesize[1];
            const uint8_t *v = f->data[2] + (size_t)y * f->linesize[2];
            uint8_t *dst = uvDst + (size_t)y * uvStride;
            for (int x = 0; x < cw; x++) {
                dst[2 * x] = u[x];
                dst[2 * x + 1] = v[x];
            }
        }
    }
}

// MARK: Audio

int sw_audio_frames(SWDecoder *d) { return d->frame->nb_samples; }
int sw_audio_rate(SWDecoder *d) { return d->frame->sample_rate; }

static int channelCount(const AVFrame *f) { return f->ch_layout.nb_channels; }

int sw_audio_channels_out(SWDecoder *d) {
    return channelCount(d->frame) >= 2 ? 2 : 1;
}

static float sampleAt(const AVFrame *f, int channel, int index, int channels) {
    enum AVSampleFormat fmt = (enum AVSampleFormat)f->format;
    int planar = av_sample_fmt_is_planar(fmt);
    enum AVSampleFormat packed = av_get_packed_sample_fmt(fmt);
    const uint8_t *p = planar ? f->extended_data[channel] : f->extended_data[0];
    int i = planar ? index : index * channels + channel;
    switch (packed) {
        case AV_SAMPLE_FMT_U8: return ((int)p[i] - 128) / 128.0f;
        case AV_SAMPLE_FMT_S16: return ((const int16_t *)p)[i] / 32768.0f;
        case AV_SAMPLE_FMT_S32: return (float)(((const int32_t *)p)[i] / 2147483648.0);
        case AV_SAMPLE_FMT_FLT: return ((const float *)p)[i];
        case AV_SAMPLE_FMT_DBL: return (float)((const double *)p)[i];
        default: return 0.0f;
    }
}

static float clampf(float v) { return v > 1.0f ? 1.0f : (v < -1.0f ? -1.0f : v); }

void sw_audio_convert(SWDecoder *d, float *out) {
    const AVFrame *f = d->frame;
    int n = f->nb_samples;
    int ch = channelCount(f);
    if (ch <= 1) {
        for (int i = 0; i < n; i++) out[i] = sampleAt(f, 0, i, ch);
        return;
    }
    for (int i = 0; i < n; i++) {
        float l, r;
        if (ch == 2) {
            l = sampleAt(f, 0, i, ch);
            r = sampleAt(f, 1, i, ch);
        } else if (ch >= 6) {
            // Front left/right, centre, LFE, back left/right (and side left/right for 7.1).
            float fl = sampleAt(f, 0, i, ch), fr = sampleAt(f, 1, i, ch), c = sampleAt(f, 2, i, ch);
            float bl = sampleAt(f, 4, i, ch), br = sampleAt(f, 5, i, ch);
            float sl = ch >= 8 ? sampleAt(f, 6, i, ch) : 0.0f, sr = ch >= 8 ? sampleAt(f, 7, i, ch) : 0.0f;
            l = (fl + 0.707f * c + 0.707f * bl + 0.707f * sl) * 0.5f;
            r = (fr + 0.707f * c + 0.707f * br + 0.707f * sr) * 0.5f;
        } else {
            l = sampleAt(f, 0, i, ch);
            r = sampleAt(f, 1, i, ch);
        }
        out[2 * i] = clampf(l);
        out[2 * i + 1] = clampf(r);
    }
}
