// One FileChooser request per process. All callbacks run on the main context
// pumped by the Blood event loop, including while a dialog is open.
#include <gio/gio.h>
#include <stdint.h>
#include <string.h>

#define DESKTOP "org.freedesktop.portal.Desktop"
#define ROOT "/org/freedesktop/portal/desktop"
#define REQUEST "org.freedesktop.portal.Request"

enum { WAITING, CANCELLED = -1, FAILED = -2 };
static struct {
    GDBusConnection *bus;
    guint response, owner;
    char *handle;
    GString *paths;
    gboolean save;
    int status;
} picker;

static void finish(void) {
    g_dbus_connection_signal_unsubscribe(picker.bus, picker.response);
    g_dbus_connection_signal_unsubscribe(picker.bus, picker.owner);
    g_clear_object(&picker.bus);
    g_clear_pointer(&picker.handle, g_free);
    if (picker.paths) g_string_free(picker.paths, TRUE);
    picker.paths = NULL;
}

void bl_portal_cancel(void) {
    if (!picker.bus) return;
    g_dbus_connection_call(picker.bus, DESKTOP, picker.handle, REQUEST, "Close",
                           NULL, NULL, G_DBUS_CALL_FLAGS_NO_AUTO_START, -1, NULL, NULL, NULL);
    // This may be the last reference to the session connection.
    g_dbus_connection_flush_sync(picker.bus, NULL, NULL);
    finish();
}

static void response(GDBusConnection *, const char *, const char *path, const char *,
                     const char *, GVariant *args, gpointer) {
    if (picker.status != WAITING || g_strcmp0(path, picker.handle)) return;
    picker.status = FAILED;
    if (!g_variant_is_of_type(args, G_VARIANT_TYPE("(ua{sv})"))) return;

    guint32 code;
    g_autoptr(GVariant) results = NULL;
    g_variant_get(args, "(u@a{sv})", &code, &results);
    if (code == 1) picker.status = CANCELLED;
    if (code != 0) return;

    g_autoptr(GVariant) uris = g_variant_lookup_value(results, "uris", G_VARIANT_TYPE_STRING_ARRAY);
    if (!uris || !g_variant_n_children(uris) || (picker.save && g_variant_n_children(uris) != 1)) return;
    // Filenames can contain newlines. Only NUL is an unambiguous separator.
    picker.paths = g_string_new(NULL);
    GVariantIter it;
    g_variant_iter_init(&it, uris);
    const char *uri;
    while (g_variant_iter_next(&it, "&s", &uri)) {
        g_autofree char *host = NULL;
        g_autofree char *file = g_filename_from_uri(uri, &host, NULL);
        if (host && *host && g_ascii_strcasecmp(host, "localhost")) return;
        if (!file || !g_path_is_absolute(file) || !g_utf8_validate(file, -1, NULL)) return;
        if (picker.paths->len) g_string_append_c(picker.paths, '\0');
        g_string_append(picker.paths, file);
    }
    if (picker.paths->len <= INT32_MAX) picker.status = (int32_t)picker.paths->len;
}

static void owner_changed(GDBusConnection *, const char *, const char *, const char *,
                          const char *, GVariant *args, gpointer) {
    const char *previous;
    g_variant_get_child(args, 1, "&s", &previous);
    if (*previous && picker.status == WAITING) picker.status = FAILED;
}

static void started(GObject *source, GAsyncResult *result, gpointer token) {
    g_autoptr(GVariant) reply = g_dbus_connection_call_finish(G_DBUS_CONNECTION(source), result, NULL);
    // A cancelled request's reply can arrive after another chooser opened.
    if (source != G_OBJECT(picker.bus) || picker.response != GPOINTER_TO_UINT(token) || picker.status != WAITING) return;
    if (!reply) {
        picker.status = FAILED;
        return;
    }
    g_free(picker.handle);
    g_variant_get(reply, "(o)", &picker.handle);
}

int32_t bl_portal_begin(int32_t save, const uint8_t *bytes, size_t len) {
    if (picker.bus) return 0;
    picker.bus = g_bus_get_sync(G_BUS_TYPE_SESSION, NULL, NULL);
    if (!picker.bus) return 0;
    g_dbus_connection_set_exit_on_close(picker.bus, FALSE);
    picker.status = WAITING;
    picker.save = save;

    // Subscribe before sending. A fast response can precede the method reply.
    g_autofree char *sender = g_strdup(g_dbus_connection_get_unique_name(picker.bus) + 1);
    g_autofree char *token = g_uuid_string_random();
    picker.handle = g_strdup_printf(ROOT "/request/%s/%s", g_strdelimit(sender, ".", '_'),
                                    g_strdelimit(token, "-", '_'));
    picker.response = g_dbus_connection_signal_subscribe(picker.bus, DESKTOP, REQUEST, "Response",
        NULL, NULL, G_DBUS_SIGNAL_FLAGS_NONE, response, NULL, NULL);
    picker.owner = g_dbus_connection_signal_subscribe(picker.bus, "org.freedesktop.DBus",
        "org.freedesktop.DBus", "NameOwnerChanged", "/org/freedesktop/DBus", DESKTOP,
        G_DBUS_SIGNAL_FLAGS_NONE, owner_changed, NULL, NULL);

    GVariantBuilder opts;
    g_variant_builder_init(&opts, G_VARIANT_TYPE_VARDICT);
    g_variant_builder_add(&opts, "{sv}", "handle_token", g_variant_new_string(token));
    g_variant_builder_add(&opts, "{sv}", "filters", g_variant_new_parsed(
        "[('Markdown', [(uint32 0, '*.md'), (0, '*.markdown')]), ('All files', [(0, '*')])]"));
    g_autofree char *file = len ? g_strndup((const char *)bytes, len) : NULL;
    if (file) {
        g_autofree char *folder = g_path_get_dirname(file);
        g_variant_builder_add(&opts, "{sv}", "current_folder", g_variant_new_bytestring(folder));
    }
    if (!save) g_variant_builder_add(&opts, "{sv}", "multiple", g_variant_new_boolean(TRUE));
    if (save) {
        g_autofree char *name = file ? g_path_get_basename(file) : g_strdup("Untitled.md");
        g_variant_builder_add(&opts, "{sv}", "current_name", g_variant_new_string(name));
    }
    // Blood's host handle is opaque, not an XID or exported Wayland surface.
    g_dbus_connection_call(picker.bus, DESKTOP, ROOT, "org.freedesktop.portal.FileChooser",
        save ? "SaveFile" : "OpenFile", g_variant_new("(ssa{sv})", "", save ? "Save As" : "Open", &opts),
        G_VARIANT_TYPE("(o)"), G_DBUS_CALL_FLAGS_NONE, -1, NULL, started, GUINT_TO_POINTER(picker.response));
    return 1;
}

// Zero while pending, a negative status, or the byte count of the UTF-8 paths.
int32_t bl_portal_poll(void) {
    if (!picker.bus) return FAILED;
    while (g_main_context_iteration(NULL, FALSE)) {}
    if (picker.status == WAITING && g_dbus_connection_is_closed(picker.bus)) picker.status = FAILED;
    int status = picker.status;
    if (status < 0) finish();
    return status;
}

void bl_portal_read(uint8_t *out, size_t len) {
    if (!picker.bus) return;
    if (picker.status > 0 && (size_t)picker.status == len) memcpy(out, picker.paths->str, len);
    finish();
}
