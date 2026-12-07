#include "feather_extract.h"

#include <jni.h>
#include <limits.h>
#include <stdint.h>
#include <string.h>

typedef struct {
    JNIEnv *env;
    jobject extractor_obj;
    jmethodID dispatch_mid;
    jlong token;
    int java_exception_pending;
} jni_progress_ctx_t;

static jlong clamp_u64_to_jlong(uint64_t val) {
    return (val > (uint64_t)INT64_MAX) ? (jlong)INT64_MAX : (jlong)val;
}

static void throw_java_exception(JNIEnv *env, const char *class_name, const char *message) {
    if ((*env)->ExceptionCheck(env)) {
        return;
    }
    jclass ex_cls = (*env)->FindClass(env, class_name);
    if (ex_cls == NULL) {
        return;
    }
    (*env)->ThrowNew(
        env,
        ex_cls,
        (message != NULL && message[0] != '\0') ? message : "Native extraction failed"
    );
    (*env)->DeleteLocalRef(env, ex_cls);
}

static int jni_progress_trampoline(
    uint64_t bytes_read,
    uint64_t total_bytes,
    uint64_t entries_extracted,
    void *user_data
) {
    jni_progress_ctx_t *ctx = (jni_progress_ctx_t *)user_data;
    if (ctx == NULL || ctx->env == NULL || ctx->dispatch_mid == NULL) {
        return 0;
    }
    if ((*ctx->env)->ExceptionCheck(ctx->env)) {
        ctx->java_exception_pending = 1;
        return 1;
    }

    jlong j_read = clamp_u64_to_jlong(bytes_read);
    jlong j_total = clamp_u64_to_jlong(total_bytes);
    jlong j_entries = clamp_u64_to_jlong(entries_extracted);

    jboolean cancelled = (*ctx->env)->CallBooleanMethod(
        ctx->env,
        ctx->extractor_obj,
        ctx->dispatch_mid,
        ctx->token,
        j_read,
        j_total,
        j_entries
    );

    if ((*ctx->env)->ExceptionCheck(ctx->env)) {
        ctx->java_exception_pending = 1;
        return 1;
    }

    return cancelled ? 1 : 0;
}

