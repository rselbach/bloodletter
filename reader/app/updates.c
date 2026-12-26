// Linux services for the Blood updater. Only the signed, bounded archive is
// kept in memory between the background check and an approved application quit.
#define _GNU_SOURCE
#include <gio/gio.h>
#include <openssl/evp.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <fcntl.h>
#include <sys/file.h>
#include <sys/stat.h>
#include <unistd.h>

#if defined(__aarch64__)
#define ARCH "aarch64"
#elif defined(__x86_64__)
#define ARCH "x86_64"
#else
#define ARCH "unsupported"
#endif

#define FEED_LIMIT (64 * 1024)
#define ARCHIVE_LIMIT (128 * 1024 * 1024)
#define CONTEXT "bloodletter-update-feed-v1\n"
#define PUBLIC_KEY "2obyIySbPw8xSuXQwzSw2sCbOixUww08jk95se82unc="

int32_t bl_update_arch(uint8_t *out, size_t capacity) {
    if (capacity < strlen(ARCH)) return 0;
    memcpy(out, ARCH, strlen(ARCH));
    return strlen(ARCH);
}

static uint8_t *decode(const uint8_t *bytes, size_t len, size_t *size) {
    if (!len || len > FEED_LIMIT || len % 4) return NULL;
    g_autofree char *text = g_strndup((const char *)bytes, len);
    g_autofree uint8_t *data = g_base64_decode(text, size);
    g_autofree char *canonical = g_base64_encode(data, *size);
    if (strlen(canonical) != len || memcmp(canonical, bytes, len)) return NULL;
    return g_steal_pointer(&data);
}

static int32_t verify(const char *public_key, const uint8_t *payload, size_t plen,
                      const uint8_t *signature, size_t slen, uint8_t *out, size_t capacity) {
    size_t n, siglen, keylen;
    g_autofree uint8_t *raw = decode(payload, plen, &n);
    g_autofree uint8_t *sig = decode(signature, slen, &siglen);
    if (!raw || !sig || siglen != 64 || n > capacity) return 0;
    g_autofree uint8_t *key = g_base64_decode(public_key, &keylen);
    EVP_PKEY *pk = EVP_PKEY_new_raw_public_key(EVP_PKEY_ED25519, NULL, key, keylen);
    EVP_MD_CTX *ctx = EVP_MD_CTX_new();
    const size_t prefix = strlen(CONTEXT);
    g_autofree uint8_t *message = g_malloc(prefix + n);
    memcpy(message, CONTEXT, prefix);
    memcpy(message + prefix, raw, n);
    gboolean ok = pk && ctx && EVP_DigestVerifyInit(ctx, NULL, NULL, NULL, pk) == 1 &&
        EVP_DigestVerify(ctx, sig, siglen, message, prefix + n) == 1;
    EVP_MD_CTX_free(ctx);
    EVP_PKEY_free(pk);
    if (!ok) return 0;
    memcpy(out, raw, n);
    return (int32_t)n;
}

int32_t bl_update_verify(const uint8_t *payload, size_t plen, const uint8_t *signature,
                         size_t slen, uint8_t *out, size_t capacity) {
    return verify(PUBLIC_KEY, payload, plen, signature, slen, out, capacity);
}

// The GIO main context is pumped by bl_desktop_poll. A single transfer is
// shared by all windows. Bound the pipe even on curl versions that only check
// Content-Length before starting a download.
static GSubprocess *transfer;
static GBytes *received;
static int32_t result;
static gint percent;

typedef struct {
    size_t limit;
    char hash[65];
} Request;

static gboolean valid_body(const Request *request, const uint8_t *bytes, size_t size) {
    if (!size || size > request->limit) return FALSE;
    if (!request->hash[0]) return TRUE; // Feed signature is verified after decoding.
    if (size != request->limit) return FALSE;
    g_autofree char *hash = g_compute_checksum_for_data(G_CHECKSUM_SHA256, bytes, size);
    return !strcmp(hash, request->hash);
}

