package com.hector.audiolibro_native;

import android.media.MediaCodec;
import android.media.MediaCodecInfo;
import android.media.MediaFormat;
import android.media.MediaMuxer;

import java.io.File;
import java.io.IOException;
import java.io.RandomAccessFile;
import java.nio.ByteBuffer;
import java.nio.ByteOrder;

/** Codifica audio PCM de 16 bit a M4A (AAC-LC en contenedor MP4). */
final class M4aEncoder {
    private static final long TIMEOUT_US = 10_000L;
    private static final int BIT_RATE = 64_000;

    private M4aEncoder() {}

    /** PCM crudo de 16 bit, sin cabecera. */
    static void encodePcm(File pcm, int sampleRate, int channels, File out) throws IOException {
        try (RandomAccessFile raf = new RandomAccessFile(pcm, "r")) {
            encode(raf, 0, raf.length(), sampleRate, channels, out);
        }
    }

    /** WAV PCM de 16 bit con cabecera canónica de 44 bytes (el que genera la app). */
    static void encodeWav(File wav, File out) throws IOException {
        try (RandomAccessFile raf = new RandomAccessFile(wav, "r")) {
            byte[] header = new byte[44];
            raf.readFully(header);
            ByteBuffer hb = ByteBuffer.wrap(header).order(ByteOrder.LITTLE_ENDIAN);
            if (!"RIFF".equals(new String(header, 0, 4)) || !"WAVE".equals(new String(header, 8, 4))) {
                throw new IOException("WAV no válido");
            }
            int channels = hb.getShort(22);
            int rate = hb.getInt(24);
            long dataLen = hb.getInt(40) & 0xFFFFFFFFL;
            encode(raf, 44, dataLen, rate, channels, out);
        }
    }

    private static void encode(RandomAccessFile raf, long offset, long dataLen, int sampleRate,
                               int channels, File out) throws IOException {
        MediaFormat format = MediaFormat.createAudioFormat(MediaFormat.MIMETYPE_AUDIO_AAC, sampleRate, channels);
        format.setInteger(MediaFormat.KEY_AAC_PROFILE, MediaCodecInfo.CodecProfileLevel.AACObjectLC);
        format.setInteger(MediaFormat.KEY_BIT_RATE, BIT_RATE);
        format.setInteger(MediaFormat.KEY_MAX_INPUT_SIZE, 16384);

        MediaCodec codec = MediaCodec.createEncoderByType(MediaFormat.MIMETYPE_AUDIO_AAC);
        codec.configure(format, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE);
        codec.start();
        MediaMuxer muxer = new MediaMuxer(out.getPath(), MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4);
        int track = -1;
        boolean muxerStarted = false;
        boolean failed = false;

        try {
            MediaCodec.BufferInfo info = new MediaCodec.BufferInfo();
            byte[] buf = new byte[16384];
            long pos = 0;
            boolean inputDone = false;
            boolean outputDone = false;
            long bytesPerSecond = (long) sampleRate * channels * 2;
            int frameBytes = 2 * channels;
            raf.seek(offset);

            long idleLoops = 0; // vueltas seguidas sin ninguna salida del códec
            while (!outputDone) {
                if (++idleLoops > 20000) throw new IOException("El codificador AAC no responde");
                if (!inputDone) {
                    int i = codec.dequeueInputBuffer(TIMEOUT_US);
                    if (i >= 0) {
                        ByteBuffer ib = codec.getInputBuffer(i);
                        int want = (int) Math.min(Math.min(buf.length, ib.capacity()), dataLen - pos);
                        want -= want % frameBytes; // siempre muestras completas
                        int n = want > 0 ? raf.read(buf, 0, want) : -1;
                        long pts = pos * 1_000_000L / bytesPerSecond;
                        if (n <= 0) {
                            codec.queueInputBuffer(i, 0, 0, pts, MediaCodec.BUFFER_FLAG_END_OF_STREAM);
                            inputDone = true;
                        } else {
                            ib.clear();
                            ib.put(buf, 0, n);
                            codec.queueInputBuffer(i, 0, n, pts, 0);
                            pos += n;
                        }
                    }
                }
                int o = codec.dequeueOutputBuffer(info, TIMEOUT_US);
                if (o == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED) {
                    track = muxer.addTrack(codec.getOutputFormat());
                    muxer.start();
                    muxerStarted = true;
                } else if (o >= 0) {
                    idleLoops = 0;
                    ByteBuffer ob = codec.getOutputBuffer(o);
                    if ((info.flags & MediaCodec.BUFFER_FLAG_CODEC_CONFIG) != 0) info.size = 0;
                    if (info.size > 0 && muxerStarted) {
                        ob.position(info.offset);
                        ob.limit(info.offset + info.size);
                        muxer.writeSampleData(track, ob, info);
                    }
                    codec.releaseOutputBuffer(o, false);
                    if ((info.flags & MediaCodec.BUFFER_FLAG_END_OF_STREAM) != 0) outputDone = true;
                }
            }
        } catch (IOException | RuntimeException e) {
            failed = true;
            throw e;
        } finally {
            try {
                codec.stop();
            } catch (Exception ignored) {
            }
            codec.release();
            if (muxerStarted) {
                try {
                    muxer.stop();
                } catch (RuntimeException e) {
                    // Sin un stop() correcto el M4A queda corrupto: mejor fallar (se entrega WAV).
                    if (!failed) {
                        muxer.release();
                        throw new IOException("No se pudo cerrar el M4A", e);
                    }
                }
            }
            muxer.release();
        }
    }
}
