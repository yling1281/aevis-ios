package com.yiban.speech;

import android.Manifest;
import android.content.Context;
import android.content.Intent;
import android.os.Build;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.speech.RecognitionListener;
import android.speech.RecognizerIntent;
import android.speech.SpeechRecognizer;
import android.util.Log;

import androidx.annotation.NonNull;

import com.getcapacitor.JSArray;
import com.getcapacitor.JSObject;
import com.getcapacitor.PermissionState;
import com.getcapacitor.Plugin;
import com.getcapacitor.PluginCall;
import com.getcapacitor.PluginMethod;
import com.getcapacitor.annotation.CapacitorPlugin;
import com.getcapacitor.annotation.Permission;
import com.getcapacitor.annotation.PermissionCallback;

import java.util.ArrayList;
import java.util.List;

/**
 * YbSpeech —— 只用系统自带的语音识别，不联网、不接任何第三方 ASR。
 *
 * JS 契约（网页 ../web/call.js 已经按这个调）：
 *
 *   await YbSpeech.isAvailable()  -> { available: boolean, offline: boolean, ... }
 *   await YbSpeech.start({ lang: 'zh-CN', preferOffline: true }) -> { text: '...' }
 *   await YbSpeech.stop()         -> {}
 *
 * available=false 表示「这台设备现在做不了本地识别」（典型：安卓没装中文离线语音包），
 * 网页据此把麦克风按钮置灰、降级，而不是弹错误。
 */
@CapacitorPlugin(
        name = "YbSpeech",
        permissions = {
                @Permission(alias = "microphone", strings = { Manifest.permission.RECORD_AUDIO })
        }
)
public class YbSpeechPlugin extends Plugin implements RecognitionListener {

    private static final String TAG = "YbSpeech";

    /** 一次识别最多等多久（毫秒）。超时就当「没听到」，返回空文本。 */
    private static final int DEFAULT_TIMEOUT_MS = 15000;

    private final Handler mainHandler = new Handler(Looper.getMainLooper());

    /** 当前正在等的 start() 调用；null 表示没在听。 */
    private PluginCall pendingCall;

    private SpeechRecognizer recognizer;

    /** 部分机型会给 partial results，超时/打断时拿来兜底。 */
    private String lastPartial = "";

    /** 本次是否用的是「纯本地」识别器（API 31+ createOnDeviceSpeechRecognizer）。 */
    private boolean usingOnDevice = false;

    private final Runnable timeoutRunnable = new Runnable() {
        @Override
        public void run() {
            Log.i(TAG, "timeout, resolving with partial text");
            PluginCall call = pendingCall;
            pendingCall = null;
            String text = lastPartial;
            lastPartial = "";
            releaseRecognizer();
            if (call != null) {
                call.resolve(textResult(text));
            }
        }
    };

    // ---------------------------------------------------------------- isAvailable

    @PluginMethod
    public void isAvailable(PluginCall call) {
        final Context ctx = getContext();
        final JSObject ret = new JSObject();

        boolean servicePresent;
        try {
            servicePresent = SpeechRecognizer.isRecognitionAvailable(ctx);
        } catch (Throwable t) {
            servicePresent = false;
        }

        if (!servicePresent) {
            // 系统里连识别服务都没有（极简 ROM、去掉了 Google/语音组件）
            ret.put("available", false);
            ret.put("offline", false);
            ret.put("reason", "no_recognition_service");
            ret.put("platform", "android");
            ret.put("apiLevel", Build.VERSION.SDK_INT);
            call.resolve(ret);
            return;
        }

        // Android 13+：可以真的问系统「装了哪些离线语种」，这是最准的判据
        if (Build.VERSION.SDK_INT >= 33 && getPermissionState("microphone") == PermissionState.GRANTED) {
            Api33Support.probe(ctx, mainHandler, new Api33Support.Callback() {
                @Override
                public void onResult(boolean onDeviceAvailable, List<String> installedLanguages) {
                    boolean hasLang = installedLanguages != null && !installedLanguages.isEmpty();
                    ret.put("available", onDeviceAvailable && hasLang);
                    ret.put("offline", onDeviceAvailable);
                    ret.put("reason", onDeviceAvailable && hasLang ? "on_device_ready" : "on_device_language_missing");
                    ret.put("languages", toJsArray(installedLanguages));
                    ret.put("platform", "android");
                    ret.put("apiLevel", Build.VERSION.SDK_INT);
                    call.resolve(ret);
                }

                @Override
                public void onFail(String reason) {
                    // 探测失败（没权限 / 系统实现不支持）→ 退到 API 31 的开关
                    boolean od = safeIsOnDeviceAvailable(ctx);
                    ret.put("available", od);
                    ret.put("offline", od);
                    ret.put("reason", reason);
                    ret.put("platform", "android");
                    ret.put("apiLevel", Build.VERSION.SDK_INT);
                    call.resolve(ret);
                }
            });
            return;
        }

        if (Build.VERSION.SDK_INT >= 31) {
            boolean od = safeIsOnDeviceAvailable(ctx);
            ret.put("available", od);
            ret.put("offline", od);
            ret.put("reason", od ? "on_device_ready" : "on_device_unavailable");
            ret.put("platform", "android");
            ret.put("apiLevel", Build.VERSION.SDK_INT);
            call.resolve(ret);
            return;
        }

        // Android 6~11：系统根本没有「离线包在不在」的公开接口。
        // 这里不硬说「不支持」——因为有识别服务的机器上 EXTRA_PREFER_OFFLINE 往往真的能离线跑，
        // 报 false 会让网页把按钮永久置灰。让网页试一次，真失败时 start() 会带原因 reject。
        ret.put("available", true);
        ret.put("offline", false);
        ret.put("reason", "legacy_unknown");
        ret.put("platform", "android");
        ret.put("apiLevel", Build.VERSION.SDK_INT);
        call.resolve(ret);
    }

