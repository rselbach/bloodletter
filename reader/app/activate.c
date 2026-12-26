// Blood exposes an opaque handle. Ask the X11 window manager to activate
// the matching client without depending on the host's private structures.
#include <glib.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <xcb/xcb.h>

static xcb_atom_t atom(xcb_connection_t *c, const char *name) {
    g_autofree xcb_intern_atom_reply_t *reply = xcb_intern_atom_reply(
        c, xcb_intern_atom(c, 1, strlen(name), name), NULL);
    return reply ? reply->atom : XCB_NONE;
}

static void request_activation(xcb_connection_t *c, xcb_window_t root,
                               const uint8_t *title, size_t len) {
    xcb_atom_t clients = atom(c, "_NET_CLIENT_LIST");
    xcb_atom_t pid = atom(c, "_NET_WM_PID");
    xcb_atom_t active = atom(c, "_NET_ACTIVE_WINDOW");
    if (!clients || !pid || !active) return;

    g_autofree xcb_get_property_reply_t *list = xcb_get_property_reply(c,
        xcb_get_property(c, 0, root, clients, XCB_ATOM_WINDOW, 0, 4096), NULL);
    if (!list || list->format != 32) return;
    xcb_window_t *ids = xcb_get_property_value(list);
    g_autofree xcb_get_property_cookie_t *cookies = g_new(xcb_get_property_cookie_t, list->value_len);
    for (uint32_t i = 0; i < list->value_len; ++i) {
        cookies[i] = xcb_get_property(c, 0, ids[i], pid, XCB_ATOM_CARDINAL, 0, 1);
    }
    for (uint32_t i = 0; i < list->value_len; ++i) {
        g_autofree xcb_get_property_reply_t *owner = xcb_get_property_reply(c, cookies[i], NULL);
        if (!owner || owner->format != 32 || owner->value_len != 1 ||
            *(uint32_t *)xcb_get_property_value(owner) != (uint32_t)getpid()) continue;
        g_autofree xcb_get_property_reply_t *name = xcb_get_property_reply(c,
            xcb_get_property(c, 0, ids[i], XCB_ATOM_WM_NAME, XCB_ATOM_STRING, 0, 64), NULL);
        if (!name || name->format != 8 || name->value_len != len ||
            memcmp(xcb_get_property_value(name), title, len)) continue;

        xcb_client_message_event_t event = {
            .response_type = XCB_CLIENT_MESSAGE, .format = 32, .window = ids[i], .type = active,
            .data.data32 = {1, XCB_CURRENT_TIME}
        };
        xcb_void_cookie_t sent = xcb_send_event_checked(c, 0, root, XCB_EVENT_MASK_SUBSTRUCTURE_REDIRECT |
                       XCB_EVENT_MASK_SUBSTRUCTURE_NOTIFY, (const char *)&event);
        free(xcb_request_check(c, sent));
        return;
    }
}

void bl_desktop_activate(const uint8_t *title, size_t len) {
    if (!len || !g_getenv("DISPLAY") || g_getenv("WAYLAND_DISPLAY")) return;
    int screen;
    xcb_connection_t *c = xcb_connect(NULL, &screen);
    if (!xcb_connection_has_error(c)) {
        xcb_screen_iterator_t it = xcb_setup_roots_iterator(xcb_get_setup(c));
        while (it.rem && screen-- > 0) xcb_screen_next(&it);
        if (it.rem) request_activation(c, it.data->root, title, len);
    }
    xcb_disconnect(c);
}