JNIEXPORT jstring JNICALL
Java_io_github_mjyoke1111_dsh_1feather_runtime_NativeExtractor_nativeExtractZstdTar(
    JNIEnv *env,
    jobject thiz,
    jstring j_archive_path,
    jstring j_dest_dir_path,
    jstring j_expected_sha256_hex,
    jint workers,
    jlong callback_token,
    jlongArray j_stats_out
) {
    if (j_archive_path == NULL || j_dest_dir_path == NULL) {
        throw_java_exception(env, "java/io/IOException", "archivePath and destDirPath must not be null");
        return NULL;
    }
    if (j_stats_out == NULL || (*env)->GetArrayLength(env, j_stats_out) < 4) {
        throw_java_exception(env, "java/io/IOException", "statsOut must be a LongArray of length >= 4");
        return NULL;
    }

    const char *archive_path = (*env)->GetStringUTFChars(env, j_archive_path, NULL);
    if (archive_path == NULL) {
        return NULL;
    }

    const char *dest_dir_path = (*env)->GetStringUTFChars(env, j_dest_dir_path, NULL);
    if (dest_dir_path == NULL) {
        (*env)->ReleaseStringUTFChars(env, j_archive_path, archive_path);
        return NULL;
    }

    const char *expected_sha256_hex = NULL;
    if (j_expected_sha256_hex != NULL) {
        expected_sha256_hex = (*env)->GetStringUTFChars(env, j_expected_sha256_hex, NULL);
        if (expected_sha256_hex == NULL) {
            (*env)->ReleaseStringUTFChars(env, j_dest_dir_path, dest_dir_path);
            (*env)->ReleaseStringUTFChars(env, j_archive_path, archive_path);
            return NULL;
        }
    }

    jclass clazz = (*env)->GetObjectClass(env, thiz);
    if (clazz == NULL) {
        if (expected_sha256_hex != NULL) {
            (*env)->ReleaseStringUTFChars(env, j_expected_sha256_hex, expected_sha256_hex);
        }
        (*env)->ReleaseStringUTFChars(env, j_dest_dir_path, dest_dir_path);
        (*env)->ReleaseStringUTFChars(env, j_archive_path, archive_path);
        return NULL;
    }

    jmethodID dispatch_mid = (*env)->GetMethodID(env, clazz, "dispatchProgress", "(JJJJ)Z");
    (*env)->DeleteLocalRef(env, clazz);
    if (dispatch_mid == NULL) {
        if (expected_sha256_hex != NULL) {
            (*env)->ReleaseStringUTFChars(env, j_expected_sha256_hex, expected_sha256_hex);
        }
        (*env)->ReleaseStringUTFChars(env, j_dest_dir_path, dest_dir_path);
        (*env)->ReleaseStringUTFChars(env, j_archive_path, archive_path);
        return NULL;
    }

    jni_progress_ctx_t progress_ctx;
    progress_ctx.env = env;
    progress_ctx.extractor_obj = thiz;
    progress_ctx.dispatch_mid = dispatch_mid;
    progress_ctx.token = callback_token;
    progress_ctx.java_exception_pending = 0;

    feather_extract_options_t opts;
    memset(&opts, 0, sizeof(opts));
    opts.worker_threads = (int)workers;
    opts.progress_interval_bytes = 512u * 1024u;
    opts.progress_cb = jni_progress_trampoline;
    opts.progress_user_data = &progress_ctx;
    opts.expected_sha256_hex = expected_sha256_hex;

    feather_extract_stats_t stats;
    memset(&stats, 0, sizeof(stats));
    char err_buf[384];
    err_buf[0] = '\0';

    int rc = feather_extract_zstd_tar(
        archive_path,
        dest_dir_path,
        &opts,
        &stats,
        err_buf,
        sizeof(err_buf)
    );

    if (expected_sha256_hex != NULL) {
        (*env)->ReleaseStringUTFChars(env, j_expected_sha256_hex, expected_sha256_hex);
    }
    (*env)->ReleaseStringUTFChars(env, j_dest_dir_path, dest_dir_path);
    (*env)->ReleaseStringUTFChars(env, j_archive_path, archive_path);

    if (progress_ctx.java_exception_pending || (*env)->ExceptionCheck(env)) {
        return NULL;
    }

    if (rc == FEATHER_EXTRACT_OK) {
        jlong out_vals[4];
        out_vals[0] = clamp_u64_to_jlong(stats.bytes_read);
        out_vals[1] = clamp_u64_to_jlong(stats.uncompressed_bytes);
        out_vals[2] = clamp_u64_to_jlong(stats.entries_extracted);
        out_vals[3] = clamp_u64_to_jlong(stats.elapsed_ms);
        (*env)->SetLongArrayRegion(env, j_stats_out, 0, 4, out_vals);
        if ((*env)->ExceptionCheck(env)) {
            return NULL;
        }
        return (*env)->NewStringUTF(env, stats.computed_sha256);
    }

    if (rc == FEATHER_EXTRACT_CANCELLED) {
        throw_java_exception(
            env,
            "java/io/InterruptedIOException",
            err_buf[0] != '\0' ? err_buf : "Native zstd tar extraction cancelled"
        );
        return NULL;
    }

    if (rc == FEATHER_EXTRACT_ERR_CHECKSUM) {
        throw_java_exception(
            env,
            "java/io/IOException",
            err_buf[0] != '\0' ? err_buf : "Archive SHA-256 mismatch"
        );
        return NULL;
    }

    throw_java_exception(
        env,
        "java/io/IOException",
        err_buf[0] != '\0' ? err_buf : "Native zstd tar extraction failed"
    );
    return NULL;
}
