// Run from a temporary user installation with the actual release tarball.
// Include the native adapter so the application never exposes a test key or
// an entry point to install an arbitrary file.
#include "../reader/app/updates.c"

static void check_signature(void) {
    // A separate test key signed "bloodletter-update-feed-v1\nGreendale".
    const char *key = "sEZ7c86w/GYTUJHilhM1P8KTZZKat8yKWhQp9Ge7d9A=";
    const uint8_t payload[] = "R3JlZW5kYWxl";
    uint8_t sig[] = "Di+F44BP3qdTsJIKMh2rqiCiGLh6Yev/YWWTX39a3bwS"
                    "OcZgOZZqztSE8wo1OuOOhHBMHiMkYok8w7S/Rw4ZDg==";
    uint8_t out[32];
    size_t n = sizeof(payload) - 1, m = sizeof(sig) - 1;
    g_assert_cmpint(verify(key, payload, n, sig, m, out, sizeof(out)), ==, 9);
    g_assert_cmpmem(out, 9, "Greendale", 9);
    g_assert_cmpint(bl_update_verify(payload, n, sig, m, out, sizeof(out)), ==, 0);
    sig[0] = 'A';
    g_assert_cmpint(verify(key, payload, n, sig, m, out, sizeof(out)), ==, 0);
}

static void check_progress(void) {
    Request request = {.limit = 8, .hash = "test"};
    uint8_t bytes[9];
    g_autoptr(GInputStream) stream = g_memory_input_stream_new_from_data("Troy", 4, NULL);
    g_assert_cmpint(read_body(stream, &request, bytes), ==, 4);
    g_assert_cmpint(bl_update_progress(), ==, 50);
    g_assert_false(valid_body(&request, bytes, 4));
    g_autoptr(GInputStream) full = g_memory_input_stream_new_from_data("Greendale", 9, NULL);
    g_assert_cmpint(read_body(full, &request, bytes), ==, -1);
    g_assert_cmpint(bl_update_progress(), ==, 99);
}

int main(int argc, char **argv) {
    g_assert_cmpint(argc, ==, 3);
    check_signature();
    check_progress();
    char *data;
    size_t len;
    g_assert_true(g_file_get_contents(argv[1], &data, &len, NULL));
    Request request = {.limit = len};
    g_autofree char *hash = g_compute_checksum_for_data(G_CHECKSUM_SHA256, (uint8_t *)data, len);
    g_strlcpy(request.hash, hash, sizeof(request.hash));
    g_assert_true(valid_body(&request, (uint8_t *)data, len));
    g_assert_false(valid_body(&request, (uint8_t *)data, len - 1));
    data[0] ^= 1;
    g_assert_false(valid_body(&request, (uint8_t *)data, len));
    data[0] ^= 1;
    g_autoptr(GBytes) archive = g_bytes_new_take(data, len);
    g_assert_true(bl_update_local());
    received = g_bytes_ref(archive);
    g_assert_false(bl_update_install((const uint8_t *)"wrong version", 13));
    g_assert_true(bl_update_local());
    received = g_bytes_ref(archive);
    g_assert_true(bl_update_install((const uint8_t *)argv[2], strlen(argv[2])));
    // The older process now points at an unlinked inode and cannot update twice.
    g_assert_false(bl_update_local());
    return 0;
}