    private boolean safeIsOnDeviceAvailable(Context ctx) {
        if (Build.VERSION.SDK_INT < 31) {
            return false;
        }
        try {
            return SpeechRecognizer.isOnDeviceRecognitionAvailable(ctx);
        } catch (Throwable t) {
            return false;
        }
    }

    private static JSArray toJsArray(List<String> list) {
        JSArray arr = new JSArray();
        if (list != null) {
            for (String s : list) {
                arr.put(s);
            }
        }
        return arr;
    }

    // ---------------------------------------------------------------- start

    @PluginMethod
    public void start(PluginCall call) {
        if (getPermissionState("microphone") != PermissionState.GRANTED) {
            requestPermissionForAlias("microphone", call, "microphonePermissionCallback");
            return;
        }
        startListening(call);
    }

    @PermissionCallback
    private void microphonePermissionCallback(PluginCall call) {
        if (getPermissionState("microphone") == PermissionState.GRANTED) {
            startListening(call);
        } else {
            call.reject("没给麦克风权限，听不了", "MIC_PERMISSION_DENIED");
        }
    }

    private void startListening(final PluginCall call) {
        final String lang = call.getString("lang", "zh-CN");
        Boolean po = call.getBoolean("preferOffline", Boolean.TRUE);
        final boolean preferOffline = po == null || po;
        Integer t = call.getInt("timeout", DEFAULT_TIMEOUT_MS);
        final int timeoutMs = t == null || t <= 0 ? DEFAULT_TIMEOUT_MS : t;

        mainHandler.post(new Runnable() {
            @Override
            public void run() {
                // 上一次还没收尾 → 用空文本收掉，保证 JS 那边的 Promise 一定会 settle
                PluginCall previous = pendingCall;
                pendingCall = null;
                releaseRecognizer();
                if (previous != null) {
                    previous.resolve(textResult(""));
                }

                SpeechRecognizer sr = null;
                boolean onDevice = false;
                try {
                    if (preferOffline && safeIsOnDeviceAvailable(getContext())) {
                        try {
                            sr = SpeechRecognizer.createOnDeviceSpeechRecognizer(getContext());
                            onDevice = true;
                        } catch (Throwable t2) {
                            Log.w(TAG, "createOnDeviceSpeechRecognizer failed, fallback", t2);
                            sr = null;
                        }
                    }
                    if (sr == null) {
                        sr = SpeechRecognizer.createSpeechRecognizer(getContext());
                    }
                } catch (Throwable t3) {
                    Log.e(TAG, "create recognizer failed", t3);
                    call.reject("系统语音识别起不来：" + t3.getMessage(), "CREATE_FAILED");
                    return;
                }

                recognizer = sr;
                usingOnDevice = onDevice;
                lastPartial = "";
                sr.setRecognitionListener(YbSpeechPlugin.this);

                try {
                    sr.startListening(buildIntent(lang, preferOffline));
                } catch (Throwable t4) {
                    Log.e(TAG, "startListening failed", t4);
                    releaseRecognizer();
                    call.reject("语音识别启动失败：" + t4.getMessage(), "START_FAILED");
                    return;
                }

                pendingCall = call;
                mainHandler.removeCallbacks(timeoutRunnable);
                mainHandler.postDelayed(timeoutRunnable, timeoutMs);
            }
        });
    }