static gssize read_body(GInputStream *pipe, const Request *request, uint8_t *bytes) {
    size_t size = 0;
    while (size <= request->limit) {
        size_t count = MIN(65536, request->limit + 1 - size);
        gssize n = g_input_stream_read(pipe, bytes + size, count, NULL, NULL);
        if (n < 0) return -1;
        if (!n) return (gssize)size;
        size += n;
        // Only archives have an exact signed length. Reserve completion for
        // the curl exit status and checksum check.
        if (request->hash[0]) g_atomic_int_set(&percent, (gint)MIN(99, size * 100 / request->limit));
    }
    return -1;
}

static void fetch(GTask *task, gpointer source, gpointer data, GCancellable *) {
    Request *request = data;
    GSubprocess *child = G_SUBPROCESS(source);
    GInputStream *pipe = g_subprocess_get_stdout_pipe(child);
    g_autofree uint8_t *bytes = g_malloc(request->limit + 1);
    gssize size = read_body(pipe, request, bytes);
    if (size < 0) {
        g_subprocess_force_exit(child);
        g_task_return_pointer(task, NULL, NULL);
        return;
    }
    gboolean ok = g_subprocess_wait_check(child, NULL, NULL) && valid_body(request, bytes, size);
    GBytes *body = ok ? g_bytes_new_take(g_steal_pointer(&bytes), size) : NULL;
    g_task_return_pointer(task, body, (GDestroyNotify)g_bytes_unref);
}

static void complete(GObject *, GAsyncResult *task, gpointer) {
    received = g_task_propagate_pointer(G_TASK(task), NULL);
    result = received ? (int32_t)g_bytes_get_size(received) : -1;
    g_clear_object(&transfer);
}

int32_t bl_update_fetch(const uint8_t *url, size_t len, uint64_t limit,
                        const uint8_t *hash, size_t hashlen) {
    if (transfer || !limit || limit > ARCHIVE_LIMIT ||
        (hashlen ? hashlen != 64 : limit > FEED_LIMIT)) return 0;
    g_clear_pointer(&received, g_bytes_unref);
    result = 0;
    g_atomic_int_set(&percent, 0);
    g_autofree char *address = g_strndup((const char *)url, len);
    g_autofree char *max = g_strdup_printf("%" G_GUINT64_FORMAT, limit);
    transfer = g_subprocess_new(G_SUBPROCESS_FLAGS_STDOUT_PIPE, NULL,
        "/usr/bin/curl", "--disable", "--silent", "--fail", "--location", "--proto", "=https",
        "--max-redirs", "5", "--max-time", "120", "--connect-timeout", "10",
        "--max-filesize", max, "--", address, NULL);
    if (!transfer) return 0;
    Request *request = g_new0(Request, 1);
    request->limit = limit;
    if (hashlen) memcpy(request->hash, hash, hashlen);
    g_autoptr(GTask) task = g_task_new(transfer, NULL, complete, NULL);
    g_task_set_task_data(task, request, g_free);
    g_task_run_in_thread(task, fetch);
    return 1;
}

int32_t bl_update_poll(void) { return result; }
int32_t bl_update_progress(void) { return g_atomic_int_get(&percent); }

void bl_update_read(uint8_t *out, size_t len) {
    if (received && len == g_bytes_get_size(received))
        memcpy(out, g_bytes_get_data(received, NULL), len);
    g_clear_pointer(&received, g_bytes_unref);
}

void bl_update_stop(void) {
    if (transfer) g_subprocess_force_exit(transfer);
    g_clear_pointer(&received, g_bytes_unref);
}

static const char *const files[] = {"bloodletter", "libwgpu_native.so", "LICENSE.blood.txt",
                                     "LICENSE.wgpu-native.txt", NULL};

static gboolean owned(const char *path, mode_t type) {
    struct stat st;
    return lstat(path, &st) == 0 && (st.st_mode & S_IFMT) == type &&
           st.st_uid == geteuid() && !(st.st_mode & 0022);
}

// A custom prefix, system package, or already-replaced executable must never
// update the user's default installation.
static char *installation(void) {
    if (geteuid() == 0) return NULL;
    g_autofree char *parent = g_build_filename(g_get_home_dir(), ".local", "lib", NULL);
    g_autofree char *dir = g_build_filename(parent, "bloodletter", NULL);
    g_autofree char *exe = g_build_filename(dir, "bloodletter", NULL);
    g_autofree char *running = g_file_read_link("/proc/self/exe", NULL);
    if (g_strcmp0(exe, running) || !owned(parent, S_IFDIR) || access(parent, W_OK) ||
        !owned(dir, S_IFDIR) || !owned(exe, S_IFREG)) return NULL;
    g_autoptr(GDir) entries = g_dir_open(dir, 0, NULL);
    if (!entries) return NULL;
    const char *entry;
    while ((entry = g_dir_read_name(entries)))
        if (!g_strv_contains(files, entry)) return NULL;
    return g_steal_pointer(&dir);
}

