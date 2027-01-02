/* Thin JNI bridge around dkaraush/tinyasr C API (version 10).
 * Compiled in CI together with libtinyasr.a into libtinyasr_jni.so
 * for Android arm64-v8a.
 */
#include <jni.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#include "tinyasr.h"

static void throw_runtime(JNIEnv *env, const char *msg) {
    jclass ex = (*env)->FindClass(env, "java/lang/IllegalStateException");
    if (ex != NULL) {
        (*env)->ThrowNew(env, ex, msg ? msg : "tinyasr error");
    }
}

JNIEXPORT jint JNICALL
Java_com_example_innerfrench_1player_TinyAsrNative_nativeVersion(JNIEnv *env, jclass clazz) {
    (void)env;
    (void)clazz;
    return (jint)tinyasr_version();
}

JNIEXPORT jlong JNICALL
Java_com_example_innerfrench_1player_TinyAsrNative_nativeLoadModels(
    JNIEnv *env,
    jclass clazz,
    jstring asr_path_j,
    jstring vad_path_j,
    jint threads
) {
    (void)clazz;
    if (asr_path_j == NULL || vad_path_j == NULL) {
        throw_runtime(env, "Model paths must not be null");
        return 0;
    }
    const char *asr_path = (*env)->GetStringUTFChars(env, asr_path_j, NULL);
    const char *vad_path = (*env)->GetStringUTFChars(env, vad_path_j, NULL);
    char err[512];
    err[0] = '\0';

    tinyasr_models *models = tinyasr_load_file(asr_path, vad_path, err, sizeof(err));
    (*env)->ReleaseStringUTFChars(env, asr_path_j, asr_path);
    (*env)->ReleaseStringUTFChars(env, vad_path_j, vad_path);

    if (models == NULL) {
        throw_runtime(env, err[0] ? err : "Failed to load TinyASR models");
        return 0;
    }
    if (threads > 0) {
        tinyasr_set_threads(models, (uint32_t)threads);
    }
    return (jlong)(intptr_t)models;
}

JNIEXPORT void JNICALL
Java_com_example_innerfrench_1player_TinyAsrNative_nativeFreeModels(
    JNIEnv *env,
    jclass clazz,
    jlong models_ptr
) {
    (void)env;
    (void)clazz;
    if (models_ptr != 0) {
        tinyasr_free((tinyasr_models *)(intptr_t)models_ptr);
    }
}

JNIEXPORT jlong JNICALL
Java_com_example_innerfrench_1player_TinyAsrNative_nativeFileNew(
    JNIEnv *env,
    jclass clazz,
    jlong models_ptr,
    jstring lang_j,
    jint beam
) {
    (void)clazz;
    tinyasr_models *models = (tinyasr_models *)(intptr_t)models_ptr;
    if (models == NULL || lang_j == NULL) {
        throw_runtime(env, "Invalid models handle or language");
        return 0;
    }
    const char *lang = (*env)->GetStringUTFChars(env, lang_j, NULL);
    char err[512];
    err[0] = '\0';

    tinyasr_file *file = tinyasr_file_new(models, lang, (uint32_t)(beam < 0 ? 0 : beam), err, sizeof(err));
    (*env)->ReleaseStringUTFChars(env, lang_j, lang);

    if (file == NULL) {
        throw_runtime(env, err[0] ? err : "Failed to create TinyASR file recognizer");
        return 0;
    }
    return (jlong)(intptr_t)file;
}

JNIEXPORT void JNICALL
Java_com_example_innerfrench_1player_TinyAsrNative_nativeFilePush(
    JNIEnv *env,
    jclass clazz,
    jlong file_ptr,
    jfloatArray pcm_j,
    jint count
) {
    (void)clazz;
    tinyasr_file *file = (tinyasr_file *)(intptr_t)file_ptr;
    if (file == NULL || pcm_j == NULL || count <= 0) return;

    jfloat *pcm = (*env)->GetFloatArrayElements(env, pcm_j, NULL);
    if (pcm == NULL) return;
    tinyasr_file_push(file, (const float *)pcm, (size_t)count);
    (*env)->ReleaseFloatArrayElements(env, pcm_j, pcm, JNI_ABORT);
}

JNIEXPORT void JNICALL
Java_com_example_innerfrench_1player_TinyAsrNative_nativeFileFinish(
    JNIEnv *env,
    jclass clazz,
    jlong file_ptr
) {
    (void)env;
    (void)clazz;
    tinyasr_file *file = (tinyasr_file *)(intptr_t)file_ptr;
    if (file != NULL) {
        tinyasr_file_finish(file);
    }
}

JNIEXPORT jstring JNICALL
Java_com_example_innerfrench_1player_TinyAsrNative_nativeFileNext(
    JNIEnv *env,
    jclass clazz,
    jlong file_ptr
) {
    (void)clazz;
    tinyasr_file *file = (tinyasr_file *)(intptr_t)file_ptr;
    if (file == NULL) return NULL;
    const char *json = tinyasr_file_next(file);
    if (json == NULL) return NULL;
    return (*env)->NewStringUTF(env, json);
}

JNIEXPORT jfloat JNICALL
Java_com_example_innerfrench_1player_TinyAsrNative_nativeFileProgress(
    JNIEnv *env,
    jclass clazz,
    jlong file_ptr
) {
    (void)env;
    (void)clazz;
    return tinyasr_file_progress((const tinyasr_file *)(intptr_t)file_ptr);
}

JNIEXPORT jfloat JNICALL
Java_com_example_innerfrench_1player_TinyAsrNative_nativeFilePosition(
    JNIEnv *env,
    jclass clazz,
    jlong file_ptr
) {
    (void)env;
    (void)clazz;
    return tinyasr_file_position((const tinyasr_file *)(intptr_t)file_ptr);
}

JNIEXPORT void JNICALL
Java_com_example_innerfrench_1player_TinyAsrNative_nativeFileFree(
    JNIEnv *env,
    jclass clazz,
    jlong file_ptr
) {
    (void)env;
    (void)clazz;
    if (file_ptr != 0) {
        tinyasr_file_free((tinyasr_file *)(intptr_t)file_ptr);
    }
}
