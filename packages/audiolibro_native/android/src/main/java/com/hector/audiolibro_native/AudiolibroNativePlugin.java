package com.hector.audiolibro_native;

import android.content.ContentResolver;
import android.content.ContentValues;
import android.content.Context;
import android.net.Uri;
import android.os.Build;
import android.os.Handler;
import android.os.Looper;
import android.provider.MediaStore;

import androidx.annotation.NonNull;

import java.io.File;
import java.io.FileInputStream;
import java.io.InputStream;
import java.io.OutputStream;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;

import io.flutter.embedding.engine.plugins.FlutterPlugin;
import io.flutter.plugin.common.MethodCall;
import io.flutter.plugin.common.MethodChannel;
import io.flutter.plugin.common.MethodChannel.MethodCallHandler;
import io.flutter.plugin.common.MethodChannel.Result;

/**
 * Herramientas nativas de la app. Es un plugin (y no código en MainActivity) para que también
 * esté disponible en el motor de Flutter del servicio de generación en segundo plano.
 */
public class AudiolibroNativePlugin implements FlutterPlugin, MethodCallHandler {
    private static final ExecutorService POOL = Executors.newSingleThreadExecutor();
    private final Handler main = new Handler(Looper.getMainLooper());
    private MethodChannel channel;
    private Context context;

    @Override
    public void onAttachedToEngine(@NonNull FlutterPluginBinding binding) {
        context = binding.getApplicationContext();
        channel = new MethodChannel(binding.getBinaryMessenger(), "audiolibro/native");
        channel.setMethodCallHandler(this);
    }

    @Override
    public void onDetachedFromEngine(@NonNull FlutterPluginBinding binding) {
        channel.setMethodCallHandler(null);
        channel = null;
        context = null;
    }

    @Override
    public void onMethodCall(@NonNull MethodCall call, @NonNull Result result) {
        switch (call.method) {
            case "encodeM4a":
                encode(call, result, false);
                break;
            case "encodePcmToM4a":
                encode(call, result, true);
                break;
            case "saveToDownloads":
                saveToDownloads(call, result);
                break;
            default:
                result.notImplemented();
        }
    }

    private void encode(MethodCall call, Result result, boolean pcm) {
        final File out = new File((String) call.argument("out"));
        final String src = call.argument(pcm ? "pcm" : "wav");
        final Integer rate = call.argument("sampleRate");
        POOL.execute(() -> {
            try {
                if (pcm) {
                    M4aEncoder.encodePcm(new File(src), rate == null ? 22050 : rate, 1, out);
                } else {
                    M4aEncoder.encodeWav(new File(src), out);
                }
                main.post(() -> result.success(out.getPath()));
            } catch (Exception e) {
                //noinspection ResultOfMethodCallIgnored
                out.delete();
                main.post(() -> result.error("ENCODE", String.valueOf(e.getMessage()), null));
            }
        });
    }

    /** Copia el archivo a Descargas/Audiolibro (Android 10+). */
    private void saveToDownloads(MethodCall call, Result result) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) {
            result.error("UNSUPPORTED", "Requiere Android 10 o superior", null);
            return;
        }
        final File src = new File((String) call.argument("path"));
        final String name = call.argument("name");
        final String mime = call.argument("mime");
        final Context ctx = context;
        POOL.execute(() -> {
            try {
                ContentValues values = new ContentValues();
                values.put(MediaStore.Downloads.DISPLAY_NAME, name);
                values.put(MediaStore.Downloads.MIME_TYPE, mime);
                values.put(MediaStore.Downloads.RELATIVE_PATH, "Download/Audiolibro");
                values.put(MediaStore.Downloads.IS_PENDING, 1);
                ContentResolver resolver = ctx.getContentResolver();
                Uri uri = resolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, values);
                if (uri == null) throw new IllegalStateException("No se pudo crear el archivo");
                try (OutputStream os = resolver.openOutputStream(uri);
                     InputStream is = new FileInputStream(src)) {
                    byte[] buf = new byte[1 << 16];
                    int n;
                    while ((n = is.read(buf)) > 0) os.write(buf, 0, n);
                }
                values.clear();
                values.put(MediaStore.Downloads.IS_PENDING, 0);
                resolver.update(uri, values, null, null);
                main.post(() -> result.success("Download/Audiolibro/" + name));
            } catch (Exception e) {
                main.post(() -> result.error("SAVE", String.valueOf(e.getMessage()), null));
            }
        });
    }
}