    private Intent buildIntent(String lang, boolean preferOffline) {
        Intent intent = new Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH);
        intent.putExtra(RecognizerIntent.EXTRA_LANGUAGE_MODEL, RecognizerIntent.LANGUAGE_MODEL_FREE_FORM);
        intent.putExtra(RecognizerIntent.EXTRA_LANGUAGE, lang);
        intent.putExtra(RecognizerIntent.EXTRA_LANGUAGE_PREFERENCE, lang);
        intent.putExtra(RecognizerIntent.EXTRA_MAX_RESULTS, 1);
        // 一次性说完就结束，别等用户手动点停
        intent.putExtra(RecognizerIntent.EXTRA_PARTIAL_RESULTS, false);
        intent.putExtra(RecognizerIntent.EXTRA_CALLING_PACKAGE, getContext().getPackageName());
        if (preferOffline) {
            // 核心：只要离线的那个引擎
            intent.putExtra(RecognizerIntent.EXTRA_PREFER_OFFLINE, true);
        }
        return intent;
    }

    // ---------------------------------------------------------------- stop

    @PluginMethod
    public void stop(PluginCall call) {
        mainHandler.post(new Runnable() {
            @Override
            public void run() {
                PluginCall pending = pendingCall;
                pendingCall = null;
                releaseRecognizer();
                // 网页的写法是「再点一次就 stop()」，此时那个 await start() 还挂着，
                // 必须给它一个 { text: '' }，否则 UI 会一直卡在 listening。
                if (pending != null) {
                    pending.resolve(textResult(""));
                }
                call.resolve();
            }
        });
    }

    // ---------------------------------------------------------------- listener

    @Override
    public void onReadyForSpeech(Bundle params) {
        Log.d(TAG, "onReadyForSpeech, onDevice=" + usingOnDevice);
    }

    @Override
    public void onBeginningOfSpeech() {
    }

    @Override
    public void onRmsChanged(float rmsdB) {
    }

    @Override
    public void onBufferReceived(byte[] buffer) {
    }

    @Override
    public void onEndOfSpeech() {
    }

    @Override
    public void onPartialResults(Bundle partialResults) {
        ArrayList<String> list = partialResults.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION);
        if (list != null && !list.isEmpty() && list.get(0) != null) {
            lastPartial = list.get(0);
        }
    }

    @Override
    public void onEvent(int eventType, Bundle params) {
    }

    @Override
    public void onError(int error) {
        Log.i(TAG, "onError " + describeError(error));
        mainHandler.removeCallbacks(timeoutRunnable);

        PluginCall call = pendingCall;
        pendingCall = null;

        String fallback = lastPartial;
        lastPartial = "";
        releaseRecognizer();

        if (call == null) {
            return;
        }

        switch (error) {
            case SpeechRecognizer.ERROR_NO_MATCH:
            case SpeechRecognizer.ERROR_SPEECH_TIMEOUT:
                // 正常情况：用户没说话 / 没听清 —— 不是错误，返回空串由网页提示「再说一次」
                call.resolve(textResult(fallback));
                break;
            case SpeechRecognizer.ERROR_NETWORK:
            case SpeechRecognizer.ERROR_NETWORK_TIMEOUT:
                call.reject("这台设备没有可用的本地语音包，系统识别只能联网；请到 设置→语音 里下载离线语音", "OFFLINE_UNAVAILABLE");
                break;
            case SpeechRecognizer.ERROR_LANGUAGE_NOT_SUPPORTED:
            case SpeechRecognizer.ERROR_LANGUAGE_UNAVAILABLE:
                call.reject("系统里没有中文离线语音包，请先到系统设置里下载", "LANGUAGE_UNAVAILABLE");
                break;
            case SpeechRecognizer.ERROR_INSUFFICIENT_PERMISSIONS:
                call.reject("没给麦克风权限，听不了", "MIC_PERMISSION_DENIED");
                break;
            case SpeechRecognizer.ERROR_RECOGNIZER_BUSY:
                call.reject("系统识别服务正忙，稍后再试", "RECOGNIZER_BUSY");
                break;
            case SpeechRecognizer.ERROR_AUDIO:
                call.reject("录音出错（麦克风被占用？）", "AUDIO_ERROR");
                break;
            case SpeechRecognizer.ERROR_SERVER:
                call.reject("识别服务报错", "SERVER_ERROR");
                break;
            case SpeechRecognizer.ERROR_CLIENT:
                call.reject("语音被中断", "CLIENT_ERROR");
                break;
            default:
                call.resolve(textResult(fallback));
                break;
        }
    }

    @Override
    public void onResults(Bundle results) {
        mainHandler.removeCallbacks(timeoutRunnable);

        PluginCall call = pendingCall;
        pendingCall = null;

        String text = "";
        if (results != null) {
            ArrayList<String> list = results.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION);
            if (list != null && !list.isEmpty() && list.get(0) != null) {
                text = list.get(0).trim();
            }
        }
        if (text.isEmpty()) {
            text = lastPartial == null ? "" : lastPartial.trim();
        }
        lastPartial = "";
        releaseRecognizer();

        if (call != null) {
            call.resolve(textResult(text));
        }
    }

    // ---------------------------------------------------------------- lifecycle

    @Override
    protected void handleOnDestroy() {
        mainHandler.post(new Runnable() {
            @Override
            public void run() {
                PluginCall pending = pendingCall;
                pendingCall = null;
                releaseRecognizer();
                if (pending != null) {
                    pending.resolve(textResult(""));
                }
            }
        });
        super.handleOnDestroy();
    }

    private void releaseRecognizer() {
        mainHandler.removeCallbacks(timeoutRunnable);
        SpeechRecognizer sr = recognizer;
        recognizer = null;
        usingOnDevice = false;
        if (sr == null) {
            return;
        }
        try {
            sr.cancel();
        } catch (Throwable ignored) {
            // 已经结束了
        }
        try {
            sr.destroy();
        } catch (Throwable ignored) {
            // 已经 destroy 过
        }
    }

    private static JSObject textResult(String text) {
        JSObject o = new JSObject();
        o.put("text", text == null ? "" : text);
        return o;
    }

    private static String describeError(int error) {
        switch (error) {
            case SpeechRecognizer.ERROR_AUDIO:
                return "ERROR_AUDIO";
            case SpeechRecognizer.ERROR_CLIENT:
                return "ERROR_CLIENT";
            case SpeechRecognizer.ERROR_INSUFFICIENT_PERMISSIONS:
                return "ERROR_INSUFFICIENT_PERMISSIONS";
            case SpeechRecognizer.ERROR_NETWORK:
                return "ERROR_NETWORK";
            case SpeechRecognizer.ERROR_NETWORK_TIMEOUT:
                return "ERROR_NETWORK_TIMEOUT";
            case SpeechRecognizer.ERROR_NO_MATCH:
                return "ERROR_NO_MATCH";
            case SpeechRecognizer.ERROR_RECOGNIZER_BUSY:
                return "ERROR_RECOGNIZER_BUSY";
            case SpeechRecognizer.ERROR_SERVER:
                return "ERROR_SERVER";
            case SpeechRecognizer.ERROR_SPEECH_TIMEOUT:
                return "ERROR_SPEECH_TIMEOUT";
            case 12:
                return "ERROR_LANGUAGE_NOT_SUPPORTED";
            case 13:
                return "ERROR_LANGUAGE_UNAVAILABLE";
            default:
                return "ERROR_" + error;
        }
    }

    /**
     * API 33 才有的 checkRecognitionSupport() 单独放一个类里，
     * 免得低版本系统在类校验阶段碰到不存在的 RecognitionSupportCallback。
     */
    private static final class Api33Support {

        interface Callback {
            void onResult(boolean onDeviceAvailable, List<String> installedLanguages);

            void onFail(String reason);
        }

        static void probe(final Context ctx, final Handler mainHandler, final Callback callback) {
            mainHandler.post(new Runnable() {
                @Override
                public void run() {
                    if (Build.VERSION.SDK_INT < 33) {
                        callback.onFail("api_too_low");
                        return;
                    }
                    SpeechRecognizer sr = null;
                    try {
                        sr = SpeechRecognizer.createOnDeviceSpeechRecognizer(ctx);
                        final SpeechRecognizer finalSr = sr;

                        Intent intent = new Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH);
                        intent.putExtra(RecognizerIntent.EXTRA_LANGUAGE_MODEL, RecognizerIntent.LANGUAGE_MODEL_FREE_FORM);
                        intent.putExtra(RecognizerIntent.EXTRA_LANGUAGE, "zh-CN");
                        intent.putExtra(RecognizerIntent.EXTRA_PREFER_OFFLINE, true);

                        sr.checkRecognitionSupport(intent, ctx.getMainExecutor(), new android.speech.RecognitionSupportCallback() {
                            @Override
                            public void onSupportResult(@NonNull android.speech.RecognitionSupport support) {
                                List<String> installed;
                                try {
                                    installed = support.getInstalledOnDeviceLanguages();
                                } catch (Throwable t) {
                                    installed = null;
                                }
                                callback.onResult(true, installed);
                                destroyQuietly(finalSr);
                            }

                            @Override
                            public void onError(int error) {
                                callback.onFail("support_error_" + error);
                                destroyQuietly(finalSr);
                            }
                        });
                    } catch (Throwable t) {
                        destroyQuietly(sr);
                        callback.onFail("probe_failed");
                    }
                }
            });
        }

        private static void destroyQuietly(SpeechRecognizer sr) {
            if (sr == null) {
                return;
            }
            try {
                sr.destroy();
            } catch (Throwable ignored) {
                // ignore
            }
        }
    }
}
