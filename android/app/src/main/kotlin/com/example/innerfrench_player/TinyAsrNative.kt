package com.example.innerfrench_player

/**
 * JNI wrapper over `libtinyasr_jni.so` (built in CI from `dkaraush/tinyasr`
 * + `android/app/src/main/cpp/tinyasr_jni.c`).
 */
object TinyAsrNative {
    val isAvailable: Boolean = try {
        System.loadLibrary("tinyasr_jni")
        true
    } catch (_: UnsatisfiedLinkError) {
        false
    }

    @JvmStatic
    external fun nativeVersion(): Int

    @JvmStatic
    external fun nativeLoadModels(
        asrPath: String,
        vadPath: String,
        threads: Int,
    ): Long

    @JvmStatic
    external fun nativeFreeModels(modelsPtr: Long)

    @JvmStatic
    external fun nativeFileNew(
        modelsPtr: Long,
        lang: String,
        beam: Int,
    ): Long

    @JvmStatic
    external fun nativeFilePush(
        filePtr: Long,
        pcm: FloatArray,
        count: Int,
    )

    @JvmStatic
    external fun nativeFileFinish(filePtr: Long)

    @JvmStatic
    external fun nativeFileNext(filePtr: Long): String?

    @JvmStatic
    external fun nativeFileProgress(filePtr: Long): Float

    @JvmStatic
    external fun nativeFilePosition(filePtr: Long): Float

    @JvmStatic
    external fun nativeFileFree(filePtr: Long)
}
