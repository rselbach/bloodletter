// GApplication owns the session bus name. Blood drives the default GIO
// context and consumes one launch at a time, outside of modal file actions.
#include <gio/gio.h>
#include <stdint.h>
#include <string.h>

static GApplication *app;
static GQueue requests = G_QUEUE_INIT;

static void activate(GApplication *, gpointer) {
    g_queue_push_tail(&requests, g_string_new(NULL));
}

static void opened(GApplication *, GFile **files, gint count, const char *, gpointer) {
    GString *paths = g_string_new(NULL);
    for (gint i = 0; i < count; ++i) {
        g_autofree char *path = g_file_get_path(files[i]);
        if (!path || !g_utf8_validate(path, -1, NULL)) continue;
        if (paths->len) g_string_append_c(paths, '\0');
        g_string_append(paths, path);
    }
    g_queue_push_tail(&requests, paths);
}

int32_t bl_desktop_start(const uint8_t *args, size_t len) {
    app = g_application_new("local.bloodletter.editor", G_APPLICATION_HANDLES_OPEN);
    g_signal_connect(app, "activate", G_CALLBACK(activate), NULL);
    g_signal_connect(app, "open", G_CALLBACK(opened), NULL);
    if (!g_application_register(app, NULL, NULL)) return 0;
    GDBusConnection *bus = g_application_get_dbus_connection(app);
    if (bus) g_dbus_connection_set_exit_on_close(bus, FALSE);
    if (!g_application_get_is_remote(app)) return 0;

    if (!len) {
        g_application_activate(app);
    } else {
        g_autoptr(GPtrArray) files = g_ptr_array_new_with_free_func(g_object_unref);
        // Resolve relative filenames in the calling process's working directory.
        const char *names = (const char *)args;
        for (size_t pos = 0; pos < len;) {
            const char *end = memchr(names + pos, 0, len - pos);
            size_t n = end ? (size_t)(end - names) - pos : len - pos;
            g_autofree char *name = g_strndup(names + pos, n);
            g_ptr_array_add(files, g_file_new_for_path(name));
            pos += n + 1;
        }
        g_application_open(app, (GFile **)files->pdata, (gint)files->len, "");
    }
    return g_dbus_connection_flush_sync(bus, NULL, NULL) ? 1 : -1;
}

int64_t bl_desktop_poll(void) {
    while (g_main_context_iteration(NULL, FALSE)) {}
    GString *paths = g_queue_peek_head(&requests);
    return paths ? (int64_t)paths->len : -1;
}

void bl_desktop_read(uint8_t *out, size_t len) {
    GString *paths = g_queue_pop_head(&requests);
    if (!paths) return;
    if (len && paths->len == len) memcpy(out, paths->str, len);
    g_string_free(paths, TRUE);
}

void bl_desktop_stop(void) {
    g_clear_object(&app);
    while (!g_queue_is_empty(&requests)) g_string_free(g_queue_pop_head(&requests), TRUE);
}