int32_t bl_update_local(void) {
    g_autofree char *dir = installation();
    return dir != NULL;
}

static gboolean unpack(const char *stage, GBytes *archive, const char *expected) {
    // Extract only signed runtime files. Never run a downloaded install script.
    g_autoptr(GSubprocessLauncher) launcher = g_subprocess_launcher_new(G_SUBPROCESS_FLAGS_STDIN_PIPE);
    g_subprocess_launcher_unsetenv(launcher, "TAR_OPTIONS");
    g_subprocess_launcher_setenv(launcher, "PATH", "/usr/bin:/bin", TRUE);
#define ROOT "bloodletter-linux-" ARCH "/"
    g_autoptr(GSubprocess) tar = g_subprocess_launcher_spawn(launcher, NULL,
        "/usr/bin/tar", "-xzf", "-", "-C", stage, "--strip-components=1", "--no-same-owner",
        ROOT "bloodletter", ROOT "libwgpu_native.so", ROOT "LICENSE.blood.txt",
        ROOT "LICENSE.wgpu-native.txt", NULL);
    if (!tar || !g_subprocess_communicate(tar, archive, NULL, NULL, NULL, NULL) ||
        !g_subprocess_get_successful(tar)) return FALSE;
    for (int i = 0; files[i]; ++i) {
        g_autofree char *path = g_build_filename(stage, files[i], NULL);
        if (!owned(path, S_IFREG)) return FALSE;
    }
    g_autofree char *exe = g_build_filename(stage, "bloodletter", NULL);
    g_autoptr(GSubprocess) probe = g_subprocess_new(G_SUBPROCESS_FLAGS_STDOUT_PIPE, NULL,
                                                    exe, "--version", NULL);
    g_autofree char *version = NULL;
    return probe && g_subprocess_communicate_utf8(probe, NULL, NULL, &version, NULL, NULL)
        && g_subprocess_get_successful(probe) && !g_strcmp0(version, expected);
}

int32_t bl_update_install(const uint8_t *version, size_t len) {
    g_autoptr(GBytes) archive = g_steal_pointer(&received);
    g_autofree char *dir = installation();
    if (!archive || !dir) return 0;
    g_autofree char *expected = g_strndup((const char *)version, len);
    g_autofree char *stage = g_strconcat(dir, ".XXXXXXXX", NULL);
    if (!g_mkdtemp(stage)) return 0;
    gboolean ok = FALSE;
    if (unpack(stage, archive, expected)) {
        // Serialize independent instances even without a desktop session bus.
        int lock = open(dir, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
        if (lock >= 0) {
            if (flock(lock, LOCK_EX | LOCK_NB) == 0 && bl_update_local())
                ok = renameat2(AT_FDCWD, stage, AT_FDCWD, dir, RENAME_EXCHANGE) == 0;
            close(lock);
        }
    }
    // On success stage now names the old runtime. Only remove our own files.
    for (int i = 0; files[i]; ++i) {
        g_autofree char *path = g_build_filename(stage, files[i], NULL);
        unlink(path);
    }
    rmdir(stage);
    return ok;
}

void bl_update_restart(const uint8_t *paths, size_t len) {
    g_autofree char *exe = g_build_filename(g_get_home_dir(), ".local", "lib", "bloodletter",
                                             "bloodletter", NULL);
    g_autoptr(GPtrArray) args = g_ptr_array_new_with_free_func(g_free);
    g_ptr_array_add(args, g_strdup(exe));
    for (size_t i = 0; i < len;) {
        size_t n = strnlen((const char *)paths + i, len - i);
        g_ptr_array_add(args, g_strndup((const char *)paths + i, n));
        i += n + 1;
    }
    g_ptr_array_add(args, NULL);
    execv(exe, (char *const *)args->pdata);
}
